import Foundation
import HazakuraNextCore
import Observation

/// The app is the single owner of checkpoints for its live recovery IDs. A closed ID is not reused.
@MainActor @Observable
final class RecoveryCheckpointQueue {
    enum QueueError: Error, Equatable {
        case storeUnavailable
        case cleanupInProgress
        case newerQueuedDraft
        case candidateChanged
    }

    struct Backend: Sendable {
        let checkpoint: @Sendable (RecoveryDraft) async throws -> Void
        let candidates: @Sendable () async throws -> [RecoveryDraft]
        let discardConfirmed: @Sendable ([RecoveryDraft]) async throws -> Void
        let discardExact: (@Sendable (RecoveryDraft) async throws -> Bool)?

        init(
            checkpoint: @escaping @Sendable (RecoveryDraft) async throws -> Void,
            candidates: @escaping @Sendable () async throws -> [RecoveryDraft],
            discardConfirmed: @escaping @Sendable ([RecoveryDraft]) async throws -> Void,
            discardExact: (@Sendable (RecoveryDraft) async throws -> Bool)? = nil
        ) {
            self.checkpoint = checkpoint
            self.candidates = candidates
            self.discardConfirmed = discardConfirmed
            self.discardExact = discardExact
        }
    }

    /// A checkpoint warning stays visible until the backlog is persisted or explicitly discarded.
    /// Errors from an explicit list or cleanup operation are thrown to its caller.
    private(set) var failure: String?
    // Only acknowledgements from this process, never another copy of the draft text.
    private var checkpointedRevisions: [UUID: UInt64] = [:]

    private static let unavailableMessage = "復旧用の保存先を利用できません。"
    private let backend: Backend?
    private let checkpointInterval: Duration
    // Keep only the latest snapshot per live ID, in first-pending order so edits cannot starve other IDs.
    @ObservationIgnored private var pending: [RecoveryDraft] = []
    @ObservationIgnored private var inFlight: RecoveryDraft?
    // Also retained across a pause for saved-version cleanup, which is not a retry gesture.
    @ObservationIgnored private var failedRevisions: [UUID: UInt64] = [:]
    private var worker: Task<Void, Never>?
    private var isCleaningUp = false

    convenience init(store: DraftRecoveryStore?) {
        self.init(backend: store.map { store in
            Backend(checkpoint: { try await store.checkpoint($0) },
                    candidates: { try await store.drafts() },
                    discardConfirmed: { try await store.discardConfirmed($0) },
                    discardExact: { try await store.discard($0) })
        }, checkpointInterval: .milliseconds(180))
    }

    init(backend: Backend?, checkpointInterval: Duration = .zero) {
        self.backend = backend
        self.checkpointInterval = checkpointInterval
    }

    func enqueue(_ draft: RecoveryDraft) {
        guard let backend else {
            failure = Self.unavailableMessage
            return
        }
        if let inFlight, inFlight.id == draft.id, inFlight.revision > draft.revision || inFlight == draft {
            return
        }
        if let index = pending.firstIndex(where: { $0.id == draft.id }) {
            if pending[index].revision <= draft.revision { pending[index] = draft }
        } else {
            pending.append(draft)
        }
        startWorkerIfNeeded(backend)
    }

    /// Lists persisted snapshots without waiting for an actively edited document to go idle.
    func candidates() async throws -> [RecoveryDraft] {
        try await requireBackend().candidates()
    }

    func discardConfirmed(_ drafts: [RecoveryDraft]) async throws {
        let backend = try requireBackend()
        guard !drafts.isEmpty else { return }
        try await withPausedCheckpoints(backend) {
            let consentChanged = pending.contains { queued in
                drafts.contains { confirmed in
                    queued.id == confirmed.id && queued.revision >= confirmed.revision && queued != confirmed
                }
            }
            guard !consentChanged else { throw QueueError.newerQueuedDraft }
            try await backend.discardConfirmed(drafts)

            // Do not check cancellation after a committed deletion: the stale writes must be dropped
            // even if the caller was cancelled. Newer edits and unrelated IDs can still write.
            pending.removeAll { queued in
                drafts.contains { confirmed in
                    queued.id == confirmed.id && (queued.revision < confirmed.revision || queued == confirmed)
                }
            }
            for draft in drafts { checkpointedRevisions[draft.id] = nil }
            if pending.isEmpty { failure = nil }
        }
    }

    /// Unlike a live tab's discard ticket, a candidate grants consent for only one stored snapshot.
    /// Revalidate the caller's state after draining writes, before handing deletion to the store.
    func discardCandidate(_ draft: RecoveryDraft, revalidate: () throws -> Void = {}) async throws {
        let backend = try requireBackend()
        guard let discardExact = backend.discardExact else { throw QueueError.storeUnavailable }
        try await withPausedCheckpoints(backend) {
            try revalidate()
            // Candidates are not live. A queued write for this ID is not covered by list consent.
            guard !pending.contains(where: { $0.id == draft.id }) else { throw QueueError.candidateChanged }
            guard try await discardExact(draft) else { throw QueueError.candidateChanged }
            checkpointedRevisions[draft.id] = nil
        }
    }

    /// A save must wait for this exact snapshot, not for a best-effort drain of the edit backlog.
    /// Ask the store even if the revision was acknowledged: the store compares the bytes too.
    /// This reserves only the store when called. The workspace must reserve the save synchronously
    /// before starting its task, then check its state again just before calling the original writer.
    /// Returns true only if a first save was protected by the original recovery snapshot at capacity.
    @discardableResult
    func checkpointBeforeOriginalSave(
        _ draft: RecoveryDraft, restoredSnapshot: RecoveryDraft? = nil, revalidate: () throws -> Void
    ) async throws -> Bool {
        guard let backend else { throw QueueError.storeUnavailable }
        var usedRestoredSnapshot = false
        try await withPausedCheckpoints(backend, retryFailuresOnResume: restoredSnapshot == nil) {
            try revalidate()
            try requireCurrentCheckpoint(draft)
            do {
                try await backend.checkpoint(draft)
                // Account for a committed checkpoint even if the save no longer has permission to proceed.
                acknowledge(draft)
                pending.removeAll { $0.id == draft.id && ($0.revision < draft.revision || $0 == draft) }
                if pending.isEmpty { failure = nil }
            } catch DraftRecoveryStore.StoreError.capacityExceeded {
                try Task.checkCancellation()
                // Only an unchanged restored snapshot can stand in for a duplicate at capacity.
                // Read the disk store now; the recovery list shown before restoring is not evidence.
                guard let restoredSnapshot, restoredSnapshot.id != draft.id,
                      SourceEquality.matches(restoredSnapshot.source, draft.source),
                      try await backend.candidates().contains(restoredSnapshot) else {
                    throw DraftRecoveryStore.StoreError.capacityExceeded
                }
                usedRestoredSnapshot = true
                // Do not acknowledge the live ID or drop its queued draft before publication.
            }
            try Task.checkCancellation()
            try revalidate()
            try requireCurrentCheckpoint(draft)
        }
        return usedRestoredSnapshot
    }

    /// After a verified original save, retire only the checkpoint for the written snapshot.
    /// A different pending snapshot belongs to the ordinary worker, even if cleanup fails.
    func removeSavedCheckpoint(_ draft: RecoveryDraft, usedRestoredSnapshot: Bool = false) async throws {
        let backend = try requireBackend()
        guard let discardExact = backend.discardExact else { throw QueueError.storeUnavailable }
        try await withPausedCheckpoints(backend, retryFailuresOnResume: false) {
            if usedRestoredSnapshot {
                // Publication was verified. Retire only the now-saved duplicate from the
                // backlog; the original recovery ID and any later live edit are untouched.
                pending.removeAll { $0 == draft }
                if failedRevisions[draft.id] == draft.revision { failedRevisions[draft.id] = nil }
                if pending.isEmpty { failure = nil }
            }
            guard checkpointedRevisions[draft.id] == draft.revision,
                  !pending.contains(where: { $0.id == draft.id && $0 != draft }) else { return }
            // A store mismatch (including a newer on-disk version) is a safe no-op.
            guard try await discardExact(draft) else { return }
            // Newer edits can enqueue during the await. Drop only an exact repeat, and
            // account for a committed deletion even if the caller was cancelled meanwhile.
            pending.removeAll { $0 == draft }
            checkpointedRevisions[draft.id] = nil
            if pending.isEmpty { failure = nil }
        }
    }

    private func requireCurrentCheckpoint(_ draft: RecoveryDraft) throws {
        guard (checkpointedRevisions[draft.id] ?? 0) <= draft.revision,
              !pending.contains(where: { $0.id == draft.id && $0.revision >= draft.revision && $0 != draft }) else {
            throw QueueError.newerQueuedDraft
        }
    }

    private func acknowledge(_ draft: RecoveryDraft) {
        if checkpointedRevisions[draft.id] != draft.revision {
            checkpointedRevisions[draft.id] = draft.revision
        }
    }

    private func withPausedCheckpoints(
        _ backend: Backend, retryFailuresOnResume: Bool = true, perform operation: () async throws -> Void
    ) async throws {
        guard !isCleaningUp else { throw QueueError.cleanupInProgress }
        try Task.checkCancellation()
        // Reserve before suspension. Edits can still queue without starting another write.
        isCleaningUp = true
        defer {
            isCleaningUp = false
            startWorkerIfNeeded(backend, retryFailures: retryFailuresOnResume)
        }
        await worker?.value
        try Task.checkCancellation()
        try await operation()
    }

    /// The live-tab owner assigns a single byte snapshot to each (ID, revision) pair.
    func hasCheckpointed(_ draft: RecoveryDraft) -> Bool {
        checkpointedRevisions[draft.id] == draft.revision
    }

    var canRetryFailedCheckpoints: Bool {
        backend != nil && failure != nil && worker == nil && !isCleaningUp && !pending.isEmpty
    }

    func retryFailedCheckpoints() {
        guard canRetryFailedCheckpoints, let backend else { return }
        startWorkerIfNeeded(backend)
    }

    /// This only joins the current worker for synchronization; it never retries failed work.
    func waitForCurrentWorker() async {
        await worker?.value
    }

    private func requireBackend() throws -> Backend {
        guard let backend else {
            failure = Self.unavailableMessage
            throw QueueError.storeUnavailable
        }
        return backend
    }

    private func canCheckpoint(_ draft: RecoveryDraft) -> Bool {
        failedRevisions[draft.id] != draft.revision
    }

    private func startWorkerIfNeeded(_ backend: Backend, retryFailures: Bool = true) {
        guard worker == nil, !isCleaningUp else { return }
        if retryFailures {
            failedRevisions.removeAll()
        } else {
            // Keep only failures for versions still in the backlog after the pause.
            let pendingIDs = Set(pending.map(\.id))
            failedRevisions = failedRevisions.filter { pendingIDs.contains($0.key) }
        }
        guard pending.contains(where: canCheckpoint) else { return }
        // A synchronous editor callback hands off to this single app-owned asynchronous worker.
        worker = Task { await drain(backend) }
    }

    private func drain(_ backend: Backend) async {
        defer { worker = nil }
        // Do not retry a failed version in the same worker. A newer revision or another
        // draft can still make progress without waiting for another keystroke.
        while !isCleaningUp, pending.contains(where: canCheckpoint) {
            // Coalesce before selecting a snapshot. Sustained typing still makes progress.
            if checkpointInterval > .zero {
                do { try await Task.sleep(for: checkpointInterval) } catch { return }
            }
            guard !isCleaningUp, let index = pending.firstIndex(where: canCheckpoint) else { break }
            let draft = pending.remove(at: index)
            inFlight = draft
            defer { inFlight = nil }
            do {
                try await backend.checkpoint(draft)
                acknowledge(draft)
            } catch {
                failedRevisions[draft.id] = draft.revision
                // Let a newer pending snapshot win. Otherwise, retain the failed one.
                if !pending.contains(where: { $0.id == draft.id }) { pending.append(draft) }
                failure = "原稿を復旧用に保存できませんでした。"
            }
        }
        if pending.isEmpty { failure = nil }
    }
}
