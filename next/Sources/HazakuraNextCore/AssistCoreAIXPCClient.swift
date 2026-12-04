import BackgroundAssets
import Foundation
import Synchronization
import System
import XPC

/// The named endpoint is only offered by the editor when its distribution configuration passes.
package enum AssistCoreAIXPCClient {
    typealias Receiver = @Sendable (XPCDictionary) -> XPCDictionary?
    typealias Disconnected = @Sendable (XPCRichError) -> Void
    typealias Connect = (_ receive: @escaping Receiver, _ disconnected: @escaping Disconnected) throws -> XPCSession

    /// The coordinator owns the caller's deadline. Once work is submitted,
    /// only matching execution evidence lets this backend return.
    @concurrent
    package static func generate(
        _ job: AssistCoreAIJob, deadline: ContinuousClock.Instant,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try await generate(job, deadline: deadline, connect: connectToService, reportTransportLoss: reportTransportLoss)
    }

    private static func connectToService(
        receive: @escaping Receiver, disconnected: @escaping Disconnected
    ) throws -> XPCSession {
        let serviceID = AssistCoreAISignedConfiguration.Lane.running.service
        return try XPCSession(xpcService: serviceID,
                              requirement: .isFromSameTeam(andMatchesSigningIdentifier: serviceID),
                              incomingMessageHandler: receive, cancellationHandler: disconnected)
    }

    // Anonymous test connections exercise correlation, not peer authentication.
    static func generate(
        _ job: AssistCoreAIJob, deadline: ContinuousClock.Instant, connect: Connect,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try await submitGeneration(job, deadline: deadline, connect: connect,
                                   reportTransportLoss: reportTransportLoss) { _ in
            AssistCoreAIXPCMessage.encodeRequest(job)
        }
    }

    /// Internal bridge for a configured host. The returned value is scoped to
    /// this registration, including its final check after staging cleanup.
    /// Not selected by any editor or unconfigured development build yet.
    @concurrent
    package static func generateRegisteredExternal(
        _ job: AssistCoreAIJob, registrationID: UUID, using store: AssistCoreAIExternalRegistrationStore,
        in privateStageParent: URL, deadline: ContinuousClock.Instant,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try await generateRegisteredExternal(job, registrationID: registrationID, deadline: deadline,
                                            withStage: { id, use in
            try await store.withTransferStage(for: id, in: privateStageParent, use: use)
        }, connect: connectToService, reportTransportLoss: reportTransportLoss)
    }

    /// For a future configured host-owned manager. An installed managed pack is
    /// staged off the main actor; neither manager initialization nor acquisition
    /// is part of this operation. The production listener is not enabled here.
    @concurrent
    package static func generateManagedFromHost(
        _ job: AssistCoreAIJob, using configuredManager: AssetPackManager, expectedVersion: Int,
        in privateStageParent: URL, deadline: ContinuousClock.Instant,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try await generateFromTransferStage(job, deadline: deadline, withStage: { use in
            try await AssistCoreAIManagedPack.withStagedLocalTransfer(using: configuredManager,
                expectedVersion: expectedVersion, in: privateStageParent, use: use)
        }, connect: connectToService, reportTransportLoss: reportTransportLoss)
    }

    typealias UseTransferStage = @Sendable (AssistCoreAIManagedPayload.TransferStage) async throws -> AssistGenerationResponse?
    typealias WithRegisteredStage = @Sendable (UUID, @escaping UseTransferStage) async throws -> AssistGenerationResponse?
    typealias TransferConnect = @Sendable (@escaping Receiver, @escaping Disconnected) throws -> XPCSession

    static func generateRegisteredExternal(
        _ job: AssistCoreAIJob, registrationID: UUID, deadline: ContinuousClock.Instant,
        pins: [AssistCoreAIManagedPayload.FilePin] = AssistCoreAIManagedPayload.pinnedFiles,
        withStage: WithRegisteredStage, connect: @escaping TransferConnect,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try await generateFromTransferStage(job, deadline: deadline, pins: pins, withStage: { use in
            try await withStage(registrationID, use)
        }, connect: connect, reportTransportLoss: reportTransportLoss)
    }

    private static func generateFromTransferStage(
        _ job: AssistCoreAIJob, deadline: ContinuousClock.Instant,
        pins: [AssistCoreAIManagedPayload.FilePin] = AssistCoreAIManagedPayload.pinnedFiles,
        withStage: (@escaping UseTransferStage) async throws -> AssistGenerationResponse?,
        connect: @escaping TransferConnect,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
        guard AssistCoreAIXPCMessage.acceptsRequestText(job) else {
            return .init(requestID: job.requestID, result: .failure(.interrupted))
        }
        return try await withStage { stage in
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
            // Only the stage opens descriptors for transfer. Its cleanup cannot
            // run while the client awaits completion.
            return try await generateExternal(job, deadline: deadline, pins: pins, openStagedFile: { path in
                guard let pin = pins.first(where: { $0.path == path }) else {
                    throw AssistCoreAIExternalAssetTransfer.Failure.invalidRequest
                }
                return try stage.open(pin)
            }, connect: connect, reportTransportLoss: reportTransportLoss)
        }
    }

    // The opener must not access the registration or the original model directory.
    static func generateExternal(
        _ job: AssistCoreAIJob, deadline: ContinuousClock.Instant,
        pins: [AssistCoreAIManagedPayload.FilePin] = AssistCoreAIManagedPayload.pinnedFiles,
        openStagedFile: @Sendable (String) throws -> FileDescriptor, connect: Connect,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter
    ) async throws -> AssistGenerationResponse? {
        try await submitGeneration(job, deadline: deadline, connect: connect,
                                   reportTransportLoss: reportTransportLoss) { nonce in
            try AssistCoreAIExternalAssetTransfer.encodeGeneration(
                job, sessionNonce: nonce, pins: pins, openStagedFile: openStagedFile
            )
        }
    }

    private static func submitGeneration(
        _ job: AssistCoreAIJob, deadline: ContinuousClock.Instant, connect: Connect,
        reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter,
        encode: @Sendable (UUID) throws -> xpc_object_t?
    ) async throws -> AssistGenerationResponse? {
        guard AssistCoreAIXPCMessage.acceptsRequestText(job) else {
            return .init(requestID: job.requestID, result: .failure(.interrupted))
        }
        let connection = ConnectionEvents()
        return try await withConfirmation(deadline: deadline, connect: connect, events: connection) { session, nonce in
            let run = Submission(requestID: job.requestID, nonce: nonce, reportTransportLoss: reportTransportLoss)
            // End the local message's lifetime before waiting. In particular,
            // do not keep the external descriptors alive in this async frame.
            do {
                guard let message = try encode(nonce) else {
                    return .init(requestID: job.requestID, result: .failure(.interrupted))
                }
                // Preparing the file descriptors can take time, even after confirmation.
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
                // Install before send so even an immediate completion has a receiver.
                guard connection.install(Route(receive: run.receive, disconnect: run.transportLost)) else {
                    throw AssistCoreAIXPCProbe.Failure.unavailable
                }
                try run.enqueue { try send(XPCDictionary(message), on: session) }
            }
            return await withTaskCancellationHandler {
                await run.execution.waitForCompletion()
            } onCancel: {
                // Registered after send: if already cancelled this runs immediately,
                // but never queues a stop before the corresponding request.
                let stop = AssistCoreAIXPCMessage.encodeCancellation(requestID: job.requestID, sessionNonce: nonce)
                try? session.send(message: XPCDictionary(stop))
            }
        }
    }

    /// An explicit offline observation, not a proof that the pack can be loaded.
    @concurrent
    package static func inspectManagedPack(
        deadline: ContinuousClock.Instant
    ) async throws -> AssistCoreAIXPCMessage.ManagedStatus {
        try await inspectManagedPack(deadline: deadline, connect: connectToService)
    }

    static func inspectManagedPack(
        deadline: ContinuousClock.Instant, connect: Connect
    ) async throws -> AssistCoreAIXPCMessage.ManagedStatus {
        try await exchangeManagedPack(deadline: deadline, connect: connect, encode: { id, nonce in
            AssistCoreAIXPCMessage.encodeManagedStatusRequest(requestID: id, sessionNonce: nonce)
        }, decode: { message, id, nonce in
            AssistCoreAIXPCMessage.decodeManagedStatusReply(message, expectedID: id, sessionNonce: nonce)
        })
    }

    /// One explicit operation. An unconfirmed outcome must be observed again
    /// via status, not retried automatically or treated as stopped OS work.
    @concurrent
    package static func mutateManagedPack(
        _ action: AssistCoreAIXPCMessage.ManagedMutation, deadline: ContinuousClock.Instant
    ) async throws -> AssistCoreAIXPCMessage.ManagedMutationOutcome {
        try await mutateManagedPack(action, deadline: deadline, connect: connectToService)
    }

    static func mutateManagedPack(
        _ action: AssistCoreAIXPCMessage.ManagedMutation, deadline: ContinuousClock.Instant, connect: Connect
    ) async throws -> AssistCoreAIXPCMessage.ManagedMutationOutcome {
        try await exchangeManagedPack(deadline: deadline, connect: connect, unconfirmedAfterSend: .outcomeUnconfirmed,
                                      encode: { id, nonce in
            AssistCoreAIXPCMessage.encodeManagedMutationRequest(action, requestID: id, sessionNonce: nonce)
        }, decode: { message, id, nonce in
            AssistCoreAIXPCMessage.decodeManagedMutationReply(message, action: action, expectedID: id, sessionNonce: nonce)
        })
    }

    private static func exchangeManagedPack<Value: Sendable>(
        deadline: ContinuousClock.Instant, connect: Connect, unconfirmedAfterSend: Value? = nil,
        encode: @Sendable (UUID, UUID) -> xpc_object_t,
        decode: @escaping @Sendable (xpc_object_t, UUID, UUID) -> Value?
    ) async throws -> Value {
        let connection = ConnectionEvents()
        return try await withConfirmation(deadline: deadline, connect: connect, events: connection) { session, nonce in
            let id = UUID()
            let request = XPCDictionary(encode(id, nonce))
            let replies = AsyncStream<Result<Value, AssistCoreAIXPCProbe.Failure>>.makeStream(bufferingPolicy: .bufferingOldest(1))
            defer { replies.continuation.finish() }
            let route = Route(receive: { input in
                guard let result = input.withUnsafeUnderlyingDictionary({ decode($0, id, nonce) }) else { return }
                replies.continuation.yield(.success(result))
            }, disconnect: {
                replies.continuation.yield(.failure(.unavailable))
            })
            guard connection.install(route) else { throw AssistCoreAIXPCProbe.Failure.unavailable }
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
            guard !connection.isDisconnected else { throw AssistCoreAIXPCProbe.Failure.unavailable }
            do {
                try send(request, on: session)
                return try await AssistCoreAIXPCProbe.waitForReply(in: replies.stream, deadline: deadline)
            } catch {
                // The attempt may already have reached the service. Closing the
                // connection does not prove that the operation or OS work stopped.
                if let unconfirmedAfterSend { return unconfirmedAfterSend }
                throw error
            }
        }
    }

    static func withConfirmation<Value: Sendable>(
        deadline: ContinuousClock.Instant, connect: Connect,
        use: @Sendable (XPCSession, UUID) async throws -> Value
    ) async throws -> Value {
        try await withConfirmation(deadline: deadline, connect: connect, events: ConnectionEvents(), use: use)
    }

    private static func withConfirmation<Value: Sendable>(
        deadline: ContinuousClock.Instant, connect: Connect, events: ConnectionEvents,
        use: @Sendable (XPCSession, UUID) async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
        let nonce = UUID()
        let replies = AsyncStream<Result<Void, AssistCoreAIXPCProbe.Failure>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        defer { replies.continuation.finish() }
        let session: XPCSession
        do {
            session = try connect({ input in
                if let route = events.route {
                    route.receive(input)
                } else {
                    let matches = input.withUnsafeUnderlyingDictionary {
                        AssistCoreAIXPCMessage.matchesConfirmationReply($0, nonce: nonce)
                    }
                    replies.continuation.yield(matches ? .success(()) : .failure(.invalidReply))
                }
                return nil
            }, { _ in
                events.disconnect()
                replies.continuation.yield(.failure(.unavailable))
            })
        } catch {
            throw AssistCoreAIXPCProbe.Failure.unavailable
        }
        defer { session.cancel(reason: "Core AI session ended") }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
        try send(XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce)), on: session)
        try await AssistCoreAIXPCProbe.waitForConfirmation(in: replies.stream, deadline: deadline)
        replies.continuation.finish()
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw AssistCoreAIXPCProbe.Failure.deadlineElapsed }
        guard !events.isDisconnected else { throw AssistCoreAIXPCProbe.Failure.unavailable }
        return try await use(session, nonce)
    }

    private static func send(_ message: XPCDictionary, on session: XPCSession) throws {
        // Use the throwing one-way send; the reply-handler API diagnoses an
        // already cancelled session. Successful enqueue is not proof of delivery.
        do { try session.send(message: message) }
        catch { throw AssistCoreAIXPCProbe.Failure.unavailable }
    }

    private struct Route: Sendable {
        let receive: @Sendable (XPCDictionary) -> Void
        let disconnect: @Sendable () -> Void
    }

    private final class ConnectionEvents: Sendable {
        private enum State { case confirming, routed(Route), disconnected(Route?) }
        private let state = Mutex<State>(.confirming)

        var isDisconnected: Bool {
            state.withLock { if case .disconnected = $0 { true } else { false } }
        }

        var route: Route? {
            state.withLock {
                switch $0 {
                case .confirming: nil
                case .routed(let run): run
                case .disconnected(let run): run
                }
            }
        }

        func install(_ route: Route) -> Bool {
            state.withLock {
                guard case .confirming = $0 else { return false }
                $0 = .routed(route)
                return true
            }
        }

        func disconnect() {
            state.withLock {
                switch $0 {
                case .confirming: $0 = .disconnected(nil)
                case .routed(let route):
                    route.disconnect()
                    $0 = .disconnected(route)
                case .disconnected: break
                }
            }
        }
    }

    final class Submission: Sendable {
        private enum Delivery {
            case enqueuing(disconnected: Bool, completion: AssistGenerationResponse?)
            case notEnqueued, waiting, lost(Task<Void, Never>), completed
        }
        private let delivery = Mutex<Delivery>(.enqueuing(disconnected: false, completion: nil))
        private let requestID: UUID
        private let nonce: UUID
        private let reportTransportLoss: AssistGenerationCoordinator.TransportLossReporter
        let execution: AssistCoreAIXPCExecution

        init(requestID: UUID, nonce: UUID, reportTransportLoss: @escaping AssistGenerationCoordinator.TransportLossReporter) {
            self.requestID = requestID
            self.nonce = nonce
            self.reportTransportLoss = reportTransportLoss
            execution = .init(requestID: requestID, sessionNonce: nonce)
        }

        func enqueue(_ send: () throws -> Void) rethrows {
            do {
                try send()
            } catch {
                // A throwing one-way send did not enqueue the message. Don't
                // report a loss as though an execution could still be running.
                delivery.withLock { $0 = .notEnqueued }
                throw error
            }
            didEnqueue()
        }

        private func didEnqueue() {
            delivery.withLock {
                guard case .enqueuing(let disconnected, let completion) = $0 else { return }
                let loss = disconnected ? reportLoss() : nil
                if let completion {
                    $0 = .completed
                    publish(completion, after: loss)
                } else if let loss {
                    $0 = .lost(loss)
                } else {
                    $0 = .waiting
                }
            }
        }

        func transportLost() {
            delivery.withLock {
                switch $0 {
                case .enqueuing(_, nil): $0 = .enqueuing(disconnected: true, completion: nil)
                case .waiting: $0 = .lost(reportLoss())
                default: break
                }
            }
        }

        func receive(_ input: XPCDictionary) {
            guard let response = input.withUnsafeUnderlyingDictionary({
                AssistCoreAIXPCMessage.decodeCompletion($0, expectedID: requestID, sessionNonce: nonce)
            }) else { return }
            delivery.withLock {
                switch $0 {
                case .enqueuing(let disconnected, nil):
                    $0 = .enqueuing(disconnected: disconnected, completion: response)
                case .waiting:
                    $0 = .completed
                    publish(response, after: nil)
                case .lost(let task):
                    $0 = .completed
                    publish(response, after: task)
                default: break
                }
            }
        }

        private func reportLoss() -> Task<Void, Never> {
            Task { [execution, reportTransportLoss] in
                await execution.invalidateCandidate()
                await reportTransportLoss()
            }
        }

        private func publish(_ response: AssistGenerationResponse, after loss: Task<Void, Never>?) {
            Task { [execution] in
                // If loss was observed first, the coordinator must hear it
                // before the completion releases the slot.
                await loss?.value
                await execution.acceptCompletion(response)
            }
        }
    }
}
