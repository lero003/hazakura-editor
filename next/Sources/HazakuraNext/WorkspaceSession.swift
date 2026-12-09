import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Observation

/// Shared by the editor view, menu actions and AppKit's close/quit delegates.
@MainActor @Observable
final class WorkspaceSession {
    struct SaveCopyRequest: Identifiable {
        let id = UUID()
        fileprivate enum Basis {
            case document(revision: UInt64)
            case assistRescue(commitID: UUID)
        }

        let documentID: UUID
        fileprivate let basis: Basis
        let source: String
        let encoding: SelectedTextFile.Encoding
        let language: WorkspaceMenuLanguage

        var isAssistRescue: Bool {
            if case .assistRescue = basis { return true }
            return false
        }
    }

    enum ExportFormat: String, Sendable {
        case html, pdf, epub

        var name: String { rawValue.uppercased() }

        fileprivate func inputLimitMessage(language: WorkspaceMenuLanguage) -> String {
            let limitKiB = MarkdownPreview.exportInputByteLimit / 1_024
            return language.title("原稿が書き出しの上限（\(limitKiB) KiB）を超えています。",
                                  "The draft exceeds the \(limitKiB) KiB export limit.",
                                  "げんこうがかきだしのじょうげん（\(limitKiB) KiB）をこえています。")
        }

        fileprivate func failure(_ reason: String, language: WorkspaceMenuLanguage) -> String {
            language.title("\(name)を書き出せませんでした。", "Could not export \(name). ",
                           "\(name)をかきだせませんでした。") + reason
        }
    }

    fileprivate struct BookExportInput {
        let sources: [MarkdownBookPreview.Source]
        let revisions: [UUID: UInt64]
    }

    struct ExportRequest: Identifiable {
        fileprivate enum Phase { case waitingForBookMetadata, waitingForMetadata, waitingForDestination, picking, rendering, cancelled, writing }
        fileprivate enum Input {
            case document(id: UUID, revision: UInt64, source: String)
            case book(BookExportInput)

            func includesDocument(_ id: UUID) -> Bool {
                switch self {
                case .document(let documentID, _, _): documentID == id
                case .book(let book): book.revisions[id] != nil
                }
            }
        }

        let id = UUID()
        let format: ExportFormat
        let language: WorkspaceMenuLanguage
        fileprivate let input: Input

        fileprivate func failure(_ reason: String) -> String {
            format.failure(reason, language: language)
        }
        fileprivate var phase: Phase = .picking
        fileprivate struct EPUBDetails {
            let metadata: MarkdownEPUBExport.Metadata
            let cover: EPUBCover?
        }
        fileprivate var epubDetails: EPUBDetails?
        // A consent token, not a file URL, security scope, or a retained raster.
        fileprivate var workspaceFigureTargetID: UUID? = nil
        fileprivate var includesManuscriptImages = false

        var waitsForBookMetadata: Bool { phase == .waitingForBookMetadata }
        var waitsForDestination: Bool { phase == .waitingForDestination }
        var isChoosingDestination: Bool { phase == .picking }
        var bookCount: Int? {
            if case .book(let snapshot) = input { return snapshot.sources.count }
            return nil
        }
    }

    struct ExportOperations {
        var renderHTML: @Sendable (String) async throws -> String = MarkdownHTMLExport.render
        var renderHTMLIncludingFigure: @Sendable (String, Int, LocalMarkdownImageReference.Leaf, CGImage) async throws -> String =
            MarkdownHTMLExport.renderIncludingFigure
        var writeHTML: @Sendable (String, URL) async throws -> Void = SelectedTextCopyWriter.writeHTML
        var renderPDF: @MainActor (String) async throws -> Data = MarkdownPDFExport.render
        var renderPDFIncludingFigure: @MainActor (String, Int, LocalMarkdownImageReference.Leaf, CGImage) async throws -> Data =
            MarkdownPDFExport.renderIncludingFigure
        var writePDF: @Sendable (Data, URL) async throws -> Void = SelectedTextCopyWriter.writePDF
        var renderEPUB: @Sendable (String, MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data = MarkdownEPUBExport.render
        var renderEPUBIncludingFigure: @Sendable (
            String, MarkdownEPUBExport.Metadata, EPUBCover?, Int, LocalMarkdownImageReference.Leaf, CGImage
        ) async throws -> Data = MarkdownEPUBExport.renderIncludingFigure
        var writeEPUB: @Sendable (Data, URL) async throws -> Void = SelectedTextCopyWriter.writeEPUB
        var renderBookPDF: @MainActor ([MarkdownBookPreview.Source]) async throws -> Data = MarkdownPDFExport.renderBook
        var renderBookEPUB: @Sendable ([MarkdownBookPreview.Source], MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data = MarkdownEPUBExport.renderBook
    }

    enum ComparisonPresentation { case sheet, pane }

    private struct ComparisonRequest: Identifiable {
        enum DiskSource {
            case picker
            case captured(SelectedTextFile)
            case saveConflict(UUID)
            case retainedOriginal(SelectedOpenAccess)

            var dependsOnOriginalContext: Bool {
                switch self {
                case .picker: false
                case .captured, .saveConflict, .retainedOriginal: true
                }
            }
        }

        var isDiskCheck: Bool {
            if case .retainedOriginal = diskSource, presentation == .sheet { return true }
            return false
        }

        let id = UUID()
        let presentation: ComparisonPresentation
        let documentID: UUID
        let revision: UInt64
        let baseline: SelectedTextFile
        let draftSource: String
        let language: WorkspaceMenuLanguage
        var diskSource: DiskSource = .picker

        var initialSheetDiffPair: ComparisonLineDiffPair? {
            guard presentation == .sheet else { return nil }
            switch diskSource {
            case .saveConflict, .captured: return .baselineToDisk
            case .picker, .retainedOriginal: return nil
            }
        }

        var initialPaneDiffPair: ComparisonLineDiffPair {
            if case .retainedOriginal = diskSource { return .diskToDraft }
            return .baselineToDisk
        }
    }

    struct ComparisonReport: Identifiable {
        let id: UUID
        fileprivate let documentID: UUID
        fileprivate let revision: UInt64
        let comparison: OriginalFileComparison
        let language: WorkspaceMenuLanguage
        let initialSheetDiffPair: ComparisonLineDiffPair?
        let initialPaneDiffPair: ComparisonLineDiffPair
        let diskTabRejection: EditorSourceAdmission.Rejection?
    }

    fileprivate struct TabComparisonPair {
        let beforeID: UUID
        let beforeRevision: UInt64
        let afterID: UUID
        let afterRevision: UInt64
    }

    private struct TabComparisonRequest {
        let id = UUID()
        let pair: TabComparisonPair
        let beforeTitle: String
        let afterTitle: String
        let beforeSource: String
        let afterSource: String
        let language: WorkspaceMenuLanguage
    }

    struct TabComparisonReport: Identifiable {
        let id: UUID
        fileprivate let pair: TabComparisonPair
        let beforeTitle: String
        let afterTitle: String
        let language: WorkspaceMenuLanguage
        let diff: LineDiff.Result
    }

    enum FolderCatalogPresentation {
        case sheet, sidebar
        case sidebarRecent(RecentWorkspaceStore.Record)
        case sidebarChild(parent: FolderCatalogReport, child: SelectedFolderCatalog.Subfolder)
        case sidebarRootRefresh(FolderCatalogReport)
        case sidebarChildRefresh(parent: FolderCatalogReport, child: FolderCatalogReport)
        case sidebarCreate(folder: FolderCatalogReport, parent: FolderCatalogReport?, name: String, presentationID: UUID)
        case sidebarRename(folder: FolderCatalogReport, parent: FolderCatalogReport?, entry: SelectedFolderCatalog.Entry,
                           name: String, presentationID: UUID)
        case sidebarTrash(folder: FolderCatalogReport, parent: FolderCatalogReport?, entry: SelectedFolderCatalog.Entry,
                          presentationID: UUID)
    }

    private enum WorkspaceOpenReason {
        case manual, launch, document(UUID)
    }

    private struct FolderCatalogRequest {
        let id = UUID()
        let presentation: FolderCatalogPresentation
        let reason: WorkspaceOpenReason
        let language: WorkspaceMenuLanguage
    }

    struct FolderCatalogReport: Identifiable {
        let id: UUID
        let catalog: SelectedFolderCatalog
        let language: WorkspaceMenuLanguage
    }

    struct FolderEntryOpening: Identifiable {
        let id = UUID()
        let catalog: SelectedFolderCatalog
        let entry: SelectedFolderCatalog.Entry
        let sidebarPresentationID: UUID?
        let sidebarReportID: UUID?
        let language: WorkspaceMenuLanguage
        let forEditing: Bool
        var isFromSidebar: Bool { sidebarPresentationID != nil }
        fileprivate(set) var hasStarted = false
    }

    enum FolderEntryRead {
        case manuscript(SelectedTextFile, SelectedOpenAccess?)
        case image(LocalImagePreview)

        init(file: SelectedTextFile, folderAccess: SelectedOpenAccess? = nil) {
            self = .manuscript(file, folderAccess)
        }

        @MainActor static func read(_ opening: FolderEntryOpening, access: SelectedOpenAccess) async throws -> Self {
            defer { withExtendedLifetime(access) {} }
            if LocalImagePreview.supportsDocument(named: opening.entry.name) {
                return .image(try await opening.catalog.readImageDocument(opening.entry.id, from: access.url))
            }
            let file = try await opening.catalog.readEntry(opening.entry.id, from: access.url)
            return .manuscript(file, opening.isFromSidebar ? access : nil)
        }
    }

    private enum FolderOriginalRefusal: Error {
        case noOwner, missingSelectedFolderAccess
        case catalog(SelectedFolderCatalog.OriginalURLRefusal)

        /// Stable support codes for failed original-save association, not write failures.
        /// The notice must not include URLs, names, source text, or underlying errors.
        var code: String {
            switch self {
            case .noOwner: "F01"
            case .missingSelectedFolderAccess: "F02"
            case .catalog(.unknownEntry): "F03"
            case .catalog(.missingParentObservation): "F04"
            case .catalog(.parentChanged): "F05"
            case .catalog(.fileChanged): "F06"
            case .catalog(.nameMismatch): "F07"
            case .catalog(.invalidFolderURL): "F08"
            case .catalog(.invalidDestinationURL): "F09"
            }
        }
    }

    struct BookPreviewRequest: Identifiable {
        struct Choice: Identifiable {
            let id: UUID
            let number: Int
            let title: String
        }
        let id = UUID()
        let choices: [Choice]
        let language: WorkspaceMenuLanguage
    }

    struct WorkspaceBookChoice: Identifiable {
        enum ID: Hashable {
            case folder(Data)
            case workspace(UUID)
        }

        let id: ID
        let name: String
        let parentPath: String
    }

    struct WorkspaceBookRequest: Identifiable {
        let id = UUID()
        let folderName: String
        let language: WorkspaceMenuLanguage
        let entries: [SelectedFolderCatalog.Entry]
        fileprivate let reportID: UUID
        fileprivate let presentationID: UUID
    }

    struct MarkdownPreviewRevision: Hashable {
        let presentationID: UUID
        let documentID: UUID
        let revision: UInt64
    }

    struct MarkdownPaneReadingPosition: Equatable {
        let revision: MarkdownPreviewRevision
        let blockIndex: Int
    }

    struct MarkdownPreviewSnapshot: Identifiable {
        let id = UUID()
        let documentID: UUID
        let revision: UInt64
        let title: String
        let source: String
        let readingResume: MarkdownReadingResume
        let language: WorkspaceMenuLanguage
        var isHTMLDocument = false
        fileprivate var workspaceImageTargetID: UUID? = nil
        var includesWorkspaceImage: Bool { workspaceImageTargetID != nil }
    }

    struct SourceNavigationRequest: Identifiable {
        let id = UUID()
        fileprivate let documentID: UUID
        fileprivate let revision: UInt64
        let title: String
        let initialQuery: String
        let language: WorkspaceMenuLanguage
        fileprivate let initialHeadingOffset: Int?

        fileprivate init(documentID: UUID, revision: UInt64, title: String, initialQuery: String = "",
                         language: WorkspaceMenuLanguage = .japanese, initialHeadingOffset: Int? = nil) {
            self.documentID = documentID
            self.revision = revision
            self.title = title
            self.initialQuery = initialQuery
            self.language = language
            self.initialHeadingOffset = initialHeadingOffset
        }
    }

    struct SourceHeading: Identifiable, Sendable {
        let id: Int // Verified UTF-16 offset in the request's source snapshot.
        let line: Int
        let level: Int
        let title: String
    }

    enum SourceHeadings: Sendable {
        case available([SourceHeading])
        case unavailable(MarkdownPreview.Limit)
    }

    struct SourceSearchReport: Identifiable {
        let id: UUID
        let results: SourceSearch.Results
        fileprivate let query: String
    }

    typealias SourceMatchDirection = SourceSearch.Direction

    private struct RecentSourceMatches {
        let request: SourceNavigationRequest
        let results: SourceSearch.Results
        let query: String
        var location: Int
    }

    private struct SourceReplacement {
        let request: SourceNavigationRequest
        let source: String
        let range: NSRange
        let text: String
        let result: String
    }

    private struct SourceReveal {
        let id: UUID
        let documentID: UUID
        let revision: UInt64
        let source: String
        let range: NSRange
        let changedNotice: String
        var focusesEditor = false
    }

    fileprivate struct ImageInsertionTarget {
        let documentID: UUID
        let revision: UInt64
        let edit: ExplicitEditTarget
        weak var association: SelectedOpenAccess?
    }

    fileprivate struct WorkspaceImageTarget {
        let id = UUID()
        let revision: MarkdownPreviewRevision
        let blockIndex: Int
        let leaf: LocalMarkdownImageReference.Leaf
        weak var association: SelectedOpenAccess?
    }

    struct ImagePreviewRequest: Identifiable {
        let id = UUID()
        let language: WorkspaceMenuLanguage
        fileprivate var insertion: ImageInsertionTarget? = nil
        fileprivate var workspaceImage: WorkspaceImageTarget? = nil
        var isInsertion: Bool { insertion != nil }
        var isWorkspaceImage: Bool { workspaceImage != nil }
    }

    private struct InsertedWorkspaceImage {
        let revision: MarkdownPreviewRevision
        let leaf: LocalMarkdownImageReference.Leaf
        weak var association: SelectedOpenAccess?
        let image: CGImage
    }

    private var insertedWorkspaceImage: InsertedWorkspaceImage?
    private var displayedWorkspaceImage: (target: WorkspaceImageTarget, image: CGImage)?

    struct ImagePreviewReport: Identifiable {
        let id: UUID
        let language: WorkspaceMenuLanguage
        let name: String
        let image: CGImage
    }

    private(set) var imagePreviewRequest: ImagePreviewRequest?
    private var queuedImageReports: [ImagePreviewReport] = []
    private(set) var imagePreviewReport: ImagePreviewReport?
    private(set) var imagePreviewReadingID: UUID?
    private(set) var imagePreviewNotice: String?
    private var activeImagePreviewID: UUID?

    @ObservationIgnored private var firstSaveWindowGeneration = UUID()
    struct SavedHistoryPanel: Identifiable {
        let id = UUID()
        let title: String
        let language: WorkspaceMenuLanguage
        fileprivate let documentID: UUID
        fileprivate let revision: UInt64
        fileprivate let baselineVersion: SelectedTextFile.Version
        fileprivate let key: SavedVersionHistory.DocumentKey
        fileprivate weak var association: SelectedOpenAccess?
    }

    private struct SavedHistoryRestore {
        let panel: SavedHistoryPanel
        let entry: SavedVersionHistory.Entry
        let comparedSource: String
    }

    private(set) var savedHistoryPanel: SavedHistoryPanel?
    private var reviewedSavedHistoryRestore: SavedHistoryRestore?
    private var pendingSavedHistoryRestore: SavedHistoryRestore?
    var readySavedHistoryRestoreID: UUID? { pendingSavedHistoryRestore?.panel.id }
    // Keep the reservation after dismissing a sheet until its operation actually returns.
    private var activeSavedHistoryOperationID: UUID?

    @ObservationIgnored weak var window: NSWindow? {
        didSet {
            if oldValue !== window {
                insertedWorkspaceImage = nil
                savedHistoryPanel = nil
                reviewedSavedHistoryRestore = nil
                pendingSavedHistoryRestore = nil
                activeAssistReview?.cancel()
                tabComparisonRequest = nil
                tabComparisonReport = nil
                latestAppliedAssist = nil
                appliedAssistReview = nil
                pendingSourceReplacement = nil
                recentSourceMatches = nil
                lastSourceQueryByTab.removeAll()
                if let id = sourceSearchRequest?.id { dismissSourceSearch(id) }
                if let id = headingJumpRequest?.id { dismissHeadingJump(id) }
                imagePreviewRequest = nil
                displayedWorkspaceImage = nil
                queuedImageReports.removeAll()
                imagePreviewReport = nil
                imagePreviewNotice = nil
                if let id = coreAIManagementRequest?.id { dismissCoreAIManagement(id) }
                if let id = cancellableOriginalSaveID { cancelOriginalSave(id) }
                firstSaveWindowGeneration = UUID()
                if let id = firstSaveRequest?.id { cancelFirstSave(id) }
                if let pendingOpen, pendingOpen.droppedAccess != nil || pendingOpen.conflictID != nil { cancelOpen(pendingOpen.id) }
                pendingSystemDocuments = nil
                selectedOriginalAccess.removeAll()
                workspaceTabHistoryTarget = nil
                initialEditorPositions.removeAll()
                originalSaveConflicts.removeAll()
                switch currentFileNotice {
                case .reopenedDiskChange, .originalSaveFollowUp: currentFileNotice = nil
                default: break
                }
                if let request = comparisonRequest, request.diskSource.dependsOnOriginalContext {
                    cancelOriginalComparison(request.id)
                }
                if oldValue != nil || sidebarRootAccess != nil { clearFolderCatalog() }
            }
        }
    }
    @ObservationIgnored private weak var activeAssistReview: AssistReviewHandoff?

    private struct AssistRescueReceipt {
        let id: UUID
        let source: String
    }

    private struct AssistCommit {
        let id = UUID()
        let documentID: UUID
        let sourceBeforeEdit: String
        // Keep the exact buffer alive if focus changes or its view is removed.
        let editor: NSTextView
        var isApplying = true
        var rescueReceipt: AssistRescueReceipt?
    }
    private var assistCommit: AssistCommit?
    var hasUnconfirmedAssistEdit: Bool { assistCommit != nil }
    var canOfferAssistRescue: Bool { assistCommit?.isApplying == false && !isBusy && !tabs.isComposing }
    var hasAssistRescueReceipt: Bool { assistCommit?.rescueReceipt != nil }
    var assistRescueTargetTitle: String? {
        guard let id = assistCommit?.documentID, let tab = tabs.tabs.first(where: { $0.id == id }) else { return nil }
        return Self.title(for: tab)
    }
    private var canOutputSelectedSource: Bool {
        guard let id = tabs.selectedID else { return false }
        return assistCommit?.documentID != id
    }
    var assistCloseNotice: String? {
        hasUnconfirmedAssistEdit ? "候補を反映した本文をまだ確認できないため、閉じられません。対象の原稿に戻り、元に戻す操作をお試しください。" : nil
    }

    func beginAssistCommit(documentID: UUID, editor: NSTextView, sourceBeforeEdit: String) -> Bool {
        guard assistCommit == nil else { return false }
        assistCommit = AssistCommit(documentID: documentID, sourceBeforeEdit: sourceBeforeEdit, editor: editor)
        return true
    }

    func finishAssistCommit(confirmed: Bool) {
        if confirmed {
            assistCommit = nil
        } else {
            assistCommit?.isApplying = false
        }
    }

    private func resolveAssistCommitIfMatching(source: String, documentID: UUID) {
        guard let commit = assistCommit, !commit.isApplying, commit.documentID == documentID,
              let window, commit.editor.window === window, window.firstResponder === commit.editor,
              !commit.editor.hasMarkedText(), !tabs.isComposing, tabs.selectedID == documentID,
              let model = tabs.selectedTab?.document,
              source.utf8.elementsEqual(commit.sourceBeforeEdit.utf8),
              commit.editor.string.utf8.elementsEqual(source.utf8), model.source.utf8.elementsEqual(source.utf8) else { return }
        if exitNotice == assistCloseNotice { exitNotice = nil }
        assistCommit = nil
    }

    func registerAssistReview(_ handoff: AssistReviewHandoff) {
        activeAssistReview?.cancel()
        activeAssistReview = handoff
    }

    func releaseAssistReview(_ handoff: AssistReviewHandoff) {
        if activeAssistReview === handoff { activeAssistReview = nil }
    }

    // Only newly restored, never-selected tabs are deferred. Once selected, keep the
    // native editor's identity for the lifetime of the tab (selection, scroll, Undo).
    private var deferredEditorIDs: Set<UUID> = []

    var editorTabs: [ScratchTabs.Tab] {
        guard !deferredEditorIDs.isEmpty else { return tabs.tabs }
        return tabs.tabs.filter { !deferredEditorIDs.contains($0.id) }
    }

    var tabs: ScratchTabs {
        didSet {
            if !deferredEditorIDs.isEmpty {
                if let selected = tabs.selectedID, deferredEditorIDs.contains(selected) { deferredEditorIDs.remove(selected) }
                let removed = deferredEditorIDs.filter { id in !tabs.tabs.contains { $0.id == id } }
                if !removed.isEmpty { deferredEditorIDs.subtract(removed) }
            }
            if case .reopenedDiskChange(let change) = currentFileNotice, !matchesReopenedDiskChange(change) {
                currentFileNotice = nil
            }
            switch currentFileNotice {
            case .originalSaveFollowUp(let notice):
                if matchingOriginalSaveAccess(for: notice) == nil { currentFileNotice = nil }
            default: break
            }
            if let request = comparisonRequest, request.diskSource.dependsOnOriginalContext,
               tabs.selectedID != request.documentID || tabs.selectedTab?.document.revision != request.revision || tabs.isComposing {
                cancelOriginalComparison(request.id)
            }
            // Check each mutation, so a round trip to another tab cannot revive the request.
            activeAssistReview?.invalidateIfTargetChanged(in: tabs)
            if let latestAppliedAssist, !tabs.tabs.contains(where: { $0.id == latestAppliedAssist.documentID }) {
                self.latestAppliedAssist = nil
            }
            if let appliedAssistReview,
               tabs.selectedID != appliedAssistReview.receipt.documentID || tabs.isComposing {
                self.appliedAssistReview = nil
            }
            // Covers all tab mutation paths, including native commits and confirmed discard.
            for id in markdownReadingPositions.keys {
                if !tabs.tabs.contains(where: { $0.id == id }) {
                    markdownReadingPositions[id] = nil
                }
            }
            for id in lastSourceQueryByTab.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                lastSourceQueryByTab[id] = nil
            }
            for id in copyWrittenRevisions.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                copyWrittenRevisions[id] = nil
            }
            let liveIDs = Set(tabs.tabs.map(\.id))
            backedUpRevisions = backedUpRevisions.filter { liveIDs.contains($0.key) }
            manuscriptImages.retainDocuments(liveIDs)
            for id in openedPaths.keys where !liveIDs.contains(id) { openedPaths[id] = nil }
            for id in originalLocationCodes.keys where !liveIDs.contains(id) { originalLocationCodes[id] = nil }
            for id in selectedOriginalAccess.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                selectedOriginalAccess[id] = nil
                originalAccessNeedsReselection.remove(id)
                unverifiedOriginalSaves[id] = nil
                originalSaveConflicts[id] = nil
            }
            for id in initialEditorPositions.keys where !tabs.tabs.contains(where: { $0.id == id && $0.document.revision == 0 }) {
                initialEditorPositions[id] = nil
            }
            // Includes tabs opened/closed through picker, recovery, and other non-tab-button paths.
            if let request = lineJumpRequest, !matchesSourceNavigation(request) {
                dismissLineJump(request.id)
            }
            if let request = headingJumpRequest, !matchesSourceNavigation(request) {
                dismissHeadingJump(request.id)
            }
            if let request = sourceSearchRequest, !matchesSourceNavigation(request) {
                dismissSourceSearch(request.id)
            }
            if let request = recentSourceMatches?.request, !matchesSourceNavigation(request) {
                if tabs.selectedID != request.documentID,
                   tabs.tabs.contains(where: { $0.id == request.documentID && $0.document.revision == request.revision }) {
                    // Keep the last completed position on its own tab, never the in-flight lookup.
                    cancelRepeatedSourceLookup()
                } else {
                    recentSourceMatches = nil
                }
            }
            if insertedWorkspaceImage.map({ !matchesInsertedWorkspaceImage($0) }) == true ||
                displayedWorkspaceImage.map({ !matchesWorkspaceImage($0.target) }) == true ||
                imagePreviewRequest?.workspaceImage.map({ !matchesWorkspaceImage($0) }) == true {
                discardWorkspaceImage()
            }
            if let report = paneComparisonReport, !isSelectedComparisonRevision(report) {
                paneComparisonReport = nil
            }
            if let request = tabComparisonRequest, !matchesTabComparison(request.pair) { tabComparisonRequest = nil }
            if let report = tabComparisonReport, !matchesTabComparison(report.pair) { tabComparisonReport = nil }
            if let panel = savedHistoryPanel, !matchesSavedHistoryPanel(panel) { dismissSavedHistory(panel.id) }
            if let restore = pendingSavedHistoryRestore, !matchesSavedHistoryPanel(restore.panel) {
                pendingSavedHistoryRestore = nil
            }
            if let pendingSourceReplacement, !matchesSourceNavigation(pendingSourceReplacement.request) {
                self.pendingSourceReplacement = nil
            }
            guard let reveal = sourceReveal else { return }
            if tabs.selectedID != reveal.documentID || tabs.isComposing {
                sourceReveal = nil
            }
        }
    }
    struct TabDiscardRequest {
        let id = UUID()
        fileprivate let ticket: ScratchTabs.DiscardTicket
    }

    private(set) var pendingDiscard: TabDiscardRequest?
    private struct OpenRequest {
        let id = UUID()
        let legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?
        let replacingTabID: UUID?
        let language: WorkspaceMenuLanguage
        var forEditing = false
        var droppedAccess: SelectedOpenAccess? = nil
        var conflictID: UUID? = nil
    }

    // Presentation hints only; neither a path copied by the user nor a support code grants write access.
    let manuscriptImages = ManuscriptImages()
    func mediaBase(for id: UUID) -> URL? {
        selectedOriginalAccess[id]?.url ?? openedPaths[id].map { URL(filePath: $0) }
    }

    /// A workspace selection grants access to its own image references while its scope is held.
    func imageOptions(for reference: ManuscriptImages.Reference, document: UUID) -> WritingOptions {
        var options = writingOptions
        if case .local(let image) = reference, let root = sidebarRootAccess?.url,
           let manuscript = mediaBase(for: document) {
            let directory = root.path(percentEncoded: false)
            let prefix = directory.hasSuffix("/") ? directory : directory + "/"
            if manuscript.path(percentEncoded: false).utf8.starts(with: prefix.utf8),
               image.path(percentEncoded: false).utf8.starts(with: prefix.utf8) {
                options.allowExternalFiles = true
            }
        }
        return options
    }

    private var openedPaths: [UUID: String] = [:]
    private var originalLocationCodes: [UUID: String] = [:]

    func fullPath(for id: UUID) -> String? {
        selectedOriginalAccess[id]?.url.path(percentEncoded: false) ?? openedPaths[id]
    }

    func unboundOriginalCode(for id: UUID) -> String? {
        selectedOriginalAccess[id] == nil ? originalLocationCodes[id] : nil
    }

    func sidebarPath(named name: String, reportID: UUID) -> String? {
        guard let report = sidebarFolderCatalog, report.id == reportID,
              sidebarFolderURLs.count == sidebarFolderTrail.count,
              report.catalog.entries.contains(where: { SourceEquality.matches($0.name, name) }) ||
                  report.catalog.subfolders.contains(where: { SourceEquality.matches($0.name, name) }),
              let parent = sidebarFolderURLs.last else { return nil }
        return SelectedFolderCatalog.listedChildURL(name, in: parent)?.path(percentEncoded: false)
    }

    private var selectedOriginalAccess: [UUID: SelectedOpenAccess] = [:]
    // A confirmed pre-replacement access refusal makes only this binding eligible
    // for an explicit fresh picker grant. Keep the old path reserved in the meantime.
    private var originalAccessNeedsReselection: Set<UUID> = []
    struct OriginalSaveConflict {
        let id: UUID
        let language: WorkspaceMenuLanguage
    }

    enum OriginalSaveConflictAction {
        case compare, saveAs, openLatest
    }

    private var originalSaveConflicts: [UUID: OriginalSaveConflict] = [:]
    var selectedOriginalSaveConflict: OriginalSaveConflict? {
        guard let id = tabs.selectedID else { return nil }
        return originalSaveConflicts[id]
    }

    func performOriginalSaveConflictAction(_ action: OriginalSaveConflictAction, conflictID: UUID) {
        guard let conflict = selectedOriginalSaveConflict, conflict.id == conflictID else { return }
        switch action {
        case .compare:
            guard canCompareOriginal, canOutputSelectedSource, let tab = tabs.selectedTab,
                  let baseline = tab.originalSaveBaseline, selectedOriginalAccess[tab.id] != nil else { return }
            fileNotice = nil
            exitNotice = nil
            comparisonRequest = ComparisonRequest(presentation: .sheet, documentID: tab.id,
                                                  revision: tab.document.revision, baseline: baseline,
                                                  draftSource: tab.document.source, language: conflict.language,
                                                  diskSource: .saveConflict(conflict.id))
        case .saveAs: requestSaveAs()
        case .openLatest:
            guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
                  let id = tabs.selectedID,
                  selectedOriginalAccess[id] != nil else { return }
            guard tabs.canCreateTab else {
                fileNotice = conflict.language.title("別タブで開くには、先にほかのタブを閉じてください。手元の原稿はそのままです。",
                    "Close another tab to make room. Your draft is unchanged.",
                    "べつのたぶでひらくには、ほかのたぶをとじてください。てもとのげんこうはそのままです。")
                return
            }
            enqueueOpen(OpenRequest(legacyEncoding: nil, replacingTabID: id, language: conflict.language, conflictID: conflictID))
        }
    }

    struct OriginalSaveWarning: Equatable {
        let id: UUID
        let language: WorkspaceMenuLanguage
        let message: String
    }

    private var unverifiedOriginalSaves: [UUID: OriginalSaveWarning] = [:]
    var selectedOriginalSaveWarning: OriginalSaveWarning? {
        guard let id = tabs.selectedID else { return nil }
        return unverifiedOriginalSaves[id]
    }

    var canRequestUnverifiedOriginalSaveCopy: Bool {
        selectedOriginalSaveWarning != nil && canSaveCopy
    }

    func requestUnverifiedOriginalSaveCopy(_ id: UUID) {
        guard let window, window.isKeyWindow, window.isVisible, canRequestUnverifiedOriginalSaveCopy,
              selectedOriginalSaveWarning?.id == id else { return }
        // Keep the unresolved publication and its recovery record attached to this tab.
        requestSaveCopy()
    }
    private var originalSaveAttemptID: UUID?
    @ObservationIgnored private var originalSaveTask: Task<Void, Never>?
    private(set) var canCancelOriginalSave = false
    var isSavingOriginal: Bool { originalSaveAttemptID != nil }

    var cancellableOriginalSaveID: UUID? { canCancelOriginalSave ? originalSaveAttemptID : nil }

    func cancelOriginalSave(_ id: UUID) {
        guard cancellableOriginalSaveID == id else { return }
        canCancelOriginalSave = false
        originalSaveTask?.cancel()
    }
    private var pendingOpen: OpenRequest?
    private struct SystemDocumentRequest {
        let id = UUID()
        let selection: SystemDocumentSelection
        let language: WorkspaceMenuLanguage
    }
    private var pendingSystemDocuments: SystemDocumentRequest?
    private var readingSystemDocuments: WorkspaceMenuLanguage?
    var systemDocumentRequestID: UUID? { pendingSystemDocuments?.id }
    var systemDocumentLanguage: WorkspaceMenuLanguage? { pendingSystemDocuments?.language ?? readingSystemDocuments }
    var openRequest: UUID? { pendingOpen?.id }
    private enum OpenPhase { case choosing, reading }
    // Cancellation invalidates the request but keeps its slot and display language until the picker/read returns.
    private var activeOpen: (phase: OpenPhase, language: WorkspaceMenuLanguage)?
    var openOperationLanguage: WorkspaceMenuLanguage? { pendingOpen?.language ?? activeOpen?.language }
    private var pendingFolderCatalog: FolderCatalogRequest?
    private(set) var recentWorkspace: RecentWorkspaceStore.Record?
    struct QuickOpenRequest: Identifiable {
        let id = UUID()
        let rootReportID: UUID
        let presentationID: UUID
        let folderName: String
        let language: WorkspaceMenuLanguage
        let searchesContents: Bool
    }
    struct WorkspaceSourceReport {
        let id: UUID
        let result: WorkspaceSourceSearch.Report
    }
    private struct QuickOpenSelection {
        let request: QuickOpenRequest
        let snapshot: WorkspaceQuickOpen
        let hitID: UUID
        var sourceMatch: (hit: WorkspaceSourceSearch.Hit, range: NSRange)?
        var sheetClosed = false
    }
    private var workspaceSourceReport: WorkspaceSourceReport?
    private var workspaceSourceRunID: UUID?
    private var runningWorkspaceSourceSearches: Set<UUID> = []
    private(set) var quickOpenRequest: QuickOpenRequest?
    private(set) var quickOpenSnapshot: WorkspaceQuickOpen?
    private(set) var quickOpenScanFailed = false
    private var quickOpenSelection: QuickOpenSelection?
    private var activeQuickOpenID: UUID?
    // No scope: closing just the sidebar may release access, not the session's metadata.
    // A partial resume never replaces the last complete record.
    @ObservationIgnored private var workspaceTabHistoryTarget: (components: [String], fingerprint: Data)?
    @ObservationIgnored private var initialEditorPositions: [UUID: EditorResumePosition] = [:]
    var folderCatalogRequest: UUID? { pendingFolderCatalog?.id }
    // A retained sidebar report contains metadata, not a scope or an operation.
    private var sidebarFolderTrail: [FolderCatalogReport] = [] {
        didSet { sidebarMutationNeedsRefresh.formIntersection(sidebarFolderTrail.map(\.id)) }
    }
    // The explicit root selection's scope is retained while its sidebar is visible.
    // Child reports never confer access; paths below the root are revalidated against
    // this grant and the listed parent before use.
    @ObservationIgnored private var sidebarRootAccess: SelectedOpenAccess?
    // Names are held as URLs only in memory, aligned with sidebarFolderTrail.
    @ObservationIgnored private var sidebarFolderURLs: [URL] = []
    private(set) var workspaceDocumentsPresentationID: UUID?
    static let sidebarFolderDepthLimit = 8
    var sidebarFolderCatalog: FolderCatalogReport? { sidebarFolderTrail.last }
    var canReturnToSidebarParent: Bool { sidebarFolderTrail.count > 1 }
    var canReuseSidebarRootAccess: Bool {
        sidebarFolderTrail.count == 1 && sidebarRootAccess != nil && window != nil
    }
    var canReuseSidebarFolderAccess: Bool {
        window != nil && sidebarRootAccess != nil && !sidebarFolderTrail.isEmpty &&
            sidebarFolderURLs.count == sidebarFolderTrail.count
    }
    private var retainedSidebarFolderURL: URL? {
        guard canReuseSidebarFolderAccess else { return nil }
        return sidebarFolderURLs.last
    }
    private func retainedSidebarFolderAccess() -> SelectedOpenAccess? {
        guard let root = sidebarRootAccess, let url = retainedSidebarFolderURL else { return nil }
        return sidebarFolderTrail.count == 1 ? root
            : SelectedOpenAccess(validatedDescendant: url, retaining: root)
    }
    private(set) var okfRequest: OKFRequest?
    var canRequestOKF: Bool { canStartPresentationAction && canReuseSidebarFolderAccess }

    func requestOKF(_ action: OKFAction) {
        guard canRequestOKF, let root = sidebarRootAccess, let parent = retainedSidebarFolderURL else { return }
        okfRequest = OKFRequest(action: action, catalogs: sidebarFolderTrail.map(\.catalog),
                                root: root, parent: parent, language: savedMenuLanguage)
    }

    func dismissOKF() { okfRequest = nil }

    var sidebarFolderDepthLimitReached: Bool { sidebarFolderTrail.count > Self.sidebarFolderDepthLimit }
    private var activeFolderReadID: UUID?
    private var sidebarMutationNeedsRefresh: Set<UUID> = []
    var hasSidebarRenameRequest: Bool {
        if case .sidebarRename? = pendingFolderCatalog?.presentation { return true }
        return false
    }
    var hasSidebarTrashRequest: Bool {
        if case .sidebarTrash? = pendingFolderCatalog?.presentation { return true }
        return false
    }
    private(set) var isCreatingSidebarMarkdown = false
    var hasSidebarMarkdownCreationRequest: Bool {
        if case .sidebarCreate? = pendingFolderCatalog?.presentation { return true }
        return false
    }
    private(set) var folderCatalogReport: FolderCatalogReport?
    private(set) var folderEntryOpening: FolderEntryOpening?
    enum SaveFollowUp {
        case none, closeTab, finishExit(@MainActor (Bool) -> Void)

        @MainActor func resolveExit(_ ready: Bool) {
            if case let .finishExit(reply) = self { reply(ready) }
        }
    }

    struct FirstSaveRequest {
        let attempt: ScratchTabs.FirstSaveAttempt
        let language: WorkspaceMenuLanguage
        let followUp: SaveFollowUp
        var id: UUID { attempt.id }
    }
    private(set) var firstSaveRequest: FirstSaveRequest?
    private var isWritingFirstSave = false
    private(set) var saveCopyRequest: SaveCopyRequest?
    // A live-tab record of successful writes, not a saved-document baseline or a URL.
    private var copyWrittenRevisions: [UUID: UInt64] = [:]
    private(set) var exportRequest: ExportRequest?
    @ObservationIgnored private var cancelActiveExportRenderer: (() -> Void)?
    private var comparisonRequest: ComparisonRequest?
    private var readingComparison: (id: UUID, language: WorkspaceMenuLanguage, isDiskCheck: Bool)?
    private(set) var comparisonReport: ComparisonReport?
    // Presentation only: unlike the sheet, this does not reserve the editing slot.
    private(set) var paneComparisonReport: ComparisonReport?
    private var tabComparisonRequest: TabComparisonRequest?
    private var readingTabComparisonID: UUID?
    private(set) var tabComparisonReport: TabComparisonReport?
    var tabComparisonRequestID: UUID? { tabComparisonRequest?.id }
    private(set) var markdownPreview: MarkdownPreviewSnapshot?
    private(set) var bookPreviewRequest: BookPreviewRequest?
    private(set) var workspaceBookRequest: WorkspaceBookRequest?
    private enum WorkspaceBookSelectionState {
        case folder(WorkspaceBookSelection)
        case workspace(Set<UUID>)
    }
    private var workspaceBookSelection: WorkspaceBookSelectionState?
    private var workspaceBookWideCatalog: WorkspaceQuickOpen?
    private(set) var workspaceBookWideChoices: [WorkspaceBookChoice]?
    var workspaceBookWideIsPartial: Bool { workspaceBookWideCatalog?.isPartial == true }
    // A closed sheet cannot free the read slot while a descriptor or parser is still in use.
    private var isLoadingWorkspaceBook = false
    private(set) var appearanceSettingsRequest: AppearanceSettingsRequest?
    private(set) var coreAIManagementRequest: CoreAIManagementRequest?
    private var confirmedBookInput: BookExportInput?
    private(set) var assistReviewSample: AssistReviewSample?

    struct AppliedAssistReview: Identifiable {
        let id = UUID()
        let receipt: AssistNativeReview.Receipt
    }

    // One confirmed receipt for this window. Not a replay token, journal, or saved baseline.
    private var latestAppliedAssist: AssistNativeReview.Receipt?
    private(set) var appliedAssistReview: AppliedAssistReview?
    // Window-local presentation, independent of the selected document and its recovery state.
    private(set) var openDocumentsExpanded: Bool
    func setOpenDocumentsExpanded(_ expanded: Bool) {
        openDocumentsExpanded = expanded
        appearanceStore?.saveOpenDocumentsExpanded(expanded)
    }

    private(set) var writingOptions: WritingOptions
    var isLMode: Bool { writingOptions.lMode }
    private(set) var isZenMode = false
    private(set) var isPreviewOnly = false
    private var hiddenSidePanes: Set<SidePane>
    private var preferredSidePaneWidths: [SidePane: CGFloat] = [:]
    // One identity per right-pane presentation; nil until the layout reports it visible.
    private(set) var workspacePreviewPresentationID: UUID?
    // Scrolling updates only this live-tab state, not the editor or the open sheet.
    @ObservationIgnored private var markdownReadingPositions: [UUID: (revision: UInt64, blockIndex: Int, anchor: MarkdownReadingAnchor?)] = [:]
    private var sourceReveal: SourceReveal? {
        didSet { cancelRepeatedSourceLookup() }
    }
    private var pendingSourceReplacement: SourceReplacement?
    var readySourceReplacementID: UUID? { pendingSourceReplacement?.request.id }
    private(set) var lineJumpRequest: SourceNavigationRequest?
    private(set) var headingJumpRequest: SourceNavigationRequest?
    @ObservationIgnored private var sourceHeadings: [SourceHeading] = []
    private(set) var sourceSearchRequest: SourceNavigationRequest?
    @ObservationIgnored private var sourceSearchRunID: UUID?
    @ObservationIgnored private var sourceSearchReport: SourceSearchReport?
    // Recall only the last completed query per live tab. Never carry match offsets across versions.
    @ObservationIgnored private var lastSourceQueryByTab: [UUID: String] = [:]
    @ObservationIgnored private var recentSourceMatches: RecentSourceMatches? {
        didSet { if recentSourceMatches == nil { cancelRepeatedSourceLookup() } }
    }
    @ObservationIgnored private var repeatedSourceLookup: (id: UUID, task: Task<Void, Never>)?
    struct ReopenedDiskChange {
        let id = UUID()
        let language: WorkspaceMenuLanguage
        fileprivate let documentID: UUID
        fileprivate let baselineVersion: SelectedTextFile.Version
        fileprivate let disk: SelectedTextFile
        fileprivate let skippedSearchJump: Bool
    }

    struct CompletedExport {
        let id: UUID
        let language: WorkspaceMenuLanguage
        fileprivate let destination: URL
        fileprivate var message: String
    }

    struct OriginalSaveFollowUpNotice {
        fileprivate enum Action { case finder, copy, saveAs }
        fileprivate let action: Action
        let id: UUID
        let language: WorkspaceMenuLanguage
        fileprivate let documentID: UUID
        fileprivate let revision: UInt64
        fileprivate let accessID: ObjectIdentifier
        fileprivate var message: String
    }

    private enum FileNotice {
        case ordinary(String)
        case originalSaveFollowUp(OriginalSaveFollowUpNotice)
        case recoveryCopy(ExitSaveTarget, String)
        case completedExport(CompletedExport)
        case reopenedDiskChange(ReopenedDiskChange)
        case blockedByComposition(String)
        case sourceReplacementRejected(WorkspaceMenuLanguage)
        case nativeEditLimit(documentID: UUID, revision: UInt64, message: String)
        case originalSaved(documentID: UUID, revision: UInt64, message: String)
        case originalDiskCheck(documentID: UUID, revision: UInt64, message: String)
    }

    private var currentFileNotice: FileNotice?
    private(set) var fileNotice: String? {
        get {
            switch currentFileNotice {
            case .recoveryCopy(_, let message): return recoveryCopyTarget == nil ? nil : message
            case .ordinary(let message), .blockedByComposition(let message): return message
            case .originalSaveFollowUp(let notice):
                return matchingOriginalSaveAccess(for: notice) != nil ? notice.message : nil
            case .completedExport(let export): return export.message
            case .reopenedDiskChange(let change):
                guard matchesReopenedDiskChange(change) else { return nil }
                if change.skippedSearchJump {
                    return change.language.title(
                        "ディスク上の原稿が変更されています。手元の本文を変えず、検索結果の位置には移動しませんでした。",
                        "The manuscript on disk changed. Your open text is unchanged, and the match was not selected.",
                        "でぃすくのげんこうがかわっています。てもとのほんぶんをかえず、けんさくしたいちにいどうしませんでした。")
                }
                return change.language.title("ディスク上の原稿が変更されています。手元の本文はそのままです。",
                    "The draft on disk has changed. Your open text is unchanged.",
                    "でぃすくのげんこうがかわっています。てもとのほんぶんはそのままです。")
            case .sourceReplacementRejected(let language):
                return language.title("対象の原稿や入力状態を確認できなかったため、置換していません。",
                    "The manuscript or its input state could not be verified. Nothing was replaced.",
                    "たいしょうのげんこうやにゅうりょくのじょうたいをかくにんできなかったため、おきかえていません。")
            case .nativeEditLimit(let id, let revision, let message), .originalSaved(let id, let revision, let message),
                 .originalDiskCheck(let id, let revision, let message):
                guard let tab = tabs.selectedTab, tab.id == id, tab.document.revision == revision,
                      !tabs.isComposing else { return nil }
                return message
            case nil: return nil
            }
        }
        set { currentFileNotice = newValue.map(FileNotice.ordinary) }
    }
    var recoveryCopyTarget: ExitSaveTarget? {
        guard case .recoveryCopy(let target, _) = currentFileNotice,
              let tab = tabs.selectedTab, tab.id == target.id, tab.document.revision == target.revision,
              !tabs.isComposing else { return nil }
        return target
    }

    func requestRecoveryCopy(_ target: ExitSaveTarget) {
        guard target == recoveryCopyTarget, canSaveCopy else { return }
        requestSaveCopy()
    }

    private func offerCopyAfterCheckpointFailure(id: UUID, revision: UInt64, language: WorkspaceMenuLanguage) {
        let message = language.title(
            "この版を復旧用に退避できなかったため、保存を中止しました。「コピーを保存…」で編集中の本文を別のファイルに残せます。",
            "Recovery is unavailable for this revision. Choose Save a Copy to keep your edits in a new file.",
            "ふっきゅうようにのこせず、ほぞんをとめました。「こぴーをほぞん…」でべつのふぁいるにのこせます。")
        currentFileNotice = .recoveryCopy(.init(id: id, revision: revision), message)
    }

    private func matchingOriginalSaveAccess(for notice: OriginalSaveFollowUpNotice) -> SelectedOpenAccess? {
        guard tabs.selectedID == notice.documentID, let access = selectedOriginalAccess[notice.documentID],
              ObjectIdentifier(access) == notice.accessID else { return nil }
        return access
    }

    var originalSaveFinderNotice: OriginalSaveFollowUpNotice? {
        // A refused save is still worth reporting after further input. The
        // optional Finder action, however, belongs to the attempted revision.
        guard case .originalSaveFollowUp(let notice) = currentFileNotice, notice.action == .finder,
              tabs.selectedTab?.document.revision == notice.revision,
              matchingOriginalSaveAccess(for: notice) != nil else { return nil }
        return notice
    }

    var canRevealOriginalSaveInFinder: Bool {
        originalSaveFinderNotice != nil && exitNotice == nil && canStartPresentationAction
    }

    var originalSaveCopyNotice: OriginalSaveFollowUpNotice? {
        guard case .originalSaveFollowUp(let notice) = currentFileNotice, notice.action == .copy,
              matchingOriginalSaveAccess(for: notice) != nil else { return nil }
        return notice
    }

    struct OriginalSaveFolderSelection {
        fileprivate let noticeID: UUID
        fileprivate let revision: UInt64
        let file: URL
    }

    func originalSaveFolderSelection(_ id: UUID) -> OriginalSaveFolderSelection? {
        guard let window, window.isVisible, window.attachedSheet == nil, exitNotice == nil, canSaveOriginal,
              let notice = originalSaveCopyNotice, notice.id == id,
              let access = matchingOriginalSaveAccess(for: notice), let tab = tabs.selectedTab else { return nil }
        return .init(noticeID: id, revision: tab.document.revision, file: access.url)
    }

    @discardableResult
    func retryOriginalSave(_ ticket: OriginalSaveFolderSelection, folder: SelectedOpenAccess) -> Task<Void, Never>? {
        guard let current = originalSaveFolderSelection(ticket.noticeID), current.revision == ticket.revision,
              let tab = tabs.selectedTab, var notice = originalSaveCopyNotice else { return nil }
        guard SelectedTextCopyWriter.matchesSaveParent(folder.url, of: current.file) else {
            notice.message = Self.saveFolderMismatchMessage(language: notice.language)
            currentFileNotice = .originalSaveFollowUp(notice)
            return nil
        }
        // The grant changes, the baseline does not. The ordinary writer must still
        // confirm identity, version, bytes and attributes before publishing.
        selectedOriginalAccess[tab.id]?.retainWorkspace(folder)
        return requestOriginalSave()
    }

    var originalSaveAsNotice: OriginalSaveFollowUpNotice? {
        guard case .originalSaveFollowUp(let notice) = currentFileNotice, notice.action == .saveAs,
              matchingOriginalSaveAccess(for: notice) != nil else { return nil }
        return notice
    }

    func requestOriginalSaveAs(_ id: UUID) {
        guard let window, window.isKeyWindow, window.isVisible, exitNotice == nil,
              originalSaveAsNotice?.id == id else { return }
        requestSaveAs()
    }

    var canRequestOriginalSaveCopy: Bool {
        originalSaveCopyNotice != nil && exitNotice == nil && canSaveCopy
    }

    func requestOriginalSaveCopy(_ id: UUID) {
        guard let window, window.isKeyWindow, window.isVisible, canRequestOriginalSaveCopy,
              originalSaveCopyNotice?.id == id else { return }
        // Independent copy of the active, committed draft; never retry the original write.
        requestSaveCopy()
    }

    func revealOriginalSaveInFinder(_ id: UUID,
        selectInFinder: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    ) {
        guard let window, window.isKeyWindow, window.isVisible, canRevealOriginalSaveInFinder,
              let notice = originalSaveFinderNotice, notice.id == id,
              let access = matchingOriginalSaveAccess(for: notice) else { return }
        // Hand Finder the selected location, not a claim about the file currently there.
        // Do not read, open, download or rebind the original as part of revealing it.
        selectInFinder(access.url)
    }

    var reopenedDiskChange: ReopenedDiskChange? {
        guard case .reopenedDiskChange(let change) = currentFileNotice,
              matchesReopenedDiskChange(change) else { return nil }
        return change
    }

    private func reopenedDiskChange(for tab: ScratchTabs.Tab, disk: SelectedTextFile,
                                    language: WorkspaceMenuLanguage, skippedSearchJump: Bool = false) -> ReopenedDiskChange? {
        // Callers have already verified the selected path and file identity.
        guard let baseline = tab.originalSaveBaseline, baseline.format.encoding == disk.format.encoding,
              baseline.originalBytes != disk.originalBytes else { return nil }
        return ReopenedDiskChange(language: language, documentID: tab.id, baselineVersion: baseline.version,
                                  disk: disk, skippedSearchJump: skippedSearchJump)
    }

    private func matchesReopenedDiskChange(_ change: ReopenedDiskChange) -> Bool {
        guard let tab = tabs.selectedTab, tab.id == change.documentID else { return false }
        return tab.originalSaveBaseline?.version == change.baselineVersion
    }

    var nativeEditLimitNotice: String? {
        guard case .nativeEditLimit = currentFileNotice else { return nil }
        return fileNotice
    }

    var fileCompositionNotice: String? {
        guard case .blockedByComposition(let message) = currentFileNotice else { return nil }
        return message
    }
    private var isWritingCopy = false
    var exitNotice: String?
    var assistSystemNotice: String?
    var showsRecovery = false
    private(set) var isDiscarding = false
    let recovery: RecoveryCheckpointQueue?
    let recoveryUnavailable: Bool
    let savedVersionHistoryStore: SavedVersionHistoryStore?
    weak var localAssistController: WorkspaceAssistController?
    let assistSystemCoordinator: AssistGenerationCoordinator?
    let isDirectRelease: Bool
    private let coreAIManagementAccess: CoreAIModelManagement.Access?
    private let bookCompositionStore: BookCompositionStore?
    private let appearanceStore: AppearancePreferenceStore?
    private let recentWorkspaceStore: RecentWorkspaceStore?
    private let onMenuLanguageChange: @MainActor () -> Void

    init(source: String, recovery: RecoveryCheckpointQueue? = nil, recoveryUnavailable: Bool = false,
         bookCompositionStore: BookCompositionStore? = nil, appearanceStore: AppearancePreferenceStore? = nil,
         recentWorkspaceStore: RecentWorkspaceStore? = nil,
         assistSystemCoordinator: AssistGenerationCoordinator? = nil,
         coreAIManagementAccess: CoreAIModelManagement.Access? = nil,
         savedVersionHistoryStore: SavedVersionHistoryStore? = nil,
         isDirectRelease: Bool = false,
         onMenuLanguageChange: @escaping @MainActor () -> Void = {}) {
        tabs = ScratchTabs(source: source)
        self.recovery = recovery
        self.recoveryUnavailable = recoveryUnavailable
        self.savedVersionHistoryStore = savedVersionHistoryStore
        self.isDirectRelease = isDirectRelease
        self.assistSystemCoordinator = isDirectRelease ? nil : assistSystemCoordinator
        self.coreAIManagementAccess = isDirectRelease ? nil : coreAIManagementAccess
        self.bookCompositionStore = bookCompositionStore
        self.appearanceStore = appearanceStore
        openDocumentsExpanded = appearanceStore?.openDocumentsExpanded ?? true
        self.writingOptions = (appearanceStore?.writingOptions() ?? .init()).forDistribution(isDirectRelease: isDirectRelease)
        self.recentWorkspaceStore = recentWorkspaceStore
        recentWorkspace = recentWorkspaceStore?.load()
        self.onMenuLanguageChange = onMenuLanguageChange
        hiddenSidePanes = appearanceStore?.loadHiddenSidePanes() ?? []
    }

    var comparisonRequestID: UUID? { comparisonRequest?.id }
    var comparisonOperationLanguage: WorkspaceMenuLanguage? { comparisonRequest?.language ?? readingComparison?.language }
    var isCheckingOriginalDisk: Bool { comparisonRequest?.isDiskCheck ?? readingComparison?.isDiskCheck ?? false }
    var isFinishingCancelledComparison: Bool { comparisonRequest == nil && readingComparison != nil }
    private var hasFolderCatalogOperation: Bool {
        folderCatalogRequest != nil || activeFolderReadID != nil || folderCatalogReport != nil || folderEntryOpening != nil
    }
    var isBusy: Bool { pendingDiscard != nil || hasExclusiveOperation }
    var isBusyForApplicationQuit: Bool {
        // A clean session can abandon an OS-initiated read. Dirty tabs must
        // still wait for the read slot before entering the usual exit confirmation.
        guard systemDocumentLanguage != nil, !tabs.tabs.contains(where: \.isDirty) else { return isBusy }
        return pendingDiscard != nil || comparisonReport != nil ||
            hasOperationBesidesComparisonReport(ignoringSystemDocumentOpen: true)
    }
    private var hasExclusiveOperation: Bool { comparisonReport != nil || hasOperationBesidesComparisonReport() }
    private func hasOperationBesidesComparisonReport(
        ignoringSystemDocumentOpen: Bool = false,
        ignoringMarkdownPreview: Bool = false
    ) -> Bool {
        openRequest != nil || activeOpen != nil || (!ignoringSystemDocumentOpen && systemDocumentLanguage != nil) ||
            hasFolderCatalogOperation || hasQuickOpenOperation || isSavingOriginal ||
            imagePreviewRequest != nil || activeImagePreviewID != nil || imagePreviewReport != nil ||
            firstSaveRequest != nil || saveCopyRequest != nil || exportRequest != nil ||
            comparisonRequest != nil || readingComparison != nil || tabComparisonRequest != nil || readingTabComparisonID != nil ||
            tabComparisonReport != nil || savedHistoryPanel != nil || activeSavedHistoryOperationID != nil ||
            pendingSavedHistoryRestore != nil ||
            (!ignoringMarkdownPreview && markdownPreview != nil) || bookPreviewRequest != nil ||
            workspaceBookRequest != nil || isLoadingWorkspaceBook ||
            assistReviewSample != nil || appliedAssistReview != nil || lineJumpRequest != nil || headingJumpRequest != nil || sourceSearchRequest != nil || okfRequest != nil || appearanceSettingsRequest != nil ||
            coreAIManagementRequest != nil || showsRecovery || isDiscarding || pendingSourceReplacement != nil
    }
    var canAddTab: Bool { canChangeTab && tabs.canCreateTab }

    enum TabDirection: Int { case previous = -1, next = 1 }

    // Consult the native editor as well as the model, even before its IME callback reaches us.
    var hasNativeMarkedText: Bool {
        (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    // SwiftUI uses observable state only; AppKit may detach its sheet after the request ends.
    var canOfferTabBarActions: Bool { !isBusy && !tabs.isComposing }

    var canChangeTab: Bool {
        canOfferTabBarActions && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    var canCycleTabs: Bool { tabs.tabs.count > 1 && tabs.selectedID != nil && canChangeTab }
    var canRequestTabClose: Bool { !hasUnconfirmedAssistEdit && tabs.selectedID != nil && canChangeTab }

    func requestTabClose(_ target: UUID? = nil) {
        guard let window, window.isVisible, window.isKeyWindow, let id = prepareTabClose(target) else { return }
        presentTabDiscard(id, in: window)
    }

    /// Closes a clean tab or reserves the confirmation before any UI is presented.
    @discardableResult
    func prepareTabClose(_ target: UUID? = nil) -> UUID? {
        guard canRequestTabClose, let id = target ?? tabs.selectedID, case let .confirm(ticket) = tabs.requestClose(id) else { return nil }
        let request = TabDiscardRequest(ticket: ticket)
        pendingDiscard = request
        return request.id
    }

    func invalidateTabDiscard() { pendingDiscard = nil }

    private func presentTabDiscard(_ id: UUID, in window: NSWindow) {
        let offersSave = canSaveFromTabClose(id)
        let alert = DraftDiscardAlert.make(scope: .tab, language: savedMenuLanguage, includesRecovery: recovery != nil,
                                           offersSaveAndClose: offersSave)
        let sheet = alert.window
        alert.beginSheetModal(for: window) { [weak self, weak window] result in
            guard let self else { return }
            guard let window, window === self.window else {
                self.resolveTabDiscard(id, discard: false)
                return
            }
            guard offersSave, result == .alertThirdButtonReturn else {
                self.resolveTabDiscard(id, discard: result == .alertSecondButtonReturn)
                return
            }
            Task { @MainActor [weak self, weak window] in
                // The reply can precede sheet detachment. Retain the request until
                // another save sheet or the writer can safely take over.
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(2)
                while let window, window.attachedSheet === sheet || sheet.sheetParent != nil {
                    guard let self, self.window === window, window.isVisible, self.pendingDiscard?.id == id,
                          clock.now < deadline else { break }
                    do { try await clock.sleep(for: .milliseconds(20)) } catch { break }
                }
                guard let self, self.pendingDiscard?.id == id else { return }
                guard let window, window === self.window, window.isVisible, sheet.sheetParent == nil else {
                    self.resolveTabDiscard(id, discard: false)
                    return
                }
                self.saveAndCloseTab(id)
            }
        }
    }

    func canSaveFromTabClose(_ id: UUID) -> Bool {
        guard let request = pendingDiscard, request.id == id, supportsEditableOriginals,
              !hasExclusiveOperation, !hasUnconfirmedAssistEdit, !hasNativeMarkedText,
              let tab = tabs.selectedTab, !tab.isReadOnly, tabs.draftForDiscard(request.ticket) != nil else { return false }
        return documentSaveRoute(for: tab) != nil
    }

    @discardableResult
    func saveAndCloseTab(
        _ id: UUID,
        writeOriginal: @escaping @MainActor (ScratchTabs.OriginalSaveAttempt, URL) async throws -> OriginalFileWriter.Receipt = {
            try await OriginalFileWriter.save($0, at: $1)
        }
    ) -> Task<Void, Never>? {
        guard pendingDiscard?.id == id else { return nil }
        let canStart = canSaveFromTabClose(id) && window?.attachedSheet == nil
        pendingDiscard = nil
        guard canStart else {
            let language = savedMenuLanguage
            fileNotice = language.title("状態が変わったため、保存せずにタブを残しました。",
                                        "The state changed. Nothing was saved, and the tab is still open.",
                                        "じょうたいがかわったため、ほぞんせずにたぶをのこしました。")
            return nil
        }
        guard let tab = tabs.selectedTab else { return nil }
        switch documentSaveRoute(for: tab) {
        case .newDestination:
            requestSaveAs(followUp: .closeTab)
            return nil
        case .original:
            return requestOriginalSave(followUp: .closeTab, write: writeOriginal)
        case nil:
            return nil
        }
    }

    struct ExitSaveTarget: Equatable {
        let id: UUID
        let revision: UInt64
    }

    // A batch must cover every dirty tab. Ask for a new destination when no
    // original grant is attached, but never skip or retry an unverified replacement.
    var exitSaveTargets: [ExitSaveTarget]? {
        guard supportsEditableOriginals, !isBusy, !hasUnconfirmedAssistEdit,
              !tabs.isComposing, !hasNativeMarkedText else { return nil }
        let dirtyTabs = tabs.tabs.filter(\.isDirty)
        guard dirtyTabs.allSatisfy({ tab in
            assistCommit?.documentID != tab.id && documentSaveRoute(for: tab) != nil
        }) else { return nil }
        return dirtyTabs.map { ExitSaveTarget(id: $0.id, revision: $0.document.revision) }
    }

    @discardableResult
    func saveDraftsBeforeExit(
        _ targets: [ExitSaveTarget],
        writeOriginal: @escaping @MainActor (ScratchTabs.OriginalSaveAttempt, URL) async throws -> OriginalFileWriter.Receipt = {
            try await OriginalFileWriter.save($0, at: $1)
        },
        reply: @escaping @MainActor (Bool) -> Void
    ) -> Task<Void, Never>? {
        guard !targets.isEmpty else { reply(false); return nil }
        let generation = firstSaveWindowGeneration
        let selectedBeforeSaving = tabs.selectedID
        let language = savedMenuLanguage
        // Each writer releases its request before calling back. Revalidate all
        // remaining IDs and revisions before opening a new panel or writing again.
        func stop(after completed: Int, in workspace: WorkspaceSession?, includeSaveError: Bool = false) {
            if let workspace, workspace.firstSaveWindowGeneration == generation, completed > 0 {
                let partial = language.title("途中まで保存しました。ウィンドウを閉じず、原稿を開いたままにしました。",
                    "Some drafts were saved. The window remains open.",
                    "とちゅうまでほぞんしました。うぃんどうをとじず、げんこうをひらいたままにしました。")
                // Keep actions attached to the exact failed tab and grant. A
                // separate exit notice would hide them in the workspace.
                if includeSaveError, case .originalSaveFollowUp(var notice) = workspace.currentFileNotice,
                   workspace.matchingOriginalSaveAccess(for: notice) != nil {
                    notice.message = partial + "\n" + notice.message
                    workspace.currentFileNotice = .originalSaveFollowUp(notice)
                    workspace.exitNotice = nil
                } else if includeSaveError, case .recoveryCopy(let target, let message) = workspace.currentFileNotice,
                          workspace.recoveryCopyTarget == target {
                    workspace.currentFileNotice = .recoveryCopy(target, partial + "\n" + message)
                    workspace.exitNotice = nil
                } else if includeSaveError, case .ordinary(let details) = workspace.currentFileNotice {
                    workspace.exitNotice = partial + "\n" + details
                } else {
                    workspace.exitNotice = partial
                }
            }
            reply(false)
        }
        func advance(_ completed: Int, in candidate: WorkspaceSession?) -> Task<Void, Never>? {
            guard let workspace = candidate, workspace.firstSaveWindowGeneration == generation,
                  workspace.window?.attachedSheet == nil, !Task.isCancelled,
                  let current = workspace.exitSaveTargets, current.elementsEqual(targets.dropFirst(completed)) else {
                stop(after: completed, in: candidate)
                return nil
            }
            if completed == targets.count {
                // The save steps temporarily select each target. Restore the working
                // tab before hiding the window or recording the workspace on quit.
                if let selectedBeforeSaving { workspace.tabs.select(selectedBeforeSaving) }
                reply(true)
                return nil
            }
            guard let target = current.first, workspace.tabs.select(target.id) else {
                stop(after: completed, in: workspace)
                return nil
            }
            let followUp = SaveFollowUp.finishExit { [weak workspace] verified in
                if verified {
                    _ = advance(completed + 1, in: workspace)
                } else {
                    stop(after: completed, in: workspace, includeSaveError: true)
                }
            }
            switch workspace.tabs.selectedTab.flatMap({ workspace.documentSaveRoute(for: $0) }) {
            case .newDestination:
                if workspace.requestSaveAs(followUp: followUp) == nil { stop(after: completed, in: workspace) }
                return nil
            case .original:
                let task = workspace.requestOriginalSave(followUp: followUp, write: writeOriginal)
                if task == nil { stop(after: completed, in: workspace) }
                return task
            case nil:
                stop(after: completed, in: workspace)
                return nil
            }
        }
        return advance(0, in: self)
    }

    // A first-save completion may synchronously start the next original save in a batch.
    // Join that attempt (not future attempts) when observing batch completion in tests.
    func waitForCurrentOriginalSave() async {
        await originalSaveTask?.value
    }

    func selectTab(_ id: UUID) {
        guard canChangeTab else { return }
        tabs.select(id)
    }

    func cycleTab(_ direction: TabDirection) {
        guard canCycleTabs, let index = tabs.tabs.firstIndex(where: { $0.id == tabs.selectedID }) else { return }
        let count = tabs.tabs.count
        tabs.select(tabs.tabs[(index + direction.rawValue + count) % count].id)
    }

    func canMoveSelectedTab(_ direction: TabDirection) -> Bool {
        guard canChangeTab, let index = tabs.tabs.firstIndex(where: { $0.id == tabs.selectedID }) else { return false }
        return tabs.tabs.indices.contains(index + direction.rawValue)
    }

    func moveSelectedTab(_ direction: TabDirection) {
        guard canMoveSelectedTab(direction) else { return }
        tabs.moveSelected(by: direction.rawValue)
    }

    var canReorderTabs: Bool { tabs.tabs.count > 1 && canChangeTab }

    func moveTab(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        guard canReorderTabs else { return }
        tabs.move(id, relativeTo: targetID, after: after)
    }

    var canEditSource: Bool {
        !isDiscarding && !hasFolderCatalogOperation && !hasQuickOpenOperation && saveCopyRequest == nil && exportRequest == nil && comparisonRequest == nil &&
            readingComparison == nil && comparisonReport == nil && markdownPreview == nil && bookPreviewRequest == nil &&
            workspaceBookRequest == nil && !isLoadingWorkspaceBook &&
            assistReviewSample == nil && appliedAssistReview == nil && lineJumpRequest == nil && headingJumpRequest == nil &&
             sourceSearchRequest == nil && appearanceSettingsRequest == nil &&
            coreAIManagementRequest == nil
    }
    var canStartPresentationAction: Bool {
        !isBusy && window?.attachedSheet == nil && !tabs.isComposing && !hasNativeMarkedText
    }
    var canPreviewMarkdown: Bool { canStartPresentationAction && tabs.selectedTab != nil }
    var canOpenAssistReviewSample: Bool { canStartPresentationAction }
    var canShowAppliedAssistReview: Bool {
        guard let latestAppliedAssist, window != nil, !hasUnconfirmedAssistEdit else { return false }
        return latestAppliedAssist.documentID == tabs.selectedID && canStartPresentationAction
    }

    func recordAppliedAssist(_ receipt: AssistNativeReview.Receipt) {
        guard receipt.origin == .workspace, receipt.confirmation == .nativeCallback,
              window != nil, let document = tabs.selectedTab?.document,
              receipt.documentID == document.id, receipt.appliedRevision == document.revision else { return }
        latestAppliedAssist = receipt
    }

    func requestAppliedAssistReview() {
        guard canShowAppliedAssistReview, let latestAppliedAssist else { return }
        appliedAssistReview = AppliedAssistReview(receipt: latestAppliedAssist)
    }

    func dismissAppliedAssistReview(_ id: UUID) {
        guard appliedAssistReview?.id == id else { return }
        appliedAssistReview = nil
    }
    var canExport: Bool {
        canOutputSelectedSource && !isBusy && !tabs.isComposing && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    var openExternalPreviewURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    func canOpenPreviewLink(from documentID: UUID, previewID: UUID? = nil) -> Bool {
        guard window?.attachedSheet == nil, !tabs.isComposing, !hasNativeMarkedText else { return false }
        if let previewID {
            guard let current = markdownPreview, current.id == previewID, current.documentID == documentID else {
                return false
            }
            return pendingDiscard == nil && comparisonReport == nil &&
                !hasOperationBesidesComparisonReport(ignoringMarkdownPreview: true)
        }
        return canStartPresentationAction && tabs.selectedID == documentID
    }

    func openPreviewLink(_ url: URL, from documentID: UUID, previewID: UUID? = nil) {
        _ = openPreviewLinkTask(url, from: documentID, previewID: previewID)
    }

    @discardableResult
    func openPreviewLinkTask(_ url: URL, from documentID: UUID, previewID: UUID? = nil) -> Task<Void, Never>? {
        guard canOpenPreviewLink(from: documentID, previewID: previewID) else { return nil }
        let language = savedMenuLanguage
        if let scheme = url.scheme?.lowercased() {
            if ["http", "https", "mailto", "tel"].contains(scheme) {
                _ = openExternalPreviewURL(url)
            } else {
                fileNotice = language.title("このリンク形式は開けません。", "This link scheme cannot be opened.", "このりんくのかたちはひらけません。")
            }
            return nil
        }
        let rawPath = url.relativePath
        if rawPath.isEmpty { return nil }
        guard !rawPath.hasPrefix("/") else {
            fileNotice = language.title("ワークスペース外の絶対パスは開けません。", "Absolute paths outside the workspace cannot be opened.", "わーくすぺーすのそとのぱすはひらけません。")
            return nil
        }
        guard let rootAccess = sidebarRootAccess, let rootCatalog = sidebarFolderTrail.first?.catalog,
              let currentURL = mediaBase(for: documentID) else {
            fileNotice = language.title("相対リンクを開くには、原稿を含むワークスペースフォルダを開いてください。",
                                        "Open the workspace folder containing this manuscript to follow relative links.",
                                        "そうたいりんくをひらくには、げんこうのわーくすぺーすふぉるだをひらいてください。")
            return nil
        }
        let rootComponents = rootAccess.url.pathComponents
        let docParentComponents = currentURL.deletingLastPathComponent().pathComponents
        guard docParentComponents.starts(with: rootComponents) else {
            fileNotice = language.title("選択中のワークスペース外のファイルは開けません。",
                                        "Files outside the selected workspace cannot be opened.",
                                        "えらんだわーくすぺーすのそとのふぁいるはひらけません。")
            return nil
        }
        var resolved = Array(docParentComponents.dropFirst(rootComponents.count))
        for part in rawPath.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                guard !resolved.isEmpty else {
                    fileNotice = language.title("選択中のワークスペース外のファイルは開けません。",
                                                "Files outside the selected workspace cannot be opened.",
                                                "えらんだわーくすぺーすのそとのふぁいるはひらけません。")
                    return nil
                }
                resolved.removeLast()
            } else {
                resolved.append(String(part))
            }
        }
        guard let targetName = resolved.last else { return nil }
        let targetParentPath = resolved.dropLast().joined(separator: "/")
        let owner = window
        return Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let snapshot = try await WorkspaceQuickOpen.scan(root: rootCatalog, at: rootAccess.url)
                guard self.window === owner, self.sidebarRootAccess === rootAccess,
                      self.canOpenPreviewLink(from: documentID, previewID: previewID) else { return }
                guard let hit = snapshot.bookHits.first(where: { $0.parentPath == targetParentPath && $0.name == targetName }) else {
                    self.fileNotice = language.title("リンク先の対応ファイルがワークスペース内に見つかりません。",
                                                     "The linked supported file was not found in the workspace.",
                                                     "りんくさきのふぁいるがわーくすぺーすにみつかりません。")
                    return
                }
                let result = try await snapshot.read(hit.id, from: rootAccess.url)
                guard self.window === owner, self.sidebarRootAccess === rootAccess,
                      self.canOpenPreviewLink(from: documentID, previewID: previewID) else { return }
                if let existing = self.openTab(matching: result.file) {
                    _ = self.tabs.select(existing.id)
                    self.markdownPreview = nil
                    if let held = self.selectedOriginalAccess[existing.id], SourceEquality.matches(held.url.path, result.url.path),
                       let change = self.reopenedDiskChange(for: existing, disk: result.file, language: language) {
                        self.currentFileNotice = .reopenedDiskChange(change)
                    }
                    return
                }
                if self.selectedOriginalAccess.values.contains(where: { $0.url.pathComponents == result.url.pathComponents }) {
                    self.fileNotice = language.title("同じ場所の原稿が開いています。開いているタブで原本の版を確認してください。",
                                                     "A manuscript at this path is already open. Compare versions from that tab.",
                                                     "おなじばしょのげんこうがひらいています。ひらいているたぶでもとのはんをかくにんしてください。")
                    return
                }
                guard self.admitSourceToEditor(result.file.source, language: language) else { return }
                if self.supportsEditableOriginals {
                    let parent = result.parent == rootAccess.url ? rootAccess
                        : SelectedOpenAccess(validatedDescendant: result.parent, retaining: rootAccess)
                    if self.openEditableOriginal(result.file,
                                                 access: SelectedOpenAccess(validatedDescendant: result.url, retaining: parent),
                                                 language: language) != nil {
                        self.markdownPreview = nil
                    }
                } else if let opened = self.tabs.openReadOnly(result.file) {
                    self.openedPaths[opened] = result.url.path(percentEncoded: false)
                    self.markdownPreview = nil
                } else {
                    self.fileNotice = language.title("開けませんでした。別のタブを閉じてからお試しください。",
                                                     "Close another tab before opening this file.",
                                                     "ひらけませんでした。べつのたぶをとじてからおためしください。")
                }
            } catch {
                guard self.window === owner else { return }
                self.fileNotice = language.title("リンク先のファイルを開けませんでした。",
                                                 "Could not open the linked file.",
                                                 "りんくさきのふぁいるをひらけませんでした。")
            }
        }
    }

    func requestAssistReviewSample() {
        guard canOpenAssistReviewSample else { return }
        assistReviewSample = AssistReviewSample()
    }

    func dismissAssistReviewSample(_ id: UUID) {
        guard assistReviewSample?.id == id else { return }
        assistReviewSample = nil
    }
    var canToggleLMode: Bool { canStartPresentationAction && tabs.selectedID != nil }

    func toggleLMode() {
        guard canToggleLMode else { return }
        writingOptions.lMode.toggle()
        appearanceStore?.saveWritingOptions(writingOptions)
    }

    var canToggleZenMode: Bool {
        canStartPresentationAction && (isZenMode || tabs.selectedID != nil)
    }

    func toggleZenMode() {
        guard canToggleZenMode else { return }
        isZenMode.toggle()
        if isZenMode {
            isPreviewOnly = false
            retireDocumentsPanePresentation()
            retireMarkdownPanePresentation()
        }
    }

    enum WorkspaceDisplayMode: Int, CaseIterable {
        case editorOnly, split, previewOnly

        func title(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .editorOnly: language.title("本文のみ", "Editor Only", "ほんぶんのみ")
            case .split: language.title("プレビュー併記", "With Preview", "ぷれびゅーをならべる")
            case .previewOnly: language.title("プレビューのみ", "Preview Only", "ぷれびゅーのみ")
            }
        }
    }

    var workspaceDisplayMode: WorkspaceDisplayMode {
        if isPreviewOnly { return .previewOnly }
        return showsSidePane(.preview) ? .split : .editorOnly
    }

    func setWorkspaceDisplayMode(_ mode: WorkspaceDisplayMode) {
        guard canToggleSidePane else { return }
        switch mode {
        case .editorOnly:
            let wasPreviewOnly = isPreviewOnly
            isPreviewOnly = false
            if showsSidePane(.preview) {
                toggleVisiblePane(.preview)
            } else if wasPreviewOnly {
                retireMarkdownPanePresentation()
            }
        case .split:
            isPreviewOnly = false
            if !showsSidePane(.preview) { toggleVisiblePane(.preview) }
        case .previewOnly:
            isPreviewOnly = true
        }
    }

    enum SidePane: Int, CaseIterable {
        case documents, preview

        var title: String { menuTitle(in: .japanese) }

        func menuTitle(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .documents: language.title("原稿一覧ペインを自動表示", "Automatically Show Manuscripts Pane", "げんこういちらんをじどうでひょうじ")
            case .preview: language.title("プレビューペインを自動表示", "Automatically Show Preview Pane", "ぷれびゅーをじどうでひょうじ")
            }
        }
    }

    var canToggleSidePane: Bool { !isZenMode && canStartPresentationAction }

    func showsSidePane(_ pane: SidePane) -> Bool { !hiddenSidePanes.contains(pane) }

    func toggleSidePane(_ pane: SidePane) {
        guard canToggleSidePane else { return }
        if pane == .preview, isPreviewOnly {
            isPreviewOnly = false
            if !showsSidePane(.preview) { toggleVisiblePane(.preview) }
            return
        }
        toggleVisiblePane(pane)
    }

    private func toggleVisiblePane(_ pane: SidePane) {
        if hiddenSidePanes.remove(pane) == nil {
            hiddenSidePanes.insert(pane)
            switch pane {
            case .documents: retireDocumentsPanePresentation()
            case .preview: retireMarkdownPanePresentation()
            }
        }
    }

    @discardableResult
    func workspaceDocumentsLayoutChanged(width: CGFloat?) -> UUID? {
        guard let width, workspacePaneLayout(width: width).sidebarWidth != nil else {
            workspaceDocumentsPresentationID = nil
            invalidateQuickOpen()
            if let id = workspaceBookRequest?.id { dismissWorkspaceBook(id) }
            return invalidateSidebarEntryOpening()
        }
        if workspaceDocumentsPresentationID == nil { workspaceDocumentsPresentationID = UUID() }
        return nil
    }

    private func retireDocumentsPanePresentation() {
        // Explicit hide and re-show can be coalesced before SwiftUI reports the layout.
        if workspaceDocumentsPresentationID != nil { workspaceDocumentsPresentationID = UUID() }
    }

    private func invalidateSidebarEntryOpening() -> UUID? {
        guard let opening = folderEntryOpening, opening.isFromSidebar else { return nil }
        cancelFolderEntry(opening.id)
        // Keep an in-flight reader's slot until its callback actually returns.
        return opening.id
    }

    private func isCurrentDocumentsPresentation(_ id: UUID) -> Bool {
        !isZenMode && showsSidePane(.documents) && workspaceDocumentsPresentationID == id
    }

    func workspacePaneLayout(width: CGFloat) -> WorkspacePaneLayout {
        WorkspacePaneLayout(width: width, isFocused: isZenMode,
                            showsDocuments: showsSidePane(.documents), showsPreview: showsSidePane(.preview),
                            isPreviewOnly: isPreviewOnly,
                            preferredWidths: preferredSidePaneWidths)
    }

    @discardableResult
    func resizeSidePane(_ pane: SidePane, to proposed: CGFloat, workspaceWidth: CGFloat) -> Bool {
        guard canToggleSidePane else { return false }
        let layout = workspacePaneLayout(width: workspaceWidth)
        guard let width = layout.resizedWidth(for: pane, proposed: proposed) else { return false }
        if width != layout.width(for: pane) { preferredSidePaneWidths[pane] = width }
        return true
    }

    enum Appearance: Int, CaseIterable {
        case system, light, dark, yakou, shokou, edohigan, shinkai, crt

        var title: String { menuTitle(in: .japanese) }

        func menuTitle(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .system: language.title("システム設定に従う", "Follow System Settings", "しすてむのせっていにしたがう")
            case .light: language.title("ライト", "Light", "らいと")
            case .dark: language.title("ダーク", "Dark", "だーく")
            case .yakou: language.title("夜光", "Yakou", "よるひかり")
            case .shokou: language.title("曙光", "Shokou", "あけぼのひかり")
            case .edohigan: language.title("江戸彼岸", "Edohigan", "えどひがん")
            case .shinkai: language.title("深海", "Shinkai", "しんかい")
            case .crt: language.title("CRT", "CRT", "しーあーるてぃー")
            }
        }
    }

    private(set) var paletteChoice: Appearance = .system

    var appearance: Appearance {
        switch paletteChoice {
        case .system, .light, .dark: break
        default: return paletteChoice
        }
        return switch window?.appearance?.name {
        case .aqua: .light
        case .darkAqua: .dark
        default: .system
        }
    }

    struct AppearanceSettingsRequest: Identifiable {
        let id = UUID()
        var opensAssistSettings = false
        let initialChoice: Appearance
        let initialReaderTextSize: MarkdownReaderTextSize
        let initialHiddenSidePanes: Set<SidePane>
        let initialMenuLanguage: WorkspaceMenuLanguage
    }

    var readerTextSizeDefault: MarkdownReaderTextSize { appearanceStore?.loadReaderTextSize() ?? .standard }

    var canSetAppearance: Bool { window != nil && canStartPresentationAction }
    var canRequestAppearanceSettings: Bool { appearanceStore != nil && canSetAppearance }

    struct CoreAIManagementRequest: Identifiable {
        let id = UUID()
        let management: CoreAIModelManagement
        let language: WorkspaceMenuLanguage
    }

    func modelManagementForSettings(_ id: UUID) -> CoreAIModelManagement? {
        guard appearanceSettingsRequest?.id == id, let coreAIManagementAccess,
              recovery != nil, !recoveryUnavailable, assistSystemCoordinator?.hasCoreAI == true else { return nil }
        return CoreAIModelManagement(access: coreAIManagementAccess)
    }

    var canRequestCoreAIManagement: Bool {
        coreAIManagementAccess != nil && recovery != nil && !recoveryUnavailable &&
            assistSystemCoordinator?.hasCoreAI == true && canSetAppearance
    }

    func requestCoreAIManagement() {
        guard canRequestCoreAIManagement, let coreAIManagementAccess else { return }
        coreAIManagementRequest = .init(management: CoreAIModelManagement(access: coreAIManagementAccess),
                                        language: savedMenuLanguage)
    }

    func dismissCoreAIManagement(_ id: UUID) {
        guard let request = coreAIManagementRequest, request.id == id else { return }
        request.management.invalidate()
        coreAIManagementRequest = nil
    }

    func requestAppearanceSettings(opensAssist: Bool = false) {
        guard canRequestAppearanceSettings, let appearanceStore else { return }
        appearanceSettingsRequest = AppearanceSettingsRequest(
            opensAssistSettings: opensAssist && !isDirectRelease, initialChoice: appearance, initialReaderTextSize: readerTextSizeDefault,
            initialHiddenSidePanes: appearanceStore.loadHiddenSidePanes(),
            initialMenuLanguage: appearanceStore.loadMenuLanguage()
        )
    }

    func dismissAppearanceSettings(_ id: UUID) {
        guard appearanceSettingsRequest?.id == id else { return }
        appearanceSettingsRequest = nil
    }

    func confirmAppearanceSettings(
        _ id: UUID, choice: Appearance, readerTextSize: MarkdownReaderTextSize, hiddenSidePanes: Set<SidePane>,
        menuLanguage: WorkspaceMenuLanguage? = nil, resettingPreferences: Bool = false, writing: WritingOptions? = nil,
        showsCurrentPreview: Bool? = nil
    ) -> Bool {
        guard let request = appearanceSettingsRequest, request.id == id, let appearanceStore, let window,
              !tabs.isComposing, !hasNativeMarkedText else { return false }
        // A displayed fallback alone does not replace an unrecognized record. Explicit reset does.
        if resettingPreferences || choice != request.initialChoice {
            guard applyAndSaveAppearance(choice, to: window) else { return false }
        }
        if resettingPreferences || readerTextSize != request.initialReaderTextSize {
            appearanceStore.saveReaderTextSize(readerTextSize)
        }
        // Save defaults independently; the layout and temporary choices of this window stay intact.
        for pane in SidePane.allCases {
            let hidden = hiddenSidePanes.contains(pane)
            if resettingPreferences || hidden != request.initialHiddenSidePanes.contains(pane) {
                appearanceStore.saveSidePane(pane, hidden: hidden)
            }
        }
        let language = menuLanguage ?? (resettingPreferences ? .japanese : request.initialMenuLanguage)
        if resettingPreferences || language != request.initialMenuLanguage {
            withMutation(keyPath: \.savedMenuLanguage) {
                appearanceStore.saveMenuLanguage(language)
            }
        }
        if var writing {
            writing = writing.forDistribution(isDirectRelease: isDirectRelease)
            writing.tabWidth = [2, 4, 8].contains(writing.tabWidth) ? writing.tabWidth : 2
            writing.focusSize = WorkspaceTextSizeControl.clamped(writing.focusSize)
            if writing.allowExternalFiles != writingOptions.allowExternalFiles || writing.allowHTTPSImages != writingOptions.allowHTTPSImages {
                manuscriptImages.reset()
            }
            localAssistController?.stopIfDisabled(by: writing)
            writingOptions = writing
            appearanceStore.saveWritingOptions(writing)
        }
        if let showsCurrentPreview, !isZenMode, showsSidePane(.preview) != showsCurrentPreview {
            toggleVisiblePane(.preview)
        }
        dismissAppearanceSettings(id)
        if language != request.initialMenuLanguage { onMenuLanguageChange() }
        return true
    }

    // Called while constructing a new window, before any editor interaction. Never writes preferences.
    func restoreAppearance() {
        guard let window, let appearanceStore else { return }
        applyAppearance(appearanceStore.load(), to: window)
    }

    func setAppearance(_ choice: Appearance) {
        guard let window, canSetAppearance else { return }
        applyAndSaveAppearance(choice, to: window)
    }

    @discardableResult
    private func applyAndSaveAppearance(_ choice: Appearance, to window: NSWindow) -> Bool {
        guard applyAppearance(choice, to: window) else { return false }
        appearanceStore?.save(choice)
        return true
    }

    @discardableResult
    private func applyAppearance(_ choice: Appearance, to window: NSWindow) -> Bool {
        switch choice {
        case .system:
            window.appearance = nil
        case .light, .dark, .yakou, .shokou, .edohigan, .shinkai, .crt:
            let name: NSAppearance.Name = [.light, .shokou, .edohigan].contains(choice) ? .aqua : .darkAqua
            guard let appearance = NSAppearance(named: name) else { return false }
            window.appearance = appearance
        }
        paletteChoice = choice
        return true
    }

    static func title(for tab: ScratchTabs.Tab, language: WorkspaceMenuLanguage = .japanese) -> String {
        if let file = tab.selectedFile {
            return tab.isComparisonSnapshot
                ? language.title("比較時：\(file.name)", "Disk snapshot: \(file.name)", "くらべたとき：\(file.name)")
                : file.name
        }
        if let original = tab.originalSaveBaseline { return original.name }
        if let origin = tab.copyOrigin {
            return language.title("\(origin.name) のコピー", "Copy of \(origin.name)", "\(origin.name) のこぴー")
        }
        return language.title("原稿 \(tab.number)", "Manuscript \(tab.number)", "げんこう \(tab.number)")
    }

    /// A display hint only. Use a single known folder name, never read the
    /// filesystem or expose a full path just to distinguish open tabs.
    func tabQualifier(for tab: ScratchTabs.Tab, in language: WorkspaceMenuLanguage) -> String? {
        let title = Self.title(for: tab, language: language)
        let peers = tabs.tabs.filter { Self.title(for: $0, language: language) == title }
        guard peers.count > 1 else { return nil }
        func folder(for id: UUID) -> String? {
            guard let url = selectedOriginalAccess[id]?.url else { return nil }
            let name = url.deletingLastPathComponent().lastPathComponent
            guard !name.isEmpty, name != "/", name.rangeOfCharacter(from: .controlCharacters) == nil,
                  name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            return name
        }
        let folders = peers.compactMap { folder(for: $0.id) }
        if Set(folders).count == peers.count, let name = folder(for: tab.id) { return name + "/" }
        return language.title("タブ \(tab.number)", "Tab \(tab.number)", "たぶ \(tab.number)")
    }

    var canPreviewBook: Bool { canStartPresentationAction && tabs.tabs.count >= 2 }

    func requestBookPreview() {
        guard canPreviewBook else { return }
        sourceReveal = nil
        confirmedBookInput = nil
        let language = savedMenuLanguage
        let choices = tabs.tabs.map { tab in
            BookPreviewRequest.Choice(id: tab.id, number: tab.number, title: Self.title(for: tab, language: language))
        }
        bookPreviewRequest = BookPreviewRequest(choices: choices, language: language)
    }

    var canPreviewWorkspaceBook: Bool {
        canStartPresentationAction && window != nil && sidebarRootAccess != nil && !hasUnconfirmedAssistEdit &&
            workspaceDocumentsPresentationID.map(isCurrentDocumentsPresentation) == true &&
            sidebarFolderCatalog.map { !sidebarMutationNeedsRefresh.contains($0.id) } == true &&
            sidebarFolderTrail.first.map {
                $0.catalog.entries.count >= WorkspaceBookSelection.chapterCount.lowerBound || !$0.catalog.subfolders.isEmpty
            } == true
    }

    func requestWorkspaceBook() {
        guard canPreviewWorkspaceBook, let presentationID = workspaceDocumentsPresentationID,
              let report = sidebarFolderCatalog else { return }
        sourceReveal = nil
        let language = savedMenuLanguage
        workspaceBookRequest = WorkspaceBookRequest(folderName: language.folderLabel(for: report.catalog.folderName),
                                                     language: language, entries: report.catalog.entries,
                                                     reportID: report.id, presentationID: presentationID)
    }

    private func workspaceBookAccess(for request: WorkspaceBookRequest) -> SelectedOpenAccess? {
        guard workspaceBookRequest?.id == request.id, window != nil, folderInputIsCommitted,
              sidebarFolderCatalog?.id == request.reportID, !sidebarMutationNeedsRefresh.contains(request.reportID),
              isCurrentDocumentsPresentation(request.presentationID) else { return nil }
        return sidebarRootAccess
    }

    func scanWorkspaceBookCandidates(_ id: UUID) async throws {
        try Task.checkCancellation()
        guard !isLoadingWorkspaceBook, workspaceBookSelection == nil,
              let request = workspaceBookRequest, request.id == id,
              let root = sidebarFolderTrail.first, let owner = window,
              let access = workspaceBookAccess(for: request) else { throw CancellationError() }
        if workspaceBookWideCatalog != nil { return }
        isLoadingWorkspaceBook = true
        defer { isLoadingWorkspaceBook = false; withExtendedLifetime(access) {} }
        do {
            let catalog = try await WorkspaceQuickOpen.scan(root: root.catalog, at: access.url)
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            workspaceBookWideCatalog = catalog
            workspaceBookWideChoices = catalog.bookHits.map {
                WorkspaceBookChoice(id: .workspace($0.id), name: $0.name, parentPath: $0.parentPath)
            }
        } catch {
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            throw error
        }
    }

    func confirmWorkspaceBook(_ id: UUID, chapterIDs: [WorkspaceBookChoice.ID]) -> Bool {
        guard let request = workspaceBookRequest, request.id == id, !isLoadingWorkspaceBook,
              !workspaceBookHasMarkedText, workspaceBookSelection == nil, workspaceBookAccess(for: request) != nil,
              WorkspaceBookSelection.chapterCount.contains(chapterIDs.count) else { return false }
        let folderIDs = chapterIDs.compactMap { id -> Data? in
            if case .folder(let entryID) = id { entryID } else { nil }
        }
        if folderIDs.count == chapterIDs.count {
            guard let selection = WorkspaceBookSelection(catalogs: sidebarFolderTrail.map(\.catalog),
                                                         orderedEntryIDs: folderIDs) else { return false }
            workspaceBookSelection = .folder(selection)
        } else {
            guard folderIDs.isEmpty, let choices = workspaceBookWideChoices else { return false }
            let chosen = Set(chapterIDs)
            guard chosen.count == chapterIDs.count, chosen.isSubset(of: Set(choices.map(\.id))) else { return false }
            let ids = chosen.compactMap { id -> UUID? in
                if case .workspace(let hitID) = id { hitID } else { nil }
            }
            workspaceBookSelection = .workspace(Set(ids))
        }
        return true
    }

    func loadWorkspaceBookChapter(_ requestID: UUID, chapterID: WorkspaceBookChoice.ID) async throws -> WorkspaceBookChapter {
        try Task.checkCancellation()
        guard !isLoadingWorkspaceBook, let request = workspaceBookRequest, request.id == requestID,
              let selection = workspaceBookSelection, let owner = window,
              let access = workspaceBookAccess(for: request) else { throw CancellationError() }
        isLoadingWorkspaceBook = true
        defer { isLoadingWorkspaceBook = false; withExtendedLifetime(access) {} }
        do {
            let result: WorkspaceBookChapter
            switch (selection, chapterID) {
            case (.folder(let folder), .folder(let entryID)) where folder.orderedEntryIDs.contains(entryID):
                result = try await folder.renderChapter(entryID, fromRoot: access.url)
            case (.workspace(let ids), .workspace(let hitID)) where ids.contains(hitID):
                guard let catalog = workspaceBookWideCatalog else { throw CancellationError() }
                result = try await catalog.renderBookChapter(hitID, fromRoot: access.url)
            default:
                throw CancellationError()
            }
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            return result
        } catch {
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            throw error
        }
    }

    /// Drop only the confirmation. The sheet keeps its in-progress choices and can
    /// reconfirm against the same bounded candidate set and current folder access.
    func returnToWorkspaceBookSelection(_ id: UUID) -> Bool {
        guard !isLoadingWorkspaceBook, workspaceBookSelection != nil,
              let request = workspaceBookRequest, request.id == id,
              workspaceBookAccess(for: request) != nil else { return false }
        workspaceBookSelection = nil
        return true
    }

    var workspaceBookHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    /// Don't discard the in-progress chapter selection when Escape is for the filter's IME.
    func cancelWorkspaceBook(_ id: UUID) {
        guard !workspaceBookHasMarkedText else { return }
        dismissWorkspaceBook(id)
    }

    func dismissWorkspaceBook(_ id: UUID) {
        guard workspaceBookRequest?.id == id else { return }
        workspaceBookRequest = nil
        workspaceBookSelection = nil
        workspaceBookWideCatalog = nil
        workspaceBookWideChoices = nil
    }

    enum BookCompositionActionError: Error, Equatable {
        case unavailable, expired, invalidChapters
    }

    var supportsBookComposition: Bool { bookCompositionStore != nil }

    private func editableBookSelection(_ id: UUID) -> BookPreviewRequest? {
        guard let request = bookPreviewRequest, request.id == id, confirmedBookInput == nil,
              !tabs.isComposing, !hasNativeMarkedText else { return nil }
        return request
    }

    func inspectBookComposition(_ id: UUID) throws -> BookComposition? {
        guard let store = bookCompositionStore else { throw BookCompositionActionError.unavailable }
        guard editableBookSelection(id) != nil else { throw BookCompositionActionError.expired }
        return try store.load()
    }

    func loadBookCompositionOrder(_ id: UUID) throws -> BookComposition.Resolution? {
        guard let composition = try inspectBookComposition(id) else { return nil }
        let resolution = composition.resolve(in: tabs)
        if case .ready(let ids) = resolution,
           let request = bookPreviewRequest, !Set(ids).isSubset(of: Set(request.choices.map(\.id))) {
            throw BookCompositionActionError.expired
        }
        return resolution
    }

    func saveBookComposition(_ id: UUID, orderedTabIDs: [UUID], replacing expected: BookComposition?) throws {
        guard let store = bookCompositionStore else { throw BookCompositionActionError.unavailable }
        guard let request = editableBookSelection(id) else { throw BookCompositionActionError.expired }
        guard Set(orderedTabIDs).isSubset(of: Set(request.choices.map(\.id))),
              let composition = BookComposition.capture(orderedTabIDs, in: tabs) else {
            throw BookCompositionActionError.invalidChapters
        }
        try store.save(composition, replacing: expected)
    }

    func confirmBookPreview(_ id: UUID, orderedTabIDs: [UUID]) -> [MarkdownBookPreview.Source]? {
        guard let request = editableBookSelection(id),
              MarkdownBookPreview.chapterCount.contains(orderedTabIDs.count) else { return nil }
        let selected = Set(orderedTabIDs)
        guard selected.count == orderedTabIDs.count,
              selected.isSubset(of: Set(request.choices.map(\.id))) else { return nil }
        let chosen = orderedTabIDs.compactMap { id in tabs.tabs.first { $0.id == id } }
        guard chosen.count == orderedTabIDs.count else { return nil }
        let sources = chosen.map { tab in
            MarkdownBookPreview.Source(id: tab.id, title: Self.title(for: tab), text: tab.document.source)
        }
        confirmedBookInput = BookExportInput(sources: sources, revisions: Dictionary(uniqueKeysWithValues:
            chosen.map { ($0.id, $0.document.revision) }
        ))
        return sources
    }

    func canReturnToBookPreviewSelection(_ id: UUID) -> Bool {
        bookPreviewRequest?.id == id && confirmedBookInput != nil && exportRequest == nil && sourceReveal == nil &&
            !tabs.isComposing && !hasNativeMarkedText &&
            (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
    }

    /// Return from a failed render without closing the chapter picker or applying its snapshot.
    func returnToBookPreviewSelection(_ id: UUID) -> Bool {
        guard canReturnToBookPreviewSelection(id) else { return false }
        confirmedBookInput = nil
        return true
    }

    func dismissBookPreview(_ id: UUID) {
        guard bookPreviewRequest?.id == id else { return }
        bookPreviewRequest = nil
        confirmedBookInput = nil
    }

    /// Reserve the confirmed book; selecting a new destination is a separate action on the parent window.
    func prepareBookEPUB(_ id: UUID) -> Bool { prepareBookExport(id, format: .epub) }

    func prepareBookExport(_ id: UUID, format: ExportFormat) -> Bool {
        guard format == .pdf || format == .epub else { return false }
        guard bookPreviewRequest?.id == id, exportRequest == nil, let book = confirmedBookInput else { return false }
        let request = ExportRequest(format: format, language: savedMenuLanguage, input: .book(book),
                                    phase: format == .epub ? .waitingForBookMetadata : .waitingForDestination)
        guard validateExportSource(request) else { return false }
        fileNotice = nil
        exitNotice = nil
        exportRequest = request
        dismissBookPreview(id)
        return true
    }

    private func bookVersionsMatch(_ book: BookExportInput) -> Bool {
        book.revisions.allSatisfy { id, revision in
            tabs.tabs.contains { $0.id == id && $0.document.revision == revision }
        }
    }

    var markdownPreviewRevision: MarkdownPreviewRevision? {
        guard !isZenMode, (showsSidePane(.preview) || isPreviewOnly), let presentationID = workspacePreviewPresentationID,
              let selected = tabs.selectedTab else { return nil }
        return MarkdownPreviewRevision(presentationID: presentationID, documentID: selected.id,
                                       revision: selected.document.revision)
    }

    // Resolve only the label at presentation time; a language change need not invalidate the parsed snapshot.
    func markdownPaneTitle(for revision: MarkdownPreviewRevision, language: WorkspaceMenuLanguage) -> String? {
        guard markdownPreviewRevision == revision, let selected = tabs.selectedTab else { return nil }
        return Self.title(for: selected, language: language)
    }

    // Shared observable conditions for controls or tasks tied to a particular right-pane revision.
    func canOfferMarkdownPaneAction(for revision: MarkdownPreviewRevision) -> Bool {
        canOfferTabBarActions && paneComparisonReport == nil && markdownPreviewRevision == revision
    }

    func canRenderLiveMarkdownPreview(for revision: MarkdownPreviewRevision) -> Bool {
        canOfferMarkdownPaneAction(for: revision) && !hasNativeMarkedText
    }

    private func workspaceImageAssociation(for revision: MarkdownPreviewRevision) -> SelectedOpenAccess? {
        guard markdownPreviewRevision == revision, paneComparisonReport == nil,
              let tab = tabs.selectedTab, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              let association = selectedOriginalAccess[revision.documentID],
              ["md", "markdown"].contains(association.url.pathExtension.lowercased()) else { return nil }
        return association
    }

    func canOfferWorkspaceImage(for revision: MarkdownPreviewRevision) -> Bool {
        window != nil && canOfferMarkdownPaneAction(for: revision) && workspaceImageAssociation(for: revision) != nil
    }

    func requestWorkspaceImage(_ leaf: LocalMarkdownImageReference.Leaf, blockIndex: Int, for revision: MarkdownPreviewRevision) {
        guard canOfferWorkspaceImage(for: revision), canChangeTab,
              let window, window.isKeyWindow, window.isVisible,
              let association = workspaceImageAssociation(for: revision), (0..<2_000).contains(blockIndex) else { return }
        let target = WorkspaceImageTarget(revision: revision, blockIndex: blockIndex, leaf: leaf, association: association)
        imagePreviewNotice = nil
        if let inserted = insertedWorkspaceImage, canReuseInsertedWorkspaceImage(leaf, for: revision) {
            insertedWorkspaceImage = nil
            displayedWorkspaceImage = (target, inserted.image)
        } else {
            insertedWorkspaceImage = nil
            imagePreviewRequest = ImagePreviewRequest(language: savedMenuLanguage, workspaceImage: target)
        }
    }

    func canReuseInsertedWorkspaceImage(_ leaf: LocalMarkdownImageReference.Leaf, for revision: MarkdownPreviewRevision) -> Bool {
        guard let inserted = insertedWorkspaceImage, inserted.revision == revision, inserted.leaf == leaf else { return false }
        return matchesInsertedWorkspaceImage(inserted)
    }

    private func matchesInsertedWorkspaceImage(_ inserted: InsertedWorkspaceImage) -> Bool {
        guard let association = inserted.association else { return false }
        return workspaceImageAssociation(for: inserted.revision) === association
    }

    private func matchesWorkspaceImage(_ target: WorkspaceImageTarget) -> Bool {
        guard let association = target.association else { return false }
        return workspaceImageAssociation(for: target.revision) === association
    }

    func workspaceImage(for revision: MarkdownPreviewRevision, blockIndex: Int,
                        leaf: LocalMarkdownImageReference.Leaf) -> CGImage? {
        guard let displayed = displayedWorkspaceImage, displayed.target.revision == revision,
              displayed.target.blockIndex == blockIndex, displayed.target.leaf == leaf,
              matchesWorkspaceImage(displayed.target) else { return nil }
        return displayed.image
    }

    func discardWorkspaceImage() {
        insertedWorkspaceImage = nil
        displayedWorkspaceImage = nil
        if let request = imagePreviewRequest, request.isWorkspaceImage { dismissImagePreview(request.id) }
    }

    func captureManualMarkdownPanePreview(for revision: MarkdownPreviewRevision) -> MarkdownPreviewSnapshot? {
        guard canOfferMarkdownPaneAction(for: revision) else { return nil }
        return captureMarkdownPreview()
    }

    func captureLiveMarkdownPreview(for revision: MarkdownPreviewRevision) -> MarkdownPreviewSnapshot? {
        guard canRenderLiveMarkdownPreview(for: revision) else { return nil }
        return captureSelectedMarkdownPreview(language: .japanese)
    }

    func captureMarkdownPreview(language: WorkspaceMenuLanguage = .japanese) -> MarkdownPreviewSnapshot? {
        guard canPreviewMarkdown else { return nil }
        return captureSelectedMarkdownPreview(language: language)
    }

    private func captureSelectedMarkdownPreview(language: WorkspaceMenuLanguage,
                                                startingAtPaneBlock: Int? = nil) -> MarkdownPreviewSnapshot? {
        guard let selected = tabs.selectedTab else { return nil }
        let revision = selected.document.revision
        let resume: MarkdownReadingResume
        if let startingAtPaneBlock {
            resume = .sameRevision(startingAtPaneBlock)
        } else if let position = markdownReadingPositions[selected.id] {
            resume = position.revision == revision ? .sameRevision(position.blockIndex) : .changedRevision(position.anchor)
        } else {
            resume = .start
        }
        let filename = selected.originalSaveBaseline?.name ?? selected.selectedFile?.name ?? selected.copyOrigin?.name
        let ext = filename.map { ($0 as NSString).pathExtension.lowercased() }
        return MarkdownPreviewSnapshot(
            documentID: selected.id, revision: revision, title: Self.title(for: selected, language: language),
            source: selected.document.source, readingResume: resume, language: language, isHTMLDocument: ext == "html" || ext == "htm"
        )
    }

    func isMarkdownPreviewCurrent(_ snapshot: MarkdownPreviewSnapshot) -> Bool {
        guard let selected = tabs.selectedTab else { return false }
        return selected.id == snapshot.documentID && selected.document.revision == snapshot.revision
    }

    /// Only the right pane can hand its current position and already decoded raster to Reader.
    func requestMarkdownPreview(fromPane revision: MarkdownPreviewRevision, position: MarkdownPaneReadingPosition? = nil) {
        guard canOfferMarkdownPaneAction(for: revision), canPreviewMarkdown else { return }
        let block = position.flatMap { hint in
            hint.revision == revision && (1..<2_000).contains(hint.blockIndex) ? hint.blockIndex : nil
        }
        guard var snapshot = captureSelectedMarkdownPreview(language: savedMenuLanguage,
                                                            startingAtPaneBlock: block) else { return }
        if let window, window.isVisible, window.isKeyWindow,
           let displayed = displayedWorkspaceImage, displayed.target.revision == revision,
           matchesWorkspaceImage(displayed.target) {
            snapshot.workspaceImageTargetID = displayed.target.id
        }
        sourceReveal = nil
        markdownPreview = snapshot
    }

    /// Geometry can track availability without holding a raster or authorizing its use.
    func workspaceImageIndexForMarkdownReader(_ previewID: UUID) -> Int? {
        currentWorkspaceReaderImage(previewID)?.target.blockIndex
    }

    func workspaceImageForMarkdownReader(_ previewID: UUID, blockIndex: Int,
                                         leaf: LocalMarkdownImageReference.Leaf) -> CGImage? {
        guard let displayed = currentWorkspaceReaderImage(previewID),
              displayed.target.blockIndex == blockIndex, displayed.target.leaf == leaf else { return nil }
        return displayed.image
    }

    private func currentWorkspaceReaderImage(_ previewID: UUID) -> (target: WorkspaceImageTarget, image: CGImage)? {
        guard window != nil, let snapshot = markdownPreview, snapshot.id == previewID,
              let targetID = snapshot.workspaceImageTargetID,
              let displayed = displayedWorkspaceImage, displayed.target.id == targetID,
              matchesWorkspaceImage(displayed.target) else { return nil }
        return displayed
    }

    func requestMarkdownPreview() {
        guard let snapshot = captureMarkdownPreview(language: savedMenuLanguage) else { return }
        sourceReveal = nil
        markdownPreview = snapshot
    }

    func rememberMarkdownReadingPosition(_ blockIndex: Int, previewID: UUID, anchor: MarkdownReadingAnchor? = nil) {
        // The renderer currently emits at most 2,000 blocks. The reader checks its actual block count.
        guard (0..<2_000).contains(blockIndex), let preview = markdownPreview, preview.id == previewID,
              !tabs.isComposing, !hasNativeMarkedText, let selected = tabs.selectedTab, selected.id == preview.documentID,
              selected.document.revision == preview.revision else { return }
        markdownReadingPositions[selected.id] = (revision: preview.revision, blockIndex: blockIndex, anchor: anchor)
    }

    func dismissMarkdownPreview(_ id: UUID) {
        guard markdownPreview?.id == id else { return }
        markdownPreview = nil
    }

    var readySourceRevealID: UUID? {
        guard markdownPreview == nil, bookPreviewRequest == nil, lineJumpRequest == nil,
              headingJumpRequest == nil, sourceSearchRequest == nil else { return nil }
        return sourceReveal?.id
    }

    func sourceRevealNeedsFocus(_ id: UUID, documentID: UUID) -> Bool {
        readySourceRevealID == id && sourceReveal?.documentID == documentID && sourceReveal?.focusesEditor == true
    }

    func requestBookReveal(_ id: UUID, chapterID: UUID, offset: Int) -> Bool {
        guard bookPreviewRequest?.id == id, sourceReveal == nil, !tabs.isComposing, !hasNativeMarkedText,
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let input = confirmedBookInput, let revision = input.revisions[chapterID],
              let source = input.sources.first(where: { $0.id == chapterID })?.text,
              let tab = tabs.tabs.first(where: { $0.id == chapterID }), tab.document.revision == revision,
              SourceEquality.matches(tab.document.source, source), Self.isValidHeadingOffset(offset, in: source),
              tabs.select(chapterID) else { return false }
        sourceReveal = SourceReveal(id: id, documentID: chapterID, revision: revision, source: source,
                                    range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、見出しに移動していません。", focusesEditor: true)
        dismissBookPreview(id)
        return true
    }

    func requestMarkdownReveal(_ previewID: UUID, offset: Int) -> Bool {
        guard let preview = markdownPreview, preview.id == previewID, sourceReveal == nil,
              !tabs.isComposing, !hasNativeMarkedText,
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let selected = tabs.selectedTab, selected.id == preview.documentID,
              selected.document.revision == preview.revision, Self.isValidHeadingOffset(offset, in: preview.source) else { return false }
        sourceReveal = SourceReveal(id: previewID, documentID: preview.documentID, revision: preview.revision,
                                    source: preview.source, range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、見出しに移動していません。", focusesEditor: true)
        return true
    }

    private static func isValidHeadingOffset(_ offset: Int, in source: String) -> Bool {
        guard offset >= 0 else { return false }
        let units = source.utf16
        guard let target = units.index(units.startIndex, offsetBy: offset, limitedBy: units.endIndex) else { return false }
        return target != units.endIndex && String.Index(target, within: source) != nil
    }

    private var canOpenSourceNavigation: Bool {
        guard canStartPresentationAction, let tab = tabs.selectedTab else { return false }
        return tab.document.source.utf8.count <= SourceSearch.sourceByteLimit
    }

    var canRequestLineJump: Bool { canOpenSourceNavigation }
    var lineJumpHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func requestLineJump() {
        guard canRequestLineJump, let tab = tabs.selectedTab else { return }
        sourceReveal = nil
        lineJumpRequest = SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision, title: Self.title(for: tab))
    }

    func cancelLineJump(_ id: UUID) {
        // Let the field editor finish handling its IME candidate before closing the sheet.
        guard !lineJumpHasMarkedText else { return }
        dismissLineJump(id)
    }

    func dismissLineJump(_ id: UUID) {
        guard lineJumpRequest?.id == id else { return }
        lineJumpRequest = nil
    }

    func confirmLineJump(_ id: UUID, line: Int) -> Bool {
        guard let request = lineJumpRequest, request.id == id, matchesSourceNavigation(request),
              !lineJumpHasMarkedText,
              let tab = tabs.selectedTab,
              let offset = SourceLineLookup.utf16Offset(of: line, in: tab.document.source) else { return false }
        sourceReveal = SourceReveal(id: id, documentID: tab.id, revision: request.revision,
                                    source: tab.document.source, range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、指定の行に移動していません。", focusesEditor: true)
        lineJumpRequest = nil
        return true
    }

    var canRequestHeadingJump: Bool { canOpenSourceNavigation }

    func requestHeadingJump() {
        guard canRequestHeadingJump, let tab = tabs.selectedTab else { return }
        sourceReveal = nil
        let source = tab.document.source
        let offset: Int?
        if let window, source.utf8.prefix(MarkdownPreview.standardInputByteLimit + 1).count <= MarkdownPreview.standardInputByteLimit {
            offset = TextKitEditor.captureSelectionStart(in: window, documentID: tab.id, source: source)
        } else {
            offset = nil
        }
        headingJumpRequest = SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision,
                                                     title: Self.title(for: tab), initialHeadingOffset: offset)
    }

    func dismissHeadingJump(_ id: UUID) {
        guard headingJumpRequest?.id == id else { return }
        headingJumpRequest = nil
        sourceHeadings = []
    }

    func loadSourceHeadings(_ id: UUID) async -> SourceHeadings? {
        guard let request = headingJumpRequest, request.id == id, matchesSourceNavigation(request),
              let source = tabs.selectedTab?.document.source else { return nil }
        guard let headings = try? await Self.projectSourceHeadings(source), !Task.isCancelled,
              headingJumpRequest?.id == id, matchesSourceNavigation(request) else { return nil }
        if case .available(let items) = headings { sourceHeadings = items }
        return headings
    }

    @concurrent private nonisolated static func projectSourceHeadings(_ source: String) async throws -> SourceHeadings {
        switch try await MarkdownPreview.render(source) {
        case .unavailable(let limit): return .unavailable(limit)
        case .rendered(let blocks):
            return .available(blocks.compactMap { block in
                guard case .heading(let level) = block.kind, let location = block.headingLocation else { return nil }
                return SourceHeading(id: location.utf16Offset, line: location.line, level: level,
                                     title: block.runs.map(\.text).joined())
            })
        }
    }

    func initialSourceHeadingID(_ id: UUID) -> Int? {
        guard let request = headingJumpRequest, request.id == id, matchesSourceNavigation(request) else { return nil }
        if let offset = request.initialHeadingOffset,
           let current = sourceHeadings.last(where: { $0.id <= offset }) {
            return current.id
        }
        return sourceHeadings.first?.id
    }

    func confirmHeadingJump(_ id: UUID, headingID: Int) -> Bool {
        guard let request = headingJumpRequest, request.id == id, matchesSourceNavigation(request),
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let tab = tabs.selectedTab, sourceHeadings.contains(where: { $0.id == headingID }) else { return false }
        sourceReveal = SourceReveal(id: id, documentID: tab.id, revision: request.revision, source: tab.document.source,
                                    range: NSRange(location: headingID, length: 0),
                                    changedNotice: savedMenuLanguage.title("原稿が変わったため、見出しに移動していません。",
                                        "The draft changed. The cursor was not moved.", "げんこうがかわったため、みだしにいどうしていません。"),
                                    focusesEditor: true)
        dismissHeadingJump(id)
        return true
    }

    var canRequestSourceSearch: Bool { canOpenSourceNavigation }
    var sourceSearchHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
            || (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func requestSourceSearch() {
        guard canRequestSourceSearch, let tab = tabs.selectedTab else { return }
        if isPreviewOnly {
            setWorkspaceDisplayMode(.split)
        }
        // Cancel any pending reveal or lookup, but keep the last selected match
        // when the user opens and dismisses Find without changing the search.
        sourceReveal = nil
        let language = savedMenuLanguage
        sourceSearchRequest = SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision,
                                                      title: tabDisplayTitle(for: tab, in: language),
                                                      initialQuery: lastSourceQueryByTab[tab.id] ?? "", language: language)
    }

    /// Scrolls and highlights a match in the active editor without dismissing the docked search bar.
    func previewSourceSearchMatch(_ id: UUID, range: NSRange) {
        guard let request = sourceSearchRequest, request.id == id,
              !sourceSearchHasMarkedText, matchesSourceNavigation(request),
              let window else { return }
        TextKitEditor.previewSourceSelection(in: window, documentID: request.documentID, range: range)
    }

    private func matchesSourceNavigation(_ request: SourceNavigationRequest) -> Bool {
        !tabs.isComposing && !hasNativeMarkedText && tabs.selectedID == request.documentID &&
            tabs.selectedTab?.document.revision == request.revision
    }

    /// Keep Escape with the sheet's field editor while composition is active.
    func cancelSourceSearch(_ id: UUID) {
        guard !sourceSearchHasMarkedText else { return }
        dismissSourceSearch(id)
    }

    func dismissSourceSearch(_ id: UUID) {
        guard sourceSearchRequest?.id == id else { return }
        resetSourceSearch(id)
        sourceSearchRequest = nil
    }

    func resetSourceSearch(_ id: UUID) {
        guard sourceSearchRequest?.id == id else { return }
        sourceSearchRunID = nil
        sourceSearchReport = nil
    }

    func searchSource(
        _ id: UUID, query: String,
        scan: @MainActor (String, String) async -> SourceSearch.Results? = WorkspaceSession.scanSource
    ) async -> SourceSearchReport? {
        guard !Task.isCancelled, !sourceSearchHasMarkedText, let request = sourceSearchRequest, request.id == id,
              matchesSourceNavigation(request), let source = tabs.selectedTab?.document.source else { return nil }
        let runID = UUID()
        sourceSearchRunID = runID
        sourceSearchReport = nil
        guard SourceSearch.canSearch(query) else { return nil }
        let results = await scan(source, query)
        guard !Task.isCancelled, !sourceSearchHasMarkedText, sourceSearchRunID == runID,
              sourceSearchRequest?.id == id, matchesSourceNavigation(request), let results else { return nil }
        let report = SourceSearchReport(id: runID, results: results, query: query)
        if let recent = recentSourceMatches, recent.request.documentID == request.documentID,
           !recent.query.utf8.elementsEqual(query.utf8) {
            // Search is byte-exact, even for canonically equivalent Unicode spellings.
            recentSourceMatches = nil
        }
        lastSourceQueryByTab[request.documentID] = query
        sourceSearchReport = report
        return report
    }

    @concurrent private nonisolated static func scanSource(_ source: String, for query: String) async -> SourceSearch.Results? {
        SourceSearch.search(query, in: source, collectingForReplacement: true)
    }

    func selectSourceSearchMatch(_ id: UUID, reportID: UUID, matchID: Int) -> Bool {
        guard !sourceSearchHasMarkedText, let request = sourceSearchRequest, request.id == id,
              matchesSourceNavigation(request), let tab = tabs.selectedTab, let report = sourceSearchReport, report.id == reportID,
              let index = report.results.matches.firstIndex(where: { $0.id == matchID }) else { return false }
        let match = report.results.matches[index]
        recentSourceMatches = RecentSourceMatches(request: request, results: report.results, query: report.query, location: match.id)
        revealSourceSearchRange(match.range, id: id, in: tab, language: request.language, focusesEditor: true)
        dismissSourceSearch(id)
        return true
    }

    private var currentRepeatedSearch: RecentSourceMatches? {
        guard repeatedSourceLookup == nil, sourceReveal == nil, canStartPresentationAction,
              let recent = recentSourceMatches, matchesSourceNavigation(recent.request),
              !recent.results.matches.isEmpty else { return nil }
        return recent
    }

    func canRepeatSourceSearch(_: SourceMatchDirection) -> Bool { currentRepeatedSearch != nil }

    @discardableResult
    func repeatSourceSearch(
        _ direction: SourceMatchDirection,
        scan: @escaping @MainActor (String, String, Int, SourceMatchDirection) async -> SourceSearch.Match? = WorkspaceSession.scanAdjacentSource
    ) -> Task<Void, Never>? {
        guard let recent = currentRepeatedSearch, let tab = tabs.selectedTab else { return nil }
        // The sheet shows only a prefix, even when the initial scan collected every match.
        let completeMatches = recent.results.allMatches
        let matches = completeMatches ?? recent.results.matches
        if let index = matches.firstIndex(where: { $0.id == recent.location }) {
            let offset = index + direction.rawValue
            if matches.indices.contains(offset) {
                revealRepeatedSourceMatch(matches[offset], in: tab)
                return nil
            }
            if completeMatches != nil || !recent.results.hasMore {
                revealRepeatedSourceMatch(matches[offset < 0 ? matches.count - 1 : 0], in: tab)
                return nil
            }
        }

        // Leave the list and replacement limits alone. A navigation command needs
        // just one match, and the bounded source scan must not block the editor.
        let source = tab.document.source
        let lookupID = UUID()
        let task = Task { [weak self] in
            let match = await scan(source, recent.query, recent.location, direction)
            guard let self, self.repeatedSourceLookup?.id == lookupID else { return }
            self.repeatedSourceLookup = nil
            guard !Task.isCancelled, let match, let current = self.currentRepeatedSearch,
                  current.request.id == recent.request.id, current.location == recent.location,
                  let selected = self.tabs.selectedTab else { return }
            self.revealRepeatedSourceMatch(match, in: selected)
        }
        repeatedSourceLookup = (lookupID, task)
        return task
    }

    @concurrent private nonisolated static func scanAdjacentSource(
        _ source: String, _ query: String, _ location: Int, _ direction: SourceMatchDirection
    ) async -> SourceSearch.Match? {
        SourceSearch.adjacentMatch(query, in: source, from: location, direction: direction)
    }

    private func cancelRepeatedSourceLookup() {
        repeatedSourceLookup?.task.cancel()
        repeatedSourceLookup = nil
    }

    private func revealRepeatedSourceMatch(_ match: SourceSearch.Match, in tab: ScratchTabs.Tab) {
        recentSourceMatches?.location = match.id
        revealSourceSearchRange(match.range, id: UUID(), in: tab, language: savedMenuLanguage, focusesEditor: false)
    }

    private func revealSourceSearchRange(_ range: NSRange, id: UUID, in tab: ScratchTabs.Tab,
                                         language: WorkspaceMenuLanguage, focusesEditor: Bool) {
        sourceReveal = SourceReveal(id: id, documentID: tab.id, revision: tab.document.revision,
                                    source: tab.document.source, range: range,
                                    changedNotice: language.title("原稿が変わったため、検索結果に移動していません。",
                                        "The manuscript changed. The cursor was not moved to the match.",
                                        "げんこうがかわったため、けんさくけっかにいどうしていません。"),
                                    focusesEditor: focusesEditor)
    }

    var canReplaceSourceSearchMatch: Bool {
        guard let request = sourceSearchRequest, let tab = tabs.selectedTab else { return false }
        return !tab.isReadOnly && !hasUnconfirmedAssistEdit && matchesSourceNavigation(request)
    }

    func requestSourceReplacement(_ id: UUID, reportID: UUID, matchID: Int, text: String,
                                  onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in }) -> Bool {
        requestSourceReplacement(id, reportID: reportID, scope: .match(matchID), text: text, onLimitExceeded: onLimitExceeded)
    }

    func requestAllSourceReplacements(_ id: UUID, reportID: UUID, text: String,
                                      onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in }) -> Bool {
        requestSourceReplacement(id, reportID: reportID, scope: .all, text: text, onLimitExceeded: onLimitExceeded)
    }

    private enum SourceReplacementScope {
        case match(Int), all
    }

    private func requestSourceReplacement(_ id: UUID, reportID: UUID, scope: SourceReplacementScope, text: String,
                                          onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void) -> Bool {
        guard canReplaceSourceSearchMatch, let request = sourceSearchRequest, request.id == id,
              pendingSourceReplacement == nil, !sourceSearchHasMarkedText,
              let report = sourceSearchReport, report.id == reportID,
              let source = tabs.selectedTab?.document.source, SourceSearch.canUseReplacement(text) else { return false }
        let matches: [SourceSearch.Match]
        switch scope {
        case .match(let matchID):
            guard let match = report.results.matches.first(where: { $0.id == matchID }) else { return false }
            matches = [match]
        case .all:
            guard let complete = report.results.allMatches else { return false }
            matches = complete
        }
        guard let edit = Self.makeSourceReplacement(request: request, source: source, matches: matches, text: text) else {
            return false
        }
        if let rejection = EditorSourceAdmission.rejection(for: edit.result) {
            onLimitExceeded(rejection)
            return false
        }
        if case .sourceReplacementRejected = currentFileNotice { currentFileNotice = nil }
        pendingSourceReplacement = edit
        dismissSourceSearch(id)
        return true
    }

    private static func makeSourceReplacement(
        request: SourceNavigationRequest, source: String, matches: [SourceSearch.Match], text: String
    ) -> SourceReplacement? {
        guard let first = matches.first else { return nil }
        let units = source.utf16
        var cursor = source.startIndex
        var offset = 0
        var start: String.Index?
        var replacement = ""
        var changed = false
        for match in matches {
            let range = match.range
            guard range.location >= offset, range.length > 0,
                  let lowerUnit = units.index(cursor, offsetBy: range.location - offset, limitedBy: units.endIndex),
                  let upperUnit = units.index(lowerUnit, offsetBy: range.length, limitedBy: units.endIndex),
                  let lower = String.Index(lowerUnit, within: source),
                  let upper = String.Index(upperUnit, within: source) else { return nil }
            if start == nil {
                start = lower
            } else {
                replacement.append(contentsOf: source[cursor..<lower])
            }
            if !source[lower..<upper].utf8.elementsEqual(text.utf8) { changed = true }
            replacement.append(contentsOf: text)
            cursor = upper
            offset = range.location + range.length
        }
        guard changed, let start else { return nil }
        // Keep the gaps byte-for-byte and submit one native replacement so Undo and
        // recovery observe one committed edit, not a series of partial mutations.
        var result = String(source[..<start])
        result.append(contentsOf: replacement)
        result.append(contentsOf: source[cursor...])
        guard result.utf8.count <= SelectedTextFile.byteLimit else { return nil }
        let span = NSRange(location: first.range.location, length: offset - first.range.location)
        return SourceReplacement(request: request, source: source, range: span, text: replacement, result: result)
    }

    /// Called from the active native editor after the sheet has detached and the window is key again.
    func performSourceReplacement(_ id: UUID, documentID: UUID, in editor: NSTextView) {
        guard let pending = pendingSourceReplacement, pending.request.id == id, pending.request.documentID == documentID,
              let window, editor.window === window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        func targetIsCurrent() -> Bool {
            self.window === window && editor.window === window && window.isVisible && window.isKeyWindow
                && window.attachedSheet == nil && sourceSearchRequest == nil && canEditSource
                && !hasUnconfirmedAssistEdit && matchesSourceNavigation(pending.request)
                && tabs.selectedTab?.isReadOnly == false && !editor.hasMarkedText()
        }
        // Focus can synchronously notify observers. Keep the request live until it returns so
        // changes of tab, revision or window during that notification retire it as well.
        let ready = targetIsCurrent() && SourceEquality.matches(editor.string, pending.source)
            && (window.firstResponder === editor || window.makeFirstResponder(editor))
            && window.firstResponder === editor
        guard pendingSourceReplacement?.request.id == id else { return }
        pendingSourceReplacement = nil
        guard ready, targetIsCurrent(), !isBusy,
              TextKitEditor.applyReviewedEdit(in: window, documentID: documentID, expectedSource: pending.source,
                                             selection: pending.range, replacement: pending.text,
                                             resultingSource: pending.result,
                                             stillCurrent: { targetIsCurrent() && !self.isBusy }) else {
            currentFileNotice = .sourceReplacementRejected(pending.request.language)
            return
        }
    }

    func cancelSourceNavigation() {
        recentSourceMatches = nil
        pendingSourceReplacement = nil
        lineJumpRequest = nil
        if let id = headingJumpRequest?.id { dismissHeadingJump(id) }
        if let id = sourceSearchRequest?.id { dismissSourceSearch(id) }
        sourceReveal = nil
    }

    /// Called by the active AppKit editor only after the sheet and native input gates allow navigation.
    func takeSourceReveal(_ id: UUID, documentID: UUID, editorSource: String) -> NSRange? {
        guard readySourceRevealID == id, let reveal = sourceReveal,
               documentID == reveal.documentID, let selected = tabs.selectedTab,
               selected.id == documentID else { return nil }
        sourceReveal = nil
        guard !isBusy, !tabs.isComposing else { return nil }
        guard selected.document.revision == reveal.revision,
               SourceEquality.matches(editorSource, reveal.source) else {
            recentSourceMatches = nil
            fileNotice = reveal.changedNotice
            return nil
        }
        return reveal.range
    }

    var canCompareTabs: Bool {
        tabs.tabs.count >= 2 && tabs.selectedID != nil && !hasUnconfirmedAssistEdit && canStartPresentationAction
    }

    func tabDisplayTitle(for tab: ScratchTabs.Tab, in language: WorkspaceMenuLanguage) -> String {
        let name = Self.title(for: tab, language: language)
        guard let qualifier = tabQualifier(for: tab, in: language) else { return name }
        return language.title("\(name)（\(qualifier)）", "\(name) (\(qualifier))", "\(name)（\(qualifier)）")
    }

    static func tabAccessibilityLabel(for tab: ScratchTabs.Tab, title: String, in language: WorkspaceMenuLanguage) -> String {
        let state: String
        if tab.isReadOnly {
            state = language.title("読み取り専用", "Read-only", "よみとりせんよう")
        } else if tab.isDirty {
            state = language.title("未保存の変更あり", "Unsaved changes", "みほぞんのへんこうあり")
        } else {
            return title
        }
        return title + (language == .english ? ", " : "、") + state
    }

    func requestTabComparison(with otherID: UUID) {
        guard canCompareTabs, let before = tabs.selectedTab, before.id != otherID,
              let after = tabs.tabs.first(where: { $0.id == otherID }) else { return }
        let language = savedMenuLanguage
        let pair = TabComparisonPair(beforeID: before.id, beforeRevision: before.document.revision,
                                     afterID: after.id, afterRevision: after.document.revision)
        fileNotice = nil
        exitNotice = nil
        tabComparisonRequest = TabComparisonRequest(pair: pair,
            beforeTitle: tabDisplayTitle(for: before, in: language),
            afterTitle: tabDisplayTitle(for: after, in: language),
            beforeSource: before.document.source, afterSource: after.document.source, language: language)
    }

    func dismissTabComparison(_ id: UUID) {
        if tabComparisonRequest?.id == id { tabComparisonRequest = nil }
        if tabComparisonReport?.id == id { tabComparisonReport = nil }
    }

    private func matchesTabComparison(_ pair: TabComparisonPair) -> Bool {
        !tabs.isComposing && !hasUnconfirmedAssistEdit && tabs.selectedID == pair.beforeID &&
            tabs.selectedTab?.document.revision == pair.beforeRevision &&
            tabs.tabs.first(where: { $0.id == pair.afterID })?.document.revision == pair.afterRevision
    }

    func readTabComparison(
        _ id: UUID,
        compare: @MainActor (String, String) async throws -> LineDiff.Result = {
            try await LineDiff.compare(before: $0, after: $1)
        }
    ) async {
        guard readingTabComparisonID == nil, let request = tabComparisonRequest, request.id == id else { return }
        readingTabComparisonID = id
        defer {
            readingTabComparisonID = nil
            if tabComparisonRequest?.id == id { tabComparisonRequest = nil }
        }
        func stillCurrent() -> Bool {
            !Task.isCancelled && tabComparisonRequest?.id == id && !hasNativeMarkedText &&
                window?.attachedSheet == nil && matchesTabComparison(request.pair)
        }
        guard stillCurrent() else { return }
        do {
            let diff = try await compare(request.beforeSource, request.afterSource)
            guard stillCurrent() else { return }
            tabComparisonReport = TabComparisonReport(id: id, pair: request.pair, beforeTitle: request.beforeTitle,
                                                      afterTitle: request.afterTitle, language: request.language, diff: diff)
        } catch is CancellationError {
            return
        } catch {
            guard stillCurrent() else { return }
            fileNotice = request.language.title("タブを比較できませんでした。", "Could not compare the tabs.", "たぶをくらべられませんでした。")
        }
    }

    private var selectedComparisonBaseline: SelectedTextFile? {
        tabs.selectedTab?.originalSaveBaseline ?? tabs.selectedTab?.copyOrigin?.baseline
    }

    var canOfferOriginalComparison: Bool { canOfferTabBarActions && selectedComparisonBaseline != nil }

    var canCompareOriginal: Bool {
        canOfferOriginalComparison && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    func canOfferPaneOriginalComparison(for revision: MarkdownPreviewRevision) -> Bool {
        canOfferMarkdownPaneAction(for: revision) && selectedComparisonBaseline != nil
    }

    func requestOriginalComparison(fromPane revision: MarkdownPreviewRevision) {
        guard canOfferPaneOriginalComparison(for: revision), let tab = tabs.selectedTab else { return }
        if selectedOriginalAccess[tab.id] != nil, unverifiedOriginalSaves[tab.id] == nil {
            requestRetainedOriginalComparison(in: .pane)
        } else {
            requestOriginalComparison(in: .pane)
        }
    }

    func requestOriginalComparison() {
        requestOriginalComparison(in: .sheet)
    }

    var canCheckOriginalDisk: Bool {
        guard canCompareOriginal, let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return selectedOriginalAccess[tab.id] != nil
    }

    /// Use only the retained grant for the active original. No picker, writer, or automatic reload.
    func requestOriginalDiskCheck() {
        requestRetainedOriginalComparison(in: .sheet)
    }

    private func requestRetainedOriginalComparison(in presentation: ComparisonPresentation) {
        guard canCheckOriginalDisk, let tab = tabs.selectedTab, let baseline = tab.originalSaveBaseline,
              let access = selectedOriginalAccess[tab.id] else { return }
        if presentation == .pane {
            fileNotice = nil
            exitNotice = nil
        }
        comparisonRequest = ComparisonRequest(presentation: presentation, documentID: tab.id,
                                              revision: tab.document.revision, baseline: baseline,
                                              draftSource: tab.document.source, language: savedMenuLanguage,
                                              diskSource: .retainedOriginal(access))
    }

    func requestReopenedDiskComparison(_ id: UUID) {
        guard canCompareOriginal, canOutputSelectedSource, let change = reopenedDiskChange, change.id == id,
              let tab = tabs.selectedTab, let baseline = tab.originalSaveBaseline else { return }
        fileNotice = nil
        exitNotice = nil
        comparisonRequest = ComparisonRequest(presentation: .sheet, documentID: tab.id,
                                              revision: tab.document.revision, baseline: baseline,
                                              draftSource: tab.document.source, language: change.language,
                                              diskSource: .captured(change.disk))
    }

    private func requestOriginalComparison(in presentation: ComparisonPresentation) {
        guard canCompareOriginal, let selected = tabs.selectedTab, let baseline = selectedComparisonBaseline else { return }
        fileNotice = nil
        exitNotice = nil
        comparisonRequest = ComparisonRequest(presentation: presentation, documentID: selected.id,
                                              revision: selected.document.revision, baseline: baseline,
                                              draftSource: selected.document.source, language: savedMenuLanguage)
    }

    var savedMenuLanguage: WorkspaceMenuLanguage {
        // UserDefaults is not observable; an approved settings write invalidates these labels.
        access(keyPath: \.savedMenuLanguage)
        return appearanceStore?.loadMenuLanguage() ?? .japanese
    }

    // The picker and result share the same saved language for the lifetime of this request.
    func originalComparisonLanguage(for id: UUID) -> WorkspaceMenuLanguage? {
        guard let request = comparisonRequest, request.id == id else { return nil }
        return request.language
    }

    func cancelOriginalComparison(_ id: UUID) {
        guard comparisonRequest?.id == id else { return }
        comparisonRequest = nil
    }

    var canRequestSavedHistory: Bool {
        guard savedVersionHistoryStore != nil, canOfferTabBarActions, let tab = tabs.selectedTab,
              !tab.isReadOnly, tab.originalSaveBaseline != nil, selectedOriginalAccess[tab.id] != nil,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return true
    }

    func requestSavedHistory() {
        guard canRequestSavedHistory, canChangeTab, let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, let baseline = tab.originalSaveBaseline,
              let association = selectedOriginalAccess[tab.id],
              let key = try? SavedVersionHistory.DocumentKey(exactFileURL: association.url, version: baseline.version)
        else { return }
        let language = savedMenuLanguage
        savedHistoryPanel = SavedHistoryPanel(title: Self.title(for: tab, language: language), language: language,
                                              documentID: tab.id, revision: tab.document.revision,
                                              baselineVersion: baseline.version, key: key, association: association)
    }

    func dismissSavedHistory(_ id: UUID) {
        guard savedHistoryPanel?.id == id else { return }
        savedHistoryPanel = nil
        reviewedSavedHistoryRestore = nil
    }

    private func matchesSavedHistoryPanel(_ panel: SavedHistoryPanel) -> Bool {
        guard let association = panel.association, selectedOriginalAccess[panel.documentID] === association,
              !tabs.isComposing, !hasNativeMarkedText, let tab = tabs.selectedTab, tab.id == panel.documentID,
              !tab.isReadOnly, tab.document.revision == panel.revision, tab.originalSaveBaseline?.version == panel.baselineVersion,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return true
    }

    /// The operation uses snapshots only. No source path or grant is passed to persistence or comparison.
    private func performSavedHistoryOperation<Output>(
        _ id: UUID,
        using operation: @MainActor (SavedVersionHistoryStore, SavedHistoryPanel, ScratchTabs.Tab) async throws -> Output?
    ) async throws -> Output? {
        guard activeSavedHistoryOperationID == nil, let panel = savedHistoryPanel, panel.id == id,
              let store = savedVersionHistoryStore, let owner = window, owner.isVisible,
              matchesSavedHistoryPanel(panel), let tab = tabs.selectedTab else { return nil }
        try Task.checkCancellation()
        activeSavedHistoryOperationID = id
        defer { activeSavedHistoryOperationID = nil }
        let output = try await operation(store, panel, tab)
        try Task.checkCancellation()
        guard savedHistoryPanel?.id == id, window === owner, owner.isVisible, matchesSavedHistoryPanel(panel) else { return nil }
        return output
    }

    func loadSavedHistory(_ id: UUID, earlierFiles: Bool, automatic: Bool = false) async throws -> [SavedVersionHistory.Entry]? {
        try await performSavedHistoryOperation(id) { store, panel, _ in
            if automatic { return try await store.automaticArchive.versions(for: panel.key) }
            if earlierFiles { return try await store.earlierFiles(at: panel.key) }
            return try await store.versions(for: panel.key)
        }
    }

    private(set) var automaticBackupNotice: String?
    private var backedUpRevisions: [UUID: UInt64] = [:]

    func checkpointAutomaticBackup() async {
        guard writingOptions.automaticBackups, !Task.isCancelled, !isBusy, !tabs.isComposing,
              !hasNativeMarkedText, !hasUnconfirmedAssistEdit, let store = savedVersionHistoryStore?.automaticArchive,
              let tab = tabs.selectedTab, tab.isDirty, !tab.isReadOnly,
              let association = selectedOriginalAccess[tab.id], let version = tab.originalSaveBaseline?.version,
              unverifiedOriginalSaves[tab.id] == nil, backedUpRevisions[tab.id] != tab.document.revision,
              let key = try? SavedVersionHistory.DocumentKey(exactFileURL: association.url, version: version) else { return }
        do {
            _ = try await store.record(tab.document.source, for: key, at: .now)
            if selectedOriginalAccess[tab.id] === association { backedUpRevisions[tab.id] = tab.document.revision }
            automaticBackupNotice = nil
        } catch is CancellationError { } catch {
            automaticBackupNotice = "直近の自動バックアップを記録できませんでした。"
        }
    }

    func recordSavedHistory(_ id: UUID) async throws -> SavedVersionHistory.Entry? {
        try await performSavedHistoryOperation(id) { store, panel, tab in
            guard let savedSource = tab.originalSaveBaseline?.source else { return nil }
            return try await store.record(savedSource, for: panel.key, at: .now)
        }
    }

    /// Removes only the confirmed record for this live panel's exact document key.
    /// Records of earlier files at this location are comparison-only.
    func removeSavedHistory(_ entryID: UUID, for panelID: UUID) async throws -> Bool? {
        try await performSavedHistoryOperation(panelID) { store, panel, _ in
            if reviewedSavedHistoryRestore?.panel.id == panelID,
               reviewedSavedHistoryRestore?.entry.id == entryID {
                reviewedSavedHistoryRestore = nil
            }
            return try await store.remove(entryID, for: panel.key)
        }
    }

    func compareSavedHistory(_ entryID: UUID, earlierFiles: Bool, automatic: Bool = false, for panelID: UUID) async throws -> LineDiff.Result? {
        guard savedHistoryPanel?.id == panelID, activeSavedHistoryOperationID == nil else { return nil }
        reviewedSavedHistoryRestore = nil
        let result: (LineDiff.Result, SavedHistoryRestore?)? = try await performSavedHistoryOperation(panelID) { store, panel, tab in
            let entries = if automatic { try await store.automaticArchive.versions(for: panel.key) }
                          else if earlierFiles { try await store.earlierFiles(at: panel.key) }
                          else { try await store.versions(for: panel.key) }
            guard savedHistoryPanel?.id == panelID, matchesSavedHistoryPanel(panel),
                  let entry = entries.first(where: { $0.id == entryID }) else { return nil }
            let source = tab.document.source
            let diff = try await LineDiff.compare(before: entry.source, after: source)
            let restore: SavedHistoryRestore?
            if !earlierFiles, case .rows = diff, EditorSourceAdmission.rejection(for: entry.source) == nil {
                restore = SavedHistoryRestore(panel: panel, entry: entry, comparedSource: source)
            } else {
                restore = nil
            }
            return (diff, restore)
        }
        reviewedSavedHistoryRestore = result?.1
        return result?.0
    }

    func canRestoreSavedHistory(_ entryID: UUID, for panelID: UUID) -> Bool {
        guard let review = reviewedSavedHistoryRestore, review.panel.id == panelID, review.entry.id == entryID,
              savedHistoryPanel?.id == panelID, activeSavedHistoryOperationID == nil, pendingSavedHistoryRestore == nil,
              window?.isVisible == true, canEditSource, !hasUnconfirmedAssistEdit,
              matchesSavedHistoryPanel(review.panel) else { return false }
        return true
    }

    /// Called by the separate confirmation only. The exact bytes that were compared are retained
    /// until the sheet detaches; no second lookup can substitute another entry after consent.
    func prepareSavedHistoryRestore(_ entryID: UUID, for panelID: UUID) -> Bool {
        guard canRestoreSavedHistory(entryID, for: panelID), let review = reviewedSavedHistoryRestore else { return false }
        fileNotice = nil
        pendingSavedHistoryRestore = review
        dismissSavedHistory(panelID)
        return true
    }

    func performSavedHistoryRestore(_ id: UUID, documentID: UUID, in editor: NSTextView) {
        guard let restore = pendingSavedHistoryRestore, restore.panel.id == id, restore.panel.documentID == documentID,
              let window, editor.window === window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        func targetIsCurrent() -> Bool {
            self.window === window && editor.window === window && window.isVisible && window.isKeyWindow
                && window.attachedSheet == nil && savedHistoryPanel == nil && canEditSource && !hasUnconfirmedAssistEdit
                && matchesSavedHistoryPanel(restore.panel) && !editor.hasMarkedText()
        }
        // Preserve the reservation while focus moves; a re-entrant observer may retire it.
        let ready = targetIsCurrent() && SourceEquality.matches(editor.string, restore.comparedSource)
            && (window.firstResponder === editor || window.makeFirstResponder(editor)) && window.firstResponder === editor
        guard pendingSavedHistoryRestore?.panel.id == id else { return }
        pendingSavedHistoryRestore = nil
        let language = restore.panel.language
        guard ready, targetIsCurrent(), !isBusy,
              TextKitEditor.applyWholeDocumentEdit(in: window, documentID: documentID, expectedSource: restore.comparedSource,
                                                  replacement: restore.entry.source,
                                                  stillCurrent: { targetIsCurrent() && !self.isBusy }) else {
            fileNotice = language.title("現在の編集面を確認できなかったため、本文を変更していません。",
                                        "The editor could not be verified. The manuscript was not changed.",
                                        "いまのへんしゅうめんをかくにんできず、ほんぶんをかえていません。")
            return
        }
        fileNotice = language.title("保存版を未保存の本文に戻しました。元に戻す操作で取り消せます。",
                                    "Restored the saved version as an unsaved edit. Use Undo to reverse it.",
                                    "ほぞんばんをみほぞんのほんぶんにもどしました。もとにもどすそうさでとりけせます。")
    }

    func dismissOriginalComparison(_ id: UUID) {
        guard comparisonReport?.id == id else { return }
        comparisonReport = nil
    }

    func dismissPaneComparison(_ id: UUID) {
        guard paneComparisonReport?.id == id else { return }
        paneComparisonReport = nil
    }

    @discardableResult
    func workspacePreviewLayoutChanged(width: CGFloat?) -> UUID? {
        if let width, workspacePaneLayout(width: width).previewWidth != nil {
            if workspacePreviewPresentationID == nil { workspacePreviewPresentationID = UUID() }
            return nil
        }
        workspacePreviewPresentationID = nil
        discardWorkspaceImage()
        return invalidatePaneComparison()
    }

    private func retireMarkdownPanePresentation() {
        // An explicit close/reopen can happen before SwiftUI reports a layout change.
        if workspacePreviewPresentationID != nil { workspacePreviewPresentationID = UUID() }
        discardWorkspaceImage()
        invalidatePaneComparison()
    }

    @discardableResult
    private func invalidatePaneComparison() -> UUID? {
        paneComparisonReport = nil
        guard let request = comparisonRequest, request.presentation == .pane else { return nil }
        cancelOriginalComparison(request.id)
        // The in-flight read keeps its slot until the picker/read/comparison returns.
        return request.id
    }

    private func isSelectedComparisonRevision(_ report: ComparisonReport) -> Bool {
        guard let tab = tabs.selectedTab else { return false }
        return tab.id == report.documentID && tab.document.revision == report.revision
    }

    func canOpenComparedDisk(_ id: UUID) -> Bool {
        guard let report = comparisonReport, report.id == id,
              report.comparison.diskStatus == .modified, report.diskTabRejection == nil, pendingDiscard == nil,
              !hasOperationBesidesComparisonReport(), tabs.canCreateTab, !hasNativeMarkedText,
              let tab = tabs.selectedTab else { return false }
        return tab.id == report.documentID && tab.document.revision == report.revision
    }

    /// Consumes the current comparison only when the captured disk version opens. No I/O or draft update.
    @discardableResult
    func openComparedDisk(_ id: UUID) -> UUID? {
        guard !Task.isCancelled, canOpenComparedDisk(id), let report = comparisonReport,
              let opened = tabs.openComparisonSnapshot(report.comparison.disk) else { return nil }
        comparisonReport = nil
        fileNotice = report.language.title("比較時に読み取ったディスク版を別タブに開きました。編集用コピーは変更していません。",
                                           "Opened the disk snapshot in a separate tab. Your edited copy is unchanged.",
                                           "くらべたときのふぁいるをべつのたぶでひらきました。へんしゅうようのこぴーはそのままです。")
        return opened
    }

    func canReadComparisonSelection(_ id: UUID) -> Bool {
        guard readingComparison?.id == id, let request = comparisonRequest, request.id == id else { return false }
        return canFinishOriginalComparison(request)
    }

    /// The caller handles one explicit picker selection and releases its scope before returning the snapshot.
    /// Only a legacy baseline fixes the decoder; Unicode baselines retain BOM detection.
    func readOriginalComparison(
        _ id: UUID, using readSelected: @MainActor (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile?
    ) async {
        await readOriginalComparison(id, using: readSelected) { baseline, disk, draft in
            await Self.compareOriginal(baseline, disk, draft)
        }
    }

    func readOriginalComparison(
        _ id: UUID, using readSelected: @MainActor (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile?,
        compare: @MainActor (SelectedTextFile, SelectedTextFile, String) async -> OriginalFileComparison,
        readLatest: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile = {
            try await SelectedTextFile.readLatest(from: $0, matching: $1)
        }
    ) async {
        guard let request = comparisonRequest, request.id == id, readingComparison == nil else { return }
        readingComparison = (id, request.language, request.isDiskCheck)
        defer {
            readingComparison = nil
            cancelOriginalComparison(id)
        }
        guard !Task.isCancelled, validateComparisonSource(request) else { return }
        do {
            let legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?
            if case let .legacyJapanese(encoding) = request.baseline.format.encoding {
                legacyEncoding = encoding
            } else {
                legacyEncoding = nil
            }
            let disk: SelectedTextFile?
            switch request.diskSource {
            case .picker:
                disk = try await readSelected(legacyEncoding)
            case .captured(let captured):
                disk = captured
            case .retainedOriginal(let access):
                if request.isDiskCheck {
                    await performOriginalDiskCheck(request, access: access, readLatest: readLatest)
                    return
                }
                guard canFinishOriginalComparison(request) else { return }
                disk = try await readRetainedOriginal(request, access: access, readLatest: readLatest)
            case .saveConflict:
                guard canFinishOriginalComparison(request), window?.attachedSheet == nil,
                      let access = selectedOriginalAccess[request.documentID] else { return }
                do {
                    defer { withExtendedLifetime(access) {} }
                    disk = try await readRetainedOriginal(request, access: access, readLatest: readLatest)
                } catch is CancellationError {
                    return
                } catch SelectedTextFile.ReadError.notDownloaded {
                    // Selecting the same offline file again does not make its bytes available.
                    throw SelectedTextFile.ReadError.notDownloaded
                } catch {
                    // A replacement, or a file no longer readable through the retained
                    // access, still requires an explicit selection before comparison.
                    guard canFinishOriginalComparison(request), window?.attachedSheet == nil else { return }
                    disk = try await readSelected(legacyEncoding)
                }
            }
            guard let disk, canFinishOriginalComparison(request) else { return }
            if let legacyEncoding, disk.format.encoding != .legacyJapanese(legacyEncoding) {
                throw SelectedTextFile.ReadError.invalidLegacyEncoding
            }
            let comparison = await compare(request.baseline, disk, request.draftSource)
            // Keep the read slot reserved through calculation, then revalidate before displaying it.
            guard canFinishOriginalComparison(request) else { return }
            let report = ComparisonReport(id: id, documentID: request.documentID,
                                          revision: request.revision, comparison: comparison, language: request.language,
                                          initialSheetDiffPair: request.initialSheetDiffPair,
                                          initialPaneDiffPair: request.initialPaneDiffPair,
                                          diskTabRejection: comparison.diskStatus == .modified
                                              ? EditorSourceAdmission.rejection(for: comparison.disk.source) : nil)
            switch request.presentation {
            case .sheet: comparisonReport = report
            case .pane:
                discardWorkspaceImage()
                paneComparisonReport = report
            }
        } catch is CancellationError {
            // Cancelling the picker or the read must not publish a comparison.
        } catch {
            guard canFinishOriginalComparison(request) else { return }
            let language = request.language
            if request.diskSource.dependsOnOriginalContext, error as? SelectedTextFile.ReadError == .notDownloaded {
                fileNotice = Self.originalComparisonNotDownloadedNotice(language)
            } else if case .retainedOriginal = request.diskSource {
                fileNotice = language.title(
                    "同じ原本を確認できませんでした。必要なら「ファイル」→「原本の版を比較…」で比較先を選んでください。",
                    "Could not verify the same original. If needed, use File → Compare Original Versions… to choose a file to compare.",
                    "おなじげんぽんをかくにんできませんでした。ひつようなら「ふぁいる」→「もとのげんこうとくらべる…」でくらべるふぁいるをえらんでください。")
            } else {
                let prefix = language.title("比較先を読み取れませんでした。", "Could not read the file for comparison. ",
                                            "くらべるふぁいるをよみとれませんでした。")
                fileNotice = prefix + Self.readFailure(error, language: language)
            }
        }
    }

    private func retainedOriginalComparisonTab(_ request: ComparisonRequest, access: SelectedOpenAccess) -> ScratchTabs.Tab? {
        guard !Task.isCancelled, comparisonRequest?.id == request.id,
              let window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil,
              !tabs.isComposing, !hasNativeMarkedText,
              let tab = tabs.selectedTab, tab.id == request.documentID, !tab.isReadOnly,
              tab.document.revision == request.revision, let baseline = tab.originalSaveBaseline,
              baseline.version == request.baseline.version, baseline.originalBytes == request.baseline.originalBytes,
              unverifiedOriginalSaves[tab.id] == nil, selectedOriginalAccess[tab.id] === access else { return nil }
        return tab
    }

    private func readRetainedOriginal(_ request: ComparisonRequest, access: SelectedOpenAccess,
        readLatest: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile
    ) async throws -> SelectedTextFile {
        let disk = try await readLatest(access.url, request.baseline)
        // The real reader also checks the selected parent and version before and after reading.
        guard request.baseline.version.identifiesSameObject(as: disk.version),
              request.baseline.name.utf8.elementsEqual(disk.name.utf8) else {
            throw SelectedTextFile.ReadError.changedWhileReading
        }
        return disk
    }

    private func performOriginalDiskCheck(
        _ request: ComparisonRequest, access: SelectedOpenAccess,
        readLatest: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile
    ) async {
        func publish(_ message: String) {
            exitNotice = nil
            currentFileNotice = .originalDiskCheck(documentID: request.documentID, revision: request.revision, message: message)
        }

        guard retainedOriginalComparisonTab(request, access: access) != nil else { return }
        let language = request.language
        do {
            let disk = try await readRetainedOriginal(request, access: access, readLatest: readLatest)
            guard let tab = retainedOriginalComparisonTab(request, access: access) else { return }
            if request.baseline.originalBytes == disk.originalBytes {
                publish(language.title("確認した原本の本文バイトは、最後に確認した保存版と同じです。",
                                       "The original’s bytes match the last confirmed saved version.",
                                       "かくにんしたげんぽんのほんぶんは、さいごにかくにんしたほぞんばんとおなじです。"))
            } else {
                exitNotice = nil
                currentFileNotice = .reopenedDiskChange(ReopenedDiskChange(
                    language: language, documentID: tab.id, baselineVersion: request.baseline.version,
                    disk: disk, skippedSearchJump: false
                ))
            }
        } catch is CancellationError {
            return
        } catch {
            guard retainedOriginalComparisonTab(request, access: access) != nil else { return }
            if error as? SelectedTextFile.ReadError == .notDownloaded {
                publish(Self.originalComparisonNotDownloadedNotice(language))
                return
            }
            publish(language.title("同じ原本の変更を確認できませんでした。必要なら原本を選び直してください。",
                                   "Could not verify changes to the same original. Select the original again if needed.",
                                   "おなじげんぽんのへんこうをかくにんできませんでした。ひつようならげんぽんをえらびなおしてください。"))
        }
    }

    private static func originalComparisonNotDownloadedNotice(_ language: WorkspaceMenuLanguage) -> String {
        language.title(
            "原本の本文はまだダウンロードされていません。Finderで原本を取得し、完了してから同じ操作をもう一度行ってください。",
            "The original’s contents have not been downloaded. Download the original in Finder, then repeat this command.",
            "もとのふぁいるのほんぶんはまだだうんろーどされていません。Finderでとり、おわってからおなじそうさをもういちどおこなってください。"
        )
    }

    @concurrent private nonisolated static func compareOriginal(
        _ baseline: SelectedTextFile, _ disk: SelectedTextFile, _ draft: String
    ) async -> OriginalFileComparison {
        OriginalFileComparison(baseline: baseline, disk: disk, draftSource: draft)
    }

    private func canFinishOriginalComparison(_ request: ComparisonRequest) -> Bool {
        guard !Task.isCancelled, comparisonRequest?.id == request.id, validateComparisonSource(request) else { return false }
        switch request.diskSource {
        case .saveConflict(let id):
            return selectedOriginalSaveConflict?.id == id && selectedOriginalAccess[request.documentID] != nil && canOutputSelectedSource
        case .retainedOriginal(let access):
            return retainedOriginalComparisonTab(request, access: access) != nil
        case .picker, .captured:
            return true
        }
    }

    private func validateComparisonSource(_ request: ComparisonRequest) -> Bool {
        let language = request.language
        guard !tabs.isComposing, !hasNativeMarkedText else {
            currentFileNotice = .blockedByComposition(language.title(
                "変換を確定またはキャンセルしてから、もう一度原本を比較してください。",
                "Confirm or cancel text composition, then compare with the original again.",
                "へんかんをかくていするか、とりけしてから、もういちどげんぽんをくらべてください。"
            ))
            return false
        }
        guard let selected = tabs.selectedTab, selected.id == request.documentID,
              selected.document.revision == request.revision else {
            fileNotice = language.title("手元の原稿が変わったため、比較をやり直してください。",
                                        "The draft changed. Compare with the original again.",
                                        "てもとのげんこうがかわったため、もういちどくらべてください。")
            return false
        }
        return true
    }

    var folderInputIsCommitted: Bool { !tabs.isComposing && !hasNativeMarkedText }
    var canOpenFolderEntry: Bool { folderInputIsCommitted && tabs.canCreateTab }

    func canOfferSidebarFolderEntry(_ entry: SelectedFolderCatalog.Entry) -> Bool {
        LocalImagePreview.supportsDocument(named: entry.name) || tabs.canCreateTab || (supportsEditableOriginals && editableTab(forSidebarEntry: entry) != nil)
    }

    private func editableTab(forSidebarEntry entry: SelectedFolderCatalog.Entry) -> ScratchTabs.Tab? {
        tabs.tabs.first { tab in
            guard selectedOriginalAccess[tab.id] != nil, let baseline = tab.originalSaveBaseline else { return false }
            return entry.identifiesSameFile(as: baseline)
        }
    }

    private func canOpenFolderEntry(_ entry: SelectedFolderCatalog.Entry, fromSidebar: Bool) -> Bool {
        folderInputIsCommitted && (fromSidebar ? canOfferSidebarFolderEntry(entry) : tabs.canCreateTab)
    }

    var canRequestFolderCatalog: Bool { !isBusy && folderInputIsCommitted && window?.attachedSheet == nil }

    private var hasQuickOpenOperation: Bool {
        quickOpenRequest != nil || quickOpenSelection != nil || activeQuickOpenID != nil || !runningWorkspaceSourceSearches.isEmpty
    }
    var canRequestQuickOpen: Bool {
        canRequestFolderCatalog && !hasUnconfirmedAssistEdit && sidebarRootAccess != nil && !sidebarFolderTrail.isEmpty &&
            workspaceDocumentsPresentationID.map(isCurrentDocumentsPresentation) == true
    }
    var quickOpenHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func requestQuickOpen() { requestWorkspaceSearch(searchesContents: false) }
    func requestWorkspaceSourceSearch() { requestWorkspaceSearch(searchesContents: true) }

    private func requestWorkspaceSearch(searchesContents: Bool) {
        guard canRequestQuickOpen, let presentationID = workspaceDocumentsPresentationID,
              let root = sidebarFolderTrail.first else { return }
        let language = savedMenuLanguage
        quickOpenRequest = QuickOpenRequest(rootReportID: root.id, presentationID: presentationID,
                                            folderName: language.folderLabel(for: root.catalog.folderName), language: language,
                                            searchesContents: searchesContents)
        if searchesContents { sourceReveal = nil }
        quickOpenScanFailed = false
        fileNotice = nil
        exitNotice = nil
    }

    private func currentQuickOpenRoot(for request: QuickOpenRequest) -> (SelectedOpenAccess, SelectedFolderCatalog)? {
        guard let access = sidebarRootAccess, let root = sidebarFolderTrail.first,
              root.id == request.rootReportID, isCurrentDocumentsPresentation(request.presentationID),
              folderInputIsCommitted, !hasUnconfirmedAssistEdit else { return nil }
        return (access, root.catalog)
    }

    func scanQuickOpen(_ id: UUID) async {
        guard activeQuickOpenID == nil, let request = quickOpenRequest, request.id == id, !request.searchesContents,
              quickOpenSnapshot == nil, let owner = window,
              let (access, catalog) = currentQuickOpenRoot(for: request) else { return }
        activeQuickOpenID = id
        defer { activeQuickOpenID = nil; withExtendedLifetime(access) {} }
        do {
            let snapshot = try await WorkspaceQuickOpen.scan(root: catalog, at: access.url)
            guard !Task.isCancelled, quickOpenRequest?.id == id, window === owner,
                  currentQuickOpenRoot(for: request)?.0 === access else { return }
            quickOpenSnapshot = snapshot
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, quickOpenRequest?.id == id, window === owner else { return }
            quickOpenScanFailed = true
        }
    }

    func resetWorkspaceSourceSearch(_ id: UUID) {
        guard let request = quickOpenRequest, request.id == id, request.searchesContents else { return }
        workspaceSourceRunID = nil
        workspaceSourceReport = nil
        quickOpenSnapshot = nil
    }

    func searchWorkspaceSource(_ id: UUID, query: String) async -> WorkspaceSourceReport? {
        guard !Task.isCancelled, SourceSearch.canSearch(query), !quickOpenHasMarkedText,
              let request = quickOpenRequest, request.id == id, request.searchesContents,
              let owner = window, let (access, catalog) = currentQuickOpenRoot(for: request) else { return nil }
        resetWorkspaceSourceSearch(id)
        let runID = UUID()
        workspaceSourceRunID = runID
        runningWorkspaceSourceSearches.insert(runID)
        defer { runningWorkspaceSourceSearches.remove(runID); withExtendedLifetime(access) {} }
        func stillCurrent() -> Bool {
            !Task.isCancelled && window === owner && quickOpenRequest?.id == id && workspaceSourceRunID == runID &&
                currentQuickOpenRoot(for: request)?.0 === access
        }
        do {
            let snapshot = try await WorkspaceQuickOpen.scan(root: catalog, at: access.url)
            guard stillCurrent() else { return nil }
            let result = try await WorkspaceSourceSearch.search(query, using: snapshot, at: access.url)
            guard stillCurrent() else { return nil }
            let report = WorkspaceSourceReport(id: runID, result: result)
            quickOpenSnapshot = snapshot
            workspaceSourceReport = report
            return report
        } catch {
            // The sheet owns the failure state, and only displays it for its current submission.
            return nil
        }
    }

    @discardableResult
    func chooseWorkspaceSourceHit(_ id: UUID, reportID: UUID, hitID: UUID, matchID: Int? = nil) -> Bool {
        guard let request = quickOpenRequest, request.id == id, request.searchesContents, !quickOpenHasMarkedText,
              currentQuickOpenRoot(for: request) != nil, let snapshot = quickOpenSnapshot,
              let report = workspaceSourceReport, report.id == reportID,
              let hit = report.result.hits.first(where: { $0.id == hitID }) else { return false }
        let match = if let matchID { hit.matches.first(where: { $0.id == matchID }) } else { hit.matches.first }
        guard let match else { return false }
        quickOpenSelection = QuickOpenSelection(request: request, snapshot: snapshot, hitID: hitID,
                                                sourceMatch: (hit, match.range))
        dismissQuickOpen(id)
        return true
    }

    @discardableResult
    func chooseQuickOpenHit(_ id: UUID, hitID: UUID, query: String = "") -> Bool {
        guard let request = quickOpenRequest, request.id == id, !request.searchesContents, !quickOpenHasMarkedText,
              currentQuickOpenRoot(for: request) != nil, let snapshot = quickOpenSnapshot,
              snapshot.matches(query).hits.contains(where: { $0.id == hitID }) else { return false }
        quickOpenSelection = QuickOpenSelection(request: request, snapshot: snapshot, hitID: hitID)
        dismissQuickOpen(id)
        return true
    }

    /// An explicit close is different from sheet teardown: leave Escape to the field editor during composition.
    func cancelQuickOpen(_ id: UUID) {
        guard !quickOpenHasMarkedText else { return }
        dismissQuickOpen(id)
    }

    func dismissQuickOpen(_ id: UUID) {
        guard quickOpenRequest?.id == id else { return }
        resetWorkspaceSourceSearch(id)
        quickOpenRequest = nil
        quickOpenSnapshot = nil
        quickOpenScanFailed = false
    }

    func quickOpenSheetDidClose() {
        guard quickOpenRequest == nil, let window, window.attachedSheet == nil else { return }
        quickOpenSelection?.sheetClosed = true
    }
    var readyQuickOpenSelectionID: UUID? {
        quickOpenSelection?.sheetClosed == true ? quickOpenSelection?.request.id : nil
    }
    var quickOpenSelectionLanguage: WorkspaceMenuLanguage? { quickOpenSelection?.request.language }
    func cancelQuickOpenSelection(_ id: UUID) {
        if quickOpenSelection?.request.id == id { quickOpenSelection = nil }
    }
    private func invalidateQuickOpen() {
        if let id = quickOpenRequest?.id { dismissQuickOpen(id) }
        quickOpenSelection = nil
    }

    func openQuickOpenSelection(_ id: UUID) async {
        guard readyQuickOpenSelectionID == id, let selection = quickOpenSelection else { return }
        guard activeQuickOpenID == nil, let owner = window, owner.attachedSheet == nil,
              let (root, _) = currentQuickOpenRoot(for: selection.request) else {
            cancelQuickOpenSelection(id)
            return
        }
        activeQuickOpenID = id
        defer {
            activeQuickOpenID = nil
            cancelQuickOpenSelection(id)
            withExtendedLifetime(root) {}
        }
        func stillCurrent() -> Bool {
            !Task.isCancelled && window === owner && owner.attachedSheet == nil &&
                readyQuickOpenSelectionID == id && currentQuickOpenRoot(for: selection.request)?.0 === root
        }
        let language = selection.request.language
        do {
            let result = if let match = selection.sourceMatch {
                try await WorkspaceSourceSearch.reopen(match.hit, using: selection.snapshot, at: root.url)
            } else {
                try await selection.snapshot.read(selection.hitID, from: root.url)
            }
            guard stillCurrent() else { return }
            if let existing = openTab(matching: result.file) {
                guard tabs.select(existing.id) else { return }
                if let match = selection.sourceMatch {
                    revealWorkspaceSourceMatch(match.range, in: existing.id, against: result.file, at: result.url, language: language)
                } else if let held = selectedOriginalAccess[existing.id], SourceEquality.matches(held.url.path, result.url.path),
                          let change = reopenedDiskChange(for: existing, disk: result.file, language: language) {
                    currentFileNotice = .reopenedDiskChange(change)
                }
                return
            }
            // Replacing a named file on disk must not create two editable tabs for its path.
            if selectedOriginalAccess.values.contains(where: { $0.url.pathComponents == result.url.pathComponents }) {
                fileNotice = language.title("同じ場所の原稿が開いています。開いているタブで原本の版を確認してください。",
                                            "A manuscript at this path is already open. Compare versions from that tab.",
                                            "おなじばしょのげんこうがひらいています。ひらいているたぶでもとのはんをかくにんしてください。")
                return
            }
            guard admitSourceToEditor(result.file.source, language: language) else { return }
            let opened: UUID?
            if supportsEditableOriginals {
                let parent = result.parent == root.url ? root : SelectedOpenAccess(validatedDescendant: result.parent, retaining: root)
                opened = openEditableOriginal(result.file, access: SelectedOpenAccess(validatedDescendant: result.url, retaining: parent),
                                              language: language)
            } else {
                opened = tabs.openReadOnly(result.file)
                if let opened { openedPaths[opened] = result.url.path(percentEncoded: false) }
                if opened == nil {
                    fileNotice = language.title("開けませんでした。別のタブを閉じてからお試しください。",
                                                "Close another tab before opening this file.",
                                                "ひらけませんでした。べつのたぶをとじてからおためしください。")
                }
            }
            if let opened, let match = selection.sourceMatch {
                revealWorkspaceSourceMatch(match.range, in: opened, against: result.file, at: result.url, language: language)
            }
        } catch is CancellationError {
            return
        } catch {
            guard stillCurrent() else { return }
            if error is SelectedFolderCatalog.ScanError || error is WorkspaceSourceSearch.SearchError {
                fileNotice = language.title("原稿かフォルダが変わりました。もう一度検索してください。",
                                            "The manuscript or folder changed. Search again.",
                                            "げんこうかふぉるだがかわりました。もういちどけんさくしてください。")
            } else {
                fileNotice = Self.readFailure(error, language: language)
            }
        }
    }

    /// Use only after the selected file has been read and checked by its opening route.
    private func openTab(matching file: SelectedTextFile) -> ScratchTabs.Tab? {
        let fingerprint = file.workspaceTabFingerprint
        return tabs.tabs.first { tab in
            // Never reload an editable tab, especially one holding a draft.
            if let baseline = tab.originalSaveBaseline {
                return baseline.workspaceTabFingerprint == fingerprint
            }
            // Metadata can change without changing the text. Never reuse a comparison snapshot
            // or let a read-only tab stand in for an explicit open-for-editing operation.
            guard !supportsEditableOriginals, !tab.isComparisonSnapshot, let snapshot = tab.selectedFile else { return false }
            return snapshot.workspaceTabFingerprint == fingerprint && snapshot.format.encoding == file.format.encoding &&
                snapshot.originalBytes == file.originalBytes
        }
    }

    private func revealWorkspaceSourceMatch(_ range: NSRange, in documentID: UUID,
                                            against disk: SelectedTextFile, at url: URL, language: WorkspaceMenuLanguage) {
        guard let tab = tabs.selectedTab, tab.id == documentID else { return }
        guard SourceEquality.matches(tab.document.source, disk.source) else {
            // The search hit was reread and verified before selection. Offer that
            // snapshot, not its offsets, when the open editor still has another version.
            if let held = selectedOriginalAccess[documentID], SourceEquality.matches(held.url.path, url.path),
               tab.originalSaveBaseline?.workspaceTabFingerprint == disk.workspaceTabFingerprint,
               let change = reopenedDiskChange(for: tab, disk: disk, language: language, skippedSearchJump: true) {
                currentFileNotice = .reopenedDiskChange(change)
                return
            }
            fileNotice = language.title("開いている本文が保存版と異なるため、検索結果の位置には移動しませんでした。",
                                        "The open text differs from the saved version. The match was not selected.",
                                        "ひらいているほんぶんがほぞんしたはんとちがうため、けんさくしたいちにいどうしませんでした。")
            return
        }
        sourceReveal = SourceReveal(id: UUID(), documentID: documentID, revision: tab.document.revision,
                                    source: tab.document.source, range: range,
                                    changedNotice: language.title("原稿が変わったため、検索結果に移動しませんでした。",
                                                                  "The manuscript changed. The match was not selected.",
                                                                  "げんこうがかわったため、けんさくしたいちにいどうしませんでした。"),
                                    focusesEditor: true)
    }

    var remembersWorkspace: Bool { recentWorkspaceStore != nil }
    var canRequestRecentWorkspace: Bool {
        recentWorkspace != nil && canRequestFolderCatalog && !isZenMode && !hasUnconfirmedAssistEdit
    }

    func requestRecentWorkspace() {
        guard canRequestRecentWorkspace, let recentWorkspace else { return }
        enqueueFolderCatalog(.sidebarRecent(recentWorkspace))
    }

    func restoreWorkspaceOnLaunch() {
        guard recentWorkspaceStore?.restoresOnLaunch == true, canRequestRecentWorkspace, let recentWorkspace else { return }
        enqueueFolderCatalog(.sidebarRecent(recentWorkspace), reason: .launch)
    }

    /// Only a successfully opened editable document can offer its containing folder.
    private func requestWorkspaceForDocument(_ id: UUID, isCurrent: () -> Bool) async {
        guard remembersWorkspace, tabs.selectedID == id, let access = selectedOriginalAccess[id] else { return }
        if let root = sidebarRootAccess, let catalog = sidebarFolderTrail.first?.catalog,
           access.url.deletingLastPathComponent().pathComponents.starts(with: root.url.pathComponents) {
            let stillIdentifiesRoot = (try? await catalog.directoryContentsMayHaveChanged(at: root.url)) != nil
            guard isCurrent(), tabs.selectedID == id, selectedOriginalAccess[id] === access, sidebarRootAccess === root else { return }
            if stillIdentifiesRoot {
                access.retainWorkspace(root)
                return
            }
        }
        let presentation: FolderCatalogPresentation = if let recentWorkspace, recentWorkspace.contains(access.url) {
            .sidebarRecent(recentWorkspace)
        } else { .sidebar }
        enqueueFolderCatalog(presentation, reason: .document(id))
    }

    func workspaceDocumentURL(for requestID: UUID) -> URL? {
        guard let request = pendingFolderCatalog, request.id == requestID,
              case let .document(tabID) = request.reason, tabs.selectedID == tabID else { return nil }
        return selectedOriginalAccess[tabID]?.url
    }

    func takeInitialEditorPosition(for id: UUID, source: String) -> EditorResumePosition? {
        guard !deferredEditorIDs.contains(id), let position = initialEditorPositions.removeValue(forKey: id),
              let tab = tabs.tabs.first(where: { $0.id == id && $0.document.revision == 0 }),
              SourceEquality.matches(source, tab.document.source) else { return nil }
        return position
    }

    func rememberWorkspaceTabsOnExit() {
        guard supportsEditableOriginals, let store = recentWorkspaceStore,
              let target = workspaceTabHistoryTarget else { return }
        var saved: [RecentWorkspaceStore.SavedTabs.Tab] = []
        var selected: Int?
        for tab in tabs.tabs {
            guard let baseline = tab.originalSaveBaseline, let access = selectedOriginalAccess[tab.id] else { continue }
            let position: EditorResumePosition? = tab.isDirty || unverifiedOriginalSaves[tab.id] != nil ? nil :
                initialEditorPositions[tab.id] ??
                    window.flatMap { TextKitEditor.captureResumePosition(in: $0, documentID: tab.id, source: baseline.source) }
            guard let record = RecentWorkspaceStore.savedTab(for: baseline, at: access.url, below: target.components,
                                                             position: position) else { continue }
            if tab.id == tabs.selectedID { selected = saved.count }
            saved.append(record)
        }
        store.saveTabs(saved, selectedIndex: selected, rootFingerprint: target.fingerprint)
    }

    private var hasPristineStarterTab: Bool {
        guard tabs.tabs.count == 1, let tab = tabs.selectedTab else { return false }
        return tab.number == 1 && tab.document.revision == 0 && tab.originalSaveBaseline == nil && !tab.isReadOnly
    }

    private func resumeWorkspaceTabs(
        _ saved: RecentWorkspaceStore.SavedTabs, root: SelectedOpenAccess,
        catalog: SelectedFolderCatalog, requestID: UUID, owner: NSWindow, language: WorkspaceMenuLanguage
    ) async throws -> Bool {
        // Collect candidates before publishing. A cancelled request or a new IME composition
        // leaves both the folder presentation and the live tabs untouched.
        var opened: [(index: Int, file: SelectedTextFile, url: URL, parent: URL, position: EditorResumePosition?)] = []
        defer { withExtendedLifetime(root) {} }
        let openedFingerprints = Set(tabs.tabs.compactMap { $0.originalSaveBaseline?.workspaceTabFingerprint })
        let available = ScratchTabs.limit - tabs.tabs.count + (hasPristineStarterTab ? 1 : 0)
        var skippedForCapacity = 0
        var legacyReadFailed = false
        for (index, tab) in saved.tabs.enumerated() where !openedFingerprints.contains(tab.fingerprint) {
            try Task.checkCancellation()
            guard window === owner, folderInputIsCommitted, !hasUnconfirmedAssistEdit,
                  folderCatalogPresentation(for: requestID) != nil else {
                throw CancellationError()
            }
            guard opened.count < available else {
                skippedForCapacity += 1
                continue
            }
            do {
                let candidate = try await RecentWorkspaceStore.readTab(tab, from: root.url, in: catalog)
                // An already-open original may no longer name the same file. Do not
                // attach a second editor to that path or count it against free slots.
                guard !selectedOriginalAccess.values.contains(where: { SourceEquality.matches($0.url.path, candidate.url.path) }) else {
                    continue
                }
                opened.append((index, candidate.file, candidate.url, candidate.parent, candidate.position))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep read failures separate from tabs not attempted due to capacity.
                if tab.legacyVersion != nil { legacyReadFailed = true }
            }
        }
        try Task.checkCancellation()
        guard window === owner, owner.attachedSheet == nil, folderInputIsCommitted, !hasUnconfirmedAssistEdit,
              folderCatalogPresentation(for: requestID) != nil else { throw CancellationError() }
        // Appending selects the new tab in ScratchTabs. Publish once, so these temporary
        // selections do not create editors or move focus before the final selection.
        var resumedTabs = tabs
        if !opened.isEmpty && hasPristineStarterTab { _ = resumedTabs.requestCloseSelected() }
        let previous = resumedTabs.selectedID
        let preserveSelection = workspaceDocumentURL(for: requestID) != nil || resumedTabs.selectedTab?.isDirty == true
        var restored: [Int: UUID] = [:]
        for (index, tab) in saved.tabs.enumerated() {
            if let existing = resumedTabs.tabs.first(where: { $0.originalSaveBaseline?.workspaceTabFingerprint == tab.fingerprint }) {
                restored[index] = existing.id
            } else if let candidate = opened.first(where: { $0.index == index }), let id = resumedTabs.openEditable(candidate.file) {
                let parentAccess = candidate.parent == root.url ? root
                    : SelectedOpenAccess(validatedDescendant: candidate.parent, retaining: root)
                selectedOriginalAccess[id] = SelectedOpenAccess(validatedDescendant: candidate.url, retaining: parentAccess)
                initialEditorPositions[id] = candidate.position
                deferredEditorIDs.insert(id)
                restored[index] = id
            }
        }
        if let target = (preserveSelection ? previous : nil) ?? saved.selectedIndex.flatMap({ restored[$0] }) ??
            previous ?? restored.min(by: { $0.key < $1.key })?.value { resumedTabs.select(target) }
        tabs = resumedTabs
        let skipped = saved.tabs.count - restored.count
        if skipped > 0 {
            var notice = language.title("前回の原稿を\(skipped)件開けませんでした。",
                                        "Could not reopen \(skipped) previous manuscripts.",
                                        "ぜんかいのげんこうを\(skipped)けんひらけませんでした。")
            if skippedForCapacity > 0 {
                notice += language.title("タブに空きがないため、\(skippedForCapacity)件を確認していません。不要なタブを閉じて、もう一度再開してください。",
                                         " \(skippedForCapacity) were not checked because there were no free tabs. Close tabs you no longer need and resume again.",
                                         "たぶにあきがないため、\(skippedForCapacity)けんをかくにんしていません。つかわないたぶをとじて、もういちどさいかいしてください。")
            }
            if legacyReadFailed {
                notice += language.title("旧文字コードの原稿は「文字コードを指定して開く」から選び直してください。",
                                         " For legacy-encoded manuscripts, open them again with an explicit encoding.",
                                         "きゅうもじこーどのげんこうは「もじこーどをえらんでひらく」からえらびなおしてください。")
            } else if skipped > skippedForCapacity {
                notice += language.title("一覧から確認できます。", " Check the folder list.", "いちらんからかくにんできます。")
            }
            fileNotice = notice
        }
        return skipped == 0
    }

    func requestFolderCatalog(in presentation: FolderCatalogPresentation = .sheet) {
        guard canRequestFolderCatalog else { return }
        switch presentation {
        case .sheet, .sidebar: enqueueFolderCatalog(presentation)
        case .sidebarRecent, .sidebarChild, .sidebarRootRefresh, .sidebarChildRefresh, .sidebarCreate, .sidebarRename, .sidebarTrash:
            break // Must originate in the current report.
        }
    }

    func canOfferSidebarRename(reportID: UUID, presentationID: UUID, entry: SelectedFolderCatalog.Entry) -> Bool {
        (canReturnToSidebarParent || canReuseSidebarRootAccess) && window != nil &&
            sidebarFolderCatalog?.id == reportID && !sidebarMutationNeedsRefresh.contains(reportID) &&
            isCurrentDocumentsPresentation(presentationID) && entry.supportsRename && !isBusy && !tabs.isComposing
    }

    @discardableResult
    func requestSidebarRename(reportID: UUID, presentationID: UUID, entryID: Data, name: String) -> Bool {
        guard canRequestFolderCatalog, let folder = sidebarFolderCatalog, folder.id == reportID,
              let entry = folder.catalog.entries.first(where: { $0.id == entryID }),
              canOfferSidebarRename(reportID: reportID, presentationID: presentationID, entry: entry),
              entry.acceptsRename(to: name), !entry.id.elementsEqual(name.utf8) else { return false }
        guard !mutationTouchesOpenFile(entry, destination: name) else {
            showSidebarRenameOpenFileNotice(savedMenuLanguage)
            return false
        }
        enqueueFolderCatalog(.sidebarRename(folder: folder, parent: sidebarFolderTrail.dropLast().last,
                                            entry: entry, name: name, presentationID: presentationID))
        return true
    }

    func canOfferSidebarTrash(reportID: UUID, presentationID: UUID, entry: SelectedFolderCatalog.Entry) -> Bool {
        canOfferSidebarRename(reportID: reportID, presentationID: presentationID, entry: entry)
    }

    @discardableResult
    func requestSidebarTrash(reportID: UUID, presentationID: UUID, entryID: Data) -> Bool {
        guard canRequestFolderCatalog, let folder = sidebarFolderCatalog, folder.id == reportID,
              let entry = folder.catalog.entries.first(where: { $0.id == entryID }),
              canOfferSidebarTrash(reportID: reportID, presentationID: presentationID, entry: entry) else { return false }
        guard !mutationTouchesOpenFile(entry) else {
            showSidebarTrashOpenFileNotice(savedMenuLanguage)
            return false
        }
        enqueueFolderCatalog(.sidebarTrash(folder: folder, parent: sidebarFolderTrail.dropLast().last,
                                           entry: entry, presentationID: presentationID))
        return true
    }

    private func mutationTouchesOpenFile(_ entry: SelectedFolderCatalog.Entry, destination: String? = nil) -> Bool {
        if tabs.tabs.contains(where: { tab in
            [tab.selectedFile, tab.originalSaveBaseline, tab.copyOrigin?.baseline].contains { snapshot in
                snapshot.map { entry.identifiesSameFile(as: $0) } == true
            }
        }) { return true }
        // An original may have been replaced externally without changing its path.
        // Conservatively refuse matching leaf names even across folders; don't resolve more URLs.
        return selectedOriginalAccess.values.contains { access in
            let leaf = access.url.lastPathComponent
            return leaf.compare(entry.name, options: .caseInsensitive) == .orderedSame ||
                destination.map { leaf.compare($0, options: .caseInsensitive) == .orderedSame } == true
        }
    }

    private func showSidebarRenameOpenFileNotice(_ language: WorkspaceMenuLanguage) {
        fileNotice = language.title("開いている原稿に関わる名前です。原稿を保存するかコピーを残し、タブを閉じてからお試しください。",
                                    "This name is associated with an open manuscript. Save it or keep a copy, then close its tab before renaming.",
                                    "ひらいているげんこうにかかわるなまえです。ほぞんするかこぴーをのこし、たぶをとじてからおためしください。")
    }

    @discardableResult
    func requestSidebarMarkdownCreation(reportID: UUID, presentationID: UUID, name: String) -> Bool {
        guard canRequestFolderCatalog, isCurrentDocumentsPresentation(presentationID),
              let folder = sidebarFolderCatalog, folder.id == reportID,
              SelectedFolderCatalog.isValidNewMarkdownName(name) else { return false }
        enqueueFolderCatalog(.sidebarCreate(folder: folder, parent: sidebarFolderTrail.dropLast().last,
                                           name: name, presentationID: presentationID))
        return true
    }

    /// Only the visible directory of a foreground workspace is eligible for a quiet refresh.
    func refreshVisibleSidebarIfChanged(reportID: UUID, presentationID: UUID) async {
        func isCurrent() -> Bool {
            isCurrentDocumentsPresentation(presentationID) && sidebarFolderCatalog?.id == reportID &&
                window?.isKeyWindow == true && canRequestFolderCatalog &&
                (window?.firstResponder as? NSTextView)?.isFieldEditor != true
        }
        guard isCurrent(), let report = sidebarFolderCatalog, let access = retainedSidebarFolderAccess() else { return }
        defer { withExtendedLifetime(access) {} }
        guard let changed = try? await report.catalog.refreshIfDirectoryChanged(from: access.url),
              !Task.isCancelled, isCurrent() else { return }
        installRefreshedSidebar(changed, replacing: report)
    }

    @discardableResult
    func requestSidebarRefresh(reportID: UUID) -> Bool {
        guard canRequestFolderCatalog, let report = sidebarFolderCatalog, report.id == reportID else { return false }
        if let parent = sidebarFolderTrail.dropLast().last {
            enqueueFolderCatalog(.sidebarChildRefresh(parent: parent, child: report))
        } else {
            enqueueFolderCatalog(.sidebarRootRefresh(report))
        }
        return true
    }

    @discardableResult
    func requestSidebarSubfolder(reportID: UUID, childID: Data) -> Bool {
        guard canRequestFolderCatalog, !sidebarFolderDepthLimitReached,
              let parent = sidebarFolderCatalog, parent.id == reportID,
              let child = parent.catalog.subfolders.first(where: { $0.id == childID }) else { return false }
        enqueueFolderCatalog(.sidebarChild(parent: parent, child: child))
        return true
    }

    private func enqueueFolderCatalog(_ presentation: FolderCatalogPresentation, reason: WorkspaceOpenReason = .manual) {
        fileNotice = nil
        exitNotice = nil
        pendingFolderCatalog = FolderCatalogRequest(presentation: presentation, reason: reason, language: savedMenuLanguage)
    }

    func folderCatalogLanguage(for id: UUID) -> WorkspaceMenuLanguage? {
        guard let request = pendingFolderCatalog, request.id == id else { return nil }
        return request.language
    }

    func folderCatalogPresentation(for id: UUID) -> FolderCatalogPresentation? {
        guard let request = pendingFolderCatalog, request.id == id else { return nil }
        if case let .document(tabID) = request.reason, tabs.selectedID != tabID { return nil }
        switch request.presentation {
        case let .sidebarChild(parent, _):
            guard sidebarFolderCatalog?.id == parent.id else { return nil }
        case let .sidebarRootRefresh(root):
            guard !canReturnToSidebarParent, sidebarFolderCatalog?.id == root.id else { return nil }
        case let .sidebarCreate(folder, parent, _, _), let .sidebarRename(folder, parent, _, _, _),
             let .sidebarTrash(folder, parent, _, _):
            guard sidebarFolderCatalog?.id == folder.id,
                  sidebarFolderTrail.dropLast().last?.id == parent?.id else { return nil }
        case let .sidebarChildRefresh(parent, child):
            guard sidebarFolderCatalog?.id == child.id,
                  sidebarFolderTrail.dropLast().last?.id == parent.id else { return nil }
        case .sheet, .sidebar, .sidebarRecent: break
        }
        return request.presentation
    }

    func cancelFolderCatalog(_ id: UUID) {
        guard folderCatalogRequest == id, !isCreatingSidebarMarkdown,
              !((hasSidebarRenameRequest || hasSidebarTrashRequest) && activeFolderReadID == id) else { return }
        pendingFolderCatalog = nil
    }

    func canReceiveSidebarTrashSelection(_ id: UUID) -> Bool {
        guard folderInputIsCommitted,
              case let .sidebarTrash(_, _, _, presentationID)? = folderCatalogPresentation(for: id) else { return false }
        return isCurrentDocumentsPresentation(presentationID)
    }

    private func showSidebarTrashOpenFileNotice(_ language: WorkspaceMenuLanguage) {
        fileNotice = language.title(
            "開いている原稿はゴミ箱に移せません。原稿を保存するかコピーを残し、タブを閉じてからお試しください。",
            "An open manuscript cannot be moved to the Trash. Save it or keep a copy, then close its tab and try again.",
            "ひらいているげんこうはごみばこにうつせません。ほぞんするかこぴーをのこし、たぶをとじてからおためしください。"
        )
    }

    func trashSidebarEntry(
        _ id: UUID, confirm: @MainActor () async -> Bool,
        chooseParent: @MainActor () async throws -> SelectedOpenAccess? = { nil },
        using trash: @MainActor (SelectedFolderCatalog, SelectedFolderCatalog?, Data, URL) async throws
            -> SelectedFolderCatalog.TrashOutcome = { folder, parent, entryID, url in
                if let parent {
                    try await parent.trashEntry(entryID, inListedChild: folder, from: url)
                } else {
                    try await folder.trashEntry(entryID, from: url)
                }
            }
    ) async {
        guard activeFolderReadID == nil, let language = folderCatalogLanguage(for: id),
              case let .sidebarTrash(folder, parent, entry, _)? = pendingFolderCatalog?.presentation else { return }
        activeFolderReadID = id
        defer {
            activeFolderReadID = nil
            cancelFolderCatalog(id)
        }
        guard let owner = window else { return }
        let retainedAccess = sidebarFolderTrail.count <= 2 ? sidebarRootAccess : nil
        func stillOwnsResult() -> Bool {
            window === owner && (retainedAccess == nil || sidebarRootAccess === retainedAccess) &&
                folderCatalogPresentation(for: id) != nil
        }
        func canProceed() -> Bool {
            guard !Task.isCancelled, stillOwnsResult(), canReceiveSidebarTrashSelection(id),
                  owner.attachedSheet == nil else { return false }
            guard !mutationTouchesOpenFile(entry) else {
                showSidebarTrashOpenFileNotice(language)
                return false
            }
            return true
        }
        guard canProceed(), await confirm(), canProceed() else { return }
        let access: SelectedOpenAccess
        if let retainedAccess {
            access = retainedAccess
        } else {
            guard parent != nil, let picked = try? await chooseParent() else { return }
            access = picked
        }
        defer { withExtendedLifetime(access) {} }
        guard canProceed() else { return }
        let outcome: SelectedFolderCatalog.TrashOutcome
        do {
            outcome = try await trash(folder.catalog, parent?.catalog, entry.id, access.url)
        } catch is CancellationError {
            return // The core only throws cancellation before committing the move.
        } catch {
            guard stillOwnsResult() else { return }
            switch error {
            case SelectedFolderCatalog.ScanError.selectionChanged, SelectedFolderCatalog.ScanError.entryNotListed:
                sidebarMutationNeedsRefresh.insert(folder.id)
                fileNotice = language.title("一覧の内容が変わりました。更新してからお試しください。",
                                            "The list changed. Refresh it before trying again.",
                                            "いちらんのないようがかわりました。こうしんしてからおためしください。")
            default:
                fileNotice = language.title("ゴミ箱に移せませんでした。フォルダへの書き込み権限を確認してください。",
                                            "Could not move the file to the Trash. Check permission to write to the folder.",
                                            "ごみばこにうつせませんでした。ふぉるだにかきこむけんげんをかくにんしてください。")
            }
            return
        }
        guard stillOwnsResult() else { return }
        sidebarMutationNeedsRefresh.insert(folder.id)
        guard outcome == .trashed else {
            fileNotice = language.title(
                "ゴミ箱への移動結果を確認できませんでした。再試行せず、一覧を更新してゴミ箱を確認してください。",
                "Could not verify the move to the Trash. Refresh the list and check the Trash before trying again.",
                "ごみばこにうつしたけっかをたしかめられませんでした。やりなおすまえに、いちらんをこうしんしてごみばこをかくにんしてください。"
            )
            return
        }
        let refreshed: SelectedFolderCatalog? = if let parent {
            try? await parent.catalog.refreshSubfolder(folder.catalog, from: access.url)
        } else {
            try? await folder.catalog.refresh(from: access.url)
        }
        guard stillOwnsResult() else { return }
        var didRefresh = false
        if let refreshed, !Task.isCancelled, folderInputIsCommitted {
            let report = FolderCatalogReport(id: id, catalog: refreshed, language: folder.language)
            if let parent {
                didRefresh = replaceSidebarChildReport(report, replacing: folder, in: parent)
            } else {
                sidebarFolderTrail = [report]
                didRefresh = true
            }
        }
        fileNotice = didRefresh
            ? language.title("「\(entry.name)」をゴミ箱に移しました。", "Moved “\(entry.name)” to the Trash.",
                             "「\(entry.name)」をごみばこにうつしました。")
            : language.title("ゴミ箱に移しましたが、一覧を更新できませんでした。",
                             "Moved the file to the Trash, but could not refresh the list.",
                             "ごみばこにうつしましたが、いちらんをこうしんできませんでした。")
    }

    func canReceiveSidebarRenameSelection(_ id: UUID) -> Bool {
        guard folderInputIsCommitted,
              case let .sidebarRename(_, _, _, _, presentationID)? = folderCatalogPresentation(for: id) else { return false }
        return isCurrentDocumentsPresentation(presentationID)
    }

    func renameSidebarEntry(
        _ id: UUID, chooseParent: @MainActor () async throws -> SelectedOpenAccess? = { nil },
        using rename: @MainActor (SelectedFolderCatalog, SelectedFolderCatalog?, Data, String, URL) async throws
            -> SelectedFolderCatalog.RenameOutcome = { folder, parent, entryID, name, url in
                if let parent {
                    try await parent.renameEntry(entryID, to: name, inListedChild: folder, from: url)
                } else {
                    try await folder.renameEntry(entryID, to: name, in: url)
                }
            }
    ) async {
        guard activeFolderReadID == nil, let language = folderCatalogLanguage(for: id),
              case let .sidebarRename(folder, parent, entry, name, _)? = folderCatalogPresentation(for: id) else { return }
        activeFolderReadID = id
        defer {
            activeFolderReadID = nil
            cancelFolderCatalog(id)
        }
        guard !Task.isCancelled, canReceiveSidebarRenameSelection(id),
              let owner = window, owner.attachedSheet == nil else { return }
        // Only reuse the retained selection when it names the exact parent (or the
        // root itself). A deeper parent must be explicitly selected for this request.
        let retainedAccess = sidebarFolderTrail.count <= 2 ? sidebarRootAccess : nil
        let access: SelectedOpenAccess
        if let retainedAccess {
            access = retainedAccess
        } else {
            guard parent != nil, let picked = try? await chooseParent() else { return }
            access = picked
        }
        defer { withExtendedLifetime(access) {} }
        func stillOwnsResult() -> Bool {
            window === owner && (retainedAccess == nil || sidebarRootAccess === retainedAccess) &&
                folderCatalogPresentation(for: id) != nil
        }
        guard !Task.isCancelled, stillOwnsResult(), canReceiveSidebarRenameSelection(id), owner.attachedSheet == nil else { return }
        // Recheck after selection, on the turn that hands the verified row to the worker.
        guard !mutationTouchesOpenFile(entry, destination: name) else {
            showSidebarRenameOpenFileNotice(language)
            return
        }
        let outcome: SelectedFolderCatalog.RenameOutcome
        do {
            outcome = try await rename(folder.catalog, parent?.catalog, entry.id, name, access.url)
        } catch is CancellationError {
            return // The writer only throws cancellation before the syscall.
        } catch {
            guard stillOwnsResult() else { return }
            let reason: String
            switch error {
            case SelectedFolderCatalog.RenamePreflightError.alreadyExists:
                reason = language.title("変更先は既存の名前と区別できません。大文字・小文字だけでなく、別の名前を指定してください。",
                                        "The destination matches an existing name. Choose a distinct name, not just a different capitalization.",
                                        "かえたいなまえは、すでにあるなまえとくべつできません。おおもじ・こもじだけではなく、べつのなまえをいれてください。")
            case SelectedFolderCatalog.ScanError.selectionChanged, SelectedFolderCatalog.ScanError.entryNotListed:
                sidebarMutationNeedsRefresh.insert(folder.id)
                reason = language.title("一覧の内容が変わりました。更新してからお試しください。",
                                        "The list changed. Refresh it before trying again.",
                                        "いちらんのないようがかわりました。こうしんしてからおためしください。")
            default:
                reason = language.title("名前とフォルダへの書き込み権限を確認してください。",
                                        "Check the name and permission to write to the folder.",
                                        "なまえとふぉるだにかきこむけんげんをかくにんしてください。")
            }
            fileNotice = language.title("名前を変更できませんでした。", "Could not rename the file. ",
                                        "なまえをかえられませんでした。") + reason
            return
        }
        guard stillOwnsResult() else { return }
        // A verified change or an uncertain outcome retires this report for mutations.
        sidebarMutationNeedsRefresh.insert(folder.id)
        guard outcome == .renamed else {
            fileNotice = language.title("名前の変更結果を確認できませんでした。再試行せず、一覧を更新して確認してください。",
                                        "Could not verify the rename. Refresh the list to check the result before trying again.",
                                        "なまえをかえたけっかをたしかめられませんでした。やりなおすまえに、いちらんをこうしんしてかくにんしてください。")
            return
        }
        let refreshed: SelectedFolderCatalog? = if let parent {
            try? await parent.catalog.refreshSubfolder(folder.catalog, from: access.url)
        } else {
            try? await folder.catalog.refresh(from: access.url)
        }
        guard stillOwnsResult() else { return }
        var didRefresh = false
        if let refreshed, !Task.isCancelled, folderInputIsCommitted {
            let report = FolderCatalogReport(id: id, catalog: refreshed, language: folder.language)
            if let parent {
                didRefresh = replaceSidebarChildReport(report, replacing: folder, in: parent)
            } else {
                sidebarFolderTrail = [report]
                didRefresh = true
            }
        }
        if didRefresh {
            fileNotice = language.title("名前を「\(name)」に変更しました。", "Renamed to “\(name)”.", "なまえを「\(name)」にかえました。")
        } else {
            fileNotice = language.title("名前を変更しましたが、一覧を更新できませんでした。",
                                        "Renamed the file, but could not refresh the list.",
                                        "なまえをかえましたが、いちらんをこうしんできませんでした。")
        }
    }

    func canReceiveSidebarMarkdownSelection(_ id: UUID) -> Bool {
        guard !isCreatingSidebarMarkdown, folderInputIsCommitted,
              case let .sidebarCreate(_, _, _, presentationID)? = folderCatalogPresentation(for: id) else { return false }
        return isCurrentDocumentsPresentation(presentationID)
    }

    /// Own the operation through publication and the optional metadata refresh. The
    /// view lends a freshly selected URL only for the duration of the callback.
    func createSidebarMarkdown(
        _ id: UUID, selecting: @MainActor (_ useSelection: @MainActor (URL) async -> Void) async -> Void
    ) async {
        guard activeFolderReadID == nil, let language = folderCatalogLanguage(for: id),
              case let .sidebarCreate(folder, parent, name, _)? = folderCatalogPresentation(for: id) else { return }
        activeFolderReadID = id
        defer {
            isCreatingSidebarMarkdown = false
            activeFolderReadID = nil
            cancelFolderCatalog(id)
        }
        guard !Task.isCancelled, canReceiveSidebarMarkdownSelection(id) else { return }
        await selecting { url in
            guard !Task.isCancelled, canReceiveSidebarMarkdownSelection(id) else { return }
            isCreatingSidebarMarkdown = true
            do {
                if let parent {
                    try await parent.catalog.createEmptyMarkdown(named: name, inListedChild: folder.catalog, from: url)
                } else {
                    try await folder.catalog.createEmptyMarkdown(named: name, in: url)
                }
            } catch is CancellationError {
                return
            } catch {
                guard folderCatalogRequest == id else { return }
                let reason: String = switch error {
                case SelectedFolderCatalog.CreateError.alreadyExists:
                    language.title("同じ名前の項目が既にあります。", "An item with that name already exists.",
                                   "おなじなまえのこうもくがすでにあります。")
                case SelectedFolderCatalog.CreateError.invalidName:
                    language.title("有効な .md ファイル名を指定してください。", "Enter a valid .md filename.",
                                   "つかえる .md ふぁいるめいをいれてください。")
                case SelectedFolderCatalog.ScanError.selectionChanged:
                    language.title("同じフォルダの現在の版を確認できませんでした。一覧を更新してからお試しください。",
                                   "Could not verify the current version of the same folder. Refresh the list and try again.",
                                   "おなじふぉるだのいまのばんをかくにんできませんでした。いちらんをこうしんしてからおためしください。")
                default:
                    language.title("選び直したローカルフォルダへの書き込み権限を確認してください。",
                                   "Check that you have permission to write to the local folder you selected again.",
                                   "えらびなおした、このMacのふぉるだにかきこむけんげんをかくにんしてください。")
                }
                let prefix = language.title("原稿を作成できませんでした。", "Could not create the manuscript. ",
                                            "げんこうをつくれませんでした。")
                fileNotice = prefix + reason
                return
            }
            // Exclusive creation already succeeded. Refresh failure or cancellation
            // must not be reported as a failed creation or trigger a retry.
            let refreshed: SelectedFolderCatalog? = if let parent {
                try? await parent.catalog.refreshSubfolder(folder.catalog, from: url)
            } else {
                try? await folder.catalog.refresh(from: url)
            }
            guard folderCatalogPresentation(for: id) != nil else { return }
            var didRefresh = false
            if let refreshed, !Task.isCancelled, folderInputIsCommitted {
                let report = FolderCatalogReport(id: id, catalog: refreshed, language: folder.language)
                if let parent {
                    didRefresh = replaceSidebarChildReport(report, replacing: folder, in: parent)
                } else {
                    sidebarFolderTrail = [report]
                    didRefresh = true
                }
            }
            fileNotice = didRefresh
                ? language.title("「\(name)」を作成しました。", "Created “\(name)”.", "「\(name)」をつくりました。")
                : language.title("「\(name)」を作成しましたが、一覧を更新できませんでした。",
                                 "Created “\(name)”, but could not refresh the list.",
                                 "「\(name)」をつくりましたが、いちらんをこうしんできませんでした。")
        }
    }

    func dismissFolderCatalogReport(_ id: UUID) {
        guard folderCatalogReport?.id == id else { return }
        folderCatalogReport = nil
    }

    func returnToSidebarParent(from id: UUID) {
        guard canRequestFolderCatalog, canReturnToSidebarParent, sidebarFolderCatalog?.id == id else { return }
        sidebarFolderTrail.removeLast()
        if sidebarFolderURLs.count > sidebarFolderTrail.count { sidebarFolderURLs.removeLast() }
        fileNotice = nil
    }

    func dismissSidebarFolderCatalog(_ id: UUID) {
        guard canRequestFolderCatalog, sidebarFolderCatalog?.id == id else { return }
        recentWorkspaceStore?.setRestoresOnLaunch(false)
        sidebarRootAccess = nil
        sidebarFolderTrail = []
        sidebarFolderURLs = []
    }

    func clearFolderCatalog() {
        invalidateQuickOpen()
        if let id = workspaceBookRequest?.id { dismissWorkspaceBook(id) }
        pendingFolderCatalog = nil
        folderCatalogReport = nil
        sidebarRootAccess = nil
        sidebarFolderTrail = []
        sidebarFolderURLs = []
        folderEntryOpening = nil
    }

    /// Stage exactly one row. A second action on the parent window starts a fresh folder selection.
    @discardableResult
    func prepareFolderEntry(reportID: UUID, entryID: Data) -> Bool {
        guard stageFolderEntry(in: folderCatalogReport, reportID: reportID, entryID: entryID, sidebarPresentationID: nil) else {
            return false
        }
        folderCatalogReport = nil
        return true
    }

    @discardableResult
    func prepareSidebarFolderEntry(reportID: UUID, presentationID: UUID, entryID: Data) -> Bool {
        guard canRequestFolderCatalog, isCurrentDocumentsPresentation(presentationID),
              stageFolderEntry(in: sidebarFolderCatalog, reportID: reportID, entryID: entryID,
                               sidebarPresentationID: presentationID) else {
            return false
        }
        fileNotice = nil
        exitNotice = nil
        if canReuseSidebarFolderAccess {
            folderEntryOpening?.hasStarted = true
        }
        return true
    }

    private func stageFolderEntry(in report: FolderCatalogReport?, reportID: UUID, entryID: Data,
                                  sidebarPresentationID: UUID?) -> Bool {
        guard let report, report.id == reportID, folderEntryOpening == nil, activeFolderReadID == nil,
              let entry = report.catalog.entries.first(where: { $0.id == entryID }),
              canOpenFolderEntry(entry, fromSidebar: sidebarPresentationID != nil) else { return false }
        // A modal list and its reselection are one flow. Sidebar rows can outlive a settings change.
        let language = sidebarPresentationID == nil ? report.language : savedMenuLanguage
        folderEntryOpening = FolderEntryOpening(catalog: report.catalog, entry: entry,
                                               sidebarPresentationID: sidebarPresentationID,
                                               sidebarReportID: sidebarPresentationID == nil ? nil : report.id,
                                               language: language,
                                               forEditing: sidebarPresentationID != nil && supportsEditableOriginals)
        return true
    }

    func canStartPreparedFolderEntry(_ id: UUID) -> Bool {
        guard let opening = folderEntryOpening, opening.id == id, !opening.hasStarted,
              activeFolderReadID == nil else { return false }
        return canOpenFolderEntry(opening.entry, fromSidebar: opening.isFromSidebar)
    }

    func startOpeningFolderEntry(_ id: UUID) {
        guard canStartPreparedFolderEntry(id) else { return }
        folderEntryOpening?.hasStarted = true
    }

    func cancelFolderEntry(_ id: UUID) {
        guard folderEntryOpening?.id == id else { return }
        folderEntryOpening = nil
    }

    func canReadFolderEntry(_ id: UUID) -> Bool {
        guard let opening = folderEntryOpening, opening.id == id, opening.hasStarted,
              canOpenFolderEntry(opening.entry, fromSidebar: opening.isFromSidebar) else { return false }
        if let presentationID = opening.sidebarPresentationID {
            guard isCurrentDocumentsPresentation(presentationID) else { return false }
        }
        if let reportID = opening.sidebarReportID {
            return sidebarFolderCatalog?.id == reportID
        }
        return true
    }

    /// `read` receives only the reserved entry. An explicit folder selection can
    /// outlive the picker only if the sidebar opens its verified file for editing.
    func readPreparedFolderEntry(
        _ id: UUID, using read: @MainActor (FolderEntryOpening) async throws -> FolderEntryRead?
    ) async {
        guard let opening = folderEntryOpening, opening.id == id, opening.hasStarted,
              activeFolderReadID == nil else { return }
        let owner = window
        activeFolderReadID = id
        defer {
            activeFolderReadID = nil
            cancelFolderEntry(id)
        }
        guard !Task.isCancelled, canReadFolderEntry(id) else { return }
        do {
            let result: FolderEntryRead?
            if opening.isFromSidebar, let access = retainedSidebarFolderAccess() {
                guard let owner, owner.attachedSheet == nil else { return }
                defer { withExtendedLifetime(access) {} }
                result = try await FolderEntryRead.read(opening, access: access)
            } else {
                result = try await read(opening)
            }
            guard let result, !Task.isCancelled, window === owner, canReadFolderEntry(id) else { return }
            if case .image(let preview) = result {
                imagePreviewReport = ImagePreviewReport(id: id, language: opening.language, name: opening.entry.name, image: preview.image)
                return
            }
            guard case .manuscript(let file, let folderAccess) = result else { return }
            let originalDestination: Result<(url: URL, folderAccess: SelectedOpenAccess), FolderOriginalRefusal>?
            if opening.forEditing, supportsEditableOriginals {
                if owner == nil {
                    originalDestination = .failure(.noOwner)
                } else if let folderAccess {
                    originalDestination = opening.catalog.resolveOriginalURL(for: opening.entry.id, in: folderAccess.url, reading: file)
                        .map { (url: $0, folderAccess: folderAccess) }
                        .mapError(FolderOriginalRefusal.catalog)
                } else {
                    originalDestination = .failure(.missingSelectedFolderAccess)
                }
            } else {
                originalDestination = nil
            }
            if case .success(let destination)? = originalDestination {
                let url = destination.url
                // The row is a hint until the parent and selected file have been checked.
                if let existing = editableTab(forSidebarEntry: opening.entry) {
                    guard tabs.select(existing.id) else { return }
                    if let held = selectedOriginalAccess[existing.id], SourceEquality.matches(held.url.path, url.path),
                       let change = reopenedDiskChange(for: existing, disk: file, language: opening.language) {
                        currentFileNotice = .reopenedDiskChange(change)
                    }
                    return
                }
                if selectedOriginalAccess.values.contains(where: { SourceEquality.matches($0.url.path, url.path) }) {
                    fileNotice = opening.language.title("同じ場所の原稿が開いています。原本の版を比較してください。",
                        "A manuscript at the same path is already open. Compare versions from its tab.",
                        "おなじばしょのげんこうがひらいています。もとのはんをくらべてください。")
                    return
                }
            }
            guard tabs.canCreateTab else {
                fileNotice = opening.language.title("既存のタブを確認できませんでした。別のタブを閉じてから開き直してください。",
                    "The existing tab could not be verified. Close another tab before opening this file.",
                    "ひらいているたぶをかくにんできませんでした。べつのたぶをとじてからひらきなおしてください。")
                return
            }
            guard admitSourceToEditor(file.source, language: opening.language) else { return }
            switch originalDestination {
            case .success(let destination)?:
                openEditableOriginal(file, access: SelectedOpenAccess(validatedDescendant: destination.url,
                                                                               retaining: destination.folderAccess),
                                     language: opening.language)
            case .failure(let refusal)?:
                // The observed bytes and original baseline are not permissions. Keep the
                // editor writable, but do not invent a URL or retain an unverified grant.
                guard let id = openEditableOriginal(file, access: nil, language: opening.language) else { return }
                originalLocationCodes[id] = refusal.code
                if let folder = folderAccess?.url {
                    openedPaths[id] = SelectedFolderCatalog.listedChildURL(opening.entry.name, in: folder)?.path(percentEncoded: false)
                }
            case nil:
                if let id = tabs.openReadOnly(file), let folder = folderAccess?.url {
                    openedPaths[id] = SelectedFolderCatalog.listedChildURL(opening.entry.name, in: folder)?.path(percentEncoded: false)
                }
            }
        } catch is CancellationError {
            // A cancelled picker/read never creates a tab or a failure notice.
        } catch {
            guard !Task.isCancelled, canReadFolderEntry(id) else { return }
            let language = opening.language
            let reason: String
            if error is SelectedFolderCatalog.ScanError {
                reason = language.title(
                    "同じフォルダとファイルを確認できませんでした。フォルダのファイル一覧を取り直してください。",
                    "Could not verify the same folder and file. List the folder’s files again.",
                    "おなじふぉるだとふぁいるをかくにんできませんでした。ふぉるだのふぁいるいちらんをとりなおしてください。"
                )
            } else {
                reason = Self.readFailure(error, language: language, fromFolderList: true)
            }
            let prefix = language.title("一覧から原稿を開けませんでした。", "Could not open the manuscript from the list. ",
                                        "いちらんからげんこうをひらけませんでした。")
            fileNotice = prefix + reason
        }
    }

    /// Only a successfully listed sidebar root keeps its explicit selection.
    func readFolderCatalog(
        _ id: UUID, chooseSidebarRoot: (@MainActor () async throws -> SelectedOpenAccess?)? = nil,
        reselectRecentRoot: (@MainActor (RecentWorkspaceStore.OpenError) async throws -> SelectedOpenAccess?)? = nil,
        using read: @MainActor () async throws -> SelectedFolderCatalog?
    ) async {
        guard let request = pendingFolderCatalog, request.id == id, activeFolderReadID == nil else { return }
        switch request.presentation {
        case .sidebarCreate, .sidebarRename, .sidebarTrash: return
        default: break
        }
        activeFolderReadID = id
        defer {
            if activeFolderReadID == id { activeFolderReadID = nil }
            cancelFolderCatalog(id)
        }
        guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
        do {
            func acceptsPickedRoot(_ access: SelectedOpenAccess) -> Bool {
                guard case let .document(tabID) = request.reason else { return true }
                guard let file = workspaceDocumentURL(for: id),
                      SelectedTextCopyWriter.matchesSaveParent(access.url, of: file) else {
                    fileNotice = request.language.title("原稿を含むフォルダと異なるため、原稿だけを開きました。",
                        "Only the file was opened because a different folder was selected.",
                        "えらんだふぉるだがちがうため、げんこうだけをひらきました。")
                    return false
                }
                // Folder listing limits do not invalidate the confirmed parent for this tab.
                selectedOriginalAccess[tabID]?.retainWorkspace(access)
                return true
            }
            var snapshot: SelectedFolderCatalog?
            var newRootAccess: SelectedOpenAccess?
            var pickedRoot = false
            var appendedFolderURL: URL?
            var refreshedChildURL: URL?
            switch request.presentation {
            case .sidebar where chooseSidebarRoot != nil:
                guard let chooseSidebarRoot, let owner = window,
                      let access = try await chooseSidebarRoot(), window === owner,
                      !Task.isCancelled, folderInputIsCommitted,
                      folderCatalogPresentation(for: id) != nil else { return }
                guard acceptsPickedRoot(access) else { return }
                newRootAccess = access
                pickedRoot = true
                snapshot = try await SelectedFolderCatalog.read(from: access.url, includingSubfolders: true)
            case let .sidebarRecent(record):
                guard let store = recentWorkspaceStore, let owner = window, owner.attachedSheet == nil else { return }
                do {
                    (newRootAccess, snapshot) = try await store.read(record)
                } catch let reason as RecentWorkspaceStore.OpenError {
                    if case .launch = request.reason {
                        guard window === owner, !Task.isCancelled, folderCatalogPresentation(for: id) != nil else { return }
                        fileNotice = request.language.title("前回のワークスペースを開けませんでした。フォルダを選び直してください。",
                            "Select the workspace folder again to reopen it.", "ぜんかいのふぉるだをえらびなおしてください。")
                        return
                    }
                    guard let reselectRecentRoot, window === owner, !Task.isCancelled, folderInputIsCommitted,
                          folderCatalogPresentation(for: id) != nil,
                          let access = try await reselectRecentRoot(reason), window === owner, !Task.isCancelled,
                          folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
                    guard acceptsPickedRoot(access) else { return }
                    newRootAccess = access
                    pickedRoot = true
                    snapshot = try await SelectedFolderCatalog.read(from: access.url, includingSubfolders: true)
                }
            case let .sidebarRootRefresh(root) where sidebarRootAccess != nil:
                guard let access = sidebarRootAccess, let window, window.attachedSheet == nil else { return }
                defer { withExtendedLifetime(access) {} }
                snapshot = try await root.catalog.refresh(from: access.url)
            case let .sidebarChild(parent, child):
                if canReuseSidebarFolderAccess, sidebarFolderCatalog?.id == parent.id,
                   let root = sidebarRootAccess, let parentURL = retainedSidebarFolderURL {
                    do {
                        snapshot = try await parent.catalog.readSubfolder(child.id, from: parentURL)
                        appendedFolderURL = parentURL.appendingPathComponent(child.name, isDirectory: true)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // The root grant was retained, but the listed parent changed.
                        // Keep the old recovery path available instead of dead-ending.
                        snapshot = try await read()
                    }
                    guard sidebarRootAccess === root else { return }
                } else {
                    snapshot = try await read()
                }
            case let .sidebarChildRefresh(parent, child):
                if canReuseSidebarFolderAccess, sidebarFolderCatalog?.id == child.id,
                   sidebarFolderTrail.dropLast().last?.id == parent.id,
                   sidebarFolderURLs.count >= 2, let root = sidebarRootAccess {
                    let parentURL = sidebarFolderURLs[sidebarFolderURLs.count - 2]
                    do {
                        let refreshed = try await parent.catalog.refreshSubfolder(child.catalog, from: parentURL)
                        snapshot = refreshed
                        if let name = refreshed.folderName {
                            refreshedChildURL = parentURL.appendingPathComponent(name, isDirectory: true)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        snapshot = try await read()
                    }
                    guard sidebarRootAccess === root else { return }
                } else {
                    snapshot = try await read()
                }
            default:
                snapshot = try await read()
            }
            guard let snapshot, !Task.isCancelled, folderInputIsCommitted,
                  folderCatalogPresentation(for: id) != nil else { return }
            var pickedRecord: RecentWorkspaceStore.Record?
            if pickedRoot, let store = recentWorkspaceStore, let access = newRootAccess {
                pickedRecord = try? await RecentWorkspaceStore.makeRecord(for: access.url, catalog: snapshot, scope: store.scope)
                guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
            }
            // A reauthorization can resume the old tabs only for the same root identity.
            let fingerprint = snapshot.workspaceRootFingerprint
            var completeTabResume = true
            if supportsEditableOriginals, let store = recentWorkspaceStore, let access = newRootAccess,
               let saved = store.loadTabs(rootFingerprint: fingerprint), !saved.tabs.isEmpty {
                if case .sidebarRecent = request.presentation, let owner = window {
                    completeTabResume = try await resumeWorkspaceTabs(saved, root: access, catalog: snapshot,
                                                                      requestID: id, owner: owner, language: request.language)
                } else {
                    completeTabResume = workspaceTabHistoryTarget?.fingerprint == fingerprint
                }
            }
            guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
            if pickedRoot, let store = recentWorkspaceStore {
                store.save(pickedRecord)
                recentWorkspace = pickedRecord
                if pickedRecord == nil {
                    fileNotice = request.language.title("フォルダを開きました。次回はフォルダを選び直してください。",
                                                        "Folder opened. Select it again next time.",
                                                        "ふぉるだをひらきました。つぎはふぉるだをえらびなおしてください。")
                }
            }
            let report = FolderCatalogReport(id: id, catalog: snapshot, language: request.language)
            switch request.presentation {
            case .sheet: folderCatalogReport = report
            case .sidebar, .sidebarRecent:
                if newRootAccess != nil { recentWorkspaceStore?.setRestoresOnLaunch(true) }
                if case .sidebarRecent = request.presentation { hiddenSidePanes.remove(.documents) }
                if case let .document(tabID) = request.reason, let root = newRootAccess, let access = selectedOriginalAccess[tabID] {
                    if !pickedRoot { access.retainWorkspace(root) }
                    hiddenSidePanes.remove(.documents)
                }
                sidebarRootAccess = newRootAccess
                workspaceTabHistoryTarget = completeTabResume ? newRootAccess.map {
                    ($0.url.pathComponents, snapshot.workspaceRootFingerprint)
                } : nil
                sidebarFolderTrail = [report]
                sidebarFolderURLs = newRootAccess.map { [$0.url] } ?? []
            case .sidebarRootRefresh: sidebarFolderTrail = [report]
            case .sidebarChild:
                sidebarFolderTrail.append(report)
                if let appendedFolderURL { sidebarFolderURLs.append(appendedFolderURL) }
            case .sidebarCreate, .sidebarRename, .sidebarTrash: return // Writes have their own handlers.
            case let .sidebarChildRefresh(parent, child):
                guard replaceSidebarChildReport(report, replacing: child, in: parent) else {
                    throw SelectedFolderCatalog.ScanError.selectionChanged
                }
                if let refreshedChildURL, sidebarFolderURLs.count == sidebarFolderTrail.count {
                    sidebarFolderURLs[sidebarFolderURLs.count - 1] = refreshedChildURL
                }
            }
        } catch is CancellationError {
            // Cancellation has no result or failure notice.
        } catch {
            guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
            let language = request.language
            let reason: String = switch error as? SelectedFolderCatalog.ScanError {
            case .changedWhileScanning, .selectionChanged, .entryNotListed:
                language.title("一覧の取得中にフォルダが変わりました。選び直してください。",
                               "The folder changed while listing manuscripts. Select it again.",
                               "いちらんをつくるあいだにふぉるだがかわりました。えらびなおしてください。")
            case .invalidLocation, .accessDenied, nil:
                language.title("リンクを含まないローカルフォルダを選び、アクセス権を確認してください。",
                               "Choose a local folder without links in its path and check your access permissions.",
                               "りんくをとおらずにえらべる、このMacのふぉるだをえらび、よみとるけんげんをかくにんしてください。")
            }
            let prefix = language.title("フォルダの一覧を取得できませんでした。", "Could not list manuscripts in the folder. ",
                                        "ふぉるだのいちらんをつくれませんでした。")
            fileNotice = prefix + reason
        }
    }

    private func replaceSidebarChildReport(
        _ updated: FolderCatalogReport, replacing child: FolderCatalogReport, in parent: FolderCatalogReport
    ) -> Bool {
        guard sidebarFolderCatalog?.id == child.id, sidebarFolderTrail.dropLast().last?.id == parent.id,
              let updatedParent = parent.catalog.updatingSubfolder(child.catalog, with: updated.catalog) else { return false }
        let parentReport = FolderCatalogReport(id: UUID(), catalog: updatedParent, language: parent.language)
        // Updating one child row does not refresh the parent's manuscript entries.
        if sidebarMutationNeedsRefresh.contains(parent.id) { sidebarMutationNeedsRefresh.insert(parentReport.id) }
        sidebarFolderTrail.replaceSubrange((sidebarFolderTrail.count - 2)..., with: [parentReport, updated])
        return true
    }

    static func editorAdmissionNotice(_ rejection: EditorSourceAdmission.Rejection, language: WorkspaceMenuLanguage) -> String {
        switch rejection {
        case .paragraphTooLong:
            language.title("UTF-8換算で1 MiBを超える段落があるため、原稿タブに開けません。元の内容は変更していません。",
                           "This cannot open in a document tab because a paragraph exceeds 1 MiB in UTF-8. The source is unchanged.",
                           "UTF-8で1 MiBをこえるだんらくがあるため、げんこうたぶにひらけません。もとのないようはかえていません。")
        case .tooManyLines:
            language.title("25万行を超えるため、原稿タブに開けません。元の内容は変更していません。",
                           "This cannot open in a document tab because it exceeds 250,000 lines. The source is unchanged.",
                           "25まんぎょうをこえるため、げんこうたぶにひらけません。もとのないようはかえていません。")
        }
    }

    static func editorReplacementLimitNotice(_ rejection: EditorSourceAdmission.Rejection, language: WorkspaceMenuLanguage) -> String {
        switch rejection {
        case .paragraphTooLong:
            language.title("変更後の段落がUTF-8換算で1 MiBを超えるため、反映していません。変更を小さくするか、段落を分けてください。",
                           "The edit was not applied because a paragraph would exceed 1 MiB in UTF-8. Try a smaller change or split the paragraph.",
                           "へんこうごのだんらくがUTF-8で1 MiBをこえるため、はんえいしていません。へんこうをちいさくするか、だんらくをわけてください。")
        case .tooManyLines:
            language.title("変更後に25万行を超えるため、反映していません。変更を小さくするか、原稿を分けてください。",
                           "The edit was not applied because it would exceed 250,000 lines. Try a smaller change or split the document.",
                           "へんこうごに25まんぎょうをこえるため、はんえいしていません。へんこうをちいさくするか、げんこうをわけてください。")
        }
    }

    private func admitSourceToEditor(_ source: String, language: WorkspaceMenuLanguage) -> Bool {
        guard let rejection = EditorSourceAdmission.rejection(for: source) else { return true }
        fileNotice = Self.editorAdmissionNotice(rejection, language: language) + language.title(
            "必要なら、別のエディタで原本を残したまま分割したコピーを作ってください。",
            " If needed, use another editor to split a copy while keeping the original.",
            "ひつようなら、べつのえでぃたでもとをのこしたまま、わけたこぴーをつくってください。"
        )
        return false
    }

    static func readFailure(_ error: Error, language: WorkspaceMenuLanguage = .japanese, fromFolderList: Bool = false) -> String {
        if let imageError = error as? LocalImagePreview.PreparationError {
            return switch imageError {
            case .inputTooLarge: language.title("20 MiB以下の画像を選んでください。", "Choose an image up to 20 MiB.", "20 MiBいかのがぞうをえらんでください。")
            case .dimensionsTooLarge: language.title("画像の寸法が大きすぎます。", "The image dimensions are too large.", "がぞうがおおきすぎます。")
            default: language.title("画像の形式と拡張子を確認してください。", "Check the image format and filename extension.", "がぞうのけいしきとかくちょうしをたしかめてください。")
            }
        }
        return switch error as? SelectedTextFile.ReadError {
        case .tooLarge:
            language.title("10 MiB以下のテキストを選んでください。", "Choose a text file of 10 MiB or less.", "10 MiBまでのてきすとをえらんでください。")
        case .invalidUTF8, .invalidUTF16:
            language.title("文字コードが不正です。UTF-8またはBOM付きUTF-16のテキストを選んでください。",
                           "The file has an invalid encoding. Choose UTF-8 text or UTF-16 text with a BOM.",
                           "もじこーどがただしくありません。UTF-8かBOMつきUTF-16のてきすとをえらんでください。")
        case .invalidLegacyEncoding:
            language.title("指定した文字コードで原稿のバイト列を保ったまま読み込めません。",
                           "The file cannot be read with the selected encoding without losing its original bytes.",
                           "えらんだもじこーどでは、もとのばいとをたもったままよみこめません。")
        case .unsupportedEncoding:
            language.title("対応する文字コードはUTF-8とBOM付きUTF-16です。",
                           "This option supports UTF-8 and UTF-16 with a BOM.",
                           "このひらきかたではUTF-8とBOMつきUTF-16がつかえます。")
        case .unsupportedFileFormat:
            language.title("PDFの形式と判定したため、テキストとしては開けません。",
                           "This file has a PDF header and cannot be opened as plain text.",
                           "PDFのけいしきとわかったため、てきすととしてはひらけません。")
        case .nonTextControls:
            language.title("テキストとして扱えない制御文字が含まれています。",
                           "The file contains control characters that are not supported as text.",
                           "てきすととしてあつかえないせいぎょもじがはいっています。")
        case .changedWhileReading:
            language.title("読み込み中にファイルが更新されました。もう一度選んでください。",
                           "The file changed while it was being read. Select it again.",
                           "よみこみちゅうにふぁいるがかわりました。もういちどえらんでください。")
        case .notDownloaded:
            if fromFolderList {
                language.title("このファイルの本文はまだダウンロードされていません。Finderでこのファイルをダウンロードし、完了したら一覧を取り直して選んでください。",
                               "The file’s contents have not been downloaded. Download this file in Finder, then refresh the folder list and select it again.",
                               "このふぁいるのほんぶんはまだだうんろーどされていません。Finderでこのふぁいるをだうんろーどし、おわったらいちらんをとりなおしてえらんでください。")
            } else {
                language.title("このファイルの本文はまだダウンロードされていません。Finderでこのファイルをダウンロードし、完了したら選び直してください。",
                               "The file’s contents have not been downloaded. Download this file in Finder, then select it again.",
                               "このふぁいるのほんぶんはまだだうんろーどされていません。Finderでこのふぁいるをだうんろーどし、おわったらえらびなおしてください。")
            }
        case .notRegularFile, .invalidLocation:
            language.title("通常のテキストファイルを選んでください。", "Choose a regular text file.", "ふつうのてきすとふぁいるをえらんでください。")
        case .accessDenied, nil:
            language.title("ファイルを読み取れません。リンク先ではなくファイルそのものを選び、アクセス権も確認してください。",
                           "Choose the file itself rather than a link, and check that you have permission to read it.",
                           "りんくではなくふぁいるそのものをえらび、よみとるけんげんがあるかたしかめてください。")
        }
    }
    private enum DocumentSaveRoute {
        case newDestination, original
    }

    /// Editing and recovery do not depend on retaining a write grant. An
    /// unbound original can only be published to a user-selected new name.
    private func documentSaveRoute(for tab: ScratchTabs.Tab) -> DocumentSaveRoute? {
        guard !tab.isReadOnly, unverifiedOriginalSaves[tab.id] == nil else { return nil }
        return tab.originalSaveBaseline != nil && selectedOriginalAccess[tab.id] != nil ? .original : .newDestination
    }

    var canSaveDocument: Bool {
        switch tabs.selectedTab.flatMap({ documentSaveRoute(for: $0) }) {
        case .newDestination: canSaveAs
        case .original: canSaveOriginal
        case nil: false
        }
    }

    private var canSaveNewDraft: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab else { return false }
        return !tab.isReadOnly && tab.originalSaveBaseline == nil
    }

    func requestDocumentSave() {
        switch tabs.selectedTab.flatMap({ documentSaveRoute(for: $0) }) {
        case .newDestination: requestSaveAs()
        case .original: requestOriginalSave()
        case nil: break
        }
    }

    @discardableResult
    func requestFirstSave(followUp: SaveFollowUp = .none) -> UUID? {
        guard canSaveNewDraft, let id = tabs.selectedID, let attempt = tabs.prepareFirstSave(for: id) else { return nil }
        return beginNewFileSave(attempt, followUp: followUp)
    }

    var canSaveAs: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        return unverifiedOriginalSaves[tab.id] == nil
    }

    @discardableResult
    func requestSaveAs() -> UUID? {
        requestSaveAs(followUp: .none)
    }

    @discardableResult
    private func requestSaveAs(followUp: SaveFollowUp) -> UUID? {
        guard canSaveAs, let tab = tabs.selectedTab else { return nil }
        guard tab.originalSaveBaseline != nil else { return requestFirstSave(followUp: followUp) }
        guard let attempt = tabs.prepareFirstSave(for: tab.id, replacingBinding: true) else { return nil }
        return beginNewFileSave(attempt, followUp: followUp)
    }

    private func beginNewFileSave(_ attempt: ScratchTabs.FirstSaveAttempt, followUp: SaveFollowUp) -> UUID {
        firstSaveRequest = FirstSaveRequest(attempt: attempt, language: savedMenuLanguage, followUp: followUp)
        fileNotice = nil
        exitNotice = nil
        return attempt.id
    }

    func prepareFirstSaveDestination(_ id: UUID) -> FirstSaveRequest? {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave,
              !Task.isCancelled, firstSaveTargetMatches(request.attempt) else { return nil }
        return request
    }

    func cancelFirstSave(_ id: UUID) {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave else { return }
        firstSaveRequest = nil
        request.followUp.resolveExit(false)
    }

    func reportSaveFolderMismatch(language: WorkspaceMenuLanguage) {
        fileNotice = Self.saveFolderMismatchMessage(language: language)
    }

    private static func saveFolderMismatchMessage(language: WorkspaceMenuLanguage) -> String {
        language.title("選んだフォルダが保存先と異なるため、保存を中止しました。本文は開いたままです。",
                                            "Saving stopped because a different folder was selected. Your draft is still open.",
                                            "べつのふぉるだがえらばれたため、ほぞんをとめました。げんこうはひらいたままです。")
    }

    func reportFirstSaveSheetDidNotDetach(_ id: UUID) {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave else { return }
        fileNotice = request.language.title("保存画面の終了を確認できなかったため、保存していません。",
                                            "The save panel did not close. Nothing was saved.",
                                            "ほぞんのがめんがとじたことをかくにんできなかったため、ほぞんしていません。")
    }

    private func firstSaveTargetMatches(_ attempt: ScratchTabs.FirstSaveAttempt) -> Bool {
        guard supportsEditableOriginals, canOutputSelectedSource, window?.attachedSheet == nil,
              !tabs.isComposing, !hasNativeMarkedText, let tab = tabs.selectedTab else { return false }
        if unverifiedOriginalSaves[tab.id] != nil { return false }
        return attempt.matchesBinding(of: tab) && tab.document.revision == attempt.revision &&
            SourceEquality.matches(tab.document.source, attempt.source)
    }

    func writeRequestedFirstSave(
        _ id: UUID, to access: SelectedOpenAccess,
        using writer: @MainActor (ScratchTabs.FirstSaveAttempt, URL) async throws -> SelectedTextCopyWriter.FirstSaveReceipt = {
            try await SelectedTextCopyWriter.writeFirstSave($0, to: $1)
        }
    ) async {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave, let recovery else { return }
        let generation = firstSaveWindowGeneration
        let attempt = request.attempt
        let priorAccess = selectedOriginalAccess[attempt.documentID]
        let language = request.language
        isWritingFirstSave = true
        var readyToExit = false
        defer {
            isWritingFirstSave = false
            firstSaveRequest = nil
            request.followUp.resolveExit(readyToExit)
        }
        func requireCurrentTarget() throws {
            try Task.checkCancellation()
            guard firstSaveWindowGeneration == generation, firstSaveRequest?.id == id,
                  selectedOriginalAccess[attempt.documentID] === priorAccess,
                  firstSaveTargetMatches(attempt) else {
                throw CancellationError()
            }
        }
        var usedRestoredSnapshot = false
        do {
            try requireCurrentTarget()
            if let draft = attempt.draft {
                usedRestoredSnapshot = try await recovery.checkpointBeforeOriginalSave(
                    draft, restoredSnapshot: attempt.restoredSnapshot, revalidate: requireCurrentTarget
                )
                try requireCurrentTarget()
            }
        } catch is CancellationError {
            if firstSaveWindowGeneration == generation, !Task.isCancelled {
                fileNotice = language.title("原稿の状態が変わったため、保存していません。",
                                            "The draft changed. Nothing was saved.",
                                            "げんこうのじょうたいがかわったため、ほぞんしていません。")
            }
            return
        } catch {
            if firstSaveWindowGeneration == generation {
                offerCopyAfterCheckpointFailure(id: attempt.documentID, revision: attempt.revision, language: language)
            }
            return
        }
        do {
            // An open tab can still hold a path after its file is moved off disk.
            // Neither first save nor Save As may publish a second original there.
            let destination = access.url.standardizedFileURL.path
            guard !selectedOriginalAccess.values.contains(where: {
                $0.url.standardizedFileURL.path.caseInsensitiveCompare(destination) == .orderedSame
            }) else {
                fileNotice = language.title(
                    "開いているタブの保存先です。別の名前を選んでください。",
                    "An open tab uses this save location. Choose a different name.",
                    "ひらいているたぶのほぞんさきです。べつのなまえをえらんでください。"
                )
                return
            }
            let receipt = try await writer(attempt, access.url)
            guard firstSaveWindowGeneration == generation, firstSaveRequest?.id == id,
                  selectedOriginalAccess[attempt.documentID] === priorAccess else { return }
            let matchesReceipt = receipt.attemptID == attempt.id &&
                receipt.destination.absoluteString.utf8.elementsEqual(access.url.absoluteString.utf8)
            if matchesReceipt, case .unverifiedAfterPublication = receipt.outcome {
                fileNotice = language.title(
                    "新しいファイルの保存結果を確認できません。選んだ場所にファイルが残っている場合があります。原稿とタブの保存先はそのままです。",
                    "Could not verify the new file. A file may already exist at the selected destination. The draft and its save location are unchanged.",
                    "あたらしいふぁいるのほぞんけっかをかくにんできません。えらんだばしょにふぁいるがのこっているばあいがあります。げんこうとたぶのほぞんさきはそのままです。"
                )
                return
            }
            guard attempt.priorOriginal == nil || tabs.selectedID == attempt.documentID,
                  matchesReceipt, case let .saved(saved) = receipt.outcome,
                  tabs.recordFirstSave(attempt, receipt: receipt) else {
                fileNotice = language.title("新しいファイルの保存結果を確認できません。原稿とタブの保存先は変更していません。選んだ場所を確認してください。",
                                            "Could not verify the new file. The draft and its save location are unchanged. Check the selected destination.",
                                            "あたらしいふぁいるをかくにんできません。げんこうとたぶのほぞんさきはかえていません。えらんだばしょをかくにんしてください。")
                return
            }
            selectedOriginalAccess[attempt.documentID] = access
            originalAccessNeedsReselection.remove(attempt.documentID)
            if displayedWorkspaceImage?.target.revision.documentID == attempt.documentID ||
                insertedWorkspaceImage?.revision.documentID == attempt.documentID { discardWorkspaceImage() }
            copyWrittenRevisions[attempt.documentID] = nil
            if attempt.priorOriginal != nil {
                originalSaveConflicts[attempt.documentID] = nil
                paneComparisonReport = nil
            }
            let cleanupFailed: Bool
            if let draft = attempt.draft {
                do {
                    try await recovery.removeSavedCheckpoint(draft, usedRestoredSnapshot: usedRestoredSnapshot)
                    cleanupFailed = false
                } catch {
                    cleanupFailed = true
                }
            } else {
                cleanupFailed = false
            }
            guard firstSaveWindowGeneration == generation,
                  selectedOriginalAccess[attempt.documentID] === access else { return }
            let listRefreshFailed = await refreshSidebarAfterSave(of: saved, at: access.url)
            guard firstSaveWindowGeneration == generation, selectedOriginalAccess[attempt.documentID] === access,
                  let tab = tabs.selectedTab, tab.id == attempt.documentID else { return }
            let laterInput = tabs.recoveryDraft(for: attempt.documentID) != nil || tabs.isComposing || hasNativeMarkedText
            var message = laterInput
                ? language.title("新しいファイルに保存しました。その後の入力は未保存です。",
                                 "Saved to a new file. Later input has not been saved.",
                                 "あたらしいふぁいるにほぞんしました。そのあとのにゅうりょくはまだほぞんしていません。")
                : language.title("新しいファイルに保存しました。", "Saved to a new file.", "あたらしいふぁいるにほぞんしました。")
            if attempt.priorOriginal != nil {
                message += language.title(" 次の保存から新しいファイルを使います。",
                                          " Future saves from this tab use the new file.",
                                          " つぎからはあたらしいふぁいるにほぞんします。")
            }
            if cleanupFailed {
                message += language.title(" 保存した版の復旧記録が残っている場合があります。",
                                          " A recovery copy of the saved version may remain.",
                                          " ほぞんしたばんのふっきゅうきろくがのこっているばあいがあります。")
            }
            if listRefreshFailed { message += Self.sidebarSaveRefreshWarning(language) }
            readyToExit = finishDocumentSave(tab: tab, savedRevision: attempt.revision, followUp: request.followUp,
                                             cleanupFailed: cleanupFailed, message: message, language: language)
        } catch is CancellationError {
            // Cancellation from the writer is only a pre-publication result.
        } catch {
            guard firstSaveWindowGeneration == generation else { return }
            fileNotice = language.title("原稿を保存できませんでした。", "Could not save the draft. ", "げんこうをほぞんできませんでした。")
                + Self.copyWriteFailure(error, language: language)
        }
    }

    private func finishDocumentSave(tab: ScratchTabs.Tab, savedRevision: UInt64, followUp: SaveFollowUp,
                                    cleanupFailed: Bool, message: String, language: WorkspaceMenuLanguage) -> Bool {
        // The writer and recovery cleanup both suspend. A receipt for an older
        // revision cannot authorize closing, even if that revision was saved.
        let mayClose = !cleanupFailed && !Task.isCancelled && window?.attachedSheet == nil &&
            !hasUnconfirmedAssistEdit && !tabs.isComposing && !hasNativeMarkedText &&
            tabs.selectedID == tab.id && tab.document.revision == savedRevision && !tab.isDirty
        let notice: String
        switch followUp {
        case .none:
            notice = message
        case .closeTab:
            if mayClose, case .closed = tabs.requestCloseSelected() {
                fileNotice = language.title("保存してタブを閉じました。", "Saved and closed the tab.", "ほぞんしてたぶをとじました。")
                return false
            }
            notice = message + language.title(" タブは開いたままです。", " The tab is still open.", " たぶはひらいたままです。")
        case .finishExit:
            // This is a receipt for this draft only. The batch checks the other tabs.
            if mayClose {
                currentFileNotice = .originalSaved(documentID: tab.id, revision: tab.document.revision, message: message)
                return true
            }
            notice = message + language.title(" ウィンドウは開いたままです。", " The window is still open.", " うぃんどうはひらいたままです。")
        }
        currentFileNotice = .originalSaved(documentID: tab.id, revision: tab.document.revision, message: notice)
        return false
    }

    /// Publishing changes the listed directory's version, whether the document
    /// was opened from the sidebar or selected separately. Use the existing
    /// workspace selection for this list, not the file's own grant.
    private func refreshSidebarAfterSave(of saved: SelectedTextFile, at destination: URL) async -> Bool {
        guard let access = retainedSidebarFolderAccess(), let report = sidebarFolderCatalog,
              report.catalog.identifiesParent(of: saved),
              destination.deletingLastPathComponent().path(percentEncoded: false).utf8
                  .elementsEqual(access.url.path(percentEncoded: false).utf8) else { return false }
        defer { withExtendedLifetime(access) {} }
        let owner = window
        let catalog = try? await report.catalog.refresh(from: access.url)
        guard !Task.isCancelled, window === owner, sidebarFolderCatalog?.id == report.id else { return false }
        guard let catalog else { return true }
        return !installRefreshedSidebar(catalog, replacing: report)
    }

    @discardableResult
    private func installRefreshedSidebar(_ catalog: SelectedFolderCatalog, replacing report: FolderCatalogReport) -> Bool {
        let updated = FolderCatalogReport(id: UUID(), catalog: catalog, language: report.language)
        if let parent = sidebarFolderTrail.dropLast().last {
            return replaceSidebarChildReport(updated, replacing: report, in: parent)
        }
        sidebarFolderTrail = [updated]
        return true
    }

    private static func sidebarSaveRefreshWarning(_ language: WorkspaceMenuLanguage) -> String {
        language.title(" 一覧は更新できませんでした。左ペインで一覧を更新してください。",
                       " The folder list could not be refreshed. Refresh it in the sidebar.",
                       " いちらんをこうしんできませんでした。ひだりがわでいちらんをこうしんしてください。")
    }

    var canSaveOriginal: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab, selectedOriginalAccess[tab.id] != nil,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return tabs.recoveryDraft(for: tab.id) != nil
    }

    /// A history association is ancillary to the already confirmed save. In particular it
    /// cannot change whether saving, recovery cleanup, or the pending exit succeeded.
    private func carryForwardSavedVersionHistory(_ receipt: OriginalFileWriter.Receipt,
                                                 attempt: ScratchTabs.OriginalSaveAttempt, original: URL) async -> Bool {
        guard let store = savedVersionHistoryStore, case .saved(let saved) = receipt.outcome,
              let transition = receipt.historyTransition else { return false }
        do {
            // Reject receipts produced for a different path, even if its inode matched the attempt.
            let previous = try SavedVersionHistory.DocumentKey(exactFileURL: original, version: attempt.baseline.version)
            let current = try SavedVersionHistory.DocumentKey(exactFileURL: original, version: saved.version)
            guard previous == transition.previous, current == transition.current else { return true }
            _ = try await store.carryForward(transition)
            _ = try await store.automaticArchive.carryForward(transition)
            return false
        } catch {
            return true
        }
    }

    private static func originalSaveRefusalNotice(_ failure: OriginalFileWriter.SaveError, hasObservedParent: Bool,
                                                  language: WorkspaceMenuLanguage) -> String {
        let copySuggestion = language.title(
            "編集内容は残っています。「コピーを保存…」で別のファイルに残せます。",
            " Your edits are still open. Use “Save a Copy…” to keep them in a separate file.",
            "へんしゅうはのこっています。「こぴーをほぞん…」でべつのふぁいるにのこせます。"
        )
        switch failure {
        case .selectionAccessDenied:
            let message = hasObservedParent
                ? language.title(
                    "原本にアクセスできなかったため、保存していません。原本を開き直してアクセスを取り直すか、別の名前で保存してください。",
                    "The original was not saved because access was denied. Open the original again to renew access, or save under a new name.",
                    "もとのふぁいるにあくせすできず、ほぞんしていません。もとのふぁいるをひらきなおすか、べつのなまえでほぞんしてください。"
                )
                : language.title(
                    "原本にアクセスできなかったため、保存していません。アクセスを確認して再試行するか、別の名前で保存してください。",
                    "The original was not saved because access was denied. Check access before trying again, or save under a new name.",
                    "もとのふぁいるにあくせすできず、ほぞんしていません。けんげんをたしかめてやりなおすか、べつのなまえでほぞんしてください。"
                )
            return message + " [S01]"
        case .accessDenied:
            return language.title(
                "この保存先では原本に安全に書き込めなかったため、保存しませんでした。",
                "The original could not be saved safely at this location.",
                "このほぞんさきではもとのふぁいるにあんぜんにかきこめなかったため、ほぞんしませんでした。"
            ) + copySuggestion + " [S02]"
        case .coordinationFailed:
            return language.title(
                "原本への書き込みを調整できなかったため、保存しませんでした。",
                "Could not coordinate writing to the original, so it was not saved.",
                "もとのふぁいるへのかきこみをちょうせいできなかったため、ほぞんしませんでした。"
            ) + copySuggestion + " [S03]"
        case .unsupportedMetadata(.changing):
            return language.title(
                "保存中に原本の属性が変わりました。少し待ってから、もう一度⌘Sで保存してください。",
                "The file’s metadata changed during saving. Wait a moment, then press ⌘S again.",
                "ほぞんちゅうに、ふぁいるのじょうほうがかわりました。すこしまってから、もういちど⌘Sでほぞんしてください。"
            ) + " [S04/changing]"
        case .unsupportedMetadata(let issue):
            return language.title(
                "原本の属性やアクセス権を保てないため、保存を止めました。編集中の本文は別名で保存できます。",
                "Saving stopped because the original file’s metadata or permissions could not be preserved. Use Save As to keep your edits in a new file.",
                "もとのふぁいるのじょうほうをたもてないため、ほぞんをとめました。かきかけのぶんはべつめいでほぞんできます。"
            ) + " [S04/\(issue.rawValue)]"
        case .replacementFailed:
            return language.title(
                "原本を置き換えられなかったため、保存しませんでした。",
                "Could not replace the original, so it was not saved.",
                "もとのふぁいるをおきかえられなかったため、ほぞんしませんでした。"
            ) + copySuggestion + " [S05]"
        case .parentAccessDenied:
            return language.title(
                "原本に保存するには、そのフォルダへのアクセスを許可してください。「コピーを保存…」も選べます。",
                "Allow access to the folder to save this original. You can also choose Save a Copy.",
                "もとのふぁいるにほぞんするには、ふぉるだのきょかがひつようです。「こぴーをほぞん…」もえらべます。"
            ) + " [S06]"
        case .materializationUnavailable:
            return language.title(
                "Mac上で原本を確認できなかったため、保存しませんでした。クラウド上の未取得ファイルなら、Finderで原本のダウンロードを完了してから、もう一度保存してください。",
                "The original was not saved because it could not be checked on this Mac. If it’s a cloud file that hasn’t been downloaded, download it in Finder, then try saving again.",
                "Macでもとのふぁいるをたしかめられず、ほぞんしませんでした。くらうどからまだとっていないふぁいるなら、Finderでだうんろーどがおわってから、もういちどほぞんしてください。"
            ) + copySuggestion + " [S07]"
        }
    }

    @discardableResult
    func requestOriginalSave(
        followUp: SaveFollowUp = .none,
        write: @escaping @MainActor (ScratchTabs.OriginalSaveAttempt, URL) async throws -> OriginalFileWriter.Receipt = {
            try await OriginalFileWriter.save($0, at: $1)
        }
    ) -> Task<Void, Never>? {
        guard canSaveOriginal, let recovery, let id = tabs.selectedID, let access = selectedOriginalAccess[id],
              let attempt = tabs.prepareOriginalSave(for: id) else { return nil }
        let owner = window
        let language = savedMenuLanguage
        // Reserve on the command's turn, before any other action can start or close this tab.
        originalSaveAttemptID = attempt.id
        canCancelOriginalSave = true
        fileNotice = nil
        exitNotice = nil
        let task = Task {
            var readyToExit = false
            defer {
                originalSaveTask = nil
                canCancelOriginalSave = false
                originalSaveAttemptID = nil
                followUp.resolveExit(readyToExit)
            }
            @MainActor func requireCurrentTarget() throws {
                try Task.checkCancellation()
                guard originalSaveAttemptID == attempt.id, window === owner, window?.attachedSheet == nil,
                      tabs.selectedID == id, selectedOriginalAccess[id] === access, canOutputSelectedSource,
                      !tabs.isComposing, !hasNativeMarkedText, tabs.recoveryDraft(for: id) == attempt.draft else {
                    throw CancellationError()
                }
            }
            do {
                try await recovery.checkpointBeforeOriginalSave(attempt.draft, revalidate: requireCurrentTarget)
                try requireCurrentTarget()
            } catch is CancellationError {
                if window === owner {
                    fileNotice = language.title("原稿の状態が変わったか、中止されたため、原本は保存していません。",
                                                "Original not saved because the draft changed or the save was cancelled.",
                                                "げんこうがかわったか、ちゅうしされたため、もとのふぁいるはほぞんしていません。")
                }
                return
            } catch {
                if window === owner {
                    offerCopyAfterCheckpointFailure(id: id, revision: attempt.draft.revision, language: language)
                }
                return
            }
            // Cancellation is offered during recovery preparation only. A replacement may
            // already have committed by the time the writer returns.
            canCancelOriginalSave = false
            originalAccessNeedsReselection.remove(id)
            do {
                // The same selection is held through the actual writer, even if the window detaches.
                let receipt = try await write(attempt, access.url)
                guard window === owner, originalSaveAttemptID == attempt.id,
                      selectedOriginalAccess[id] === access else { return }
                guard receipt.attemptID == attempt.id else {
                    fileNotice = language.title("保存結果を確認できません。原本の版を比較してください。",
                                                "Could not confirm the save result. Compare the original versions.",
                                                "ほぞんけっかをかくにんできません。もとのふぁいるとくらべてください。")
                    return
                }
                let accepted = tabs.recordOriginalSave(attempt, receipt: receipt)
                switch receipt.outcome {
                case .saved, .unchanged:
                    if !accepted {
                        fileNotice = language.title("保存後の状態を確認できません。原本の版を比較してください。",
                                                    "Could not confirm the state after saving. Compare the original versions.",
                                                    "ほぞんごのじょうたいをかくにんできません。もとのふぁいるとくらべてください。")
                    } else {
                        originalSaveConflicts[id] = nil
                        // The original is already verified. Recovery cleanup must not turn
                        // that success into a save failure or affect any later edit.
                        let cleanupFailed: Bool
                        do {
                            try await recovery.removeSavedCheckpoint(attempt.draft)
                            cleanupFailed = false
                        } catch {
                            cleanupFailed = true
                        }
                        guard window === owner, selectedOriginalAccess[id] === access else { return }
                        let historyCarryFailed = await carryForwardSavedVersionHistory(receipt, attempt: attempt, original: access.url)
                        guard window === owner, selectedOriginalAccess[id] === access else { return }
                        let listRefreshFailed: Bool
                        if case let .saved(saved) = receipt.outcome {
                            listRefreshFailed = await refreshSidebarAfterSave(of: saved, at: access.url)
                        } else {
                            listRefreshFailed = false
                        }
                        guard window === owner, selectedOriginalAccess[id] === access,
                              let tab = tabs.selectedTab, tab.id == id else { return }
                        let laterInput = tabs.recoveryDraft(for: id) != nil || tabs.isComposing || hasNativeMarkedText
                        var message = laterInput
                            ? language.title("保存を始めた時点の版を原本に保存しました。その後の入力は未保存です。",
                                             "Saved the version from when the save began. Later input has not been saved.",
                                             "ほぞんをはじめたときのばんをほぞんしました。そのあとのにゅうりょくはまだほぞんしていません。")
                            : language.title("原本に保存しました。", "Saved to the original.", "もとのふぁいるにほぞんしました。")
                        if cleanupFailed {
                            message += language.title(" 保存した版の復旧記録が残っている場合があります。",
                                                      " A recovery copy of the saved version may remain.",
                                                      " ほぞんしたばんのふっきゅうきろくがのこっているばあいがあります。")
                        }
                        if historyCarryFailed {
                            message += language.title(" 保存版履歴を新しい原本に引き継げませんでした。既存の履歴は削除していません。",
                                                      " The saved-version history could not be carried forward. Existing history was not deleted.",
                                                      " ほぞんばんのりれきをあたらしいもとのふぁいるにひきつげませんでした。いままでのりれきはけしていません。")
                        }
                        if listRefreshFailed { message += Self.sidebarSaveRefreshWarning(language) }
                        readyToExit = finishDocumentSave(tab: tab, savedRevision: attempt.draft.revision, followUp: followUp,
                                                         cleanupFailed: cleanupFailed, message: message, language: language)
                    }
                case .conflict:
                    originalSaveConflicts[id] = OriginalSaveConflict(id: attempt.id, language: language)
                case .unverifiedAfterReplacement(let directory):
                    originalSaveConflicts[id] = nil
                    let name = directory.lastPathComponent
                    let message = language.title(
                        "置き換え後の原本を確認できないため、このタブからの原本保存を停止しました。原本と同じフォルダの「\(name)」に置き換え前のファイルが残っている場合があります。原本の版を比較してください。手元の編集は「コピーを保存…」で別ファイルに残せます。",
                        "Could not verify the original after replacement. Saving to it from this tab is disabled. The folder “\(name)” next to the original may contain the displaced file. Compare the original versions. Use Save a Copy to keep your edits in a separate file.",
                        "おきかえごのもとのふぁいるをかくにんできないため、このたぶからのもとのふぁいるへのほぞんをとめました。もとのふぁいるとおなじふぉるだの「\(name)」におきかえまえのふぁいるがのこっているばあいがあります。もとのふぁいるとくらべてください。てがもとのへんしゅうは「こぴーをほぞん…」でべつのふぁいるにのこせます。"
                    )
                    unverifiedOriginalSaves[id] = OriginalSaveWarning(id: attempt.id, language: language, message: message)
                }
            } catch {
                guard window === owner, originalSaveAttemptID == attempt.id,
                      selectedOriginalAccess[id] === access else { return }
                if let reported = error as? OriginalFileWriter.SaveError {
                    let failure: OriginalFileWriter.SaveError = reported == .parentAccessDenied && access.hasFolderSelection
                        ? .accessDenied : reported
                    let hasObservedParent = attempt.baseline.hasObservedParent
                    if failure == .selectionAccessDenied, hasObservedParent {
                        originalAccessNeedsReselection.insert(id)
                    }
                    let message = Self.originalSaveRefusalNotice(failure, hasObservedParent: hasObservedParent,
                                                                 language: language)
                    let action: OriginalSaveFollowUpNotice.Action? = switch failure {
                    case .materializationUnavailable: .finder
                    case .parentAccessDenied: .copy
                    case .unsupportedMetadata: .saveAs
                    case .accessDenied where reported == .parentAccessDenied: .saveAs
                    default: nil
                    }
                    if let action {
                        let notice = OriginalSaveFollowUpNotice(action: action, id: attempt.id, language: language, documentID: id,
                            revision: attempt.draft.revision, accessID: ObjectIdentifier(access), message: message)
                        if matchingOriginalSaveAccess(for: notice) != nil {
                            currentFileNotice = .originalSaveFollowUp(notice)
                        }
                    } else {
                        fileNotice = message
                    }
                } else if error as? SelectedTextCopyWriter.WriteError == .accessDenied {
                    fileNotice = Self.originalSaveRefusalNotice(.accessDenied, hasObservedParent: attempt.baseline.hasObservedParent,
                                                                language: language)
                } else if case .legacyJapanese = attempt.baseline.format.encoding,
                   error as? SelectedTextCopyWriter.WriteError == .invalidText {
                    let encoding = attempt.baseline.format.encoding.displayName(in: language)
                    fileNotice = language.title(
                        "\(encoding)で表せない文字、またはテキストとして扱えない文字があるため、原本に保存しませんでした。編集内容は残っています。必要なら文字コードを指定してUTF-8のコピーを保存してください。",
                        "The original was not saved because the draft contains characters that cannot be represented in \(encoding) or are not supported as text. Your edits are still open. If needed, choose UTF-8 when saving a copy.",
                        "\(encoding)であらわせないもじか、てきすととしてあつかえないもじがあるため、もとのふぁいるにほぞんしませんでした。へんしゅうはのこっています。ひつようなら UTF-8 をえらんでこぴーをほぞんしてください。"
                    )
                } else if error as? SelectedTextCopyWriter.WriteError == .unsupportedFileFormat {
                    fileNotice = language.title("原本に保存しませんでした。", "The original was not saved. ", "もとのふぁいるにほぞんしませんでした。")
                        + Self.copyWriteFailure(error, language: language)
                } else {
                    fileNotice = language.title("原本に保存できませんでした。編集内容は残っています。",
                                                "Could not save to the original. Your edits are still open.",
                                                "もとのふぁいるにほぞんできませんでした。へんしゅうしたないようはのこっています。")
                }
            }
        }
        originalSaveTask = task
        return task
    }

    var canMakeEditableCopy: Bool { canAddTab && tabs.selectedTab?.isReadOnly == true }
    var canSaveCopy: Bool {
        canOutputSelectedSource && !isBusy && !tabs.isComposing && !hasNativeMarkedText &&
            window?.attachedSheet == nil && tabs.selectedTab?.isReadOnly == false
    }

    func makeEditableCopy() {
        guard canMakeEditableCopy, let id = tabs.makeEditableCopyOfSelection() else { return }
        if let draft = tabs.recoveryDraft(for: id) { recovery?.enqueue(draft) }
        fileNotice = nil
    }

    enum CopySaveStatus {
        case currentRevision, earlierRevision
    }

    var selectedCopySaveStatus: CopySaveStatus? {
        guard canOutputSelectedSource, saveCopyRequest == nil, !tabs.isComposing, !hasNativeMarkedText, !isDiscarding,
              let tab = tabs.selectedTab, let written = copyWrittenRevisions[tab.id] else { return nil }
        return tab.document.revision == written ? .currentRevision : .earlierRevision
    }

    func requestSaveCopy(encoding: SelectedTextFile.Encoding? = nil) {
        guard canSaveCopy, let selected = tabs.selectedTab else { return }
        exitNotice = nil
        fileNotice = nil
        saveCopyRequest = SaveCopyRequest(documentID: selected.id, basis: .document(revision: selected.document.revision),
                                          source: selected.document.source,
                                          encoding: encoding ?? selected.originalSaveBaseline?.format.encoding ?? selected.copyOrigin?.format.encoding ?? .utf8,
                                          language: savedMenuLanguage)
    }

    private func canReadAssistRescueSource(_ commit: AssistCommit) -> Bool {
        !commit.isApplying && tabs.tabs.contains(where: { $0.id == commit.documentID }) &&
            !tabs.isComposing && !hasNativeMarkedText && !commit.editor.hasMarkedText()
    }

    /// A successful copy is evidence of publication, not permission to close or proof of the current file contents.
    func currentAssistRescueReceiptID() -> UUID? {
        guard !isBusy, window?.attachedSheet == nil, let commit = assistCommit,
              let receipt = commit.rescueReceipt, canReadAssistRescueSource(commit),
              SourceEquality.matches(commit.editor.string, receipt.source) else { return nil }
        return receipt.id
    }

    @discardableResult
    func completeAssistRescueCloseConfirmation(_ receiptID: UUID, approved: Bool) -> Bool {
        approved && closeAfterAssistRescue(receiptID)
    }

    /// Call only after the user confirms closing the tab for this particular rescue copy.
    /// This closes the divergent editing surface, rather than unlocking it for normal editing.
    @discardableResult
    func closeAfterAssistRescue(_ receiptID: UUID) -> Bool {
        guard currentAssistRescueReceiptID() == receiptID, let commit = assistCommit,
              let receipt = commit.rescueReceipt else {
            exitNotice = "救出後に原稿の状態が変わったため、タブは閉じていません。"
            return false
        }
        if let draft = tabs.recoveryDraft(for: commit.documentID),
           !SourceEquality.matches(draft.source, receipt.source),
           recoveryUnavailable || recovery?.hasCheckpointed(draft) != true {
            exitNotice = "救出した本文と別の確定版をまだ退避できていないため、原稿は閉じていません。"
            return false
        }
        // On the main actor with no suspension: keep the checkpoint and consume the lock only on close.
        guard tabs.closeAfterRescue(commit.documentID) else { return false }
        assistCommit = nil
        exitNotice = nil
        return true
    }

    /// A deliberate rescue saves the retained editor, not an unverified model revision.
    func requestAssistRescueCopy() {
        guard !isBusy, window?.attachedSheet == nil,
              let commit = assistCommit, canReadAssistRescueSource(commit) else { return }
        exitNotice = nil
        fileNotice = nil
        // A separate BOM preserves a leading U+FEFF as part of the rescued body.
        saveCopyRequest = SaveCopyRequest(documentID: commit.documentID, basis: .assistRescue(commitID: commit.id),
                                          source: commit.editor.string, encoding: .utf8BOM, language: .japanese)
    }

    func prepareSaveCopyDestination(_ requestID: UUID) -> Bool {
        guard let request = saveCopyRequest, request.id == requestID, !isWritingCopy, !Task.isCancelled else { return false }
        return validateSaveCopySource(request)
    }

    func cancelSaveCopy(_ requestID: UUID) {
        guard saveCopyRequest?.id == requestID, !isWritingCopy else { return }
        saveCopyRequest = nil
    }

    func writeRequestedCopy(
        _ requestID: UUID, to destination: URL,
        using writer: @Sendable (String, SelectedTextFile.Encoding, URL) async throws -> Void = SelectedTextCopyWriter.write
    ) async {
        guard let request = saveCopyRequest, request.id == requestID, !isWritingCopy else { return }
        defer { isWritingCopy = false; saveCopyRequest = nil }
        guard !Task.isCancelled, validateSaveCopySource(request) else { return }
        isWritingCopy = true
        do {
            try await writer(request.source, request.encoding, destination)
            // A successful return means the new file was published. Rescue does not certify a model revision.
            switch request.basis {
            case .document(let revision):
                if tabs.tabs.contains(where: { $0.id == request.documentID }) {
                    copyWrittenRevisions[request.documentID] = revision
                }
            case .assistRescue(let commitID):
                // Writing suspends; do not attach proof of this copy to a different adoption.
                if assistCommit?.id == commitID {
                    assistCommit?.rescueReceipt = AssistRescueReceipt(id: request.id, source: request.source)
                }
                fileNotice = "救出用のコピーを保存しました。元の原稿と復旧記録は変更していません。"
            }
        } catch is CancellationError {
            // The writer only reports cancellation before publishing the new file.
        } catch {
            let language = request.language
            if case .legacyJapanese = request.encoding, error as? SelectedTextCopyWriter.WriteError == .invalidText {
                let encoding = request.encoding.displayName(in: language)
                fileNotice = language.title(
                    "\(encoding)で表せない文字、またはテキストとして扱えない文字が含まれています。原稿は変更していません。",
                    "The draft contains characters that cannot be represented in \(encoding) or are not supported as text. The draft is unchanged.",
                    "\(encoding)であらわせないもじか、てきすととしてあつかえないもじがあります。げんこうはそのままです。"
                )
            } else {
                let prefix = language.title("コピーを保存できませんでした。", "Could not save a copy. ", "こぴーをほぞんできませんでした。")
                fileNotice = prefix + Self.copyWriteFailure(error, language: language)
            }
        }
    }

    private func validateSaveCopySource(_ request: SaveCopyRequest) -> Bool {
        switch request.basis {
        case .assistRescue(let commitID):
            guard let commit = assistCommit, commit.id == commitID, canReadAssistRescueSource(commit),
                  SourceEquality.matches(commit.editor.string, request.source) else {
                fileNotice = "救出する本文の状態が変わったため、保存していません。もう一度お試しください。"
                return false
            }
            return true
        case .document(let revision):
            return validateDocumentCopy(request, revision: revision)
        }
    }

    private func validateDocumentCopy(_ request: SaveCopyRequest, revision: UInt64) -> Bool {
        guard assistCommit?.documentID != request.documentID else {
            fileNotice = request.language.title(
                "候補を反映した本文をまだ確認できないため、コピーを保存していません。",
                "No copy was saved because the text after applying the suggestion is not yet confirmed.",
                "ていあんをはんえいしたほんぶんをまだかくにんできないため、こぴーはほぞんしていません。"
            )
            return false
        }
        guard !tabs.isComposing, !hasNativeMarkedText else {
            fileNotice = request.language.title(
                "変換を確定またはキャンセルしてから、もう一度コピーを保存してください。",
                "Confirm or cancel text composition, then try saving a copy again.",
                "へんかんをかくていするか、とりけしてから、もういちどこぴーをほぞんしてください。"
            )
            return false
        }
        guard let selected = tabs.selectedTab, selected.id == request.documentID,
              selected.document.revision == revision else {
            fileNotice = request.language.title(
                "原稿が変わったため、コピーを保存していません。もう一度お試しください。",
                "The draft changed, so no copy was saved. Please try again.",
                "げんこうがかわったため、こぴーはほぞんしていません。もういちどおためしください。"
            )
            return false
        }
        return true
    }

    private static func copyWriteFailure(_ error: Error, language: WorkspaceMenuLanguage = .japanese) -> String {
        switch error as? SelectedTextCopyWriter.WriteError {
        case .alreadyExists:
            language.title("同じ名前の項目が既にあります。別の名前を選んでください。",
                           "An item with that name already exists. Choose a different name.",
                           "おなじなまえのものがすでにあります。べつのなまえをえらんでください。")
        case .tooLarge:
            language.title("保存時の文字コードで、BOMを含めて10 MiB以下の原稿だけ保存できます。",
                           "The draft must be 10 MiB or less in the selected encoding, including the BOM.",
                           "ほぞんするもじこーどで、BOMもふくめて10 MiBまでのげんこうをほぞんできます。")
        case .invalidText:
            language.title("テキストとして扱えない文字が含まれています。",
                           "The draft contains characters that are not supported as text.",
                           "てきすととしてあつかえないもじがあります。")
        case .unsupportedFileFormat:
            language.title("保存するとPDFの先頭行と区別できないため、テキストとして保存できません。編集内容は残っています。",
                           "The resulting bytes would start with a PDF header and could not be reopened as plain text. Your edits are still open.",
                           "ほぞんするとPDFのさいしょのぎょうとみわけられないため、てきすととしてほぞんできません。へんしゅうしたないようはのこっています。")
        case .ambiguousLeadingBOM:
            language.title("先頭の不可視文字（U+FEFF）がBOMと区別できないため、BOMなしのUTF-8では保存できません。原稿は変更していません。",
                           "The leading invisible character (U+FEFF) would be read as a BOM, so the draft cannot be saved as UTF-8 without a BOM. The draft is unchanged.",
                           "さいしょのめにみえないもじ（U+FEFF）がBOMとみわけられないため、BOMなしのUTF-8ではほぞんできません。げんこうはそのままです。")
        case .invalidLocation:
            language.title("ローカルの保存先を選んでください。", "Choose a location on this Mac.", "このMacにあるほぞんさきをえらんでください。")
        default:
            language.title("リンクを含まず、自分だけが書き込めるローカルフォルダを選んでください。",
                           "Choose a local folder with no links in its path, where only you can write.",
                           "ほぞんさきまでにりんくがなく、じぶんだけがかきこめる、このMacのふぉるだをえらんでください。")
        }
    }

    var completedExport: CompletedExport? {
        guard case .completedExport(let export) = currentFileNotice else { return nil }
        return export
    }

    var canRevealExport: Bool { completedExport != nil && exitNotice == nil && canStartPresentationAction }

    func revealExport(_ id: UUID, selectInFinder: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        guard canRevealExport, let export = completedExport, export.id == id else { return }
        // This is an explicit Finder selection, not a request to open or run the file.
        selectInFinder(export.destination)
    }

    func hasWorkspaceFigureForExport(for revision: MarkdownPreviewRevision) -> Bool {
        guard let displayed = displayedWorkspaceImage, displayed.target.revision == revision else { return false }
        return matchesWorkspaceImage(displayed.target)
    }

    func canExportWorkspaceFigure(for revision: MarkdownPreviewRevision) -> Bool {
        guard canExport, let window, window.isKeyWindow, window.isVisible else { return false }
        return hasWorkspaceFigureForExport(for: revision)
    }

    func requestWorkspaceFigureExport(_ format: ExportFormat, for revision: MarkdownPreviewRevision) {
        guard canExportWorkspaceFigure(for: revision), let displayed = displayedWorkspaceImage else { return }
        requestExport(format, workspaceFigureTargetID: displayed.target.id)
    }

    func requestExport(_ format: ExportFormat) {
        let includesImages = appearanceStore != nil && writingOptions.embedImages
        let target = includesImages ? displayedWorkspaceImage?.target : nil
        requestExport(format, workspaceFigureTargetID: target.flatMap { matchesWorkspaceImage($0) ? $0.id : nil },
                      includesManuscriptImages: includesImages)
    }

    private func requestExport(_ format: ExportFormat, workspaceFigureTargetID: UUID?, includesManuscriptImages: Bool = false) {
        guard canExport, let selected = tabs.selectedTab else { return }
        exitNotice = nil
        let language = savedMenuLanguage
        let source = selected.document.source
        let limit = MarkdownPreview.exportInputByteLimit
        // Only check the bounded input size on the UI path. Structure and output
        // size still require rendering, and remain checked before publication.
        guard source.utf8.prefix(limit + 1).count <= limit else {
            fileNotice = format.failure(format.inputLimitMessage(language: language), language: language)
            return
        }
        fileNotice = nil
        exportRequest = ExportRequest(format: format, language: language, input: .document(
            id: selected.id, revision: selected.document.revision, source: source
        ), phase: format == .epub ? .waitingForMetadata : .picking, workspaceFigureTargetID: workspaceFigureTargetID,
           includesManuscriptImages: includesManuscriptImages)
    }

    var epubMetadataRequestID: UUID? {
        guard let request = exportRequest, request.phase == .waitingForMetadata else { return nil }
        return request.id
    }

    var exportPickerID: UUID? {
        guard let request = exportRequest else { return nil }
        switch request.phase {
        case .waitingForBookMetadata, .waitingForMetadata, .waitingForDestination: return nil
        case .picking, .rendering, .cancelled, .writing: return request.id
        }
    }

    func startBookExportMetadata(_ id: UUID) {
        guard let request = exportRequest, request.id == id, request.waitsForBookMetadata,
              window?.attachedSheet == nil else { return }
        guard validateExportSource(request) else { cancelExport(id); return }
        exportRequest?.phase = .waitingForMetadata
    }

    private var epubMetadataHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func confirmEPUBMetadata(_ id: UUID, metadata: MarkdownEPUBExport.Metadata, cover: EPUBCover? = nil) -> Bool {
        guard let request = exportRequest, request.id == id, request.phase == .waitingForMetadata,
              !epubMetadataHasMarkedText else { return false }
        guard validateExportSource(request) else { dismissEPUBMetadata(id); return false }
        exportRequest?.epubDetails = .init(metadata: metadata, cover: cover)
        exportRequest?.phase = .waitingForDestination
        return true
    }

    func cancelEPUBMetadata(_ id: UUID) {
        guard !epubMetadataHasMarkedText else { return }
        dismissEPUBMetadata(id)
    }

    // Lifecycle cleanup must still clear the matching request if the sheet is removed.
    func dismissEPUBMetadata(_ id: UUID) {
        guard epubMetadataRequestID == id else { return }
        cancelExport(id)
    }

    func startPickingExportDestination(_ id: UUID) {
        guard let request = exportRequest, request.id == id, request.waitsForDestination,
              (request.format == .pdf || request.epubDetails != nil), window?.attachedSheet == nil else { return }
        guard validateExportSource(request) else { cancelExport(id); return }
        exportRequest?.phase = .picking
    }

    func exportDestinationRequest(_ id: UUID) -> ExportRequest? {
        guard let request = exportRequest, request.id == id, request.phase == .picking,
              !Task.isCancelled, validateExportSource(request) else { return nil }
        return request
    }

    var cancellableExportRenderID: UUID? { exportRequest?.phase == .rendering ? exportRequest?.id : nil }
    var isFinishingCancelledExport: Bool { exportRequest?.phase == .cancelled }

    func cancelExportRendering(_ id: UUID) {
        guard cancellableExportRenderID == id else { return }
        cancelExport(id)
    }

    func cancelExport(_ id: UUID) {
        guard let request = exportRequest, request.id == id else { return }
        switch request.phase {
        case .waitingForBookMetadata, .waitingForMetadata, .waitingForDestination, .picking: exportRequest = nil
        case .rendering:
            exportRequest?.phase = .cancelled
            cancelActiveExportRenderer?()
        case .cancelled, .writing: break
        }
    }

    func writeRequestedExport(_ id: UUID, to destination: URL) async {
        await writeRequestedExport(id, to: destination, using: .init())
    }

    /// One picker choice authorizes this format and destination only; keep it reserved until completion.
    func writeRequestedExport(_ id: UUID, to destination: URL, using operations: ExportOperations) async {
        guard let request = exportRequest, request.id == id, request.phase == .picking else { return }
        exportRequest?.phase = .rendering
        defer { exportRequest = nil }

        guard !Task.isCancelled, validateExportSource(request) else { return }
        let language = request.language
        let localDestination = language.title("ローカルの保存先を選んでください。", "Choose a location on this Mac.",
                                              "このMacにあるほぞんさきをえらんでください。")
        guard destination.isFileURL else {
            fileNotice = request.failure(localDestination)
            return
        }
        let fileExtension = request.format.rawValue
        guard !destination.hasDirectoryPath, destination.pathExtension.lowercased() == fileExtension else {
            fileNotice = request.failure(language.title("拡張子が .\(fileExtension) の新しいファイル名を選んでください。",
                                                        "Choose a new filename ending in .\(fileExtension).",
                                                        ".\(fileExtension) でおわるあたらしいふぁいるめいをえらんでください。"))
            return
        }

        guard SelectedTextCopyWriter.isValidDestinationURL(destination) else {
            fileNotice = request.failure(localDestination)
            return
        }

        switch request.input {
        case .book(let book):
            if request.format == .pdf {
                await renderAndWriteExport(request, to: destination, render: {
                    try await operations.renderBookPDF(book.sources)
                }, write: operations.writePDF)
                return
            }
            guard let details = request.epubDetails else { return }
            await renderAndWriteExport(request, to: destination, render: {
                try await operations.renderBookEPUB(book.sources, details.metadata, details.cover)
            }, write: operations.writeEPUB)
        case .document(let documentID, _, let source):
            var unreadableImages = 0
            func captures() async throws -> [MarkdownHTMLExport.CapturedImage] {
                guard request.includesManuscriptImages, source.contains("!"),
                      sidebarRootAccess != nil || writingOptions.allowExternalFiles || writingOptions.allowHTTPSImages ||
                          manuscriptImages.hasSelections(for: documentID) else { return [] }
                guard case .rendered(let blocks) = try await MarkdownPreview.renderForExport(source, includesSiblingImages: true) else {
                    return []
                }
                var captures: [MarkdownHTMLExport.CapturedImage] = []
                var decodedBytes = 0
                for (index, block) in blocks.enumerated() {
                    try Task.checkCancellation()
                    guard let run = block.runs.first, let destination = run.imageDestination,
                          let ref = ManuscriptImages.Reference(destination, manuscript: mediaBase(for: documentID)) else { continue }
                    guard validateExportSource(request) else { throw CancellationError() }
                    let image: CGImage?
                    if let id = request.workspaceFigureTargetID, let selected = currentWorkspaceFigure(id),
                       selected.target.blockIndex == index, selected.target.leaf == run.siblingImage {
                        image = selected.image
                    } else {
                        do {
                            image = try await manuscriptImages.read(ref, for: documentID, options: imageOptions(for: ref, document: documentID))
                        } catch {
                            try Task.checkCancellation()
                            if error is CancellationError { throw error }
                            unreadableImages += 1
                            continue
                        }
                    }
                    if let image {
                        decodedBytes += image.bytesPerRow * image.height
                        guard captures.count < 16, decodedBytes <= 64 * 1024 * 1024 else { throw MarkdownHTMLExport.ExportError.tooLarge }
                        captures.append(.init(blockIndex: index, destination: destination, image: image))
                    }
                }
                return captures
            }
            switch request.format {
            case .html:
                await renderAndWriteExport(request, to: destination, render: {
                    let images = try await captures()
                    if !images.isEmpty { return try await MarkdownHTMLExport.render(source: source, captures: images) }
                    if let targetID = request.workspaceFigureTargetID {
                        guard let figure = self.currentWorkspaceFigure(targetID) else { throw CancellationError() }
                        return try await operations.renderHTMLIncludingFigure(source, figure.target.blockIndex,
                                                                               figure.target.leaf, figure.image)
                    }
                    return try await operations.renderHTML(source)
                }, write: operations.writeHTML)
            case .pdf:
                await renderAndWriteExport(request, to: destination, render: {
                    let images = try await captures()
                    if !images.isEmpty { return try await MarkdownPDFExport.render(source: source, captures: images) }
                    if let targetID = request.workspaceFigureTargetID {
                        guard let figure = self.currentWorkspaceFigure(targetID) else { throw CancellationError() }
                        return try await operations.renderPDFIncludingFigure(source, figure.target.blockIndex,
                                                                              figure.target.leaf, figure.image)
                    }
                    return try await operations.renderPDF(source)
                }, write: operations.writePDF)
            case .epub:
                guard let details = request.epubDetails else { return }
                await renderAndWriteExport(request, to: destination, render: {
                    let images = try await captures()
                    if !images.isEmpty { return try await MarkdownEPUBExport.render(source: source, metadata: details.metadata, cover: details.cover, captures: images) }
                    if let targetID = request.workspaceFigureTargetID {
                        guard let figure = self.currentWorkspaceFigure(targetID) else { throw CancellationError() }
                        return try await operations.renderEPUBIncludingFigure(
                            source, details.metadata, details.cover, figure.target.blockIndex, figure.target.leaf, figure.image
                        )
                    }
                    return try await operations.renderEPUB(source, details.metadata, details.cover)
                }, write: operations.writeEPUB)
            }
            if unreadableImages > 0, var result = completedExport, result.id == id {
                result.message += language.title(
                    " 読み込めない画像が\(unreadableImages)件あり、代替テキストを使用しました。",
                    " Used alternative text for \(unreadableImages) unavailable image(s).",
                    " よみこめないがぞう\(unreadableImages)けんを、せつめいぶんでかきだしました。"
                )
                currentFileNotice = .completedExport(result)
            }
        }
    }

    private func renderAndWriteExport<Payload: Sendable>(
        _ request: ExportRequest, to destination: URL,
        render: @escaping @MainActor () async throws -> Payload,
        write: @MainActor (Payload, URL) async throws -> Void
    ) async {
        let name = request.format.name
        let language = request.language
        let owner = window
        let payload: Payload
        do {
            payload = try await runExportRenderer {
                // The renderer starts in a separate task; recheck after that scheduling hop.
                guard self.validateExportSource(request) else { throw CancellationError() }
                return try await render()
            }
        } catch is CancellationError {
            return
        } catch {
            guard canFinishRendering(request, owner: owner) else { return }
            fileNotice = request.failure(Self.exportRenderFailure(error, format: request.format, language: language))
            return
        }
        // Recheck authorization after rendering; a late native callback can still commit text.
        guard canFinishRendering(request, owner: owner) else { return }
        exportRequest?.phase = .writing
        do {
            try await write(payload, destination)
            // The writer may return after cancellation if it already published the file.
            let filename = destination.lastPathComponent
            let message = language.title("\(name)を書き出しました：「\(filename)」。原稿はそのままです。",
                                         "Exported \(name): “\(filename)”. The draft is unchanged.",
                                         "\(name)をかきだしました：「\(filename)」。げんこうはそのままです。")
            currentFileNotice = .completedExport(.init(id: request.id, language: language, destination: destination, message: message))
        } catch is CancellationError {
            // The writer only reports cancellation before publishing the new file.
        } catch {
            let reason: String
            switch error as? SelectedTextCopyWriter.WriteError {
            case .tooLarge:
                reason = language.title("生成した\(name)が書き出しの上限を超えています。",
                                        "The generated \(name) exceeds the export limit.",
                                        "つくった\(name)がかきだしのじょうげんをこえています。")
            case .invalidPDF, .invalidEPUB:
                reason = language.title("有効な\(name)を生成できませんでした。", "Could not generate a valid \(name) file.",
                                        "ゆうこうな\(name)をつくれませんでした。")
            default: reason = Self.copyWriteFailure(error, language: language)
            }
            fileNotice = request.failure(reason)
        }
    }

    private func runExportRenderer<Payload: Sendable>(
        _ render: @escaping @MainActor () async throws -> Payload
    ) async throws -> Payload {
        // The window action can cancel only generation, not the surrounding picker or writer.
        let task = Task { @MainActor in
            try Task.checkCancellation()
            return try await render()
        }
        cancelActiveExportRenderer = { task.cancel() }
        defer { cancelActiveExportRenderer = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func canFinishRendering(_ request: ExportRequest, owner: NSWindow?) -> Bool {
        guard !Task.isCancelled, window === owner, owner?.isVisible != false,
              exportRequest?.id == request.id, exportRequest?.phase == .rendering else { return false }
        return validateExportSource(request)
    }

    private func currentWorkspaceFigure(_ targetID: UUID) -> (target: WorkspaceImageTarget, image: CGImage)? {
        guard let displayed = displayedWorkspaceImage, displayed.target.id == targetID,
              matchesWorkspaceImage(displayed.target) else { return nil }
        return displayed
    }

    private func validateExportSource(_ request: ExportRequest) -> Bool {
        let language = request.language
        let name = request.format.name
        if let commit = assistCommit, request.input.includesDocument(commit.documentID) {
            fileNotice = language.title("候補を反映した本文をまだ確認できないため、\(name)を書き出していません。",
                                        "\(name) was not exported because the applied suggestion could not yet be verified.",
                                        "こうほをはんえいしたほんぶんをまだかくにんできないため、\(name)をかきだしていません。")
            return false
        }
        guard !tabs.isComposing, !hasNativeMarkedText else {
            currentFileNotice = .blockedByComposition(language.title(
                "原稿の変換を確定またはキャンセルしてから、もう一度\(name)を書き出してください。",
                "Confirm or cancel text composition, then try exporting \(name) again.",
                "げんこうのへんかんをかくていするか、とりけしてから、もういちど\(name)をかきだしてください。"
            ))
            return false
        }
        if let targetID = request.workspaceFigureTargetID,
           (window?.isVisible != true || currentWorkspaceFigure(targetID) == nil) {
            fileNotice = request.failure(language.title(
                "右プレビューの図版が変わったため、保存していません。もう一度お試しください。",
                "The figure in the right preview changed. Nothing was saved. Try again.",
                "みぎのぷれびゅーのずはんがかわったため、ほぞんしていません。もういちどおためしください。"
            ))
            return false
        }
        switch request.input {
        case .document(let id, let revision, let source):
            if let selected = tabs.selectedTab, selected.id == id, selected.document.revision == revision,
               request.workspaceFigureTargetID == nil || SourceEquality.matches(selected.document.source, source) { return true }
        case .book(let book):
            if bookVersionsMatch(book) { return true }
        }
        fileNotice = language.title("原稿の状態が変わったため、\(name)を書き出していません。もう一度お試しください。",
                                    "The draft changed, so \(name) was not exported. Try again.",
                                    "げんこうのじょうたいがかわったため、\(name)をかきだしていません。もういちどおためしください。")
        return false
    }

    private static func exportRenderFailure(_ error: Error, format: ExportFormat, language: WorkspaceMenuLanguage) -> String {
        let structureLimit = language.title("原稿の構造が変換処理の上限を超えています。",
                                            "The draft is too complex to export.",
                                            "げんこうのこうぞうがかきだしのじょうげんをこえています。")
        switch error as? MarkdownHTMLExport.ExportError {
        case .unavailable(.inputTooLarge):
            return format.inputLimitMessage(language: language)
        case .unavailable(.tooManyBlocks), .unavailable(.tooComplex): return structureLimit
        case .figureMismatch:
            return language.title("原稿内の図版の位置を確認できません。右プレビューで選び直してください。",
                                  "Could not verify the figure’s location in the draft. Select it again in the right preview.",
                                  "げんこうのずはんのいちをかくにんできません。みぎのぷれびゅーでえらびなおしてください。")
        case .figureUnavailable:
            return language.title("図版を上限内のPNGに変換できません。図版なしの\(format.name)でも書き出せます。",
                                  "Could not encode the figure as a PNG within the limit. You can export \(format.name) without the figure.",
                                  "ずはんをじょうげんないのPNGにできません。ずはんなしの\(format.name)でもかきだせます。")
        case .tooLarge:
            if format == .html {
                return language.title("生成したHTMLが書き出しの上限を超えています。",
                                      "The generated HTML exceeds the export limit.",
                                      "つくったHTMLがかきだしのじょうげんをこえています。")
            }
            return language.title("\(format.name)変換用の本文が書き出しの上限を超えています。",
                                  "The text prepared for \(format.name) exceeds the export limit.",
                                  "\(format.name)にへんかんするほんぶんがかきだしのじょうげんをこえています。")
        case .unavailable(.parseFailed), nil: break
        }
        if format == .pdf {
            func pageLimitMessage() -> String {
                let limit = MarkdownPDFPaper.pageLimit
                return language.title("PDFのページ数が書き出しの上限（\(limit)ページ）を超えています。",
                                      "The PDF exceeds the \(limit)-page export limit.",
                                      "PDFのページすうがかきだしのじょうげん（\(limit)ページ）をこえています。")
            }
            if let rejection = error as? MarkdownPDFPaper.LayoutRejection {
                if rejection == .pageLimit { return pageLimitMessage() }
                if rejection == .figureUnavailable || rejection == .figureBounds {
                    return language.title("図版をページ内に配置できません。図版なしのPDFでも書き出せます。",
                                          "Could not place the figure on a page. You can export PDF without the figure.",
                                          "ずはんをぺーじのなかにおけません。ずはんなしのPDFでもかきだせます。")
                }
                return language.title("原稿の描画範囲が書き出しの上限を超えています。",
                                      "The draft layout exceeds the export limit.",
                                      "げんこうをえがくはんいがかきだしのじょうげんをこえています。")
            }
            switch error as? MarkdownPDFExportError {
            case .documentTooLarge: return pageLimitMessage()
            case .pdfTooLarge: return exportSizeLimit(format, language: language)
            case .timedOut:
                return language.title("PDFへの変換に時間がかかりすぎました。", "PDF conversion took too long.",
                                      "PDFへのへんかんにじかんがかかりすぎました。")
            case .renderingFailed, nil: break
            }
        }
        switch error as? MarkdownBookPreview.Failure {
        case .invalidSelection:
            return language.title("対象の原稿を選び直してください。", "Select the drafts again.", "げんこうをえらびなおしてください。")
        case .tooLarge:
            return language.title("選んだ原稿の合計が上限（256 KiB）を超えています。",
                                  "The selected drafts exceed the combined 256 KiB limit.",
                                  "えらんだげんこうのごうけいがじょうげん（256 KiB）をこえています。")
        case .unavailable(_, .inputTooLarge):
            return language.title("原稿1件あたりの上限（128 KiB）を超えています。",
                                  "A draft exceeds the 128 KiB per-draft limit.",
                                  "げんこう1けんあたりのじょうげん（128 KiB）をこえています。")
        case .unavailable(_, .tooManyBlocks), .unavailable(_, .tooComplex): return structureLimit
        case .unavailable(_, .parseFailed), nil: break
        }
        if format == .epub {
            switch error as? MarkdownEPUBExport.ExportError {
            case .emptyDocument:
                return language.title("書き出す本文がありません。", "There is no text to export.", "かきだすほんぶんがありません。")
            case .tooManyChapters:
                return language.title("章の数が書き出しの上限（128章）を超えています。",
                                      "The book exceeds the 128-chapter export limit.",
                                      "しょうのかずがかきだしのじょうげん（128しょう）をこえています。")
            default: break
            }
            if (error as? EPUBStoredArchive.ArchiveError) == .tooLarge {
                return exportSizeLimit(format, language: language)
            }
        }
        return language.title("原稿を\(format.name)に変換できませんでした。", "Could not convert the draft to \(format.name).",
                              "げんこうを\(format.name)にへんかんできませんでした。")
    }

    private static func exportSizeLimit(_ format: ExportFormat, language: WorkspaceMenuLanguage) -> String {
        let bytes = format == .epub ? EPUBStoredArchive.byteLimit : SelectedTextCopyWriter.pdfByteLimit
        let mib = bytes / (1024 * 1024)
        return language.title("生成した\(format.name)が書き出しの上限（\(mib) MiB）を超えています。",
                              "The generated \(format.name) exceeds the \(mib) MiB export limit.",
                              "つくった\(format.name)がかきだしのじょうげん（\(mib) MiB）をこえています。")
    }

    func reportNativeEditLimit(_ rejection: EditorSourceAdmission.Rejection, for id: UUID) {
        guard let tab = tabs.selectedTab, tab.id == id else { return }
        currentFileNotice = .nativeEditLimit(documentID: id, revision: tab.document.revision,
                                        message: Self.editorReplacementLimitNotice(rejection, language: savedMenuLanguage))
    }

    func applyCommittedSource(_ source: String, to id: UUID) {
        if let draft = tabs.applyCommittedSource(source, to: id) {
            if !isDiscarding { exitNotice = nil }
            recovery?.enqueue(draft)
        }
        // Undo can restore bytes already present in the model, without creating a revision.
        resolveAssistCommitIfMatching(source: source, documentID: id)
    }

    enum RecoveryStatus {
        case unconfirmed, checkpointed
    }

    var selectedRecoveryStatus: RecoveryStatus? {
        guard let recovery, !recoveryUnavailable, !tabs.isComposing, !hasNativeMarkedText, !isDiscarding,
              let id = tabs.selectedID, let draft = tabs.recoveryDraft(for: id) else { return nil }
        return recovery.hasCheckpointed(draft) ? .checkpointed : .unconfirmed
    }

    var canRequestRecovery: Bool {
        recovery != nil && !isBusy && !tabs.isComposing && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    var canOfferRecoveryCheckpointRetry: Bool {
        !recoveryUnavailable && recovery?.canRetryFailedCheckpoints == true && canOfferTabBarActions
    }

    func retryRecoveryCheckpoints() {
        guard canOfferRecoveryCheckpointRetry, !hasNativeMarkedText, window?.attachedSheet == nil else { return }
        recovery?.retryFailedCheckpoints()
    }

    func requestRecovery() {
        guard canRequestRecovery else { return }
        showsRecovery = true
    }

    func recoveryCandidates() async throws -> [RecoveryDraft] {
        let drafts = try await recovery?.candidates() ?? []
        let activeIDs = Set(tabs.recoveryDrafts.map(\.id))
        return drafts.filter { !activeIDs.contains($0.id) }
    }

    enum RecoveryCopyError: Error, Equatable {
        case candidateChanged
    }

    func writeRecoveryCopy(_ draft: RecoveryDraft, to destination: URL, whilePresented: () -> Bool = { true }) async throws {
        guard showsRecovery, !isDiscarding, let recovery, whilePresented() else { throw CancellationError() }
        try Task.checkCancellation()
        let owner = window
        let persisted = try await recovery.candidates()
        try Task.checkCancellation()
        guard showsRecovery, !isDiscarding, window === owner, whilePresented() else { throw CancellationError() }
        guard !tabs.recoveryDrafts.contains(where: { $0.id == draft.id }), persisted.contains(draft) else {
            throw RecoveryCopyError.candidateChanged
        }
        // This operation reads a frozen, persisted snapshot, not the live editor or its selection.
        try await SelectedTextCopyWriter.writeRecoveryCopy(draft, to: destination)
    }

    enum RecoveryCandidateDeletionError: Error {
        case uncommittedInput
    }

    var recoveryDeletionInputIsCommitted: Bool { !tabs.isComposing && !hasNativeMarkedText }

    func forgetRecoveryCandidate(_ draft: RecoveryDraft) async throws {
        guard let recovery else { throw CancellationError() }
        try validateRecoveryCandidateDeletion(draft.id)
        try await recovery.discardCandidate(draft) {
            try validateRecoveryCandidateDeletion(draft.id)
        }
    }

    private func validateRecoveryCandidateDeletion(_ id: UUID) throws {
        guard showsRecovery, !isDiscarding, !tabs.recoveryDrafts.contains(where: { $0.id == id }) else {
            throw CancellationError()
        }
        guard recoveryDeletionInputIsCommitted else { throw RecoveryCandidateDeletionError.uncommittedInput }
    }

    var canRestoreRecoveryDraft: Bool {
        showsRecovery && !isDiscarding && openRequest == nil && pendingDiscard == nil &&
            tabs.canCreateTab && !hasNativeMarkedText
    }

    enum RecoveryRestoreResult: Equatable {
        case restored
        case unavailable
        case exceedsEditorLimit(EditorSourceAdmission.Rejection)
    }

    func restore(_ draft: RecoveryDraft) -> RecoveryRestoreResult {
        guard canRestoreRecoveryDraft, !tabs.recoveryDrafts.contains(where: { $0.id == draft.id }) else {
            return .unavailable
        }
        // Validate only on an explicit open, before the new tab can reach TextKit.
        // The persisted snapshot remains available to the separate full-copy path.
        if let rejection = EditorSourceAdmission.rejection(for: draft.source) {
            return .exceedsEditorLimit(rejection)
        }
        guard tabs.restoreDraft(draft) != nil else { return .unavailable }
        if let restored = tabs.recoveryDrafts.last { recovery?.enqueue(restored) }
        return .restored
    }

    @discardableResult
    func resolveTabDiscard(_ id: UUID, discard: Bool) -> Task<Void, Never>? {
        guard let request = pendingDiscard, request.id == id else { return nil }
        // Consume only the current request, including cancellation or a now-invalid approval.
        defer { pendingDiscard = nil }
        guard discard else { return nil }
        let ticket = request.ticket
        guard !hasUnconfirmedAssistEdit, !hasExclusiveOperation, !hasNativeMarkedText,
              let draft = tabs.draftForDiscard(ticket) else {
            exitNotice = "原稿の状態が変わったため、閉じませんでした。操作をやり直してください。"
            return nil
        }
        // Reserve synchronously, before releasing the confirmation.
        isDiscarding = true
        return Task {
            defer { isDiscarding = false }
            _ = await finishDiscard([draft]) { !self.hasNativeMarkedText && self.tabs.discard(ticket) }
        }
    }

    func reserveExitDiscard() -> [RecoveryDraft]? {
        guard !hasUnconfirmedAssistEdit, !isBusy, !tabs.isComposing, !hasNativeMarkedText else { return nil }
        isDiscarding = true
        return tabs.recoveryDrafts
    }

    /// Keep editing reserved until the delegate synchronously dispatches its native decision.
    func finishExitDiscard(_ confirmed: [RecoveryDraft], reply: (Bool) -> Void) async {
        defer { isDiscarding = false }
        let ready = await finishDiscard(confirmed) {
            !self.tabs.isComposing && !self.hasNativeMarkedText && self.tabs.recoveryDrafts == confirmed
        }
        reply(ready)
    }

    private func finishDiscard(_ confirmed: [RecoveryDraft], then accept: () -> Bool) async -> Bool {
        if let notice = assistCloseNotice {
            exitNotice = notice
            return false
        }
        exitNotice = nil
        do {
            try await recovery?.discardConfirmed(confirmed)
        } catch {
            exitNotice = "復旧記録を整理できなかったため、原稿は閉じていません。もう一度お試しください。"
            return false
        }
        guard !hasUnconfirmedAssistEdit, accept() else {
            // If the authorization no longer applies, re-stage any still-open drafts whose
            // older checkpoint may have just been removed. Never discard the new in-memory text.
            for draft in tabs.recoveryDrafts { recovery?.enqueue(draft) }
            exitNotice = assistCloseNotice ?? "原稿の状態が変わったため、閉じませんでした。操作をやり直してください。"
            return false
        }
        return true
    }

    var canOpenImagePreview: Bool { window != nil && canChangeTab }

    func requestImagePreview() {
        guard canOpenImagePreview else { return }
        imagePreviewNotice = nil
        imagePreviewRequest = ImagePreviewRequest(language: savedMenuLanguage)
    }

    var canDecorateSelectedMarkdown: Bool {
        guard canChangeTab, canEditSource, !hasUnconfirmedAssistEdit,
              let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        return TextKitEditor.hasReviewedSelection(in: window, documentID: tab.id)
    }

    /// An explicit source edit in the current native buffer. Never saves or requires a file grant.
    func decorateSelectedMarkdown(_ decoration: MarkdownSelectionDecoration) {
        guard canDecorateSelectedMarkdown, let window, let tab = tabs.selectedTab,
              let target = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              SourceEquality.matches(target.source, tab.document.source),
              let range = Range(target.range, in: target.source), !range.isEmpty else { return }
        guard let edit = decoration.make(replacing: target.source[range],
                                         precededBy: target.source[..<range.lowerBound].last,
                                         followedBy: target.source[range.upperBound...].first) else {
            fileNotice = savedMenuLanguage.title(
                "この選択には装飾を追加できません。1行の本文を、端の空白や隣接する装飾記号を避けて選んでください。",
                "Cannot format this selection. Select text on one line, avoiding edge whitespace and adjacent formatting markers.",
                "このせんたくにはそうしょくをつけられません。1ぎょうのほんぶんを、はしのくうはくやとなりのきごうをさけてえらんでください。"
            )
            return
        }
        fileNotice = nil
        _ = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: edit.replacement,
                                           selectionInReplacement: edit.selectionInReplacement,
                                           onLimitExceeded: { self.reportNativeEditLimit($0, for: tab.id) },
                                           stillCurrent: {
            // Do not recapture here: TextKit calls this while its edit transaction is active.
            self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                && !self.hasUnconfirmedAssistEdit && self.tabs.selectedID == tab.id
                && self.tabs.selectedTab?.document.revision == tab.document.revision
                && self.tabs.selectedTab?.isReadOnly == false
        })
    }

    var canContinueMarkdownList: Bool {
        guard canChangeTab, canEditSource, !hasUnconfirmedAssistEdit,
              let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        return TextKitEditor.hasExplicitEditCaret(in: window, documentID: tab.id)
    }

    func continueMarkdownList() {
        guard canContinueMarkdownList, let window, let tab = tabs.selectedTab,
              let target = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              SourceEquality.matches(target.source, tab.document.source),
              let range = Range(target.range, in: target.source), range.isEmpty else { return }
        guard let insertion = MarkdownListContinuation.insertion(in: target.source, at: range.lowerBound) else {
            fileNotice = savedMenuLanguage.title(
                "続けたいリスト項目の本文の末尾にカーソルを置いてください。",
                "Place the cursor at the end of a supported list item with text.",
                "つづけたいリストこうもくのほんぶんのおわりにカーソルをおいてください。"
            )
            return
        }
        fileNotice = nil
        _ = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: insertion,
                                            selectionInReplacement: NSRange(location: insertion.utf16.count, length: 0),
                                            onLimitExceeded: { self.reportNativeEditLimit($0, for: tab.id) },
                                            stillCurrent: {
            self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                && !self.hasUnconfirmedAssistEdit && self.tabs.selectedID == tab.id
                && self.tabs.selectedTab?.document.revision == tab.document.revision
                && self.tabs.selectedTab?.isReadOnly == false
        })
    }

    func adjustMarkdownListIndentation(_ direction: MarkdownListIndentation) {
        guard canContinueMarkdownList, let window, let tab = tabs.selectedTab,
              let target = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              SourceEquality.matches(target.source, tab.document.source),
              let range = Range(target.range, in: target.source), range.isEmpty else { return }
        guard let edit = direction.plan(in: target.source, at: range.lowerBound) else {
            fileNotice = savedMenuLanguage.title(
                "本文のあるリスト行で、行頭の半角スペースが2つずつ揃っている場合にだけ字下げを変えられます。",
                "Indentation can be changed only on a supported list line with text and indentation in pairs of spaces.",
                "ほんぶんのあるりすとで、ぎょうのはじめのはんかくすぺーすが2つずつそろっているばあいだけ、じさげをかえられます。"
            )
            return
        }
        fileNotice = nil
        _ = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: edit.replacement,
                                            replacementRange: edit.range, selectionInReplacement: edit.selectionInReplacement,
                                            onLimitExceeded: { self.reportNativeEditLimit($0, for: tab.id) },
                                            stillCurrent: {
            self.window === window && window.isVisible && window.isKeyWindow && self.canChangeTab && self.canEditSource
                && !self.hasUnconfirmedAssistEdit && self.tabs.selectedID == tab.id
                && self.tabs.selectedTab?.document.revision == tab.document.revision
                && self.tabs.selectedTab?.isReadOnly == false
        })
    }

    var canRequestImageInsertion: Bool {
        guard supportsEditableOriginals, canOpenImagePreview, canEditSource,
              let window, window.isVisible, window.isKeyWindow,
              let editor = window.firstResponder as? NSTextView, editor.isEditable, !editor.isFieldEditor,
              editor.selectedRanges.count == 1, !hasUnconfirmedAssistEdit,
              let tab = tabs.selectedTab, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              unverifiedOriginalSaves[tab.id] == nil, let association = selectedOriginalAccess[tab.id] else { return false }
        return ["md", "markdown"].contains(association.url.pathExtension.lowercased())
    }

    func requestImageInsertion() {
        guard canRequestImageInsertion, let window, let tab = tabs.selectedTab,
              let association = selectedOriginalAccess[tab.id],
              let edit = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              canRequestImageInsertion, self.window === window else { return }
        let insertion = ImageInsertionTarget(documentID: tab.id, revision: tab.document.revision, edit: edit,
                                             association: association)
        guard matchesImageInsertion(insertion, in: window) else { return }
        insertedWorkspaceImage = nil
        imagePreviewNotice = nil
        imagePreviewRequest = ImagePreviewRequest(language: savedMenuLanguage, insertion: insertion)
    }

    private func matchesImageInsertion(_ target: ImageInsertionTarget, in owner: NSWindow) -> Bool {
        guard window === owner, target.edit.editor.window === owner, target.edit.editor.isEditable,
              !tabs.isComposing, target.edit.editor.selectedRanges.count == 1,
              target.edit.editor.selectedRange() == target.edit.range, !target.edit.editor.hasMarkedText(),
              canEditSource, !hasUnconfirmedAssistEdit,
              let tab = tabs.selectedTab, tab.id == target.documentID,
              tab.document.revision == target.revision, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              unverifiedOriginalSaves[tab.id] == nil, let association = target.association,
              selectedOriginalAccess[tab.id] === association else { return false }
        return SourceEquality.matches(tab.document.source, target.edit.source) &&
            SourceEquality.matches(target.edit.editor.string, target.edit.source)
    }

    func dismissImagePreview(_ id: UUID) {
        if imagePreviewRequest?.id == id { imagePreviewRequest = nil }
        if imagePreviewReport?.id == id { imagePreviewReport = queuedImageReports.isEmpty ? nil : queuedImageReports.removeFirst() }
    }

    func openImagePreview(
        _ id: UUID, select: () async throws -> SelectedOpenAccess?,
        read: ((URL) async throws -> LocalImagePreview)? = nil
    ) async {
        guard let owner = window, let request = imagePreviewRequest, request.id == id,
              activeImagePreviewID == nil else { return }
        let standalone = !request.isInsertion && !request.isWorkspaceImage
        let read = read ?? { url in
            if standalone { return try await LocalImagePreview.readDocument(from: url) }
            return try await LocalImagePreview.read(from: url)
        }
        activeImagePreviewID = id
        defer {
            activeImagePreviewID = nil
            imagePreviewReadingID = nil
            if imagePreviewRequest?.id == id { imagePreviewRequest = nil }
        }
        func canContinue() -> Bool {
            guard imagePreviewRequest?.id == id, window === owner, owner.attachedSheet == nil,
                  !tabs.isComposing, !hasNativeMarkedText, !Task.isCancelled else { return false }
            if let target = request.workspaceImage {
                return owner.isVisible && owner.isKeyWindow && matchesWorkspaceImage(target)
            }
            return true
        }
        do {
            guard canContinue(), let access = try await select(), canContinue() else { return }
            imagePreviewReadingID = id
            if let target = request.workspaceImage, let association = target.association {
                defer { withExtendedLifetime(access) {} }
                // Match only the URL supplied by the picker. Never derive a file URL from Markdown.
                guard try LocalMarkdownImageReference.matches(target.leaf, image: access.url, manuscript: association.url) else {
                    imagePreviewNotice = request.language.title("参照されている画像ファイルを選んでください。",
                        "Choose the referenced image file.", "さんしょうされているがぞうふぁいるをえらんでください。")
                    return
                }
                let preview = try await read(access.url)
                guard canContinue() else { return }
                displayedWorkspaceImage = (target, preview.image)
                return
            }
            guard !request.isWorkspaceImage else { return }
            // Borrow only the selected image's grant. Do not retain it in a preview or an edit.
            defer { withExtendedLifetime(access) {} }
            let reference: (source: String, leaf: LocalMarkdownImageReference.Leaf)?
            if let insertion = request.insertion {
                guard matchesImageInsertion(insertion, in: owner), let association = insertion.association else {
                    noticeImageInsertionChanged(request.language)
                    return
                }
                // Refuse an out-of-scope URL before even reading its image bytes.
                reference = try LocalMarkdownImageReference.insertion(image: access.url, manuscript: association.url)
            } else {
                reference = nil
            }
            let preview = try await read(access.url)
            guard canContinue() else { return }
            if let insertion = request.insertion, let reference {
                func targetIsCurrent() -> Bool {
                    canContinue() && owner.isVisible && owner.isKeyWindow && matchesImageInsertion(insertion, in: owner)
                }
                let editor = insertion.edit.editor
                guard targetIsCurrent(), owner.firstResponder === editor || owner.makeFirstResponder(editor),
                      targetIsCurrent() else {
                    if canContinue() { noticeImageInsertionChanged(request.language) }
                    return
                }
                var exceededLimit = false
                let presentationBeforeEdit = markdownPreviewRevision?.presentationID
                if TextKitEditor.applyExplicitEdit(insertion.edit, in: owner, documentID: insertion.documentID,
                                                    replacement: reference.source, onLimitExceeded: { rejection in
                    exceededLimit = true
                    reportNativeEditLimit(rejection, for: insertion.documentID)
                }, stillCurrent: { targetIsCurrent() }) {
                    // Reuse only in the pane and revision of this exact committed insertion.
                    if window === owner, let revision = markdownPreviewRevision, revision.documentID == insertion.documentID,
                       revision.revision == insertion.revision + 1, revision.presentationID == presentationBeforeEdit,
                       let association = insertion.association, workspaceImageAssociation(for: revision) === association {
                        displayedWorkspaceImage = nil
                        insertedWorkspaceImage = InsertedWorkspaceImage(revision: revision, leaf: reference.leaf,
                                                                        association: association, image: preview.image)
                    }
                } else if !exceededLimit, canContinue() {
                    noticeImageInsertionChanged(request.language)
                }
            } else {
                imagePreviewReport = ImagePreviewReport(id: id, language: request.language,
                                                        name: access.url.lastPathComponent, image: preview.image)
            }
        } catch is CancellationError {
            return
        } catch {
            guard canContinue() else { return }
            let language = request.language
            if standalone {
                imagePreviewNotice = Self.readFailure(error, language: language)
                return
            }
            let message: String
            switch error {
            case LocalMarkdownImageReference.ReferenceError.notSameDirectory:
                message = language.title("原稿と同じフォルダにある画像を選んでください。",
                                         "Choose an image in the same folder as the manuscript.",
                                         "げんこうとおなじふぉるだにあるがぞうをえらんでください。")
            case LocalMarkdownImageReference.ReferenceError.invalidSelection,
                 LocalMarkdownImageReference.ReferenceError.unsupportedManuscript:
                message = language.title("画像参照を作れませんでした。原稿と同じフォルダの画像を選び直してください。",
                                         "Could not create a reference. Choose an image in the manuscript’s folder.",
                                         "がぞうのさんしょうをつくれませんでした。げんこうとおなじふぉるだのがぞうをえらびなおしてください。")
            case LocalImagePreview.PreparationError.inputTooLarge, SelectedTextFile.ReadError.tooLarge:
                message = language.title("4 MiB以下の画像を選んでください。", "Choose an image up to 4 MiB.", "4 MiBいかのがぞうをえらんでください。")
            case LocalImagePreview.PreparationError.dimensionsTooLarge:
                message = language.title("各辺4,096ピクセル以下・合計1,200万画素以下の画像を選んでください。",
                                         "Choose an image of at most 4,096 pixels per side and 12 million pixels in total.",
                                         "かくへん4,096ぴくせるいか、ぜんぶで1,200まんがそいかのがぞうをえらんでください。")
            case LocalImagePreview.PreparationError.invalidImage, LocalImagePreview.PreparationError.unsupportedImage,
                 LocalMarkdownImageReference.ReferenceError.unsupportedImage:
                message = language.title("正常な静止PNGまたはJPEGを選んでください。", "Choose a valid still PNG or JPEG.",
                                         "せいじょうなPNGかJPEGのせいしがをえらんでください。")
            default:
                message = language.title("この画像を読み取れませんでした。Macに保存されたPNGまたはJPEGを選び直してください。",
                                         "This image could not be read. Choose a PNG or JPEG stored on this Mac.",
                                         "このがぞうをよみとれませんでした。MacにほぞんされたPNGかJPEGをえらびなおしてください。")
            }
            imagePreviewNotice = message
        }
    }

    private func noticeImageInsertionChanged(_ language: WorkspaceMenuLanguage) {
        imagePreviewNotice = language.title("原稿や選択範囲が変わったため、画像参照を挿入していません。",
                                            "The manuscript or selection changed. No image reference was inserted.",
                                            "げんこうやせんたくはんいがかわったため、がぞうのさんしょうをいれていません。")
    }

    func requestOpen(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil) {
        guard canAddTab else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: nil, language: savedMenuLanguage))
    }

    var supportsEditableOriginals: Bool { recovery != nil && !recoveryUnavailable }
    var canOpenForEditing: Bool {
        supportsEditableOriginals && canChangeTab && (tabs.canCreateTab || !selectedOriginalAccess.isEmpty)
    }

    func requestOpenForEditing(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil) {
        guard canOpenForEditing else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: nil,
                                language: savedMenuLanguage, forEditing: true))
    }

    func noticeBlockedSystemDocumentOpen() {
        fileNotice = savedMenuLanguage.title("操作や文字変換を終えてから、もう一度原稿を開いてください。",
                                            "Finish the current operation or text composition, then open the manuscripts again.",
                                            "そうさやもじのへんかんをおえてから、もういちどげんこうをひらいてください。")
    }

    @discardableResult
    func requestSystemDocumentOpen(_ selection: SystemDocumentSelection) -> Bool {
        guard !selection.isEmpty else { return false }
        // Finder may deliver its launch event just after didFinishLaunching.
        if let pending = pendingFolderCatalog, case .launch = pending.reason {
            cancelFolderCatalog(pending.id)
            if activeFolderReadID == pending.id { activeFolderReadID = nil }
        }
        guard window != nil, canChangeTab, !hasUnconfirmedAssistEdit else {
            noticeBlockedSystemDocumentOpen()
            return false
        }
        fileNotice = nil
        exitNotice = nil
        pendingSystemDocuments = SystemDocumentRequest(selection: selection, language: savedMenuLanguage)
        return true
    }

    func cancelSystemDocumentOpen(_ id: UUID) {
        if pendingSystemDocuments?.id == id { pendingSystemDocuments = nil }
    }

    func readSystemDocuments(
        _ id: UUID, read: ((URL) async throws -> SelectedTextFile)? = nil
    ) async {
        guard let request = pendingSystemDocuments, request.id == id, readingSystemDocuments == nil,
              let owner = window else { return }
        let language = request.language
        let forEditing = supportsEditableOriginals
        readingSystemDocuments = language
        defer {
            cancelSystemDocumentOpen(id)
            readingSystemDocuments = nil
        }
        func stillCurrent() -> Bool {
            guard !Task.isCancelled, pendingSystemDocuments?.id == id, window === owner else { return false }
            guard owner.attachedSheet == nil, folderInputIsCommitted, !hasUnconfirmedAssistEdit else {
                noticeBlockedSystemDocumentOpen()
                return false
            }
            return true
        }
        var images: [ImagePreviewReport] = []
        var firstSelected: UUID?
        var firstDiskChange: ReopenedDiskChange?
        var failed = request.selection.skipped
        var firstFailure: String?
        for access in request.selection.files {
            guard stillCurrent() else { return }
            do {
                if LocalImagePreview.supportsDocument(named: access.url.lastPathComponent) {
                    let preview = try await LocalImagePreview.readDocument(from: access.url)
                    guard stillCurrent() else { return }
                    images.append(ImagePreviewReport(id: UUID(), language: language, name: access.url.lastPathComponent, image: preview.image))
                    continue
                }
                let file = if let read {
                    try await read(access.url)
                } else if forEditing {
                    try await SelectedTextFile.readForEditing(from: access.url)
                } else {
                    try await SelectedTextFile.read(from: access.url)
                }
                guard stillCurrent() else { return }
                if let existing = openTab(matching: file) {
                    if firstSelected == nil {
                        firstSelected = existing.id
                        if let held = selectedOriginalAccess[existing.id], SourceEquality.matches(held.url.path, access.url.path) {
                            firstDiskChange = reopenedDiskChange(for: existing, disk: file, language: language)
                        }
                    }
                    continue
                }
                // A replaced path may still have an unsaved editable tab. Do not open it for writing again.
                if selectedOriginalAccess.values.contains(where: { $0.url.pathComponents == access.url.pathComponents }) {
                    failed += 1
                    firstFailure = firstFailure ?? language.title("同じ場所の原稿が開いています。原本の版を比較してください。",
                                                                  "A manuscript at the same path is already open. Compare versions from its tab.",
                                                                  "おなじばしょのげんこうがひらいています。もとのはんをくらべてください。")
                    continue
                }
                guard tabs.canCreateTab else {
                    failed += 1
                    firstFailure = firstFailure ?? language.title("別のタブを閉じてから開き直してください。",
                                                                  "Close another tab and try again.",
                                                                  "べつのたぶをとじてから、ひらきなおしてください。")
                    continue
                }
                if let rejection = EditorSourceAdmission.rejection(for: file.source) {
                    failed += 1
                    firstFailure = firstFailure ?? Self.editorAdmissionNotice(rejection, language: language)
                    continue
                }
                if let opened = forEditing
                    ? openEditableOriginal(file, access: access, language: language) : tabs.openReadOnly(file) {
                    if !forEditing { openedPaths[opened] = access.url.path(percentEncoded: false) }
                    firstSelected = firstSelected ?? opened
                    // Subsequent reads never take the eventual focus away from the first delivered manuscript.
                    if let firstSelected { tabs.select(firstSelected) }
                } else {
                    failed += 1
                }
            } catch is CancellationError {
                return
            } catch {
                guard stillCurrent() else { return }
                failed += 1
                firstFailure = firstFailure ?? Self.readFailure(error, language: language)
            }
        }
        guard stillCurrent() else { return }
        if let firstSelected { tabs.select(firstSelected) }
        if let first = images.first {
            queuedImageReports = Array(images.dropFirst())
            imagePreviewReport = first
        }
        if failed > 0 {
            fileNotice = language.title("開けなかったファイル：\(failed)件。",
                                        failed == 1 ? "1 file could not be opened." : "\(failed) files could not be opened.",
                                        "ひらけなかったふぁいる：\(failed)けん。") + (firstFailure.map { " \($0)" } ?? "")
        } else if let firstDiskChange, matchesReopenedDiskChange(firstDiskChange) {
            currentFileNotice = .reopenedDiskChange(firstDiskChange)
        } else if images.isEmpty, let firstSelected {
            await requestWorkspaceForDocument(firstSelected, isCurrent: stillCurrent)
        }
    }

    func canAcceptDroppedFile(from documentID: UUID?) -> Bool {
        // Like the Open menu, a drop can return to an existing original without allocating a tab.
        window != nil && tabs.selectedID == documentID && (canAddTab || canOpenForEditing)
    }

    /// Reserve the ordinary open slot before returning to AppKit. This is an explicit
    /// selection of this URL only, not authority to open or retain its parent folder.
    func requestDroppedFile(_ url: URL, from documentID: UUID?) -> Bool {
        guard canAcceptDroppedFile(from: documentID), SelectedFileURL.isLocalAbsolute(url) else { return false }
        enqueueOpen(OpenRequest(legacyEncoding: nil, replacingTabID: nil, language: savedMenuLanguage,
                                forEditing: supportsEditableOriginals, droppedAccess: SelectedOpenAccess(droppedURL: url)))
        return true
    }

    func isOpeningDroppedFile(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.droppedAccess != nil
    }

    func readDroppedFile(
        _ id: UUID, read: ((URL) async throws -> SelectedTextFile)? = nil
    ) async {
        guard isOpeningDroppedFile(id), let request = pendingOpen, let access = request.droppedAccess else { return }
        await finishOpen(id) { _ in
            guard beginOpenRead(id) else { return nil }
            if try await previewDocumentIfRequested(access.url, request: id) { return nil }
            let file = if let read {
                try await read(access.url)
            } else if request.forEditing {
                try await SelectedTextFile.readForEditing(from: access.url)
            } else {
                try await SelectedTextFile.read(from: access.url)
            }
            return (file, access)
        }
    }

    func isOpeningForEditing(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.forEditing == true && pendingOpen?.droppedAccess == nil
    }

    var canReopenSelectedFile: Bool {
        guard let tab = tabs.selectedTab else { return false }
        return tab.isReadOnly && !tab.isComparisonSnapshot && canChangeTab
    }

    func requestReopenSelectedFile(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?) {
        guard canReopenSelectedFile, let id = tabs.selectedID else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: id, language: savedMenuLanguage))
    }

    func isReopeningFile(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.replacingTabID != nil && pendingOpen?.conflictID == nil
    }

    func isOpeningLatestAfterConflict(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.conflictID != nil
    }

    func openLatestAfterConflict(
        _ request: UUID, read: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile = {
            try await SelectedTextFile.readLatest(from: $0, matching: $1)
        }
    ) async {
        guard isOpeningLatestAfterConflict(request), let pendingOpen, let conflictID = pendingOpen.conflictID,
              let id = pendingOpen.replacingTabID, activeOpen == nil else { return }
        let owner = window
        let language = pendingOpen.language
        activeOpen = (.reading, language)
        defer {
            activeOpen = nil
            cancelOpen(request)
        }
        guard selectedOriginalSaveConflict?.id == conflictID, let access = selectedOriginalAccess[id],
              canContinueOpen(request), supportsEditableOriginals, canOutputSelectedSource,
              window?.attachedSheet == nil, let attempt = tabs.prepareOriginalSave(for: id) else { return }
        let unchanged = language.title("最新版を開けませんでした。手元の原稿はそのままです。",
                                      "Could not open the latest version. Your draft is unchanged.",
                                      "さいしんばんをひらけませんでした。てもとのげんこうはそのままです。")
        func canFinish() -> Bool {
            window === owner && selectedOriginalSaveConflict?.id == conflictID &&
                selectedOriginalAccess[id] === access && window?.attachedSheet == nil &&
                canOutputSelectedSource && canContinueOpen(request)
        }
        do {
            let latest = try await read(access.url, attempt.baseline)
            guard canFinish(), admitSourceToEditor(latest.source, language: language) else { return }
            guard let latestID = tabs.openLatestOriginal(latest, preserving: attempt) else {
                fileNotice = unchanged
                return
            }
            selectedOriginalAccess[id] = nil
            originalAccessNeedsReselection.remove(id)
            selectedOriginalAccess[latestID] = access
            originalSaveConflicts[id] = nil
            fileNotice = language.title("ディスクの最新版を編集用に開きました。手元の原稿は保存先を持たない別タブに残っています。",
                                        "Opened the latest disk version for editing. Your draft remains in its tab, without a save location.",
                                        "でぃすくのさいしんばんをへんしゅうようにひらきました。てもとのげんこうは、ほぞんさきのないべつのたぶにのこっています。")
        } catch is CancellationError {
            return
        } catch {
            guard canFinish() else { return }
            if error as? SelectedTextFile.ReadError == .changedWhileReading {
                fileNotice = unchanged + language.title(" 同じファイルであることを確認できません。比較または別名保存をお試しください。",
                    " Could not verify the same file. Try comparing versions or saving your draft under a new name.",
                    " おなじふぁいるかかくにんできません。くらべるか、べつのなまえでほぞんしてください。")
            } else {
                fileNotice = unchanged + " " + Self.readFailure(error, language: language)
            }
        }
    }

    private func enqueueOpen(_ request: OpenRequest) {
        exitNotice = nil
        fileNotice = nil
        pendingOpen = request
    }

    var cancellableOpenReadID: UUID? { activeOpen?.phase == .reading ? openRequest : nil }
    var isFinishingCancelledOpen: Bool { openRequest == nil && activeOpen != nil }

    /// Called only after a picker selection or an accepted drop, before reading its contents.
    func beginOpenRead(_ request: UUID) -> Bool {
        guard activeOpen?.phase == .choosing, canContinueOpen(request) else { return false }
        activeOpen?.phase = .reading
        return true
    }

    func cancelOpenRead(_ request: UUID) {
        guard cancellableOpenReadID == request else { return }
        cancelOpen(request)
    }

    func cancelOpen(_ request: UUID) {
        if openRequest == request { pendingOpen = nil }
    }

    func openSelectedFile(
        _ request: UUID, displayURL: () -> URL? = { nil }, read: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile?
    ) async {
        guard !isOpeningForEditing(request), !isOpeningDroppedFile(request), !isOpeningLatestAfterConflict(request) else { return }
        await finishOpen(request, displayURL: displayURL) { encoding in
            guard let file = try await read(encoding) else { return nil }
            return (file, nil)
        }
    }

    func previewDocumentIfRequested(_ url: URL, request: UUID) async throws -> Bool {
        guard let pendingOpen, pendingOpen.id == request, pendingOpen.legacyEncoding == nil,
              pendingOpen.replacingTabID == nil, pendingOpen.conflictID == nil,
              LocalImagePreview.supportsDocument(named: url.lastPathComponent) else { return false }
        let owner = window
        let preview = try await LocalImagePreview.readDocument(from: url)
        if window === owner, owner?.attachedSheet == nil, canContinueOpen(request) {
            imagePreviewReport = ImagePreviewReport(id: request, language: pendingOpen.language,
                                                    name: url.lastPathComponent, image: preview.image)
        }
        return true
    }

    func openSelectedFileForEditing(
        _ request: UUID, choose: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedOpenAccess?
    ) async {
        guard isOpeningForEditing(request), supportsEditableOriginals else { return }
        let owner = window
        await finishOpen(request) { encoding in
            guard let access = try await choose(encoding), window === owner, beginOpenRead(request) else { return nil }
            defer { withExtendedLifetime(access) {} }
            if try await previewDocumentIfRequested(access.url, request: request) { return nil }
            let file = try await SelectedTextFile.readForEditing(from: access.url, legacyEncoding: encoding)
            return (file, access)
        }
    }

    @discardableResult
    private func openEditableOriginal(_ file: SelectedTextFile, access: SelectedOpenAccess?, language: WorkspaceMenuLanguage) -> UUID? {
        guard let id = tabs.openEditable(file) else {
            fileNotice = language.title("同じ原本がすでに開いているか、タブが上限に達しています。",
                                        "The original is already open for editing, or the tab limit has been reached.",
                                        "おなじもとのふぁいるがすでにひらいているか、たぶがいっぱいです。")
            return nil
        }
        selectedOriginalAccess[id] = access
        return id
    }

    /// Only a direct file picker may attach a new grant, never a successful read
    /// by itself. A denied old grant remains reserved until this check succeeds.
    private func confirmOriginalAccess(_ file: SelectedTextFile, access: SelectedOpenAccess, for tab: ScratchTabs.Tab,
                                       replacing previous: SelectedOpenAccess?, request: UUID, owner: NSWindow?,
                                       language: WorkspaceMenuLanguage) async {
        guard let baseline = tab.originalSaveBaseline else { return }
        let generation = firstSaveWindowGeneration
        let selectedID = tabs.selectedID
        func matchesPickedVersion(_ picked: SelectedTextFile) -> Bool {
            baseline.version == picked.version && baseline.originalBytes == picked.originalBytes &&
                baseline.format.encoding == picked.format.encoding && SourceEquality.matches(baseline.name, picked.name)
        }
        let verified: SelectedTextFile?
        let pathMatches = previous.map { SourceEquality.matches($0.url.path, access.url.path) } ?? true
        if baseline.hasObservedParent, file.hasObservedParent, matchesPickedVersion(file),
           pathMatches {
            // Recheck the observed parent, exact leaf and pinned file under the new grant.
            verified = try? await SelectedTextFile.readLatest(from: access.url, matching: baseline)
        } else {
            verified = nil
        }
        guard !Task.isCancelled, firstSaveWindowGeneration == generation, window === owner,
              window?.attachedSheet == nil, canContinueOpen(request) else { return }
        guard tabs.selectedID == selectedID, selectedOriginalAccess[tab.id] === previous,
              previous == nil || originalAccessNeedsReselection.contains(tab.id),
              unverifiedOriginalSaves[tab.id] == nil,
              let liveTab = tabs.tabs.first(where: { $0.id == tab.id }), liveTab.document.revision == tab.document.revision,
              let live = liveTab.originalSaveBaseline, matchesPickedVersion(live),
              let verified, matchesPickedVersion(verified),
              !selectedOriginalAccess.contains(where: { id, held in
                  id != tab.id && SourceEquality.matches(held.url.path, access.url.path)
              }), tabs.select(tab.id) else {
            fileNotice = language.title(
                "開いたときと同じ原本と版を確認できなかったため、保存先は変更していません。編集中の原稿は別の名前で保存できます。",
                "Could not confirm the same original and version. The save location is unchanged. You can save your edits under a new name.",
                "おなじふぁいるとばんをかくにんできなかったため、ほぞんさきはかえていません。べつのなまえでほぞんできます。"
            )
            return
        }
        selectedOriginalAccess[tab.id] = access
        originalAccessNeedsReselection.remove(tab.id)
        fileNotice = previous == nil ? nil : language.title(
            "原本を選び直しました。まだ保存していません。⌘Sで保存を試してください。",
            "The original was selected again. Nothing has been saved yet. Press Command-S to retry saving.",
            "もとのふぁいるをえらびなおしました。まだほぞんしていません。⌘Sでもういちどほぞんをためしてください。"
        )
    }

    private func finishOpen(
        _ request: UUID, displayURL: () -> URL? = { nil },
        read: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> (SelectedTextFile, SelectedOpenAccess?)?
    ) async {
        guard let pendingOpen, pendingOpen.id == request, activeOpen == nil else { return }
        let owner = window
        let language = pendingOpen.language
        activeOpen = (.choosing, language)
        defer {
            activeOpen = nil
            cancelOpen(request)
        }
        guard canContinueOpen(request) else { return }
        do {
            // The editor may have regained focus and started composing during the read.
            guard let (file, access) = try await read(pendingOpen.legacyEncoding),
                  window === owner, canContinueOpen(request) else { return }
            let choseDirectly = pendingOpen.forEditing && pendingOpen.droppedAccess == nil &&
                pendingOpen.conflictID == nil && supportsEditableOriginals
            if pendingOpen.forEditing, let access, supportsEditableOriginals,
               let existing = tabs.tabs.first(where: { tab in
                   guard let held = selectedOriginalAccess[tab.id] else { return false }
                   return SourceEquality.matches(held.url.path, access.url.path)
               }), let baseline = existing.originalSaveBaseline {
                if choseDirectly, originalAccessNeedsReselection.contains(existing.id),
                   let previous = selectedOriginalAccess[existing.id] {
                    await confirmOriginalAccess(file, access: access, for: existing, replacing: previous,
                                                request: request, owner: owner, language: language)
                    return
                }
                // Otherwise reuse the native editor without changing its baseline or grant.
                guard baseline.workspaceTabFingerprint == file.workspaceTabFingerprint,
                      baseline.format.encoding == file.format.encoding else {
                    fileNotice = language.title(
                        "同じ場所の原稿が開いています。原本の版を比較してください。",
                        "A manuscript at the same path is already open. Compare versions from its tab.",
                        "おなじばしょのげんこうがひらいています。もとのはんをくらべてください。"
                    )
                    return
                }
                guard tabs.select(existing.id) else { return }
                if let change = reopenedDiskChange(for: existing, disk: file, language: language) {
                    currentFileNotice = .reopenedDiskChange(change)
                }
                return
            }
            if choseDirectly, let access, let unbound = tabs.tabs.first(where: { tab in
                selectedOriginalAccess[tab.id] == nil &&
                    tab.originalSaveBaseline?.version.identifiesSameObject(as: file.version) == true
            }) {
                await confirmOriginalAccess(file, access: access, for: unbound, replacing: nil,
                                            request: request, owner: owner, language: language)
                return
            }
            guard admitSourceToEditor(file.source, language: language) else { return }
            if pendingOpen.forEditing {
                guard let access, supportsEditableOriginals else { return }
                guard tabs.canCreateTab else {
                    fileNotice = language.title("新しい原稿を開くには、別のタブを閉じてください。",
                                                "Close another tab to open a new manuscript.",
                                                "あたらしいげんこうをひらくには、べつのたぶをとじてください。")
                    return
                }
                if let opened = openEditableOriginal(file, access: access, language: language), choseDirectly {
                    await requestWorkspaceForDocument(opened) { window === owner && canContinueOpen(request) }
                }
            } else if let replacingID = pendingOpen.replacingTabID {
                switch (pendingOpen.legacyEncoding, file.format.encoding) {
                case let (.some(requested), .legacyJapanese(actual)) where requested == actual:
                    break
                case (.none, .utf8), (.none, .utf8BOM), (.none, .utf16LE), (.none, .utf16BE):
                    break
                default:
                    fileNotice = language.title("指定した文字コードで読み直せませんでした。元のタブはそのままです。",
                                                "Could not reopen with the selected encoding. The original tab is unchanged.",
                                                "えらんだもじこーどでよみなおせませんでした。もとのたぶはそのままです。")
                    return
                }
                guard tabs.reopenReadOnly(file, replacing: replacingID) else {
                    fileNotice = language.title(
                        "開いたときと同じ版のファイルではないため、読み直しませんでした。別のタブで開いて確認してください。",
                        "The selected file does not match the version you opened. Open it in a separate tab to review it.",
                        "ひらいたときとおなじばんではないため、よみなおしませんでした。べつのたぶでひらいてかくにんしてください。"
                    )
                    return
                }
                if let id = tabs.selectedID { openedPaths[id] = displayURL()?.path(percentEncoded: false) }
            } else if let opened = tabs.openReadOnly(file) {
                openedPaths[opened] = (access?.url ?? displayURL())?.path(percentEncoded: false)
            } else {
                fileNotice = language.title("開けませんでした。別のタブを閉じてから、もう一度お試しください。",
                                            "Could not open the file. Close another tab and try again.",
                                            "ひらけませんでした。べつのたぶをとじてから、もういちどおためしください。")
            }
        } catch is CancellationError {
            return
        } catch {
            guard window === owner, canContinueOpen(request) else { return }
            let failure = pendingOpen.replacingTabID == nil
                ? language.title("開けませんでした。", "Could not open the file. ", "ひらけませんでした。")
                : language.title("読み直せませんでした。", "Could not reopen the file. ", "よみなおせませんでした。")
            fileNotice = failure + Self.readFailure(error, language: language)
        }
    }

    private func canContinueOpen(_ request: UUID) -> Bool {
        guard !Task.isCancelled, let pendingOpen, pendingOpen.id == request else { return false }
        if pendingOpen.droppedAccess != nil, window == nil || window?.attachedSheet != nil { return false }
        if let replacingID = pendingOpen.replacingTabID, tabs.selectedID != replacingID {
            fileNotice = pendingOpen.language.title("選択中のタブが変わったため、読み直しませんでした。",
                                                    "The selected tab changed, so the file was not reopened.",
                                                    "えらんだたぶがかわったため、よみなおしませんでした。")
            return false
        }
        guard !tabs.isComposing, !hasNativeMarkedText else {
            fileNotice = pendingOpen.language.title("変換を確定またはキャンセルしてから、もう一度ファイルを開いてください。",
                                                    "Confirm or cancel text composition, then try opening the file again.",
                                                    "へんかんをかくていするか、とりけしてから、もういちどふぁいるをひらいてください。")
            return false
        }
        return true
    }

    func newTab() {
        guard canAddTab else { return }
        tabs.newTab()
    }
}
