import Foundation
@testable import HazakuraNextCore
import Testing

@MainActor
struct AssistGenerationSlotTests {
    // Only the origin is sampled; every transition receives an explicit instant.
    private let startTime = ContinuousClock().now
    private var deadline: ContinuousClock.Instant { startTime.advanced(by: .seconds(1)) }
    private var beforeDeadline: ContinuousClock.Instant { deadline.advanced(by: .milliseconds(-1)) }
    private var afterDeadline: ContinuousClock.Instant { deadline.advanced(by: .milliseconds(1)) }

    @Test(arguments: [-1, 0])
    func rejectsStartAtOrPastTheDeadline(_ deadlineOffsetMilliseconds: Int) throws {
        let slot = AssistGenerationSlot()
        let request = try makeRequest()
        let elapsed = startTime.advanced(by: .milliseconds(deadlineOffsetMilliseconds))

        do {
            _ = try slot.start(request, deadline: elapsed, now: startTime)
            Issue.record("An elapsed deadline must not reserve the slot.")
        } catch AssistGenerationSlot.StartError.deadlineElapsed {
            // Expected rejection.
        }
        #expect(slot.isBusy == false)
    }

    @Test func onlyOneRequestRunsAndMatchingCompletionIsDeliveredOnce() throws {
        let slot = AssistGenerationSlot()
        let request = try makeRequest()
        let otherRequest = try makeRequest()
        let response = AssistGenerationResponse(requestID: request.requestID, result: .success("新しい本文"))
        #expect(slot.isBusy == false)

        let ticket = try slot.start(request, deadline: deadline, now: startTime)
        #expect(slot.isBusy)
        try expectBusyStart(slot, request: otherRequest, deadline: deadline, now: startTime)

        let result = try #require(slot.finish(ticket, response: response, now: beforeDeadline))
        #expect(result.requestID == request.requestID)
        #expect(result.result == response.result)
        #expect(slot.isBusy == false)
        #expect(slot.finish(ticket, response: response, now: beforeDeadline) == nil)
    }

    @Test func cancellationEmitsOnceButHoldsSlotUntilConfirmedCompletion() throws {
        let slot = AssistGenerationSlot()
        let request = try makeRequest()
        let ticket = try slot.start(request, deadline: deadline, now: startTime)
        let response = AssistGenerationResponse(requestID: request.requestID, result: .success("遅い候補"))

        let result = try #require(slot.cancel(ticket))
        #expect(result.requestID == request.requestID)
        #expect(result.result == .failure(.cancelled))
        #expect(slot.cancel(ticket) == nil)
        #expect(slot.interrupt(ticket, now: beforeDeadline) == nil)
        #expect(slot.expire(ticket, now: deadline) == nil)
        #expect(slot.isBusy)
        try expectBusyStart(slot, request: request, deadline: afterDeadline, now: deadline)

        #expect(slot.finish(ticket, response: response, now: deadline) == nil)
        #expect(slot.isBusy == false)
    }

    @Test func expiryIsInclusiveAndHoldsSlotUntilConfirmedTermination() throws {
        let slot = AssistGenerationSlot()
        let request = try makeRequest()
        let ticket = try slot.start(request, deadline: deadline, now: startTime)

        #expect(slot.expire(ticket, now: beforeDeadline) == nil)
        #expect(slot.isBusy)
        let result = try #require(slot.expire(ticket, now: deadline))
        #expect(result.requestID == request.requestID)
        #expect(result.result == .failure(.timedOut))
        #expect(slot.expire(ticket, now: afterDeadline) == nil)
        #expect(slot.cancel(ticket) == nil)
        #expect(slot.interrupt(ticket, now: afterDeadline) == nil)
        #expect(slot.isBusy)
        try expectBusyStart(slot, request: request, deadline: afterDeadline, now: deadline)

        #expect(slot.finish(ticket, response: nil, now: afterDeadline) == nil)
        #expect(slot.isBusy == false)
    }

    @Test(arguments: [0, 1])
    func completionWithoutTimerNotificationStillEnforcesDeadline(_ millisecondsPastDeadline: Int) throws {
        let slot = AssistGenerationSlot()
        let request = try makeRequest()
        let ticket = try slot.start(request, deadline: deadline, now: startTime)
        let response = AssistGenerationResponse(requestID: request.requestID, result: .success("遅い候補"))
        let finishTime = deadline.advanced(by: .milliseconds(millisecondsPastDeadline))

        let result = try #require(slot.finish(ticket, response: response, now: finishTime))
        #expect(result.requestID == request.requestID)
        #expect(result.result == .failure(.timedOut))
        #expect(slot.isBusy == false)
        #expect(slot.expire(ticket, now: finishTime) == nil)
    }

    @Test(arguments: [false, true])
    func terminalReturnWithoutUsableReplyIsInterrupted(_ includesMismatchedReply: Bool) throws {
        let slot = AssistGenerationSlot()
        let request = try makeRequest()
        let otherRequest = try makeRequest()
        let ticket = try slot.start(request, deadline: deadline, now: startTime)
        let response = includesMismatchedReply
            ? AssistGenerationResponse(requestID: otherRequest.requestID, result: .success("別の候補"))
            : nil

        let result = try #require(slot.finish(ticket, response: response, now: beforeDeadline))
        #expect(result.requestID == request.requestID)
        #expect(result.result == .failure(.interrupted))
        #expect(slot.isBusy == false)
        #expect(slot.finish(ticket, response: response, now: beforeDeadline) == nil)
    }

    @Test func matchingBackendFailureIsDeliveredWithoutLeavingTheSlotBusy() throws {
        let slot = AssistGenerationSlot()
        let request = try makeRequest()
        let ticket = try slot.start(request, deadline: deadline, now: startTime)
        let response = AssistGenerationResponse(requestID: request.requestID, result: .failure(.unavailable))

        let result = try #require(slot.finish(ticket, response: response, now: beforeDeadline))
        #expect(result.requestID == request.requestID)
        #expect(result.result == .failure(.unavailable))
        #expect(slot.cancel(ticket) == nil)
        #expect(slot.isBusy == false)
    }

    @Test func oldAndForeignTicketsCannotAffectAReusedRequestID() throws {
        let slot = AssistGenerationSlot()
        let otherSlot = AssistGenerationSlot()
        let request = try makeRequest()
        let old = try slot.start(request, deadline: deadline, now: startTime)
        let foreign = try otherSlot.start(request, deadline: deadline, now: startTime)
        let response = AssistGenerationResponse(requestID: request.requestID, result: .success("候補"))
        _ = try #require(slot.finish(old, response: response, now: startTime))

        let current = try slot.start(request, deadline: deadline, now: startTime)
        #expect(current != old)
        #expect(current != foreign)
        for stale in [old, foreign] {
            #expect(slot.cancel(stale) == nil)
            #expect(slot.expire(stale, now: deadline) == nil)
            #expect(slot.interrupt(stale, now: deadline) == nil)
            #expect(slot.finish(stale, response: response, now: deadline) == nil)
            #expect(slot.isBusy)
        }

        // The stale deadline callbacks must not consume even the current ticket's timeout.
        let result = try #require(slot.expire(current, now: deadline))
        #expect(result.requestID == request.requestID)
        #expect(result.result == .failure(.timedOut))
        for stale in [old, foreign] {
            #expect(slot.finish(stale, response: nil, now: deadline) == nil)
            #expect(slot.isBusy)
        }
        try expectBusyStart(slot, request: request, deadline: afterDeadline, now: deadline)
        #expect(slot.finish(current, response: response, now: deadline) == nil)
        #expect(slot.isBusy == false)

        let restarted = try slot.start(request, deadline: afterDeadline, now: deadline)
        let delivered = try #require(slot.finish(restarted, response: response, now: deadline))
        #expect(delivered.result == response.result)
        #expect(slot.isBusy == false)
    }

    private func makeRequest() throws -> AssistGenerationRequest {
        let source = "原稿本文"
        let tabs = ScratchTabs(source: source)
        let selection = NSRange(location: 0, length: source.utf16.count)
        return try AssistProposalFlow().begin(tabs: tabs, editorSource: source, selection: selection).generationRequest()
    }

    private func expectBusyStart(
        _ slot: AssistGenerationSlot, request: AssistGenerationRequest,
        deadline: ContinuousClock.Instant, now: ContinuousClock.Instant
    ) throws {
        do {
            _ = try slot.start(request, deadline: deadline, now: now)
            Issue.record("A busy slot must reject a competing request.")
        } catch AssistGenerationSlot.StartError.busy {
            // Expected rejection.
        }
    }
}
