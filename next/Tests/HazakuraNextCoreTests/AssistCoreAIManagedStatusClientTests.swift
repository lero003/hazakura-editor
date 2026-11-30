import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIManagedStatusClientTests {
    @Test(.timeLimit(.minutes(1)))
    func inspectsOnTheConfirmedSession() async throws {
        let fixture = AnonymousPeer { peer, requestID, nonce in
            try Self.reply(.expectedVersionReported, requestID: requestID, nonce: nonce, to: peer)
        }
        defer { fixture.stop() }

        let status = try await fixture.inspect(deadline: .now + .seconds(5))

        #expect(status == .expectedVersionReported)
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.probeCount == 1)
        #expect(fixture.requestCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func ignoresRepliesWithAnUnmatchedRequestIDOrSessionNonce() async throws {
        let fixture = AnonymousPeer { peer, requestID, nonce in
            // Same transport, wrong correlation. Distinct results expose accepting either reply.
            try Self.reply(.busy, requestID: UUID(), nonce: nonce, to: peer)
            try Self.reply(.unsupported, requestID: requestID, nonce: UUID(), to: peer)
            try Self.reply(.versionMismatch, requestID: requestID, nonce: nonce, to: peer)
        }
        defer { fixture.stop() }

        let status = try await fixture.inspect(deadline: .now + .seconds(5))

        #expect(status == .versionMismatch)
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.requestCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func disconnectAfterTheRequestIsUnavailableAndDoesNotRetry() async {
        let fixture = AnonymousPeer { peer, _, _ in
            peer.cancel(reason: "Synthetic peer disconnected after the request")
        }
        defer { fixture.stop() }

        await #expect(throws: AssistCoreAIXPCProbe.Failure.unavailable) {
            try await fixture.inspect(deadline: .now + .seconds(5))
        }
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.probeCount == 1)
        #expect(fixture.requestCount == 1)
    }

    private enum Stop: String, CaseIterable, Sendable { case deadline, cancellation }

    @Test(.timeLimit(.minutes(1)), arguments: Stop.allCases)
    private func aSilentPeerDoesNotPreventTermination(_ stop: Stop) async throws {
        let events = AsyncStream<InspectionEvent>.makeStream()
        let fixture = AnonymousPeer { _, _, _ in events.continuation.yield(.requestReceived) }
        let deadline = ContinuousClock.now + (stop == .deadline ? .seconds(3) : .seconds(30))
        let worker = Task {
            let result: Result<AssistCoreAIXPCMessage.ManagedStatus, any Error>
            do { result = .success(try await fixture.inspect(deadline: deadline)) }
            catch { result = .failure(error) }
            events.continuation.yield(.returned(result))
            events.continuation.finish()
        }
        // Not a delivery wait: cap test observation if the client stalls despite the
        // deadline or ignores cancellation. The silent peer never sends a status reply.
        let watchdog = Task {
            do {
                try await Task.sleep(for: .seconds(8))
                events.continuation.finish()
            } catch { }
        }
        defer {
            worker.cancel()
            watchdog.cancel()
            events.continuation.finish()
            fixture.stop()
        }
        var received = events.stream.makeAsyncIterator()
        guard case .requestReceived? = await received.next() else {
            Issue.record("Expected the confirmed status request before testing termination")
            return
        }
        if stop == .cancellation { worker.cancel() }

        guard case let .returned(result)? = await received.next() else {
            Issue.record("Client did not return while waiting for a status reply")
            return
        }
        switch stop {
        case .deadline:
            #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) { try result.get() }
        case .cancellation:
            #expect(throws: CancellationError.self) { try result.get() }
        }
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.requestCount == 1)
    }

    @Test
    func anExpiredDeadlineDoesNotOpenAConnection() async {
        await #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) {
            try await AssistCoreAIXPCClient.inspectManagedPack(deadline: .now, connect: { _, _ in
                Issue.record("An expired status request must not connect")
                throw AssistCoreAIXPCProbe.Failure.unavailable
            })
        }
    }

    private enum InspectionEvent: Sendable {
        case requestReceived
        case returned(Result<AssistCoreAIXPCMessage.ManagedStatus, any Error>)
    }

    private static func reply(
        _ status: AssistCoreAIXPCMessage.ManagedStatus, requestID: UUID, nonce: UUID, to peer: XPCSession
    ) throws {
        let message = AssistCoreAIXPCMessage.encodeManagedStatusReply(status, requestID: requestID, sessionNonce: nonce)
        try peer.send(message: XPCDictionary(message))
    }

    // Anonymous in-process transport only; this does not assert peer authentication.
    private final class AnonymousPeer: Sendable {
        private struct Observation {
            var connectionAttempts = 0
            var probes: [UUID] = []
            var confirmed = Set<UUID>()
            var requestCount = 0
            var peers: [XPCSession] = []
        }

        private final class State: Sendable {
            let observation = Mutex(Observation())
        }

        private let state = State()
        private let listener: XPCListener

        init(onRequest: @escaping @Sendable (XPCSession, UUID, UUID) throws -> Void) {
            let state = self.state
            listener = XPCListener { incoming in
                incoming.accept { peer in
                    state.observation.withLock { $0.peers.append(peer) }
                    let nonceOnThisPeer = Mutex<UUID?>(nil)
                    return Server { [weak state, weak peer] input in
                        guard let state, let peer else { return }
                        do {
                            try input.withUnsafeUnderlyingDictionary { message in
                                if let nonce = AssistCoreAIXPCMessage.confirmationProbeNonce(message) {
                                    nonceOnThisPeer.withLock { $0 = nonce }
                                    state.observation.withLock { $0.probes.append(nonce) }
                                    let reply = try #require(AssistCoreAIXPCMessage.replyToConfirmationProbe(message))
                                    try peer.send(message: XPCDictionary(reply))
                                    return
                                }
                                let nonce = try #require(nonceOnThisPeer.withLock { $0 }, "No confirmation on this peer")
                                let requestID = try #require(AssistCoreAIXPCMessage.decodeManagedStatusRequest(
                                    message, sessionNonce: nonce), "Expected a body-free request with this peer's nonce")
                                let confirmed = state.observation.withLock { state in
                                    state.requestCount += 1
                                    return state.confirmed.contains(nonce)
                                }
                                #expect(confirmed, "The client must receive confirmation before sending")
                                try onRequest(peer, requestID, nonce)
                            }
                        } catch {
                            Issue.record("Synthetic peer failed: \(error)")
                            peer.cancel(reason: "Synthetic peer failed")
                        }
                    }
                }
            }
        }

        var connectionAttempts: Int { state.observation.withLock { $0.connectionAttempts } }
        var probeCount: Int { state.observation.withLock { $0.probes.count } }
        var requestCount: Int { state.observation.withLock { $0.requestCount } }

        func inspect(deadline: ContinuousClock.Instant) async throws -> AssistCoreAIXPCMessage.ManagedStatus {
            let state = self.state
            return try await AssistCoreAIXPCClient.inspectManagedPack(deadline: deadline, connect: { receive, disconnected in
                state.observation.withLock { $0.connectionAttempts += 1 }
                return try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: { (input: XPCDictionary) -> XPCDictionary? in
                    input.withUnsafeUnderlyingDictionary { message in
                        state.observation.withLock { state in
                            for nonce in state.probes where AssistCoreAIXPCMessage.matchesConfirmationReply(message, nonce: nonce) {
                                _ = state.confirmed.insert(nonce)
                            }
                        }
                    }
                    return receive(input)
                }, cancellationHandler: disconnected)
            })
        }

        func stop() { listener.cancel() }
    }

    private struct Server: XPCPeerHandler {
        let onMessage: @Sendable (XPCDictionary) -> Void

        func handleIncomingRequest(_ input: XPCDictionary) -> XPCDictionary? {
            onMessage(input)
            return nil
        }
    }
}
