import Foundation

/// Owns the transitions for one execution slot, not the task or its clock.
/// The future app-level caller must share one instance across windows.
@MainActor
package final class AssistGenerationSlot {
    package struct Ticket: Equatable, Sendable {
        fileprivate let id = UUID()
        fileprivate init() {}
    }

    package enum StartError: Error, Equatable { case busy, deadlineElapsed }

    private enum Phase {
        case idle
        case running(ticket: Ticket, requestID: UUID, deadline: ContinuousClock.Instant)
        case draining(Ticket)
    }

    private var phase: Phase = .idle

    package init() {}

    package var isBusy: Bool {
        if case .idle = phase { return false }
        return true
    }

    package func start(
        _ request: AssistGenerationRequest, deadline: ContinuousClock.Instant, now: ContinuousClock.Instant
    ) throws -> Ticket {
        guard case .idle = phase else { throw StartError.busy }
        guard now < deadline else { throw StartError.deadlineElapsed }
        let ticket = Ticket()
        phase = .running(ticket: ticket, requestID: request.requestID, deadline: deadline)
        return ticket
    }

    /// Invalidates publication but does not attest that the backend has stopped.
    package func cancel(_ ticket: Ticket) -> AssistGenerationResponse? {
        guard case .running(let active, let requestID, _) = phase, active == ticket else { return nil }
        phase = .draining(ticket)
        return .init(requestID: requestID, result: .failure(.cancelled))
    }

    package func expire(_ ticket: Ticket, now: ContinuousClock.Instant) -> AssistGenerationResponse? {
        guard case .running(let active, let requestID, let deadline) = phase,
              active == ticket, now >= deadline else { return nil }
        phase = .draining(ticket)
        return .init(requestID: requestID, result: .failure(.timedOut))
    }

    /// Transport loss invalidates publication but does not establish that execution ended.
    package func interrupt(_ ticket: Ticket, now: ContinuousClock.Instant) -> AssistGenerationResponse? {
        guard case .running(let active, let requestID, let deadline) = phase, active == ticket else { return nil }
        phase = .draining(ticket)
        return .init(requestID: requestID, result: .failure(now >= deadline ? .timedOut : .interrupted))
    }

    /// Call only after confirmed backend termination, not after cancellation or transport loss alone.
    /// A nil response means there is no usable terminal reply. Sample `now` at delivery.
    package func finish(
        _ ticket: Ticket, response: AssistGenerationResponse?, now: ContinuousClock.Instant
    ) -> AssistGenerationResponse? {
        switch phase {
        case .running(let active, let requestID, let deadline) where active == ticket:
            phase = .idle
            guard now < deadline else { return .init(requestID: requestID, result: .failure(.timedOut)) }
            guard let response, response.requestID == requestID else {
                return .init(requestID: requestID, result: .failure(.interrupted))
            }
            return response
        case .draining(let active) where active == ticket:
            phase = .idle
            return nil
        default:
            return nil
        }
    }
}
