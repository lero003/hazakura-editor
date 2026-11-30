import CryptoKit
import Darwin
import Foundation
import System
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedStageTreeTests {
    @Test func presentsExactReadOnlyTreeAndRemovesItAfterUse() async throws {
        try await withFixture { fixture in
            let result = try await confirmation { used in
                try await AssistCoreAIManagedPayload.withStagedTree(
                    fixture.pins, in: fixture.parent, openFile: { try fixture.openFile($0) }
                ) { tree in
                    used()
                    await Task.yield()
                    let entries = try FileManager.default.subpathsOfDirectory(atPath: tree.path)
                    #expect(tree.deletingLastPathComponent().path == fixture.parent.path)
                    #expect(Set(entries) == ["fixture.json", "decoder", "decoder/tokenizer", "decoder/tokenizer/weights.bin"])
                    for source in fixture.sources {
                        let url = tree.appending(path: source.pin.path, directoryHint: .notDirectory)
                        let actual = try Data(contentsOf: url)
                        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                        #expect(actual == source.bytes)
                        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o400)
                    }
                    return 42
                }
            }

            #expect(result == 42)
            let remaining = try fixture.parentEntries()
            #expect(remaining.isEmpty)
        }
    }

    @Test func rejectsSecondSameSizeHashMismatchWithoutCallingUseOrLeavingATree() async throws {
        try await withFixture { fixture in
            var pins = fixture.pins
            var wrongBytes = fixture.sources[1].bytes
            wrongBytes[wrongBytes.startIndex] ^= 0xFF
            pins[1] = Self.pin(pins[1].path, for: wrongBytes)
            let mismatchedPins = pins

            await confirmation(expectedCount: 2) { opened in
                await confirmation(expectedCount: 0) { used in
                    await #expect(throws: AssistCoreAIManagedPayload.StagingError.invalidPayload) {
                        try await AssistCoreAIManagedPayload.withStagedTree(
                            mismatchedPins, in: fixture.parent, openFile: { path in
                                let descriptor = try fixture.openFile(path)
                                opened()
                                return descriptor
                            }
                        ) { _ in
                            used()
                        }
                    }
                }
            }

            let remaining = try fixture.parentEntries()
            #expect(remaining.isEmpty)
        }
    }

    @Test func removesTreeWhenUseThrows() async throws {
        try await withFixture { fixture in
            await confirmation { used in
                await #expect(throws: UseError.deliberateFailure) {
                    try await AssistCoreAIManagedPayload.withStagedTree(
                        fixture.pins, in: fixture.parent, openFile: { try fixture.openFile($0) }
                    ) { tree -> Void in
                        let first = fixture.sources[0]
                        let file = tree.appending(path: first.pin.path, directoryHint: .notDirectory)
                        let actual = try Data(contentsOf: file)
                        #expect(actual == first.bytes)
                        used()
                        throw UseError.deliberateFailure
                    }
                }
            }

            let remaining = try fixture.parentEntries()
            #expect(remaining.isEmpty)
        }
    }

    @Test func cancellationKeepsTheTreeUntilUseReturns() async throws {
        try await withFixture { fixture in
            let sibling = fixture.parent.appending(component: "unrelated")
            let unrelated = Data([42])
            try unrelated.write(to: sibling, options: .withoutOverwriting)
            let operation = Task {
                try await AssistCoreAIManagedPayload.withStagedTree(
                    fixture.pins, in: fixture.parent, openFile: { try fixture.openFile($0) }
                ) { tree in
                    withUnsafeCurrentTask { $0?.cancel() }
                    await Task.yield()
                    #expect(Task.isCancelled)
                    let first = fixture.sources[0]
                    let bytes = try Data(contentsOf: tree.appending(path: first.pin.path))
                    #expect(bytes == first.bytes)
                }
            }
            await #expect(throws: CancellationError.self) { try await operation.value }
            let remaining = try fixture.parentEntries()
            let siblingBytes = try Data(contentsOf: sibling)
            #expect(remaining == ["unrelated"])
            #expect(siblingBytes == unrelated)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func directlyLaunchedWorkerKeepsTheStageAndExecutionSlotUntilExit() async throws {
        try await withFixture { fixture in
            let ready = AsyncStream<URL>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let stopObserved = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let successfulExit = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let allowExit = AsyncStream<Void>.makeStream()
            let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                      selectedSource: "合成原稿", instruction: "")
            let retry = AssistCoreAIJob(requestID: UUID(), model: job.model, operation: .rewrite,
                                        selectedSource: "再試行", instruction: "")
            let nonce = UUID()
            let owner = AssistCoreAIXPCExecutionOwner { incoming in
                guard incoming.requestID == job.requestID else { return .success("新しい候補") }
                return await withTaskCancellationHandler {
                    do {
                        return try await AssistCoreAIManagedPayload.withStagedTree(
                            fixture.pins, in: fixture.parent, openFile: { try fixture.openFile($0) }
                        ) { tree in
                            try await Self.runFixtureChild(
                                reading: tree.appending(path: fixture.sources[0].pin.path),
                                firstByte: Data(fixture.sources[0].bytes.prefix(1)),
                                until: allowExit.stream
                            ) {
                                ready.continuation.yield(tree)
                            }
                            successfulExit.continuation.yield(())
                            return .success("取消済みの候補")
                        }
                    } catch is CancellationError {
                        return .failure(.cancelled)
                    } catch {
                        return .failure(.interrupted)
                    }
                } onCancel: {
                    stopObserved.continuation.yield(())
                }
            }
            let caller = Task {
                defer {
                    ready.continuation.finish()
                    stopObserved.continuation.finish()
                    successfulExit.continuation.finish()
                }
                return await owner.run(job, sessionNonce: nonce)
            }
            try await withTaskCancellationHandler {
                do {
                    var readiness = ready.stream.makeAsyncIterator()
                    let tree = try #require(await readiness.next())
                    let stopped = await owner.requestStop(requestID: job.requestID, sessionNonce: nonce)
                    try #require(stopped)
                    var cancellation = stopObserved.stream.makeAsyncIterator()
                    try #require(await cancellation.next() != nil)
                    #expect(await owner.isBusy)
                    #expect(await owner.run(retry, sessionNonce: nonce) == nil)
                    let staged = try Data(contentsOf: tree.appending(path: fixture.sources[0].pin.path))
                    #expect(staged == fixture.sources[0].bytes)
                } catch {
                    // Never unwind the fixture's temporary directory while the child may use it.
                    allowExit.continuation.finish()
                    _ = await caller.value
                    throw error
                }
                allowExit.continuation.finish()
                let response = await caller.value
                // The owner reports cancellation even if the worker failed.
                // Verify the actual child result separately in the test task.
                var observedExit = successfulExit.stream.makeAsyncIterator()
                try #require(await observedExit.next() != nil, "The fixture child did not exit successfully.")
                #expect(response?.requestID == job.requestID)
                #expect(response?.result == .failure(.cancelled))
                #expect(try fixture.parentEntries().isEmpty)
                #expect(await owner.isBusy == false)
                #expect(await owner.run(retry, sessionNonce: nonce)?.result == .success("新しい候補"))
            } onCancel: {
                allowExit.continuation.finish()
                caller.cancel()
            }
        }
    }

    // Test-only direct child; no app launcher, shell, model, or document input.
    private static func runFixtureChild(
        reading file: URL, firstByte expectedByte: Data, until allowExit: AsyncStream<Void>, onOutput: () -> Void
    ) async throws {
        let input = Pipe()
        let output = Pipe()
        let exit = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let process = Process()
        process.executableURL = URL(filePath: "/bin/cat")
        // Read the staged file again after the parent closes stdin. It must
        // remain accessible to the child after the owner receives cancellation.
        process.arguments = ["-u", file.path, "-", file.path]
        process.environment = [:]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { child in
            exit.continuation.yield(child.terminationReason == .exit && child.terminationStatus == 0)
            exit.continuation.finish()
        }
        try process.run()
        let exitDriver = Task.detached {
            var gate = allowExit.makeAsyncIterator()
            _ = await gate.next()
            try? input.fileHandleForWriting.close()
        }
        // The test reads one byte; the remaining fixed synthetic output fits in the pipe.
        // Hold the read result, including failure, until the child has definitively exited.
        let firstByte = Result { try output.fileHandleForReading.read(upToCount: 1) }
        if (try? firstByte.get()) == expectedByte { onOutput() }
        else { exitDriver.cancel() }
        let waitForExit = Task.detached {
            var status = exit.stream.makeAsyncIterator()
            return await status.next()
        }
        let exitedNormally = await waitForExit.value
        // On unexpected early exit, the stdin gate must not mask that exit.
        exitDriver.cancel()
        await exitDriver.value
        withExtendedLifetime(process) {}
        guard exitedNormally == true else { throw UseError.workerExitFailed }
        guard try firstByte.get() == expectedByte else { throw UseError.workerOutputMismatch }
    }

    @Test func cleanupDoesNotRemoveAnUnrecognizedEntry() async throws {
        try await withFixture { fixture in
            let unexpected = Data([42])
            await #expect(throws: AssistCoreAIManagedPayload.StagingError.cleanupFailed) {
                try await AssistCoreAIManagedPayload.withStagedTree(
                    fixture.pins, in: fixture.parent, openFile: { try fixture.openFile($0) }
                ) { tree in
                    // A reader is not allowed to create files; check that even
                    // this contract violation doesn't prompt recursive removal.
                    try unexpected.write(to: tree.appending(component: "extra"), options: .withoutOverwriting)
                }
            }
            let roots = try fixture.parentEntries()
            let name = try #require(roots.first)
            #expect(roots.count == 1)
            let root = fixture.parent.appending(component: name, directoryHint: .isDirectory)
            let remaining = try FileManager.default.contentsOfDirectory(atPath: root.path)
            let bytes = try Data(contentsOf: root.appending(component: "extra"))
            #expect(remaining == ["extra"])
            #expect(bytes == unexpected)
        }
    }

    private enum UseError: Error, Equatable {
        case deliberateFailure, workerExitFailed, workerOutputMismatch
    }

    private struct Source: Sendable {
        let pin: AssistCoreAIManagedPayload.FilePin
        let bytes: Data
        let url: URL
    }

    private struct Fixture: Sendable {
        let parent: URL
        let sources: [Source]

        var pins: [AssistCoreAIManagedPayload.FilePin] { sources.map(\.pin) }

        func openFile(_ path: String) throws -> FileDescriptor {
            let source = try #require(sources.first { $0.pin.path == path })
            // The staging code owns the newly opened descriptor.
            return try FileDescriptor.open(FilePath(source.url.path), .readOnly)
        }

        func parentEntries() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: parent.path)
        }
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let fm = FileManager.default
        let resolved = try #require(URL.temporaryDirectory.withUnsafeFileSystemRepresentation {
            $0.flatMap { Darwin.realpath($0, nil) }
        })
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        let root = base.appending(component: "hazakura-stage-tree-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let parent = root.appending(component: "staging", directoryHint: .isDirectory)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)

        // Keep the source leaves outside the staging parent, as in the staged-file tests.
        let paths = ["fixture.json", "decoder/tokenizer/weights.bin"]
        let sources = try paths.enumerated().map { index, path in
            let bytes = Data((0..<400).map { UInt8(truncatingIfNeeded: $0 + index * 17) })
            let url = root.appending(component: "input-\(index).bin", directoryHint: .notDirectory)
            try bytes.write(to: url, options: .withoutOverwriting)
            return Source(pin: Self.pin(path, for: bytes), bytes: bytes, url: url)
        }
        try await body(Fixture(parent: parent, sources: sources))
    }

    private static func pin(_ path: String, for bytes: Data) -> AssistCoreAIManagedPayload.FilePin {
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return .init(path: path, byteCount: bytes.count, sha256: digest)
    }
}
