import AppKit
import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNext

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RecoveryCheckpointQueueTests {
    @Test func coalescesByRecoveryIDWithoutPuttingAnUpdatedIDAtTheBack() async throws {
        let gate = Gate()
        defer { gate.release() }
        let store = ControlledStore(firstCheckpointGate: gate)
        let queue = makeQueue(store)
        var calls = store.calls.makeAsyncIterator()
        let first = draft(1)
        let next = draft(2, id: first.id)
        let latest = draft(3, id: first.id)
        let other = draft(1)
        let otherLatest = draft(2, id: other.id)

        queue.enqueue(first)
        try #require(await calls.next() == .checkpoint(first))
        queue.enqueue(next)
        queue.enqueue(other)
        queue.enqueue(latest)
        queue.enqueue(next) // An older snapshot cannot replace the pending latest one.
        queue.enqueue(otherLatest)
        gate.release()
        await queue.waitForCurrentWorker()

        #expect(await store.history == [.checkpoint(first), .checkpoint(latest), .checkpoint(otherLatest)])
        #expect(await store.overlappingMutations == false)
        #expect(queue.failure == nil)
    }

    @Test(arguments: [true, false])
    func cleanupWaitsThenSuppressesConfirmedOrOlderWritesOnlyOnSuccess(succeeds: Bool) async throws {
        let writeGate = Gate()
        let cleanupGate = Gate()
        defer { writeGate.release(); cleanupGate.release() }
        let store = ControlledStore(firstCheckpointGate: writeGate, cleanupGate: cleanupGate,
                                    failsCleanup: !succeeds)
        let queue = makeQueue(store)
        var calls = store.calls.makeAsyncIterator()
        let first = draft(1)
        let confirmed = draft(2, id: first.id)
        let older = draft(1)
        let confirmedAfterOlder = draft(2, id: older.id)
        let editedDuringCleanup = draft(1)
        let edit = draft(2, id: editedDuringCleanup.id)
        let latestEdit = draft(3, id: editedDuringCleanup.id)
        let unrelated = draft(1)
        let batch = [confirmed, confirmedAfterOlder, editedDuringCleanup]

        queue.enqueue(first)
        try #require(await calls.next() == .checkpoint(first))
        queue.enqueue(confirmed)
        queue.enqueue(older)
        queue.enqueue(editedDuringCleanup)

        // Begin the cleanup synchronously on MainActor, before releasing the write gate.
        let cleanup = Task.immediate { @MainActor in try await queue.discardConfirmed(batch) }
        #expect(await store.history == [.checkpoint(first)])
        writeGate.release()
        try #require(await calls.next() == .discard(batch))
        #expect(await store.overlappingMutations == false)
        queue.enqueue(confirmed)
        queue.enqueue(edit)
        queue.enqueue(unrelated)
        queue.enqueue(latestEdit)
        #expect(await store.history == [.checkpoint(first), .discard(batch)])
        cleanupGate.release()

        if succeeds {
            try await cleanup.value
        } else {
            await #expect(throws: TestError.io) { try await cleanup.value }
        }
        await queue.waitForCurrentWorker()
        let retained = succeeds ? [] : [Call.checkpoint(confirmed), .checkpoint(older)]
        #expect(await store.history == [.checkpoint(first), .discard(batch)] + retained + [
            .checkpoint(latestEdit), .checkpoint(unrelated),
        ])
        let candidates = try await queue.candidates()
        #expect(candidates.contains(latestEdit))
        #expect(candidates.contains(unrelated))
        #expect(candidates.contains(confirmed) == !succeeds)
        #expect(candidates.contains(older) == !succeeds)
        #expect(queue.hasCheckpointed(first) == false)
        #expect(queue.hasCheckpointed(confirmed) == !succeeds)
        #expect(queue.hasCheckpointed(latestEdit))
        #expect(queue.hasCheckpointed(unrelated))
        #expect(await store.overlappingMutations == false)
    }

    @Test func cleanupBeforeWorkerStartsDiscardsWithoutWritingConfirmedSnapshot() async throws {
        let store = ControlledStore()
        let queue = makeQueue(store)
        let confirmed = draft(1)

        queue.enqueue(confirmed)
        try await queue.discardConfirmed([confirmed])
        await queue.waitForCurrentWorker()

        #expect(await store.history == [.discard([confirmed])])
        let candidates = try await queue.candidates()
        #expect(candidates.isEmpty)
    }

    @Test func queuedNewerEditAbortsCleanupBeforeAnyPersistentDeletion() async throws {
        let gate = Gate()
        defer { gate.release() }
        let store = ControlledStore(firstCheckpointGate: gate)
        let queue = makeQueue(store)
        var calls = store.calls.makeAsyncIterator()
        let first = draft(1)
        let newer = draft(2, id: first.id)
        queue.enqueue(first)
        try #require(await calls.next() == .checkpoint(first))
        let cleanup = Task.immediate { @MainActor in try await queue.discardConfirmed([first]) }
        queue.enqueue(newer)
        gate.release()
        var rejected = false
        do { try await cleanup.value } catch { rejected = true }
        #expect(rejected)
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(first), .checkpoint(newer)])
    }

    @Test func failedVersionDoesNotBlockNewerDraftOrOtherIDs() async throws {
        let gate = Gate()
        defer { gate.release() }
        let store = ControlledStore(firstCheckpointGate: gate, failsFirstCheckpoint: true)
        let queue = makeQueue(store)
        var calls = store.calls.makeAsyncIterator()
        let first = draft(1)
        let latest = draft(2, id: first.id)
        let healthy = draft(1)
        let other = draft(1)

        queue.enqueue(first)
        try #require(await calls.next() == .checkpoint(first))
        queue.enqueue(latest)
        queue.enqueue(healthy)
        gate.release()
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(first), .checkpoint(latest), .checkpoint(healthy)])
        let candidatesAfterFailure = try await queue.candidates()
        #expect(candidatesAfterFailure.contains(latest))
        #expect(candidatesAfterFailure.contains(healthy))
        #expect(queue.failure == nil)

        queue.enqueue(other)
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(first), .checkpoint(latest), .checkpoint(healthy), .checkpoint(other)])
        #expect(queue.failure == nil)
    }

    @Test(arguments: [false, true])
    func explicitRetryUsesTheRetainedCommittedVersionWithoutAnotherEdit(_ keepsFailing: Bool) async throws {
        let store = ControlledStore(failsFirstCheckpoint: true, failsEveryCheckpoint: keepsFailing)
        let queue = makeQueue(store)
        let session = WorkspaceSession(source: "初期値", recovery: queue)
        let id = try #require(session.tabs.selectedID)
        #expect(!session.canOfferRecoveryCheckpointRetry)
        session.applyCommittedSource("退避対象\r\nか\u{3099}", to: id)
        let committed = try #require(session.tabs.recoveryDraft(for: id))
        await queue.waitForCurrentWorker()
        try #require(queue.failure != nil)
        #expect(await store.history == [.checkpoint(committed)])
        #expect(!queue.hasCheckpointed(committed))

        session.tabs.setComposing(true, in: id)
        #expect(!session.canOfferRecoveryCheckpointRetry)
        session.retryRecoveryCheckpoints()
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(committed)])
        session.tabs.setComposing(false, in: id)

        try #require(session.canOfferRecoveryCheckpointRetry)
        session.retryRecoveryCheckpoints()
        #expect(!session.canOfferRecoveryCheckpointRetry)
        #expect(queue.failure != nil)
        session.retryRecoveryCheckpoints()
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(committed), .checkpoint(committed)])
        #expect(await store.overlappingMutations == false)
        #expect(session.tabs.recoveryDraft(for: id) == committed)
        #expect(session.tabs.selectedID == id)
        #expect(queue.hasCheckpointed(committed) == !keepsFailing)
        #expect((queue.failure != nil) == keepsFailing)
        #expect(session.canOfferRecoveryCheckpointRetry == keepsFailing)
        let saved = await store.candidates()
        if keepsFailing {
            #expect(saved.isEmpty)
        } else {
            #expect(saved.first?.source.utf8.elementsEqual(committed.source.utf8) == true)
        }
    }

    @Test func retryControlDoesNotDependOnTheTimingOfNativeSheetDetachment() async throws {
        let store = ControlledStore(failsFirstCheckpoint: true)
        let queue = makeQueue(store)
        let session = WorkspaceSession(source: "初期値", recovery: queue)
        let id = try #require(session.tabs.selectedID)
        session.applyCommittedSource("確定版", to: id)
        let committed = try #require(session.tabs.recoveryDraft(for: id))
        await queue.waitForCurrentWorker()
        try #require(session.canOfferRecoveryCheckpointRetry)

        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let window = RetrySheetWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        let sheet = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        sheet.isReleasedWhenClosed = false
        defer { window.close(); sheet.close() }
        session.window = window
        session.requestMarkdownPreview()
        let preview = try #require(session.markdownPreview)
        #expect(!session.canOfferRecoveryCheckpointRetry)
        window.simulatedSheet = sheet
        session.dismissMarkdownPreview(preview.id)
        #expect(session.canOfferRecoveryCheckpointRetry)
        session.retryRecoveryCheckpoints()
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(committed)])

        window.simulatedSheet = nil
        session.retryRecoveryCheckpoints()
        await queue.waitForCurrentWorker()
        #expect(queue.hasCheckpointed(committed))
        #expect(await store.history == [.checkpoint(committed), .checkpoint(committed)])
    }

    @Test func cancellingCleanupWhileAwaitingAWriteKeepsPendingWorkAndUnblocksQueue() async throws {
        let gate = Gate()
        defer { gate.release() }
        let store = ControlledStore(firstCheckpointGate: gate)
        let queue = makeQueue(store)
        var calls = store.calls.makeAsyncIterator()
        let first = draft(1)
        let confirmed = draft(2, id: first.id)
        queue.enqueue(first)
        try #require(await calls.next() == .checkpoint(first))
        queue.enqueue(confirmed)
        let cleanup = Task.immediate { @MainActor in try await queue.discardConfirmed([confirmed]) }

        await #expect(throws: RecoveryCheckpointQueue.QueueError.cleanupInProgress) {
            try await queue.discardConfirmed([confirmed])
        }
        cleanup.cancel()
        gate.release()
        await #expect(throws: CancellationError.self) { try await cleanup.value }
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(first), .checkpoint(confirmed)])
    }

    @Test(arguments: [true, false])
    func candidateCleanupPreservesQueuedLiveWrites(willDelete: Bool) async throws {
        let firstWrite = Gate()
        let deletionBegan = Gate()
        let finishDeletion = Gate()
        defer { firstWrite.release(); deletionBegan.release(); finishDeletion.release() }
        let store = ControlledStore(firstCheckpointGate: firstWrite)
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: store.checkpoint,
            candidates: { await store.candidates() },
            discardConfirmed: store.discardConfirmed,
            discardExact: { _ in
                deletionBegan.release()
                await finishDeletion.wait()
                return willDelete
            }
        ))
        let live = draft(1)
        let next = draft(2, id: live.id)
        let candidate = draft(3)
        var calls = store.calls.makeAsyncIterator()
        queue.enqueue(live)
        try #require(await calls.next() == .checkpoint(live))
        let deletion = Task.immediate { @MainActor in try await queue.discardCandidate(candidate) }
        queue.enqueue(next)
        firstWrite.release()
        await deletionBegan.wait()
        #expect(await store.history == [.checkpoint(live)])
        await #expect(throws: RecoveryCheckpointQueue.QueueError.cleanupInProgress) {
            try await queue.discardConfirmed([live])
        }
        finishDeletion.release()
        if willDelete {
            try await deletion.value
        } else {
            await #expect(throws: RecoveryCheckpointQueue.QueueError.candidateChanged) { try await deletion.value }
        }
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(live), .checkpoint(next)])
        #expect(queue.hasCheckpointed(next))
    }

    @Test func aQueuedWriteForTheCandidateIDPreventsDeletion() async throws {
        let firstWrite = Gate()
        defer { firstWrite.release() }
        let store = ControlledStore(firstCheckpointGate: firstWrite)
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: store.checkpoint,
            candidates: { await store.candidates() },
            discardConfirmed: store.discardConfirmed,
            discardExact: { _ in
                Issue.record("Queued work for the candidate ID must prevent deletion.")
                return true
            }
        ))
        let live = draft(1)
        let candidate = draft(2)
        let queued = draft(3, id: candidate.id)
        var calls = store.calls.makeAsyncIterator()
        queue.enqueue(live)
        try #require(await calls.next() == .checkpoint(live))
        let deletion = Task.immediate { @MainActor in try await queue.discardCandidate(candidate) }
        queue.enqueue(queued)
        firstWrite.release()
        await #expect(throws: RecoveryCheckpointQueue.QueueError.candidateChanged) { try await deletion.value }
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(live), .checkpoint(queued)])
    }

    @Test func originalSaveCheckpointWaitsForTheWorkerAndChecksTheExactBytesBeforeReturning() async throws {
        let firstWrite = Gate()
        defer { firstWrite.release() }
        let store = ControlledStore(firstCheckpointGate: firstWrite)
        let queue = makeQueue(store)
        var calls = store.calls.makeAsyncIterator()
        let unrelated = draft(1)
        let target = RecoveryDraft(id: UUID(), revision: 2, source: "\u{FEFF}か\u{3099}\r\n本文\n")
        let otherPending = draft(1)
        queue.enqueue(unrelated)
        try #require(await calls.next() == .checkpoint(unrelated))
        queue.enqueue(otherPending)
        queue.enqueue(target)

        let preparation = Task.immediate { @MainActor in
            try await queue.checkpointBeforeOriginalSave(target) {}
        }
        #expect(await store.history == [.checkpoint(unrelated)])
        firstWrite.release()
        try await preparation.value
        #expect(queue.hasCheckpointed(target))
        #expect(await store.candidates().contains(target))
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(unrelated), .checkpoint(target), .checkpoint(otherPending)])
        #expect(await store.overlappingMutations == false)
    }

    @Test func originalSaveCheckpointDoesNotAcknowledgeAFailedWrite() async throws {
        let store = ControlledStore(failsFirstCheckpoint: true)
        let queue = makeQueue(store)
        let target = draft(1)
        await #expect(throws: TestError.io) {
            try await queue.checkpointBeforeOriginalSave(target) {}
        }
        #expect(queue.hasCheckpointed(target) == false)
        #expect(await store.candidates().isEmpty)
        #expect(queue.failure == nil) // The explicit save caller, not the edit backlog, reports this failure.
    }

    @Test func failedSaveCheckpointKeepsTheSameVersionEnqueuedDuringItsWrite() async throws {
        let firstWrite = Gate()
        defer { firstWrite.release() }
        let store = ControlledStore(firstCheckpointGate: firstWrite, failsFirstCheckpoint: true)
        let queue = makeQueue(store)
        var calls = store.calls.makeAsyncIterator()
        let target = draft(1)
        let preparation = Task.immediate { @MainActor in
            try await queue.checkpointBeforeOriginalSave(target) {}
        }
        try #require(await calls.next() == .checkpoint(target))
        queue.enqueue(target)
        firstWrite.release()
        await #expect(throws: TestError.io) { try await preparation.value }
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(target), .checkpoint(target)])
        #expect(await store.candidates() == [target])
        #expect(queue.failure == nil)
    }

    @Test func newerEditQueuedDuringSaveCheckpointPreventsReturningSuccess() async throws {
        let firstWrite = Gate()
        defer { firstWrite.release() }
        let store = ControlledStore(firstCheckpointGate: firstWrite)
        let queue = makeQueue(store)
        let target = draft(1)
        let newer = draft(2, id: target.id)
        let unrelated = draft(1)
        var calls = store.calls.makeAsyncIterator()
        let preparation = Task.immediate { @MainActor in
            try await queue.checkpointBeforeOriginalSave(target) {}
        }
        try #require(await calls.next() == .checkpoint(target))
        queue.enqueue(newer)
        queue.enqueue(unrelated)
        firstWrite.release()
        await #expect(throws: RecoveryCheckpointQueue.QueueError.newerQueuedDraft) { try await preparation.value }
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(target), .checkpoint(newer), .checkpoint(unrelated)])
        #expect(queue.hasCheckpointed(newer))
        #expect(queue.hasCheckpointed(unrelated))
    }

    @Test(arguments: [true, false])
    func originalSaveCheckpointRejectsADifferentQueuedSnapshot(isNewer: Bool) async throws {
        let firstWrite = Gate()
        defer { firstWrite.release() }
        let store = ControlledStore(firstCheckpointGate: firstWrite)
        let queue = makeQueue(store)
        let unrelated = draft(1)
        let target = RecoveryDraft(id: UUID(), revision: 2, source: "が")
        let queued = RecoveryDraft(id: target.id, revision: isNewer ? 3 : 2, source: "か\u{3099}")
        var calls = store.calls.makeAsyncIterator()
        queue.enqueue(unrelated)
        try #require(await calls.next() == .checkpoint(unrelated))
        let preparation = Task.immediate { @MainActor in
            try await queue.checkpointBeforeOriginalSave(target) {}
        }
        queue.enqueue(queued)
        firstWrite.release()
        await #expect(throws: RecoveryCheckpointQueue.QueueError.newerQueuedDraft) { try await preparation.value }
        await queue.waitForCurrentWorker()
        #expect(await store.history == [.checkpoint(unrelated), .checkpoint(queued)])
    }

    @Test func originalSaveCheckpointRechecksCallerAfterPersistenceWithoutUndoingTheCheckpoint() async throws {
        let firstWrite = Gate()
        defer { firstWrite.release() }
        let store = ControlledStore(firstCheckpointGate: firstWrite)
        let queue = makeQueue(store)
        let target = draft(1)
        var isCurrent = true
        var calls = store.calls.makeAsyncIterator()
        let preparation = Task.immediate { @MainActor in
            try await queue.checkpointBeforeOriginalSave(target) {
                guard isCurrent else { throw CancellationError() }
            }
        }
        try #require(await calls.next() == .checkpoint(target))
        isCurrent = false
        firstWrite.release()
        await #expect(throws: CancellationError.self) { try await preparation.value }
        #expect(queue.hasCheckpointed(target))
        #expect(await store.candidates() == [target])
    }

    @Test(arguments: [false, true])
    func savedCheckpointCleanupDoesNotLoseEditsQueuedDuringDeletion(enqueueNewer: Bool) async throws {
        let deleteGate = Gate()
        defer { deleteGate.release() }
        let store = ControlledStore(cleanupGate: deleteGate)
        let queue = RecoveryCheckpointQueue(backend: .init(
            checkpoint: store.checkpoint, candidates: { await store.candidates() },
            discardConfirmed: { _ in Issue.record("Save cleanup must use exact deletion.") },
            discardExact: store.discardExact
        ))
        let saved = draft(1)
        let newer = draft(2, id: saved.id)
        var calls = store.calls.makeAsyncIterator()
        try await queue.checkpointBeforeOriginalSave(saved) {}
        try #require(await calls.next() == .checkpoint(saved))
        let cleanup = Task.immediate { @MainActor in try await queue.removeSavedCheckpoint(saved) }
        try #require(await calls.next() == .discard([saved]))
        queue.enqueue(saved)
        if enqueueNewer { queue.enqueue(newer) }
        // No worker may start until the exact deletion returns.
        await queue.waitForCurrentWorker()
        let expectedHistory: [Call] = [.checkpoint(saved), .discard([saved])]
        #expect(await store.history == expectedHistory)
        deleteGate.release()
        try await cleanup.value
        await queue.waitForCurrentWorker()

        #expect(await store.history == expectedHistory + (enqueueNewer ? [.checkpoint(newer)] : []))
        #expect(await store.candidates() == (enqueueNewer ? [newer] : []))
        #expect(!queue.hasCheckpointed(saved))
        #expect(queue.hasCheckpointed(newer) == enqueueNewer)
        #expect(await store.overlappingMutations == false)
    }

    @Test func unavailableStoreWarnsOnEnqueueAndDoesNotSilentlyConfirmCleanup() async {
        let queue = RecoveryCheckpointQueue(store: nil)
        let confirmed = draft(1)
        queue.enqueue(confirmed)
        #expect(queue.failure != nil)
        await #expect(throws: RecoveryCheckpointQueue.QueueError.storeUnavailable) {
            _ = try await queue.candidates()
        }
        await #expect(throws: RecoveryCheckpointQueue.QueueError.storeUnavailable) {
            try await queue.discardConfirmed([confirmed])
        }
    }

    private func makeQueue(_ store: ControlledStore) -> RecoveryCheckpointQueue {
        RecoveryCheckpointQueue(backend: .init(checkpoint: store.checkpoint,
                                               candidates: { await store.candidates() },
                                               discardConfirmed: store.discardConfirmed))
    }

    private func draft(_ revision: UInt64, id: UUID = UUID()) -> RecoveryDraft {
        RecoveryDraft(id: id, revision: revision, source: "原稿\(revision)")
    }
}

@MainActor
private final class RetrySheetWindow: NSWindow {
    var simulatedSheet: NSWindow?
    override var attachedSheet: NSWindow? { simulatedSheet }
}

/// A one-shot, cancellation-aware gate. Finishing before the waiter arrives also opens it.
private struct Gate: Sendable {
    private let pair = AsyncStream<Void>.makeStream()

    func wait() async {
        var iterator = pair.stream.makeAsyncIterator()
        _ = await iterator.next()
    }

    func release() { pair.continuation.finish() }
}

private enum TestError: Error, Sendable { case io }

private enum Call: Equatable, Sendable {
    case checkpoint(RecoveryDraft)
    case discard([RecoveryDraft])
}

private actor ControlledStore {
    nonisolated let calls: AsyncStream<Call>
    private let continuation: AsyncStream<Call>.Continuation
    private let firstCheckpointGate: Gate?
    private let cleanupGate: Gate?
    private let failsFirstCheckpoint: Bool
    private let failsEveryCheckpoint: Bool
    private let failsCleanup: Bool
    private var stored: [UUID: RecoveryDraft] = [:]
    private var activeMutations = 0
    private var firstCheckpoint = true
    private(set) var history: [Call] = []
    private(set) var overlappingMutations = false

    init(firstCheckpointGate: Gate? = nil, cleanupGate: Gate? = nil,
         failsFirstCheckpoint: Bool = false, failsCleanup: Bool = false, failsEveryCheckpoint: Bool = false) {
        (calls, continuation) = AsyncStream<Call>.makeStream()
        self.firstCheckpointGate = firstCheckpointGate
        self.cleanupGate = cleanupGate
        self.failsFirstCheckpoint = failsFirstCheckpoint
        self.failsEveryCheckpoint = failsEveryCheckpoint
        self.failsCleanup = failsCleanup
    }

    func checkpoint(_ draft: RecoveryDraft) async throws {
        begin(.checkpoint(draft))
        defer { activeMutations -= 1 }
        if firstCheckpoint {
            firstCheckpoint = false
            await firstCheckpointGate?.wait()
            if failsFirstCheckpoint { throw TestError.io }
        }
        if failsEveryCheckpoint { throw TestError.io }
        stored[draft.id] = draft
    }

    func candidates() -> [RecoveryDraft] { Array(stored.values) }

    func discardConfirmed(_ drafts: [RecoveryDraft]) async throws {
        begin(.discard(drafts))
        defer { activeMutations -= 1 }
        await cleanupGate?.wait()
        if failsCleanup { throw TestError.io }
        for draft in drafts {
            if let existing = stored[draft.id], existing.revision < draft.revision || existing == draft {
                stored[draft.id] = nil
            }
        }
    }

    func discardExact(_ draft: RecoveryDraft) async throws -> Bool {
        begin(.discard([draft]))
        defer { activeMutations -= 1 }
        await cleanupGate?.wait()
        guard stored[draft.id] == draft else { return false }
        stored[draft.id] = nil
        return true
    }

    private func begin(_ call: Call) {
        activeMutations += 1
        overlappingMutations = overlappingMutations || activeMutations > 1
        history.append(call)
        continuation.yield(call)
    }
}
