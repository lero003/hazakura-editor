import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIManagedMutationXPCTests {
    typealias Wire = AssistCoreAIXPCMessage
    typealias Action = Wire.ManagedMutation
    typealias Outcome = Wire.ManagedMutationOutcome

    @Test(arguments: [Action.acquire, .remove])
    func requestsCarryOnlyTheirActionAndSessionEnvelope(action: Action) throws {
        let id = UUID()
        let nonce = UUID()
        let request = Wire.encodeManagedMutationRequest(action, requestID: id, sessionNonce: nonce)
        let execution: UInt64 = action == .acquire ? 5 : 6
        #expect(xpc_dictionary_get_count(request) == 4)
        #expect(xpc_dictionary_get_uint64(request, "execution") == execution)
        let decoded = try #require(Wire.decodeManagedMutationRequest(request, sessionNonce: nonce))
        #expect(decoded.action == action)
        #expect(decoded.id == id)
        #expect(Wire.decodeManagedMutationRequest(request, sessionNonce: UUID()) == nil)
        #expect(Wire.decodeManagedStatusRequest(request, sessionNonce: nonce) == nil)
        #expect(Wire.matchesCancellation(request, expectedID: id, sessionNonce: nonce) == false)
        #expect(Wire.decodeRequest(request) == nil)

        xpc_dictionary_set_string(request, "packID", "not a caller parameter")
        #expect(Wire.decodeManagedMutationRequest(request, sessionNonce: nonce) == nil)
        xpc_dictionary_set_value(request, "packID", nil)
        xpc_dictionary_set_uint64(request, "execution", action == .acquire ? 7 : 8)
        #expect(Wire.decodeManagedMutationRequest(request, sessionNonce: nonce) == nil)
        xpc_dictionary_set_int64(request, "execution", Int64(execution))
        #expect(Wire.decodeManagedMutationRequest(request, sessionNonce: nonce) == nil)
        xpc_dictionary_set_uint64(request, "execution", execution)
        xpc_dictionary_set_string(request, "session", nonce.uuidString)
        #expect(Wire.decodeManagedMutationRequest(request, sessionNonce: nonce) == nil)
    }

    @Test(arguments: [Action.acquire, .remove])
    func repliesBindTheActionAndAcceptOnlyItsTypedOutcomes(action: Action) throws {
        let id = UUID()
        let nonce = UUID()
        let other: Action = action == .acquire ? .remove : .acquire
        let request = Wire.encodeManagedMutationRequest(action, requestID: id, sessionNonce: nonce)
        #expect(Wire.decodeManagedMutationReply(request, action: action, expectedID: id, sessionNonce: nonce) == nil)
        let actionOutcomes: [Outcome] = action == .acquire
            ? [.expectedVersionReported] : [.notLocallyConfirmed, .versionMismatch, .noLongerReported]
        let sharedOutcomes: [Outcome] = [.unsupported, .unconfigured, .busy, .cancelledBeforeStart, .outcomeUnconfirmed]
        let execution: UInt64 = action == .acquire ? 7 : 8
        for outcome in actionOutcomes + sharedOutcomes {
            let reply = try #require(Wire.encodeManagedMutationReply(outcome, action: action, requestID: id,
                                                                    sessionNonce: nonce))
            #expect(xpc_dictionary_get_count(reply) == 5)
            #expect(xpc_dictionary_get_uint64(reply, "execution") == execution)
            #expect(xpc_dictionary_get_value(reply, "packOutcome") != nil)
            #expect(Wire.decodeManagedMutationReply(reply, action: action, expectedID: id, sessionNonce: nonce) == outcome)
            #expect(Wire.decodeManagedMutationReply(reply, action: other, expectedID: id, sessionNonce: nonce) == nil)
            #expect(Wire.decodeManagedMutationReply(reply, action: action, expectedID: UUID(), sessionNonce: nonce) == nil)
            #expect(Wire.decodeManagedMutationReply(reply, action: action, expectedID: id, sessionNonce: UUID()) == nil)
            #expect(Wire.decodeManagedStatusReply(reply, expectedID: id, sessionNonce: nonce) == nil)
            #expect(Wire.decodeCompletion(reply, expectedID: id, sessionNonce: nonce) == nil)
        }
        for outcome in actionOutcomes {
            #expect(Wire.encodeManagedMutationReply(outcome, action: other, requestID: id, sessionNonce: nonce) == nil)
            let reply = try #require(Wire.encodeManagedMutationReply(outcome, action: action, requestID: id,
                                                                    sessionNonce: nonce))
            xpc_dictionary_set_uint64(reply, "execution", other == .acquire ? 7 : 8)
            #expect(Wire.decodeManagedMutationReply(reply, action: other, expectedID: id, sessionNonce: nonce) == nil)
        }

        let reply = try #require(Wire.encodeManagedMutationReply(.busy, action: action, requestID: id,
                                                                sessionNonce: nonce))
        xpc_dictionary_set_uint64(reply, "localVersion", 19)
        #expect(Wire.decodeManagedMutationReply(reply, action: action, expectedID: id, sessionNonce: nonce) == nil)
        xpc_dictionary_set_value(reply, "localVersion", nil)
        xpc_dictionary_set_int64(reply, "packOutcome", Int64(Outcome.busy.rawValue))
        #expect(Wire.decodeManagedMutationReply(reply, action: action, expectedID: id, sessionNonce: nonce) == nil)
        xpc_dictionary_set_uint64(reply, "packOutcome", UInt64.max)
        #expect(Wire.decodeManagedMutationReply(reply, action: action, expectedID: id, sessionNonce: nonce) == nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [Action.acquire, .remove])
    func onlyOneMutationFollowsConfirmationOnItsOwnSession(action: Action) async throws {
        let id = UUID()
        let nonce = UUID()
        let otherNonce = UUID()
        let ended = AsyncStream<Void>.makeStream()
        defer { ended.continuation.finish() }
        let events = Mutex<[Event]>([])
        let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in
            Issue.record("A management request must not start inference")
            return .failure(.unavailable)
        }, inspectManagedPack: {
            Issue.record("A mutation must not route to the status operation")
            return .unsupported
        }, acquireManagedPack: {
            events.withLock { $0.append(.entered(.acquire)) }
            return .observedLocalVersion(19)
        }, removeManagedPack: {
            events.withLock { $0.append(.entered(.remove)) }
            return .noLongerReported
        }, afterRequestingStop: nil)
        let session = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: {
            events.withLock { $0.append(.begin) }
            return {
                events.withLock { $0.append(.end) }
                ended.continuation.yield(())
            }
        }, sendManagedMutation: { actualAction, outcome, actualID, actualNonce in
            #expect(actualAction == action)
            #expect(actualID == id)
            #expect(actualNonce == nonce)
            events.withLock { $0.append(.reply(outcome)) }
        }, sendCompletion: { _, _ in Issue.record("A mutation reply is not an inference completion") })
        let request = mutation(action, id: id, nonce: nonce)
        #expect(session.handleIncomingRequest(request) == nil)
        #expect(session.hasAdmittedRequest == false)
        let confirmation = try #require(session.handleIncomingRequest(probe(nonce)))
        #expect(confirmation.withUnsafeUnderlyingDictionary { Wire.matchesConfirmationReply($0, nonce: nonce) })
        #expect(session.handleIncomingRequest(probe(otherNonce)) == nil)
        #expect(session.handleIncomingRequest(mutation(action, id: id, nonce: otherNonce)) == nil)
        #expect(session.hasAdmittedRequest == false)
        #expect(events.withLock { $0.isEmpty })

        #expect(session.handleIncomingRequest(request) == nil)
        try #require(session.hasAdmittedRequest)
        #expect(session.handleIncomingRequest(request) == nil)
        var transactions = ended.stream.makeAsyncIterator()
        try #require(await transactions.next() != nil)
        #expect(session.handleIncomingRequest(mutation(action == .acquire ? .remove : .acquire, id: UUID(), nonce: nonce)) == nil)
        #expect(session.handleIncomingRequest(probe(UUID())) == nil)
        let expected: Outcome = action == .acquire ? .expectedVersionReported : .noLongerReported
        #expect(events.withLock { $0 } == [.begin, .entered(action), .reply(expected), .end])
        #expect(await owner.isBusy == false)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [Action.acquire, .remove], [false, true])
    func cancellationOrDisconnectAfterEntryKeepsTheTransactionAndSlotUntilReturn(
        action: Action, disconnect: Bool
    ) async throws {
        let id = UUID()
        let nonce = UUID()
        let entered = AsyncStream<Void>.makeStream()
        let cancelled = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let ended = AsyncStream<Void>.makeStream()
        let busyReplies = AsyncStream<Outcome>.makeStream()
        defer {
            release.continuation.finish()
            entered.continuation.finish()
            cancelled.continuation.finish()
            ended.continuation.finish()
            busyReplies.continuation.finish()
        }
        // An independently owned gate simulates an SDK call that does not return on cancellation.
        let gate = Task {
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let events = Mutex<[Event]>([])
        let runEnteredMutation: @Sendable (Action) async -> Void = { actual in
            guard actual == action else {
                Issue.record("A busy competing mutation must not enter the SDK")
                return
            }
            await withTaskCancellationHandler {
                events.withLock { $0.append(.entered(actual)) }
                entered.continuation.yield(())
                await gate.value
                events.withLock { $0.append(.returned) }
            } onCancel: {
                cancelled.continuation.yield(())
            }
        }
        let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in
            Issue.record("The shared slot must not admit inference during a pending mutation")
            return .failure(.unavailable)
        }, inspectManagedPack: {
            Issue.record("The shared slot must not admit a status observation during a pending mutation")
            return .unsupported
        }, acquireManagedPack: {
            await runEnteredMutation(.acquire)
            return .observedLocalVersion(19)
        }, removeManagedPack: {
            await runEnteredMutation(.remove)
            return .noLongerReported
        }, afterRequestingStop: nil)
        let session = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: {
            events.withLock { $0.append(.begin) }
            return {
                events.withLock { $0.append(.end) }
                ended.continuation.yield(())
            }
        }, sendManagedMutation: { actualAction, outcome, actualID, actualNonce in
            #expect(actualAction == action)
            #expect(actualID == id)
            #expect(actualNonce == nonce)
            events.withLock { $0.append(.reply(outcome)) }
        }, sendCompletion: { _, _ in Issue.record("Unexpected inference completion") })
        try #require(session.handleIncomingRequest(probe(nonce)) != nil)
        #expect(session.handleIncomingRequest(mutation(action, id: id, nonce: nonce)) == nil)
        try #require(session.hasAdmittedRequest)
        var entry = entered.stream.makeAsyncIterator()
        try #require(await entry.next() != nil)
        #expect(session.cancelIfMatching(cancellation(id: UUID(), nonce: nonce)) == false)
        #expect(session.cancelIfMatching(cancellation(id: id, nonce: UUID())) == false)

        let drain: Task<Void, Never>?
        if disconnect {
            let task = try #require(session.disconnect())
            drain = task
        } else {
            drain = nil
            try #require(session.cancelIfMatching(cancellation(id: id, nonce: nonce)))
            #expect(session.cancelIfMatching(cancellation(id: id, nonce: nonce)) == false)
        }
        var cancellations = cancelled.stream.makeAsyncIterator()
        try #require(await cancellations.next() != nil)
        #expect(await owner.isBusy)
        #expect(await owner.inspectManagedPackExplicitly() == .busy)
        let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: "合成原稿", instruction: "")
        #expect(await owner.run(job, sessionNonce: UUID()) == nil)

        let otherAction: Action = action == .acquire ? .remove : .acquire
        let otherNonce = UUID()
        let otherID = UUID()
        let competingSession = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: { {} },
                                                             sendManagedMutation: { actual, outcome, actualID, actualNonce in
            #expect(actual == otherAction)
            #expect(actualID == otherID)
            #expect(actualNonce == otherNonce)
            busyReplies.continuation.yield(outcome)
        }, sendCompletion: { _, _ in Issue.record("Unexpected inference completion") })
        try #require(competingSession.handleIncomingRequest(probe(otherNonce)) != nil)
        #expect(competingSession.handleIncomingRequest(mutation(otherAction, id: otherID, nonce: otherNonce)) == nil)
        var refusals = busyReplies.stream.makeAsyncIterator()
        #expect(await refusals.next() == .busy)
        #expect(events.withLock { $0 } == [.begin, .entered(action)])

        release.continuation.finish()
        var transactions = ended.stream.makeAsyncIterator()
        try #require(await transactions.next() != nil)
        await drain?.value
        #expect(await owner.isBusy == false)
        let expected: [Event] = disconnect
            ? [.begin, .entered(action), .returned, .end]
            : [.begin, .entered(action), .returned, .reply(.outcomeUnconfirmed), .end]
        #expect(events.withLock { $0 } == expected)
    }

    private enum Event: Equatable {
        case begin, entered(Action), returned, reply(Outcome), end
    }

    private func probe(_ nonce: UUID) -> XPCDictionary {
        XPCDictionary(Wire.makeConfirmationProbe(nonce: nonce))
    }

    private func mutation(_ action: Action, id: UUID, nonce: UUID) -> XPCDictionary {
        XPCDictionary(Wire.encodeManagedMutationRequest(action, requestID: id, sessionNonce: nonce))
    }

    private func cancellation(id: UUID, nonce: UUID) -> XPCDictionary {
        XPCDictionary(Wire.encodeCancellation(requestID: id, sessionNonce: nonce))
    }
}
