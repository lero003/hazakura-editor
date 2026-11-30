import CryptoKit
import Darwin
import Foundation
import System
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIExternalAssetTransferTests {
    private typealias Transfer = AssistCoreAIExternalAssetTransfer
    private typealias Payload = AssistCoreAIManagedPayload

    @Test(.timeLimit(.minutes(1)))
    func anonymousTransferRestagesExactlyOnceAndCleansUpAfterUse() async throws {
        let fixture = try Fixture()
        let id = UUID()
        let nonce = UUID()
        let received = AsyncStream<Transfer.Received?>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let listener = XPCListener { incoming in
            incoming.accept(incomingMessageHandler: { (input: XPCDictionary) -> XPCDictionary? in
                received.continuation.yield(input.withUnsafeUnderlyingDictionary {
                    Transfer.decode($0, requestID: id, sessionNonce: nonce, pins: fixture.pins)
                })
                received.continuation.finish()
                return nil
            })
        }
        defer { listener.cancel(); received.continuation.finish() }
        let client = try XPCSession(endpoint: listener.endpoint, cancellationHandler: { _ in
            received.continuation.finish()
        })
        defer { client.cancel(reason: "Synthetic transfer finished") }
        let message = try Transfer.encode(requestID: id, sessionNonce: nonce, pins: fixture.pins) {
            try fixture.open($0)
        }
        try client.send(message: XPCDictionary(message))
        var replies = received.stream.makeAsyncIterator()
        let delivered = await replies.next()
        let assets = try #require(delivered ?? nil)
        let output = try await assets.withStagedPayload(in: fixture.destination) { root in
            let entries = try FileManager.default.subpathsOfDirectory(atPath: root.path)
            #expect(Set(entries) == ["first", "sub", "sub/second"])
            let contents = try fixture.pins.map { try Data(contentsOf: root.appending(path: $0.path)) }
            #expect(contents == fixture.contents)
            return contents
        }
        #expect(output == fixture.contents)
        #expect(try fixture.destinationEntries().isEmpty)
        await #expect(throws: Transfer.Failure.alreadyConsumed) {
            try await assets.withStagedPayload(in: fixture.destination) { _ in
                Issue.record("A received asset set is single use")
            }
        }
    }

    @Test func generationBindsTheNestedTransferToTheJobAndConfirmedSession() throws {
        let fixture = try Fixture()
        let nonce = UUID()
        let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: "合成原稿", instruction: "簡潔に")
        func newEnvelope() throws -> xpc_object_t {
            try Transfer.encodeGeneration(job, sessionNonce: nonce, pins: fixture.pins) { try fixture.open($0) }
        }
        let valid = try newEnvelope()
        let decoded = try #require(Transfer.decodeGeneration(valid, sessionNonce: nonce, pins: fixture.pins))
        #expect(decoded.job.requestID == job.requestID)
        #expect(decoded.job.selectedSource == job.selectedSource)
        #expect(Transfer.decodeGeneration(valid, sessionNonce: UUID(), pins: fixture.pins) == nil)

        let differentJob = AssistCoreAIJob(requestID: UUID(), model: job.model, operation: job.operation,
                                           selectedSource: job.selectedSource, instruction: job.instruction)
        let wrongJob = try newEnvelope()
        let encodedDifferentJob = try #require(AssistCoreAIXPCMessage.encodeRequest(differentJob))
        xpc_dictionary_set_value(wrongJob, "job", encodedDifferentJob)
        #expect(Transfer.decodeGeneration(wrongJob, sessionNonce: nonce, pins: fixture.pins) == nil)

        let extra = try newEnvelope()
        xpc_dictionary_set_string(extra, "path", "/synthetic")
        #expect(Transfer.decodeGeneration(extra, sessionNonce: nonce, pins: fixture.pins) == nil)
    }

    @Test func anUnconfiguredExecutorDiscardsTheUnconsumedGrantWithoutFallingBack() async throws {
        let fixture = try Fixture()
        let nonce = UUID()
        let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: "合成原稿", instruction: "")
        let message = try Transfer.encodeGeneration(job, sessionNonce: nonce, pins: fixture.pins) { try fixture.open($0) }
        let decoded = try #require(Transfer.decodeGeneration(message, sessionNonce: nonce, pins: fixture.pins))
        await confirmation(expectedCount: 0) { managed in
            let owner = AssistCoreAIXPCExecutionOwner { _ in
                managed()
                return .success("配布モデルへの代替")
            }
            let reply = await owner.run(job, sessionNonce: nonce, source: .transferred(decoded.assets))
            #expect(reply?.result == .failure(.unavailable))
        }
        // Keep the Received object alive: release should not depend on deinit.
        await #expect(throws: Transfer.Failure.alreadyConsumed) {
            try await decoded.assets.withStagedPayload(in: fixture.destination) { _ in
                Issue.record("A rejected request retained its descriptors")
            }
        }
        #expect(try fixture.destinationEntries().isEmpty)
    }

    @Test func rejectsWrongCorrelationShapeAndDescriptors() throws {
        let fixture = try Fixture()
        let id = UUID()
        let nonce = UUID()
        func makeMessage() throws -> xpc_object_t {
            try Transfer.encode(requestID: id, sessionNonce: nonce, pins: fixture.pins) { try fixture.open($0) }
        }
        let valid = try makeMessage()
        func decode(_ message: xpc_object_t) -> Transfer.Received? {
            Transfer.decode(message, requestID: id, sessionNonce: nonce, pins: fixture.pins)
        }
        #expect(Transfer.decode(valid, requestID: UUID(), sessionNonce: nonce, pins: fixture.pins) == nil)
        #expect(Transfer.decode(valid, requestID: id, sessionNonce: UUID(), pins: fixture.pins) == nil)
        let extra = try makeMessage()
        xpc_dictionary_set_string(extra, "path", "/synthetic")
        #expect(decode(extra) == nil)
        let short = try makeMessage()
        xpc_dictionary_set_value(short, "assets", xpc_array_create(nil, 0))
        #expect(decode(short) == nil)
        let incorrectType = try makeMessage()
        let array = try #require(xpc_dictionary_get_value(incorrectType, "assets"))
        xpc_array_set_int64(array, 1, 0)
        #expect(decode(incorrectType) == nil)

        let writable = try fixture.open("sub/second", flags: O_RDWR)
        defer { try? writable.close() }
        let writableMessage = try makeMessage()
        let writableArray = try #require(xpc_dictionary_get_value(writableMessage, "assets"))
        let writableBox = try #require(xpc_fd_create(writable.rawValue))
        xpc_array_set_value(writableArray, 1, writableBox)
        #expect(decode(writableMessage) == nil)
        let directory = try FileDescriptor.open(FilePath(fixture.destination.path), .readOnly,
                                                options: [.directory, .closeOnExec])
        defer { try? directory.close() }
        let directoryMessage = try makeMessage()
        let directoryArray = try #require(xpc_dictionary_get_value(directoryMessage, "assets"))
        let directoryBox = try #require(xpc_fd_create(directory.rawValue))
        xpc_array_set_value(directoryArray, 1, directoryBox)
        #expect(decode(directoryMessage) == nil)
    }

    @Test func rejectsExecuteOnlyDescriptors() throws {
        let fixture = try Fixture()
        let id = UUID()
        let nonce = UUID()
        try FileManager.default.setAttributes([.posixPermissions: 0o700],
                                             ofItemAtPath: fixture.directory.appending(path: "sub/second").path)
        #expect(throws: Transfer.Failure.invalidDescriptor) {
            try Transfer.encode(requestID: id, sessionNonce: nonce, pins: fixture.pins) {
                try fixture.open($0, flags: $0 == "sub/second" ? O_EXEC : O_RDONLY)
            }
        }
        let message = try Transfer.encode(requestID: id, sessionNonce: nonce, pins: fixture.pins) { try fixture.open($0) }
        let descriptor = try fixture.open("sub/second", flags: O_EXEC)
        defer { try? descriptor.close() }
        let box = try #require(xpc_fd_create(descriptor.rawValue))
        let array = try #require(xpc_dictionary_get_value(message, "assets"))
        xpc_array_set_value(array, 1, box)
        #expect(Transfer.decode(message, requestID: id, sessionNonce: nonce, pins: fixture.pins) == nil)
    }

    @Test func stopsBeforeUseWhenTransferredBytesDoNotMatchThePin() async throws {
        let fixture = try Fixture()
        let id = UUID()
        let nonce = UUID()
        // Same-size files, reversed. Shape and access mode alone must not authorize use.
        let message = try Transfer.encode(requestID: id, sessionNonce: nonce, pins: fixture.pins) {
            try fixture.open($0 == "first" ? "sub/second" : "first")
        }
        let assets = try #require(Transfer.decode(message, requestID: id, sessionNonce: nonce, pins: fixture.pins))
        await #expect(throws: Payload.StagingError.invalidPayload) {
            try await assets.withStagedPayload(in: fixture.destination) { _ in
                Issue.record("Unverified assets must not reach the consumer")
            }
        }
        #expect(try fixture.destinationEntries().isEmpty)
    }

    private final class Fixture: Sendable {
        let directory: URL
        let destination: URL
        let contents = [Data([0x41, 0x00]), Data([0x42, 0x00])]
        let pins: [Payload.FilePin]

        init() throws {
            let resolved = URL.temporaryDirectory.withUnsafeFileSystemRepresentation {
                $0.flatMap { Darwin.realpath($0, nil) }
            }
            let path = try #require(resolved)
            defer { free(path) }
            directory = URL(fileURLWithPath: String(cString: path), isDirectory: true)
                .appending(component: "hazakura-fd-transfer-\(UUID())", directoryHint: .isDirectory)
            destination = directory.appending(component: "destination", directoryHint: .isDirectory)
            pins = zip(["first", "sub/second"], contents).map { path, data in
                .init(path: path, byteCount: data.count, sha256: SHA256.hash(data: data)
                    .map { String(format: "%02x", $0) }.joined())
            }
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: false,
                                       attributes: [.posixPermissions: 0o700])
                try fm.createDirectory(at: directory.appending(component: "sub"), withIntermediateDirectories: false,
                                       attributes: [.posixPermissions: 0o700])
                for (pin, bytes) in zip(pins, contents) {
                    try bytes.write(to: directory.appending(path: pin.path), options: .withoutOverwriting)
                }
            } catch {
                try? fm.removeItem(at: directory)
                throw error
            }
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func open(_ path: String, flags: Int32 = O_RDONLY) throws -> FileDescriptor {
            let fd = Darwin.open(directory.appending(path: path).path, flags | O_CLOEXEC | O_NOFOLLOW_ANY)
            return FileDescriptor(rawValue: try #require(fd >= 0 ? fd : nil))
        }

        func destinationEntries() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: destination.path)
        }
    }
}
