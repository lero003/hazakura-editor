import BackgroundAssets
import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIManagedStatusXPCTests {
    @Test func statusMessagesBindTheRequestAndSessionWithoutCarryingText() {
        let id = UUID()
        let nonce = UUID()
        let request = AssistCoreAIXPCMessage.encodeManagedStatusRequest(requestID: id, sessionNonce: nonce)
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusRequest(request, sessionNonce: nonce) == id)
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusRequest(request, sessionNonce: UUID()) == nil)
        #expect(AssistCoreAIXPCMessage.decodeRequest(request) == nil)
        xpc_dictionary_set_string(request, "path", "not accepted")
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusRequest(request, sessionNonce: nonce) == nil)
        xpc_dictionary_set_value(request, "path", nil)
        xpc_dictionary_set_int64(request, "execution", 3)
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusRequest(request, sessionNonce: nonce) == nil)

        let reply = AssistCoreAIXPCMessage.encodeManagedStatusReply(.expectedVersionReported, requestID: id,
                                                                  sessionNonce: nonce)
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusReply(reply, expectedID: id, sessionNonce: nonce)
                == .expectedVersionReported)
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusReply(reply, expectedID: UUID(), sessionNonce: nonce) == nil)
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusReply(reply, expectedID: id, sessionNonce: UUID()) == nil)
        #expect(AssistCoreAIXPCMessage.decodeCompletion(reply, expectedID: id, sessionNonce: nonce) == nil)
        xpc_dictionary_set_uint64(reply, "packStatus", UInt64.max)
        #expect(AssistCoreAIXPCMessage.decodeManagedStatusReply(reply, expectedID: id, sessionNonce: nonce) == nil)
    }

    @Test func offlineStatusOnlyReadsTheVersionOfTheDownloadedFixedPack() async {
        let observed = Mutex<[String]>([])
        let status = await AssistCoreAIManagedPack.inspectExpectedLocalVersion(expectedVersion: 42, readStatus: { id in
            observed.withLock { $0.append(id) }
            return .downloaded
        }, readLocalVersion: { id in
            observed.withLock { $0.append(id) }
            return 41
        })
        #expect(status == .versionMismatch)
        #expect(observed.withLock { $0 } == ["hazakura-coreai-gemma4-e4b-v2", "hazakura-coreai-gemma4-e4b-v2"])
        let stale = await AssistCoreAIManagedPack.inspectExpectedLocalVersion(expectedVersion: 42, readStatus: { _ in
            [.downloaded, .obsolete]
        }, readLocalVersion: { _ in
            Issue.record("An obsolete pack is not eligible for a version observation")
            return 42
        })
        #expect(stale == .staleOrObsolete)
    }

    @Test(.timeLimit(.minutes(1)))
    func statusIsExplicitSingleUseAndSharesTheSlotUntilObservationReturns() async throws {
        let id = UUID()
        let nonce = UUID()
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        let replies = AsyncStream<AssistCoreAIXPCMessage.ManagedStatus>.makeStream()
        let activity = Mutex<[String]>([])
        defer { started.continuation.finish(); release.continuation.finish(); replies.continuation.finish() }
        let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in
            Issue.record("Status must not start inference")
            return .failure(.unavailable)
        }, inspectManagedPack: {
            started.continuation.yield(())
            var gate = release.stream.makeAsyncIterator()
            _ = await gate.next()
            return .expectedVersionReported
        }, acquireManagedPack: {
            Issue.record("Status must not acquire the pack")
            return .outcomeUnconfirmed
        }, removeManagedPack: {
            Issue.record("Status must not remove the pack")
            return .outcomeUnconfirmed
        }, afterRequestingStop: nil)
        let session = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: {
            activity.withLock { $0.append("begin") }
            return { activity.withLock { $0.append("end") } }
        }, sendManagedStatus: { status, actualID, actualNonce in
            #expect(actualID == id)
            #expect(actualNonce == nonce)
            activity.withLock { $0.append("reply") }
            replies.continuation.yield(status)
        }, sendCompletion: { _, _ in Issue.record("A status reply is not an inference completion") })
        let request = XPCDictionary(AssistCoreAIXPCMessage.encodeManagedStatusRequest(requestID: id, sessionNonce: nonce))
        #expect(session.handleIncomingRequest(request) == nil)
        #expect(!session.hasAdmittedRequest)
        let confirmation = XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce))
        try #require(session.handleIncomingRequest(confirmation) != nil)
        let wrongSession = XPCDictionary(AssistCoreAIXPCMessage.encodeManagedStatusRequest(requestID: id, sessionNonce: UUID()))
        #expect(session.handleIncomingRequest(wrongSession) == nil)
        #expect(!session.hasAdmittedRequest)
        #expect(activity.withLock { $0.isEmpty })
        #expect(session.handleIncomingRequest(request) == nil)
        try #require(session.hasAdmittedRequest)
        var observations = started.stream.makeAsyncIterator()
        try #require(await observations.next() != nil)
        #expect(await owner.acquireManagedPackExplicitly() == .busy)
        #expect(await owner.removeManagedPackExplicitly() == .busy)
        let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: "原文", instruction: "")
        #expect(await owner.run(job, sessionNonce: UUID()) == nil)
        #expect(await owner.inspectManagedPackExplicitly() == .busy)
        #expect(session.handleIncomingRequest(request) == nil)
        #expect(activity.withLock { $0 } == ["begin"])
        release.continuation.yield(())
        var results = replies.stream.makeAsyncIterator()
        #expect(await results.next() == .expectedVersionReported)
        #expect(!(await owner.isBusy))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func cancelledObservationHoldsActivityAndTheSlotUntilItReturns(disconnect: Bool) async throws {
        let id = UUID()
        let nonce = UUID()
        let release = AsyncStream<Void>.makeStream()
        // The independently owned gate models an SDK call that does not return on cancellation.
        let gate = Task {
            var iterator = release.stream.makeAsyncIterator()
            _ = await iterator.next()
        }
        let entered = AsyncStream<Void>.makeStream()
        let cancelled = AsyncStream<Void>.makeStream()
        let ended = AsyncStream<Void>.makeStream()
        defer {
            release.continuation.finish()
            entered.continuation.finish()
            cancelled.continuation.finish()
            ended.continuation.finish()
        }
        let statuses = Mutex<[AssistCoreAIXPCMessage.ManagedStatus]>([])
        let activityEnded = Mutex(false)
        let owner = AssistCoreAIXPCExecutionOwner(runUntilQuiescent: { _ in .failure(.unavailable) }, inspectManagedPack: {
            await withTaskCancellationHandler {
                entered.continuation.yield(())
                await gate.value
            } onCancel: {
                cancelled.continuation.yield(())
            }
            return .expectedVersionReported
        }, afterRequestingStop: nil)
        let session = AssistCoreAIXPCServiceSession(owner: owner, beginExecutionTransaction: {
            return {
                activityEnded.withLock { $0 = true }
                ended.continuation.yield(())
            }
        }, sendManagedStatus: { value, _, _ in
            statuses.withLock { $0.append(value) }
        }, sendCompletion: { _, _ in Issue.record("Unexpected generation completion") })
        try #require(session.handleIncomingRequest(XPCDictionary(AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce))) != nil)
        _ = session.handleIncomingRequest(XPCDictionary(AssistCoreAIXPCMessage.encodeManagedStatusRequest(
            requestID: id, sessionNonce: nonce)))
        try #require(session.hasAdmittedRequest)
        var observation = entered.stream.makeAsyncIterator()
        try #require(await observation.next() != nil)

        let drain: Task<Void, Never>?
        if disconnect {
            drain = try #require(session.disconnect())
        } else {
            drain = nil
            try #require(session.cancelIfMatching(XPCDictionary(AssistCoreAIXPCMessage.encodeCancellation(
                requestID: id, sessionNonce: nonce))))
        }
        var stop = cancelled.stream.makeAsyncIterator()
        try #require(await stop.next() != nil)
        #expect(await owner.isBusy)
        #expect(!activityEnded.withLock { $0 })
        #expect(statuses.withLock { $0 }.isEmpty)
        release.continuation.yield(())
        var end = ended.stream.makeAsyncIterator()
        try #require(await end.next() != nil)
        await drain?.value
        #expect(!(await owner.isBusy))
        #expect(statuses.withLock { $0 } == (disconnect ? [] : [.cancelled]))
    }
}
