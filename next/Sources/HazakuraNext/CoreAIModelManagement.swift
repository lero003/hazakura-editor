import Foundation
import HazakuraNextCore
import Observation

/// State of one explicitly opened management sheet. It never loads a model or edits a document.
@MainActor @Observable
final class CoreAIModelManagement {
    typealias Message = AssistCoreAIXPCMessage

    struct Access: Sendable {
        let inspect: @Sendable (ContinuousClock.Instant) async throws -> Message.ManagedStatus
        let mutate: @Sendable (Message.ManagedMutation, ContinuousClock.Instant) async throws -> Message.ManagedMutationOutcome

        var external: CoreAIExternalModelManagement.Access? = nil

        static let live: Self = {
            let external = (try? AssistCoreAIExternalRegistrationStore.defaultDirectory()).map { directory in
                CoreAIExternalModelManagement.Access.live(store: .init(directory: directory))
            }
            return Self(inspect: { try await AssistCoreAIXPCClient.inspectManagedPack(deadline: $0) },
                        mutate: { try await AssistCoreAIXPCClient.mutateManagedPack($0, deadline: $1) },
                        external: external)
        }()
    }

    enum Result: Equatable {
        case mutation(action: Message.ManagedMutation, outcome: Message.ManagedMutationOutcome)
        case mutationNotSent(Message.ManagedMutation)
    }

    private let access: Access
    private var active = true
    private var operation: Operation?
    private(set) var observation: Message.ManagedStatus?
    private(set) var observationFailed = false
    private(set) var removalOffer: UUID?
    private(set) var result: Result?

    private struct Operation {
        let id: UUID
        let action: Message.ManagedMutation?
        let task: Task<Void, Never>
    }

    let external: CoreAIExternalModelManagement?

    init(access: Access) {
        self.access = access
        external = access.external.map(CoreAIExternalModelManagement.init(access:))
    }

    var isBusy: Bool { operation != nil }
    var canInspect: Bool { active && !isBusy }
    var canAcquire: Bool { canInspect && observation == .notLocallyReported }

    @discardableResult func inspect() -> Task<Void, Never>? {
        guard canInspect else { return nil }
        clearObservation()
        let id = UUID()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        let task = Task { [weak self, access] in
            guard !Task.isCancelled else { return }
            let status = try? await access.inspect(deadline)
            guard let self, operation?.id == id else { return }
            observation = status
            observationFailed = status == nil
            if status == .expectedVersionReported { removalOffer = UUID() }
            operation = nil
        }
        operation = .init(id: id, action: nil, task: task)
        return task
    }

    @discardableResult func acquire() -> Task<Void, Never>? {
        guard canAcquire else { return nil }
        return mutate(.acquire, timeout: .seconds(600))
    }

    @discardableResult func remove(offer: UUID) -> Task<Void, Never>? {
        guard canInspect, removalOffer == offer else { return nil }
        return mutate(.remove, timeout: .seconds(30))
    }

    func stopWaiting() {
        guard let operation else { return }
        self.operation = nil
        if let action = operation.action {
            result = .mutation(action: action, outcome: .outcomeUnconfirmed)
        }
        operation.task.cancel()
    }

    func invalidate() {
        active = false
        clearObservation()
        stopWaiting()
        external?.invalidate()
    }

    private func clearObservation() {
        observation = nil
        observationFailed = false
        removalOffer = nil
    }

    private func mutate(_ action: Message.ManagedMutation, timeout: Duration) -> Task<Void, Never> {
        clearObservation()
        result = nil
        let id = UUID()
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let task = Task { [weak self, access] in
            guard !Task.isCancelled else { return }
            let outcome: Result
            do {
                outcome = .mutation(action: action, outcome: try await access.mutate(action, deadline))
            } catch {
                // The host API only throws before attempting to send the mutation.
                outcome = .mutationNotSent(action)
            }
            guard let self, operation?.id == id else { return }
            result = outcome
            operation = nil
        }
        operation = .init(id: id, action: action, task: task)
        return task
    }
}
