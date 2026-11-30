import Foundation
import HazakuraNextCore
import Observation

/// Manages one private registration. It never chooses the inference backend or loads a model.
@MainActor @Observable
final class CoreAIExternalModelManagement {
    typealias Record = AssistCoreAIExternalRegistrationStore.Record

    struct Access: Sendable {
        let load: @Sendable () async throws -> Record?
        let register: @Sendable (URL) async throws -> Record
        let revalidate: @Sendable (AssistCoreAIExternalRegistration) async throws -> Void
        let unregister: @Sendable (UUID) async throws -> Void

        static func live(store: AssistCoreAIExternalRegistrationStore) -> Self {
            Self(load: { try await store.load() }, register: { url in
                let registration = try await AssistCoreAIExternalRegistration.register(url)
                try Task.checkCancellation()
                return try await store.save(registration)
            }, revalidate: { try await $0.revalidate() }, unregister: { try await store.unregister(expected: $0) })
        }
    }

    enum Status: Equatable {
        case unchecked, notRegistered, verified, unusable, selectionRejected, unavailable
    }

    private let access: Access
    private var active = true
    private var task: Task<Void, Never>?
    private(set) var status: Status = .unchecked
    private(set) var removalOffer: UUID?

    init(access: Access) { self.access = access }

    var isBusy: Bool { task != nil }
    var canInspect: Bool { active && !isBusy }
    var canRegister: Bool { canInspect && (status == .notRegistered || status == .selectionRejected) }

    func rejectSelection() {
        guard canRegister else { return }
        status = .selectionRejected
    }

    @discardableResult func inspect() -> Task<Void, Never>? {
        start { access in
            guard let record = try await access.load() else { return (.notRegistered, nil) }
            let status: Status
            do {
                try await access.revalidate(record.registration)
                status = .verified
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                status = .unusable
            }
            try Task.checkCancellation()
            // Verification does not hold the store lock: another window may have removed or replaced this record.
            guard try await access.load()?.id == record.id else { return (.unavailable, nil) }
            return (status, record.id)
        }
    }

    @discardableResult func register(_ url: URL) -> Task<Void, Never>? {
        guard canRegister else { return nil }
        return start { access in
            do {
                let record = try await access.register(url)
                return (.verified, record.id)
            } catch is AssistCoreAIExternalRegistration.Failure {
                return (.selectionRejected, nil)
            }
        }
    }

    @discardableResult func unregister(expected id: UUID) -> Task<Void, Never>? {
        guard removalOffer == id else { return nil }
        return start { access in
            try await access.unregister(id)
            return (.notRegistered, nil)
        }
    }

    func invalidate() {
        active = false
        removalOffer = nil
        task?.cancel()
        task = nil
    }

    private func start(
        _ operation: @escaping @Sendable (Access) async throws -> (Status, UUID?)
    ) -> Task<Void, Never>? {
        guard canInspect else { return nil }
        status = .unchecked
        removalOffer = nil
        let task = Task { [weak self, access] in
            let result: (Status, UUID?)
            do {
                try Task.checkCancellation()
                result = try await operation(access)
            } catch {
                result = (.unavailable, nil)
            }
            guard let self, active else { return }
            (status, removalOffer) = result
            self.task = nil
        }
        self.task = task
        return task
    }
}
