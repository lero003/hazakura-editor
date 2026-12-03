import CryptoKit
import Darwin
import Foundation
import Synchronization
import System
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIExternalXPCExecutionTests {
    private typealias Transfer = AssistCoreAIExternalAssetTransfer
    private typealias Message = AssistCoreAIXPCMessage

    enum Payload: CaseIterable, Sendable { case pinned, changedBytes }

    private enum Delivery: Equatable, Sendable {
        case confirmed, barrier, unexpected
        case completion(Result<String, AssistGenerationResponse.Failure>, stageIsEmpty: Bool)
    }

    private struct WorkerCall: Sendable {
        let job: AssistCoreAIJob
        let root: URL
        let permissions: Int?
        let bytes: Data?
    }

    @Test(.timeLimit(.minutes(1)), arguments: Payload.allCases)
    func externalGenerationUsesOnlyReceiverStaging(_ payload: Payload) async throws {
        let fixture = try Fixture(payload: payload)
        let job = makeJob()
        let nonce = UUID()
        let candidate = "合成候補"
        let workers = Mutex<[WorkerCall]>([])
        let managedStages = Mutex(0)
        let owner = AssistCoreAIServiceExecution.makeOwner(withStagedPayload: { _ in
            managedStages.withLock { $0 += 1 }
            return .success("配布モデルへの代替")
        }, receivedAssetStageParent: fixture.destination, runWorker: { job, root in
            let attributes = try? FileManager.default.attributesOfItem(atPath: root.path)
            let bytes = try? Data(contentsOf: root.appending(path: fixture.pins[0].path))
            let call = WorkerCall(job: job, root: root,
                                  permissions: (attributes?[.posixPermissions] as? NSNumber)?.intValue, bytes: bytes)
            workers.withLock { $0.append(call) }
            return .success(candidate)
        })
        let connections = AssistCoreAIXPCServiceListener.Connections(externalTransferPins: fixture.pins)
        let barrier = Mutex<(@Sendable () throws -> Void)?>(nil)
        let listener = makeListener(connections, owner: owner) { session in
            barrier.withLock { $0 = { [weak session] in
                let session = try #require(session)
                try session.send(message: XPCDictionary(xpc_dictionary_create(nil, nil, 0)))
            } }
        }
        defer { listener.cancel() }
        let peer = try Peer(listener, job: job, nonce: nonce, fixture: fixture)
        defer { peer.close() }
        var iterator = peer.deliveries.makeAsyncIterator()

        // The probe follows the external generation in the same inbound FIFO.
        try peer.send(fixture.generation(makeJob(), nonce: nonce))
        try peer.confirm()
        try #require(await iterator.next() == .confirmed, "Expected confirmation without prior admission")
        #expect(workers.withLock { $0 }.isEmpty)
        #expect(await owner.isBusy == false)
        #expect(fixture.stageIsEmpty)

        try peer.send(fixture.generation(makeJob(), nonce: UUID()))
        let mismatchedID = try fixture.generation(makeJob(), nonce: nonce)
        xpc_dictionary_set_value(mismatchedID, "job", try #require(Message.encodeRequest(makeJob())))
        try peer.send(mismatchedID)
        let extraKey = try fixture.generation(makeJob(), nonce: nonce)
        xpc_dictionary_set_bool(extraKey, "extra", true)
        try peer.send(extraKey)

        let valid = try fixture.generation(job, nonce: nonce)
        #expect(xpc_dictionary_get_count(valid) == 2)
        #expect(xpc_dictionary_get_value(valid, "job") != nil)
        #expect(xpc_dictionary_get_value(valid, "transfer") != nil)
        try peer.send(valid)
        try peer.send(fixture.generation(job, nonce: nonce))
        let expected: Result<String, AssistGenerationResponse.Failure> = payload == .pinned
            ? .success(candidate) : .failure(.interrupted)
        try #require(await iterator.next() == .completion(expected, stageIsEmpty: true),
                     "Only the valid envelope should complete, after receiver staging has been cleaned up")

        // Check for extra deliveries already queued ahead of this outbound FIFO marker.
        let sendBarrier = try #require(barrier.withLock { $0 })
        try sendBarrier()
        #expect(await iterator.next() == .barrier)
        let calls = workers.withLock { $0 }
        #expect(managedStages.withLock { $0 } == 0)
        #expect(fixture.stageIsEmpty)
        if payload == .pinned {
            try #require(calls.count == 1)
            let call = try #require(calls.first)
            #expect(call.job.requestID == job.requestID)
            #expect(call.job.selectedSource == job.selectedSource)
            #expect(call.job.instruction == job.instruction)
            #expect(call.root.deletingLastPathComponent().path == fixture.destination.path)
            #expect(call.permissions == 0o700)
            #expect(call.bytes == fixture.pinnedBytes)
        } else {
            #expect(calls.isEmpty, "Same-size changed bytes must not reach the worker")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func listenerWithoutOptInIgnoresExternalEnvelopeEvenWithConfiguredOwner() async throws {
        let fixture = try Fixture(payload: .pinned)
        let managed = makeJob()
        let candidate = "合成の配布モデル候補"
        let managedStages = Mutex(0)
        let workers = Mutex<[UUID]>([])
        let owner = AssistCoreAIServiceExecution.makeOwner(withStagedPayload: { use in
            managedStages.withLock { $0 += 1 }
            return await use(fixture.directory)
        }, receivedAssetStageParent: fixture.destination, runWorker: { job, _ in
            workers.withLock { $0.append(job.requestID) }
            return .success(candidate)
        })
        let listener = makeListener(.init(), owner: owner)
        defer { listener.cancel() }
        let peer = try Peer(listener, job: managed, fixture: fixture)
        defer { peer.close() }
        var iterator = peer.deliveries.makeAsyncIterator()
        try peer.confirm()
        try #require(await iterator.next() == .confirmed)

        // The managed job can take the session's only request slot only if
        // the preceding external envelope on the same FIFO was ignored.
        try peer.send(fixture.generation(makeJob(), nonce: peer.nonce))
        try peer.send(try #require(Message.encodeRequest(managed)))
        try #require(await iterator.next() == .completion(.success(candidate), stageIsEmpty: true))
        #expect(workers.withLock { $0 } == [managed.requestID])
        #expect(managedStages.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func hostManagedTransferOnlyRejectsDirectJobsAndLifecycleButAdmitsThePinnedTransfer() async throws {
        let fixture = try Fixture(payload: .pinned)
        let job = makeJob()
        let nonce = UUID()
        let candidate = "合成候補"
        let owner = AssistCoreAIServiceExecution.makeOwner(withStagedPayload: { _ in
            Issue.record("A transfer-only session must not stage through a local manager")
            return .failure(.interrupted)
        }, receivedAssetStageParent: fixture.destination, runWorker: { accepted, root in
            #expect(accepted.requestID == job.requestID)
            #expect(root.deletingLastPathComponent().path == fixture.destination.path)
            do {
                let bytes = try fixture.readStagedBytes(in: root)
                #expect(bytes == fixture.pinnedBytes)
                return .success(candidate)
            } catch {
                Issue.record("Could not read the pinned receiver stage: \(error)")
                return .failure(.interrupted)
            }
        })
        let replies = AsyncStream<AssistGenerationResponse>.makeStream()
        defer { replies.continuation.finish() }
        let session = AssistCoreAIXPCServiceSession(
            owner: owner, externalTransferPins: fixture.pins, requestPolicy: .hostManagedTransferOnly,
            beginExecutionTransaction: { {} },
            sendManagedStatus: { _, _, _ in Issue.record("Transfer-only session sent a lifecycle status") },
            sendManagedMutation: { _, _, _, _ in Issue.record("Transfer-only session sent a lifecycle mutation result") }
        ) { response, confirmedNonce in
            #expect(confirmedNonce == nonce)
            #expect(fixture.stageIsEmpty, "The receiver stage must be removed before completion")
            replies.continuation.yield(response)
        }
        defer { session.disconnect() }
        let probe = XPCDictionary(Message.makeConfirmationProbe(nonce: nonce))
        let confirmation = try #require(session.handleIncomingRequest(probe))
        try #require(confirmation.withUnsafeUnderlyingDictionary { Message.matchesConfirmationReply($0, nonce: nonce) })

        let rejected = [
            try #require(Message.encodeRequest(makeJob())),
            Message.encodeManagedStatusRequest(requestID: UUID(), sessionNonce: nonce),
            Message.encodeManagedMutationRequest(.acquire, requestID: UUID(), sessionNonce: nonce),
            Message.encodeManagedMutationRequest(.remove, requestID: UUID(), sessionNonce: nonce),
        ]
        for request in rejected {
            #expect(session.handleIncomingRequest(XPCDictionary(request)) == nil)
            try #require(session.hasAdmittedRequest == false)
        }

        let transfer = XPCDictionary(try fixture.generation(job, nonce: nonce))
        #expect(session.handleIncomingRequest(transfer) == nil)
        try #require(session.hasAdmittedRequest)
        var responses = replies.stream.makeAsyncIterator()
        let response = try #require(await responses.next())
        #expect(response.requestID == job.requestID)
        #expect(response.result == .success(candidate))
    }

    @Test(.timeLimit(.minutes(1)))
    func matchingCancellationKeepsStageAndSlotUntilWorkerReturns() async throws {
        let fixture = try Fixture(payload: .pinned)
        let first = makeJob()
        let busy = makeJob()
        let fresh = makeJob()
        let started = AsyncStream<URL>.makeStream()
        let stopped = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        // Wait in a separate task so cancellation of the worker does not end
        // the stream wait. Model a worker that still needs to drain after stop.
        let allowWorkerToReturn = Task {
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        defer {
            release.continuation.finish()
            stopped.continuation.finish()
            started.continuation.finish()
        }
        let workers = Mutex<[UUID]>([])
        let managedStages = Mutex(0)
        let candidate = "合成候補"
        let owner = AssistCoreAIServiceExecution.makeOwner(withStagedPayload: { _ in
            managedStages.withLock { $0 += 1 }
            return .failure(.unavailable)
        }, receivedAssetStageParent: fixture.destination, runWorker: { job, root in
            workers.withLock { $0.append(job.requestID) }
            if job.requestID == first.requestID {
                await withTaskCancellationHandler {
                    started.continuation.yield(root)
                    await allowWorkerToReturn.value
                } onCancel: {
                    stopped.continuation.yield(())
                }
            }
            return .success(candidate)
        })
        let listener = makeListener(.init(externalTransferPins: fixture.pins), owner: owner)
        defer { listener.cancel() }
        let firstPeer = try Peer(listener, job: first, fixture: fixture)
        defer { firstPeer.close() }
        var firstReplies = firstPeer.deliveries.makeAsyncIterator()
        try firstPeer.confirm()
        try #require(await firstReplies.next() == .confirmed)
        try firstPeer.send(fixture.generation(first, nonce: firstPeer.nonce))
        var starts = started.stream.makeAsyncIterator()
        let tree = try #require(await starts.next())

        try firstPeer.send(Message.encodeCancellation(requestID: first.requestID, sessionNonce: firstPeer.nonce))
        var stops = stopped.stream.makeAsyncIterator()
        try #require(await stops.next() != nil, "The matching wire stop must cancel the active worker")
        #expect(await owner.isBusy)
        #expect(try fixture.readStagedBytes(in: tree) == fixture.pinnedBytes)

        let busyPeer = try Peer(listener, job: busy, fixture: fixture)
        defer { busyPeer.close() }
        var busyReplies = busyPeer.deliveries.makeAsyncIterator()
        try busyPeer.confirm()
        try #require(await busyReplies.next() == .confirmed)
        try busyPeer.send(fixture.generation(busy, nonce: busyPeer.nonce))
        try #require(await busyReplies.next() == .completion(.failure(.unavailable), stageIsEmpty: false))
        #expect(try fixture.readStagedBytes(in: tree) == fixture.pinnedBytes)

        release.continuation.finish()
        try #require(await firstReplies.next() == .completion(.failure(.cancelled), stageIsEmpty: true))
        #expect(await owner.isBusy == false)

        let freshPeer = try Peer(listener, job: fresh, fixture: fixture)
        defer { freshPeer.close() }
        var freshReplies = freshPeer.deliveries.makeAsyncIterator()
        try freshPeer.confirm()
        try #require(await freshReplies.next() == .confirmed)
        try freshPeer.send(fixture.generation(fresh, nonce: freshPeer.nonce))
        #expect(await freshReplies.next() == .completion(.success(candidate), stageIsEmpty: true))
        #expect(workers.withLock { $0 } == [first.requestID, fresh.requestID])
        #expect(managedStages.withLock { $0 } == 0)
    }

    @Test(.timeLimit(.minutes(1)), arguments: Payload.allCases)
    func hostSendsExternalAssetsOverTheConfirmedConnection(_ payload: Payload) async throws {
        let fixture = try Fixture(payload: payload)
        let job = makeJob()
        let workerIDs = Mutex<[UUID]>([])
        let managedCalls = Mutex(0)
        let connectionCount = Mutex(0)
        let owner = AssistCoreAIServiceExecution.makeOwner(withStagedPayload: { _ in
            managedCalls.withLock { $0 += 1 }
            return .failure(.interrupted)
        }, receivedAssetStageParent: fixture.destination, runWorker: { job, _ in
            workerIDs.withLock { $0.append(job.requestID) }
            return .success("合成候補")
        })
        let listener = makeListener(.init(externalTransferPins: fixture.pins), owner: owner)
        defer { listener.cancel() }

        let result = try await AssistCoreAIXPCClient.generateExternal(
            job, deadline: .now.advanced(by: .seconds(10)), pins: fixture.pins,
            openStagedFile: fixture.openStagedFile, connect: { receive, disconnected in
                connectionCount.withLock { $0 += 1 }
                return try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: receive,
                                      cancellationHandler: disconnected)
            }, reportTransportLoss: { Issue.record("Unexpected transport loss") }
        )
        #expect(result?.requestID == job.requestID)
        let expected: Result<String, AssistGenerationResponse.Failure> = payload == .pinned
            ? .success("合成候補") : .failure(.interrupted)
        #expect(result?.result == expected)
        #expect(workerIDs.withLock { $0 } == (payload == .pinned ? [job.requestID] : []))
        #expect(connectionCount.withLock { $0 } == 1)
        #expect(managedCalls.withLock { $0 } == 0)
        #expect(fixture.stageIsEmpty)
    }

    enum StageChange: CaseIterable, Sendable { case intact, symbolicLink, replacedFile }

    @Test(.timeLimit(.minutes(1)), arguments: StageChange.allCases)
    func registeredGenerationBorrowsThePrivateStageUntilTheReply(_ change: StageChange) async throws {
        let fixture = try Fixture(payload: .pinned)
        let job = makeJob()
        let registrationID = UUID()
        let workerIDs = Mutex<[UUID]>([])
        let source = fixture.directory.appending(path: fixture.pins[0].path)
        let owner = AssistCoreAIServiceExecution.makeOwner(withStagedPayload: { _ in
            Issue.record("Unexpected managed fallback")
            return .failure(.interrupted)
        }, receivedAssetStageParent: fixture.destination, runWorker: { job, root in
            workerIDs.withLock { $0.append(job.requestID) }
            #expect((try? fixture.readStagedBytes(in: root)) == fixture.pinnedBytes)
            return .success("合成候補")
        })
        let listener = makeListener(.init(externalTransferPins: fixture.pins), owner: owner)
        defer { listener.cancel() }
        let result: Result<AssistGenerationResponse?, any Error>
        do {
            // The stage provider is the seam for the store's registration checks.
            let reply = try await AssistCoreAIXPCClient.generateRegisteredExternal(
                job, registrationID: registrationID, deadline: .now.advanced(by: .seconds(10)),
                pins: fixture.pins, withStage: { id, use in
                    #expect(id == registrationID)
                    return try await AssistCoreAIManagedPayload.withTransferStage(fixture.pins, in: fixture.directory,
                                                                                openFile: fixture.openStagedFile) { stage in
                        let leaf = stage.root.appending(path: fixture.pins[0].path)
                        if change != .intact {
                            let fm = FileManager.default
                            // Keep the original inode allocated so replacement cannot reuse it.
                            let moved = stage.root.appending(path: "original")
                            try fm.moveItem(at: leaf, to: moved)
                            defer { try? fm.moveItem(at: moved, to: leaf) }
                            if change == .symbolicLink {
                                try fm.createSymbolicLink(at: leaf, withDestinationURL: source)
                            } else {
                                try Data([0x42, 0x00]).write(to: leaf, options: .withoutOverwriting)
                                try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: leaf.path)
                            }
                            defer { try? fm.removeItem(at: leaf) }
                            return try await use(stage)
                        }
                        let reply = try await use(stage)
                        #expect(try fixture.readStagedBytes(in: stage.root) == fixture.pinnedBytes)
                        #expect(fixture.stageIsEmpty)
                        return reply
                    }
                }, connect: { receive, disconnected in
                    try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: receive,
                                   cancellationHandler: disconnected)
                }, reportTransportLoss: { Issue.record("Unexpected transport loss") }
            )
            result = .success(reply)
        } catch {
            result = .failure(error)
        }
        if change != .intact {
            #expect(throws: AssistCoreAIManagedPayload.StagingError.outputUnavailable) { try result.get() }
        } else {
            let reply = try result.get()
            #expect(reply?.requestID == job.requestID)
            #expect(reply?.result == .success("合成候補"))
        }
        #expect(workerIDs.withLock { $0 } == (change == .intact ? [job.requestID] : []))
        #expect(try Data(contentsOf: source) == fixture.pinnedBytes)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).sorted()
                == ["payload.bin", "receiver"])
    }

    @Test(.timeLimit(.minutes(1)))
    func expiredExternalRequestDoesNotBorrowTheRegistrationOrConnect() async throws {
        let job = makeJob()
        await #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) {
            _ = try await AssistCoreAIXPCClient.generateRegisteredExternal(
                job, registrationID: UUID(), deadline: .now, pins: [], withStage: { _, _ in
                    Issue.record("Expired request opened the registration")
                    return nil
                }, connect: { _, _ in
                    Issue.record("Expired request connected to the service")
                    throw AssistCoreAIXPCProbe.Failure.unavailable
                }, reportTransportLoss: { Issue.record("Expired request submitted work") }
            )
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellationWhileOpeningTheLastExternalDescriptorDoesNotSubmit() async throws {
        let fixture = try Fixture(payload: .pinned)
        let job = makeJob()
        let openCount = Mutex(0)
        let owner = AssistCoreAIServiceExecution.makeOwner(withStagedPayload: { _ in
            Issue.record("Unexpected managed fallback")
            return .failure(.interrupted)
        }, receivedAssetStageParent: fixture.destination, runWorker: { _, _ in
            Issue.record("Unexpected external execution")
            return .failure(.interrupted)
        })
        let listener = makeListener(.init(externalTransferPins: fixture.pins), owner: owner)
        defer { listener.cancel() }

        // Keep the sending closure outside the Swift Testing macro (Swift 6.3).
        let submission = Task { @Sendable in
            try await AssistCoreAIXPCClient.generateExternal(
                job, deadline: .now.advanced(by: .seconds(10)), pins: fixture.pins,
                openStagedFile: { path in
                    let descriptor = try fixture.openStagedFile(path)
                    openCount.withLock { $0 += 1 }
                    withUnsafeCurrentTask { $0?.cancel() }
                    return descriptor
                }, connect: { receive, disconnected in
                    try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: receive,
                                   cancellationHandler: disconnected)
                }, reportTransportLoss: { Issue.record("Unsent work must not report a transport loss") }
            )
        }
        let result = await submission.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(openCount.withLock { $0 } == 1)
        #expect(await owner.isBusy == false)
        #expect(fixture.stageIsEmpty)
    }

    private func makeListener(
        _ connections: AssistCoreAIXPCServiceListener.Connections, owner: AssistCoreAIXPCExecutionOwner,
        configure: @escaping @Sendable (XPCSession) -> Void = { _ in }
    ) -> XPCListener {
        // Production routing over anonymous in-process transport, not a named service.
        XPCListener { incoming in connections.accept(incoming, owner: owner, configure: configure) }
    }

    private struct Peer {
        let session: XPCSession
        let nonce: UUID
        private let replies: (stream: AsyncStream<Delivery>, continuation: AsyncStream<Delivery>.Continuation)

        init(_ listener: XPCListener, job: AssistCoreAIJob, nonce: UUID = UUID(), fixture: Fixture) throws {
            self.nonce = nonce
            let replies = AsyncStream<Delivery>.makeStream()
            self.replies = replies
            session = try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: {
                (input: XPCDictionary) -> XPCDictionary? in
                let delivery = input.withUnsafeUnderlyingDictionary { message -> Delivery in
                    if xpc_dictionary_get_count(message) == 0 { return .barrier }
                    if Message.matchesConfirmationReply(message, nonce: nonce) { return .confirmed }
                    guard let response = Message.decodeCompletion(message, expectedID: job.requestID,
                                                                   sessionNonce: nonce) else { return .unexpected }
                    // Snapshot cleanup at receipt, not after the test task wakes up.
                    return .completion(response.result, stageIsEmpty: fixture.stageIsEmpty)
                }
                replies.continuation.yield(delivery)
                return nil
            }, cancellationHandler: { _ in replies.continuation.finish() })
        }

        var deliveries: AsyncStream<Delivery> { replies.stream }

        func send(_ message: xpc_object_t) throws { try session.send(message: XPCDictionary(message)) }

        func confirm() throws { try send(Message.makeConfirmationProbe(nonce: nonce)) }

        func close() {
            replies.continuation.finish()
            session.cancel(reason: "Synthetic external generation test ended")
        }
    }

    private func makeJob() -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: "合成原稿", instruction: "短くする")
    }

    private final class Fixture: Sendable {
        let directory: URL
        let destination: URL
        let pinnedBytes = Data([0x41, 0x00])
        let pins: [AssistCoreAIManagedPayload.FilePin]

        init(payload: Payload) throws {
            let resolved = try #require(URL.temporaryDirectory.withUnsafeFileSystemRepresentation {
                $0.flatMap { Darwin.realpath($0, nil) }
            })
            defer { Darwin.free(resolved) }
            directory = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
                .appending(component: "hazakura-external-xpc-\(UUID())", directoryHint: .isDirectory)
            destination = directory.appending(component: "receiver", directoryHint: .isDirectory)
            let digest = SHA256.hash(data: pinnedBytes).map { String(format: "%02x", $0) }.joined()
            let pin = AssistCoreAIManagedPayload.FilePin(path: "payload.bin", byteCount: pinnedBytes.count, sha256: digest)
            pins = [pin]
            let fm = FileManager.default
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                try fm.createDirectory(at: destination, withIntermediateDirectories: false,
                                       attributes: [.posixPermissions: 0o700])
                let senderBytes = payload == .pinned ? pinnedBytes : Data([0x42, 0x00])
                try senderBytes.write(to: directory.appending(path: pin.path), options: .withoutOverwriting)
            } catch {
                try? fm.removeItem(at: directory)
                throw error
            }
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func generation(_ job: AssistCoreAIJob, nonce: UUID) throws -> xpc_object_t {
            try Transfer.encodeGeneration(job, sessionNonce: nonce, pins: pins, openStagedFile: openStagedFile)
        }

        func openStagedFile(_ path: String) throws -> FileDescriptor {
            try FileDescriptor.open(FilePath(directory.appending(path: path).path), .readOnly,
                                    options: [.closeOnExec, .noFollow])
        }

        func readStagedBytes(in root: URL) throws -> Data {
            try Data(contentsOf: root.appending(path: pins[0].path))
        }

        var stageIsEmpty: Bool {
            (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) == []
        }
    }
}
