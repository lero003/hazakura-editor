import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspaceBookCompositionTests {
    @Test func explicitSaveReloadsInAnotherSessionWithoutChangingManuscriptsTabsOrRecovery() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let chapters = try fixture.writeChapters()
        let urls = [chapters.first, chapters.second]
        let originalBytes = try urls.map { try Data(contentsOf: $0) }
        let recoveryStore = DraftRecoveryStore(directory: fixture.folder.appending(path: "recovery", directoryHint: .isDirectory))
        let recovery = RecoveryCheckpointQueue(store: recoveryStore)
        let session = WorkspaceSession(source: "下書き", recovery: recovery, bookCompositionStore: fixture.store)
        let scratch = try #require(session.tabs.selectedID)
        session.applyCommittedSource("未保存の原稿 か\u{3099}\r\n", to: scratch)
        await recovery.waitForCurrentWorker()
        let draft = try #require(session.tabs.recoveryDraft(for: scratch))
        try #require(try await recoveryStore.drafts() == [draft])
        let first = try await open(chapters.first, in: session)
        let second = try await open(chapters.second, in: session)
        let original = snapshot(of: session)
        let request = try requestBook(in: session)

        #expect(session.supportsBookComposition)
        #expect(try session.inspectBookComposition(request) == nil)
        #expect(try session.loadBookCompositionOrder(request) == nil)
        #expect(try fixture.store.load() == nil)
        try session.saveBookComposition(request, orderedTabIDs: [second, first], replacing: nil)
        let saved = try #require(try session.inspectBookComposition(request))
        #expect(try fixture.store.load() == saved)
        #expect(snapshot(of: session) == original)
        #expect(session.bookPreviewRequest?.id == request)

        let reopenedRecovery = RecoveryCheckpointQueue(store: recoveryStore)
        let reopened = WorkspaceSession(source: "別の下書き", recovery: reopenedRecovery,
                                        bookCompositionStore: try fixture.makeStore())
        let newFirst = try await open(chapters.first, in: reopened)
        let newSecond = try await open(chapters.second, in: reopened)
        try #require(newFirst != first && newSecond != second)
        let reopenedOriginal = snapshot(of: reopened)
        let reopenedRequest = try requestBook(in: reopened)

        #expect(try reopened.inspectBookComposition(reopenedRequest) == saved)
        #expect(try reopened.loadBookCompositionOrder(reopenedRequest) == .ready([newSecond, newFirst]))
        #expect(snapshot(of: reopened) == reopenedOriginal)
        // Loading supplies a choice, not a confirmation or a new persisted order.
        let confirmed = try #require(reopened.confirmBookPreview(reopenedRequest, orderedTabIDs: [newFirst, newSecond]))
        #expect(confirmed.map(\.id) == [newFirst, newSecond])
        #expect(try fixture.store.load() == saved)
        await recovery.waitForCurrentWorker()
        await reopenedRecovery.waitForCurrentWorker()
        #expect(try await recoveryStore.drafts() == [draft])
        let finalBytes = try urls.map { try Data(contentsOf: $0) }
        #expect(finalBytes == originalBytes)
    }

    @Test func missingAndAmbiguousChaptersNeverProduceAPartialOrder() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let chapters = try fixture.writeChapters()
        let initial = WorkspaceSession(source: "未選択", bookCompositionStore: fixture.store)
        let initialFirst = try await open(chapters.first, in: initial)
        let initialSecond = try await open(chapters.second, in: initial)
        let initialRequest = try requestBook(in: initial)
        try initial.saveBookComposition(initialRequest, orderedTabIDs: [initialSecond, initialFirst], replacing: nil)
        let saved = try #require(try fixture.store.load())

        let reopened = WorkspaceSession(source: "未選択", bookCompositionStore: try fixture.makeStore())
        let first = try await open(chapters.first, in: reopened)
        let comparison = try await SelectedTextFile.read(from: chapters.second)
        let comparisonID = reopened.tabs.openComparisonSnapshot(comparison)
        try #require(comparisonID != nil)
        let firstRequest = try requestBook(in: reopened)
        let missingState = snapshot(of: reopened)
        #expect(try reopened.loadBookCompositionOrder(firstRequest) == .unavailable(missing: [0], ambiguous: []))
        #expect(snapshot(of: reopened) == missingState)

        reopened.dismissBookPreview(firstRequest)
        let duplicate = try await open(chapters.first, in: reopened)
        try #require(duplicate != first)
        let secondRequest = try requestBook(in: reopened)
        let ambiguousState = snapshot(of: reopened)
        #expect(try reopened.loadBookCompositionOrder(secondRequest) == .unavailable(missing: [0], ambiguous: [1]))
        #expect(snapshot(of: reopened) == ambiguousState)
        #expect(try fixture.store.load() == saved)
    }

    enum InvalidChapters: CaseIterable, Sendable {
        case tooFew, duplicateID, unknownID, unsavedChapter, ambiguousFile, openedAfterRequest
    }

    @Test(arguments: InvalidChapters.allCases)
    func invalidChaptersCannotCreateARecord(_ invalid: InvalidChapters) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let chapters = try fixture.writeChapters()
        let session = WorkspaceSession(source: "未保存の原稿", bookCompositionStore: fixture.store)
        let scratch = try #require(session.tabs.selectedID)
        let first = try await open(chapters.first, in: session)
        let second = try await open(chapters.second, in: session)
        if invalid == .ambiguousFile {
            _ = try await open(chapters.first, in: session)
        }
        let request = try requestBook(in: session)
        let orderedIDs: [UUID]
        switch invalid {
        case .tooFew: orderedIDs = [first]
        case .duplicateID: orderedIDs = [first, first]
        case .unknownID: orderedIDs = [first, UUID()]
        case .unsavedChapter: orderedIDs = [first, scratch]
        case .ambiguousFile: orderedIDs = [first, second]
        case .openedAfterRequest:
            let thirdURL = fixture.folder.appending(path: "第三章.md")
            try Data("# 第三章\n".utf8).write(to: thirdURL)
            let third = try await open(thirdURL, in: session)
            orderedIDs = [first, third]
        }
        let original = snapshot(of: session)

        #expect(throws: WorkspaceSession.BookCompositionActionError.invalidChapters) {
            try session.saveBookComposition(request, orderedTabIDs: orderedIDs, replacing: nil)
        }
        #expect(try fixture.store.load() == nil)
        #expect(session.bookPreviewRequest?.id == request)
        #expect(snapshot(of: session) == original)
    }

    @Test func staleRequestMarkedInputAndConfirmedPreviewRejectAllCompositionActions() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let chapters = try fixture.writeChapters()
        let session = WorkspaceSession(source: "変換する下書き", bookCompositionStore: fixture.store)
        let scratch = try #require(session.tabs.selectedID)
        let first = try await open(chapters.first, in: session)
        let second = try await open(chapters.second, in: session)
        let selectedScratch = session.tabs.select(scratch)
        try #require(selectedScratch)
        let stale = try requestBook(in: session)
        session.dismissBookPreview(stale)
        let current = try requestBook(in: session)
        try #require(current != stale)
        let orderedIDs = [second, first]
        try session.saveBookComposition(current, orderedTabIDs: orderedIDs, replacing: nil)
        let saved = try #require(try fixture.store.load())
        let original = snapshot(of: session)
        let reversedIDs = [first, second]

        expectActionsRejected(by: .expired, request: stale, in: session, attempting: reversedIDs, replacing: saved)
        session.tabs.setComposing(true, in: scratch)
        try #require(session.tabs.isComposing)
        expectActionsRejected(by: .expired, request: current, in: session, attempting: reversedIDs, replacing: saved)
        #expect(session.tabs.isComposing)
        session.tabs.setComposing(false, in: scratch)
        #expect(try session.loadBookCompositionOrder(current) == .ready(orderedIDs))
        try #require(session.confirmBookPreview(current, orderedTabIDs: orderedIDs) != nil)
        expectActionsRejected(by: .expired, request: current, in: session, attempting: reversedIDs, replacing: saved)
        #expect(try fixture.store.load() == saved)
        #expect(snapshot(of: session) == original)
    }

    @Test func noStoreLeavesOrdinaryBookPreviewAvailable() throws {
        let session = WorkspaceSession(source: "最初の原稿")
        let first = try #require(session.tabs.selectedID)
        session.newTab()
        let second = try #require(session.tabs.selectedID)
        let request = try requestBook(in: session)
        let orderedIDs = [second, first]

        #expect(session.supportsBookComposition == false)
        expectActionsRejected(by: .unavailable, request: request, in: session, attempting: orderedIDs, replacing: nil)
        let confirmed = try #require(session.confirmBookPreview(request, orderedTabIDs: orderedIDs))
        #expect(confirmed.map(\.id) == orderedIDs)
    }

    @Test func staleReplacementCannotOverwriteTheRecordChangedSinceInspection() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let chapters = try fixture.writeChapters()
        let session = WorkspaceSession(source: "未選択", bookCompositionStore: fixture.store)
        let first = try await open(chapters.first, in: session)
        let second = try await open(chapters.second, in: session)
        let request = try requestBook(in: session)
        try session.saveBookComposition(request, orderedTabIDs: [first, second], replacing: nil)
        let reviewed = try #require(try session.inspectBookComposition(request))

        let otherStore = try fixture.makeStore()
        let newer = try #require(BookComposition.capture([second, first], in: session.tabs))
        try otherStore.save(newer, replacing: reviewed)
        #expect(throws: BookCompositionStore.Failure.changed) {
            try session.saveBookComposition(request, orderedTabIDs: [first, second], replacing: reviewed)
        }
        #expect(try session.loadBookCompositionOrder(request) == .ready([second, first]))
        let current = try #require(try session.inspectBookComposition(request))
        #expect(current == newer)
        try session.saveBookComposition(request, orderedTabIDs: [first, second], replacing: current)
        #expect(try otherStore.load() == reviewed)
    }

    private func requestBook(in session: WorkspaceSession, sourceLocation: SourceLocation = #_sourceLocation) throws -> UUID {
        session.requestBookPreview()
        return try #require(session.bookPreviewRequest?.id, sourceLocation: sourceLocation)
    }

    private func open(_ url: URL, in session: WorkspaceSession, sourceLocation: SourceLocation = #_sourceLocation) async throws -> UUID {
        let file = try await SelectedTextFile.read(from: url)
        let id = session.tabs.openReadOnly(file)
        return try #require(id, sourceLocation: sourceLocation)
    }

    private func expectActionsRejected(
        by error: WorkspaceSession.BookCompositionActionError, request: UUID, in session: WorkspaceSession,
        attempting ids: [UUID], replacing expected: BookComposition?, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        #expect(throws: error, sourceLocation: sourceLocation) { try session.inspectBookComposition(request) }
        #expect(throws: error, sourceLocation: sourceLocation) { try session.loadBookCompositionOrder(request) }
        #expect(throws: error, sourceLocation: sourceLocation) {
            try session.saveBookComposition(request, orderedTabIDs: ids, replacing: expected)
        }
    }

    private struct WorkspaceState: Equatable {
        struct Tab: Equatable {
            let id: UUID
            let revision: UInt64
            let sourceBytes: Data
        }

        let tabs: [Tab]
        let selected: UUID?
        let drafts: [RecoveryDraft]
    }

    private func snapshot(of session: WorkspaceSession) -> WorkspaceState {
        WorkspaceState(tabs: session.tabs.tabs.map {
            .init(id: $0.id, revision: $0.document.revision, sourceBytes: Data($0.document.source.utf8))
        }, selected: session.tabs.selectedID, drafts: session.tabs.recoveryDrafts)
    }

    @MainActor
    private struct Fixture {
        let folder: URL
        let store: BookCompositionStore
        private let defaults: UserDefaults
        private let domain: String

        init() throws {
            let domain = "dev.hazakura.editor.next.test.workspace-book-composition.\(UUID())"
            self.domain = domain
            defaults = try #require(UserDefaults(suiteName: domain))
            store = try #require(BookCompositionStore(suiteName: domain))
            // The production reader rejects symlink ancestors, including aliases in the temp path.
            let rawPath = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
                path.flatMap { Darwin.realpath($0, nil) }
            }
            let canonical = try #require(rawPath)
            defer { free(canonical) }
            folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
                .appending(path: "hazakura-workspace-book-\(UUID())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func makeStore() throws -> BookCompositionStore {
            try #require(BookCompositionStore(suiteName: domain))
        }

        func writeChapters() throws -> (first: URL, second: URL) {
            let first = folder.appending(path: "第一章.md")
            let second = folder.appending(path: "第二章.md")
            try Data("# 第一章\r\n風\r\n".utf8).write(to: first)
            try Data("# 第二章\n月\n".utf8).write(to: second)
            return (first, second)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: domain)
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
