import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIXPCClientTests {
    private enum Reply: CaseIterable, Sendable {
        case matching, differentNonce, echo, disconnect
    }

    @Test(.timeLimit(.minutes(1)), arguments: Reply.allCases)
    private func lendsOnlyTheSessionThatReceivedAValidReply(_ reply: Reply) async throws {
        // Record the exact client end, and retain the accepted server end until teardown.
        let opened = Mutex<[XPCSession]>([])
        let accepted = Mutex<XPCSession?>(nil)
        let confirmations = Mutex<[UUID]>([])
        let uses = Mutex(0)
        let listener = XPCListener { incoming in
            incoming.accept { peer in
                accepted.withLock { $0 = peer }
                return Server { [weak peer] input in
                    input.withUnsafeUnderlyingDictionary { dictionary in
                        guard let nonce = AssistCoreAIXPCMessage.confirmationProbeNonce(dictionary) else { return }
                        confirmations.withLock { $0.append(nonce) }
                        switch reply {
                        case .matching:
                            if let message = AssistCoreAIXPCMessage.replyToConfirmationProbe(dictionary) {
                                try? peer?.send(message: XPCDictionary(message))
                            }
                        case .differentNonce:
                            let otherProbe = AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: UUID())
                            if let message = AssistCoreAIXPCMessage.replyToConfirmationProbe(otherProbe) {
                                try? peer?.send(message: XPCDictionary(message))
                            }
                        case .echo: try? peer?.send(message: input)
                        case .disconnect: peer?.cancel(reason: "Synthetic peer disconnected")
                        }
                    }
                }
            }
        }
        defer { listener.cancel() }
        let connect: (@escaping AssistCoreAIXPCClient.Receiver, @escaping AssistCoreAIXPCClient.Disconnected) throws -> XPCSession = {
            receive, disconnected in
            let session = try XPCSession(endpoint: listener.endpoint,
                                         incomingMessageHandler: receive, cancellationHandler: disconnected)
            opened.withLock { $0.append(session) }
            return session
        }
        let use: @Sendable (XPCSession, UUID) async throws -> UUID = { confirmed, nonce in
            uses.withLock { $0 += 1 }
            #expect(confirmed === opened.withLock { $0.first })
            #expect(confirmations.withLock { $0 } == [nonce])
            return nonce
        }
        if reply == .matching {
            let usedNonce = try await AssistCoreAIXPCClient.withConfirmation(deadline: .now + .seconds(5), connect: connect, use: use)
            #expect(confirmations.withLock { $0 } == [usedNonce])
            #expect(uses.withLock { $0 } == 1)
        } else {
            let error: AssistCoreAIXPCProbe.Failure = reply == .disconnect ? .unavailable : .invalidReply
            await #expect(throws: error) {
                try await AssistCoreAIXPCClient.withConfirmation(deadline: .now + .seconds(5), connect: connect, use: use)
            }
            #expect(uses.withLock { $0 } == 0)
            #expect(confirmations.withLock { $0 }.count == 1)
        }
        #expect(opened.withLock { $0.count } == 1)
    }

    @Test
    func anExpiredDeadlineDoesNotOpenOrLendASession() async throws {
        await #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) {
            try await AssistCoreAIXPCClient.withConfirmation(deadline: .now, connect: { _, _ in
                Issue.record("An expired confirmation cannot open a session")
                throw AssistCoreAIXPCProbe.Failure.unavailable
            }) { _, _ in
                Issue.record("An expired confirmation cannot lend a session")
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionClosedBeforeTheFirstSendDoesNotLendTheSession() async throws {
        let listener = XPCListener { incoming in incoming.accept { _ in Server { _ in } } }
        defer { listener.cancel() }
        await #expect(throws: AssistCoreAIXPCProbe.Failure.unavailable) {
            try await AssistCoreAIXPCClient.withConfirmation(deadline: .now + .seconds(5), connect: { receive, disconnected in
                let session = try XPCSession(endpoint: listener.endpoint,
                                             incomingMessageHandler: receive, cancellationHandler: disconnected)
                session.cancel(reason: "Synthetic connection closed before the first send")
                return session
            }) { _, _ in
                Issue.record("A closed connection cannot lend a session")
            }
        }
    }

    private struct Server: XPCPeerHandler {
        let onMessage: @Sendable (XPCDictionary) -> Void

        func handleIncomingRequest(_ input: XPCDictionary) -> XPCDictionary? {
            onMessage(input)
            return nil
        }
    }
}
