import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIManagedMutationClientTests {
    @Test(.timeLimit(.minutes(1)), arguments: [Message.ManagedMutation.acquire, .remove])
    private func returnsTheMatchingOutcomeOnTheConfirmedSession(_ action: Message.ManagedMutation) async throws {
        let expected: Message.ManagedMutationOutcome = action == .acquire ? .expectedVersionReported : .noLongerReported
        let fixture = AnonymousPeer { peer, received, id, nonce in
            #expect(received == action)
            try Self.reply(expected, action: received, id: id, nonce: nonce, to: peer)
        }
        defer { fixture.stop() }

        let outcome = try await fixture.mutate(action, deadline: .now + .seconds(5))

        #expect(outcome == expected)
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.probeCount == 1)
        #expect(fixture.requestCount == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func ignoresWrongIDNonceActionAndReadOnlyStatusReplies() async throws {
        let fixture = AnonymousPeer { peer, action, id, nonce in
            // Valid frames on the same transport, each mismatching only one aspect.
            try Self.reply(.busy, action: action, id: UUID(), nonce: nonce, to: peer)
            try Self.reply(.unsupported, action: action, id: id, nonce: UUID(), to: peer)
            try Self.reply(.unconfigured, action: .remove, id: id, nonce: nonce, to: peer)
            let status = Message.encodeManagedStatusReply(.busy, requestID: id, sessionNonce: nonce)
            try peer.send(message: XPCDictionary(status))
            try Self.reply(.expectedVersionReported, action: action, id: id, nonce: nonce, to: peer)
        }
        defer { fixture.stop() }

        let outcome = try await fixture.mutate(.acquire, deadline: .now + .seconds(5))

        #expect(outcome == .expectedVersionReported)
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.requestCount == 1)
    }

    private enum Stop: String, CaseIterable, Sendable { case disconnect, cancellation, deadline }

    @Test(.timeLimit(.minutes(1)), arguments: Stop.allCases)
    private func postSendTerminationIsUnconfirmedAndDoesNotRetry(_ stop: Stop) async throws {
        let events = AsyncStream<MutationEvent>.makeStream()
        let fixture = AnonymousPeer { peer, action, _, _ in
            #expect(action == .remove)
            // The peer deliberately never sends a mutation result.
            events.continuation.yield(.requestReceived(peer))
        }
        let deadline = ContinuousClock.now + (stop == .deadline ? .seconds(3) : .seconds(30))
        let worker = Task {
            let result: Result<Message.ManagedMutationOutcome, any Error>
            do { result = .success(try await fixture.mutate(.remove, deadline: deadline)) }
            catch { result = .failure(error) }
            events.continuation.yield(.returned(result))
            events.continuation.finish()
        }
        // Only bounds test observation. In the cancellation and disconnect cases
        // the client deadline is longer, so it cannot mask a missed signal.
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
        guard case let .requestReceived(peer)? = await received.next() else {
            Issue.record("Expected the mutation request before ending the wait")
            return
        }

        switch stop {
        case .disconnect: peer.cancel(reason: "Synthetic peer disconnected after receiving the mutation")
        case .cancellation: worker.cancel()
        case .deadline: break // Wait for the client deadline without closing the peer.
        }

        guard case let .returned(result)? = await received.next() else {
            Issue.record("Client did not return after ending a post-send wait")
            return
        }
        #expect(try result.get() == .outcomeUnconfirmed)
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.probeCount == 1)
        #expect(fixture.requestCount == 1)
    }

    @Test
    func anExpiredDeadlineFailsBeforeConnecting() async {
        await #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) {
            try await AssistCoreAIXPCClient.mutateManagedPack(.acquire, deadline: .now, connect: { _, _ in
                Issue.record("An expired mutation must not open a connection")
                throw AssistCoreAIXPCProbe.Failure.unavailable
            })
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func invalidConfirmationFailsBeforeSendingTheMutation() async {
        let fixture = AnonymousPeer(validConfirmation: false) { _, _, _, _ in
            Issue.record("A mutation must not be sent without confirmation")
        }
        defer { fixture.stop() }

        await #expect(throws: AssistCoreAIXPCProbe.Failure.invalidReply) {
            try await fixture.mutate(.remove, deadline: .now + .seconds(5))
        }
        #expect(fixture.connectionAttempts == 1)
        #expect(fixture.probeCount == 1)
        #expect(fixture.requestCount == 0)
    }

    private typealias Message = AssistCoreAIXPCMessage

    private enum MutationEvent: Sendable {
        case requestReceived(XPCSession)
        case returned(Result<Message.ManagedMutationOutcome, any Error>)
    }

    private static func reply(
        _ outcome: Message.ManagedMutationOutcome, action: Message.ManagedMutation, id: UUID, nonce: UUID,
        to peer: XPCSession
    ) throws {
        let message = try #require(Message.encodeManagedMutationReply(
            outcome, action: action, requestID: id, sessionNonce: nonce))
        try peer.send(message: XPCDictionary(message))
    }

    // Anonymous in-process transport only: this does not exercise signing or real model assets.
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

        init(
            validConfirmation: Bool = true,
            onRequest: @escaping @Sendable (XPCSession, Message.ManagedMutation, UUID, UUID) throws -> Void
        ) {
            let state = self.state
            listener = XPCListener { incoming in
                incoming.accept { peer in
                    state.observation.withLock { $0.peers.append(peer) }
                    let nonceOnThisPeer = Mutex<UUID?>(nil)
                    let mutationIDOnThisPeer = Mutex<UUID?>(nil)
                    return Server { [weak state = state, weak peer] input in
                        guard let state, let peer else { return }
                        do {
                            try input.withUnsafeUnderlyingDictionary { message in
                                if let nonce = Message.confirmationProbeNonce(message) {
                                    nonceOnThisPeer.withLock { $0 = nonce }
                                    state.observation.withLock { $0.probes.append(nonce) }
                                    let probe = validConfirmation ? message : Message.makeConfirmationProbe(nonce: UUID())
                                    let reply = try #require(Message.replyToConfirmationProbe(probe))
                                    try peer.send(message: XPCDictionary(reply))
                                    return
                                }
                                let nonce = try #require(nonceOnThisPeer.withLock { $0 }, "No probe on this peer")
                                if let id = mutationIDOnThisPeer.withLock({ $0 }),
                                   Message.matchesCancellation(message, expectedID: id, sessionNonce: nonce) {
                                    // Stay silent on any correlated stop as well as on the mutation.
                                    return
                                }
                                let request = try #require(Message.decodeManagedMutationRequest(message, sessionNonce: nonce),
                                                           "Expected a body-free mutation on this peer")
                                mutationIDOnThisPeer.withLock { $0 = request.id }
                                let confirmed = state.observation.withLock { state in
                                    state.requestCount += 1
                                    return state.confirmed.contains(nonce)
                                }
                                #expect(confirmed, "The client must receive confirmation before sending the mutation")
                                try onRequest(peer, request.action, request.id, nonce)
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

        func mutate(_ action: Message.ManagedMutation, deadline: ContinuousClock.Instant) async throws -> Message.ManagedMutationOutcome {
            let state = self.state
            return try await AssistCoreAIXPCClient.mutateManagedPack(action, deadline: deadline, connect: { receive, disconnected in
                state.observation.withLock { $0.connectionAttempts += 1 }
                return try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: { (input: XPCDictionary) -> XPCDictionary? in
                    input.withUnsafeUnderlyingDictionary { message in
                        state.observation.withLock { state in
                            for nonce in state.probes where Message.matchesConfirmationReply(message, nonce: nonce) {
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
