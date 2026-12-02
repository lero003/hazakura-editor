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
            language.title("\(format.name)を書き出せませんでした。", "Could not export \(format.name). ",
                           "\(format.name)をかきだせませんでした。") + reason
        }
        fileprivate var phase: Phase = .picking
        fileprivate struct EPUBDetails {
            let metadata: MarkdownEPUBExport.Metadata
            let cover: EPUBCover?
        }
        fileprivate var epubDetails: EPUBDetails?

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
        var writeHTML: @Sendable (String, URL) async throws -> Void = SelectedTextCopyWriter.writeHTML
        var renderPDF: @MainActor (String) async throws -> Data = MarkdownPDFExport.render
        var writePDF: @Sendable (Data, URL) async throws -> Void = SelectedTextCopyWriter.writePDF
        var renderEPUB: @Sendable (String, MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data = MarkdownEPUBExport.render
        var writeEPUB: @Sendable (Data, URL) async throws -> Void = SelectedTextCopyWriter.writeEPUB
        var renderBookEPUB: @Sendable ([MarkdownBookPreview.Source], MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data = MarkdownEPUBExport.renderBook
    }

    enum ComparisonPresentation { case sheet, pane }

    private struct ComparisonRequest: Identifiable {
        let id = UUID()
        let presentation: ComparisonPresentation
        let documentID: UUID
        let revision: UInt64
        let baseline: SelectedTextFile
        let draftSource: String
        let language: WorkspaceMenuLanguage
    }

    struct ComparisonReport: Identifiable {
        let id: UUID
        fileprivate let documentID: UUID
        fileprivate let revision: UInt64
        let comparison: OriginalFileComparison
        let language: WorkspaceMenuLanguage
        let diskTabRejection: EditorSourceAdmission.Rejection?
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

    private struct FolderCatalogRequest {
        let id = UUID()
        let presentation: FolderCatalogPresentation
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

    struct FolderEntryRead {
        let file: SelectedTextFile
        let folderAccess: SelectedOpenAccess?

        init(file: SelectedTextFile, folderAccess: SelectedOpenAccess? = nil) {
            self.file = file
            self.folderAccess = folderAccess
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

    struct MarkdownPreviewRevision: Hashable {
        let presentationID: UUID
        let documentID: UUID
        let revision: UInt64
    }

    struct MarkdownPreviewSnapshot: Identifiable {
        let id = UUID()
        let documentID: UUID
        let revision: UInt64
        let title: String
        let source: String
        let readingResume: MarkdownReadingResume
        let language: WorkspaceMenuLanguage
    }

    struct SourceNavigationRequest: Identifiable {
        let id = UUID()
        fileprivate let documentID: UUID
        fileprivate let revision: UInt64
        let title: String
    }

    struct SourceSearchReport: Identifiable {
        let id: UUID
        let results: SourceSearch.Results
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

    @ObservationIgnored private var firstSaveWindowGeneration = UUID()
    @ObservationIgnored weak var window: NSWindow? {
        didSet {
            if oldValue !== window {
                activeAssistReview?.cancel()
                latestAppliedAssist = nil
                appliedAssistReview = nil
                pendingSourceReplacement = nil
                if let id = sourceSearchRequest?.id { dismissSourceSearch(id) }
                if let id = coreAIManagementRequest?.id { dismissCoreAIManagement(id) }
                if let id = cancellableOriginalSaveID { cancelOriginalSave(id) }
                firstSaveWindowGeneration = UUID()
                if let id = firstSaveRequest?.id { cancelFirstSave(id) }
                if let pendingOpen, pendingOpen.droppedAccess != nil { cancelOpen(pendingOpen.id) }
                selectedOriginalAccess.removeAll()
                originalSaveConflicts.removeAll()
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

    var tabs: ScratchTabs {
        didSet {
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
            for id in copyWrittenRevisions.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                copyWrittenRevisions[id] = nil
            }
            for id in selectedOriginalAccess.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                selectedOriginalAccess[id] = nil
                unverifiedOriginalSaves[id] = nil
                originalSaveConflicts[id] = nil
            }
            // Includes tabs opened/closed through picker, recovery, and other non-tab-button paths.
            if let request = lineJumpRequest, !matchesSourceNavigation(request) {
                dismissLineJump(request.id)
            }
            if let request = sourceSearchRequest, !matchesSourceNavigation(request) {
                dismissSourceSearch(request.id)
            }
            if let report = paneComparisonReport, !isSelectedComparisonRevision(report) {
                paneComparisonReport = nil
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
    }

    private var selectedOriginalAccess: [UUID: SelectedOpenAccess] = [:]
    struct OriginalSaveConflict {
        let id: UUID
        let language: WorkspaceMenuLanguage
    }

    enum OriginalSaveConflictAction {
        case compare, saveCopy
    }

    private var originalSaveConflicts: [UUID: OriginalSaveConflict] = [:]
    var selectedOriginalSaveConflict: OriginalSaveConflict? {
        guard let id = tabs.selectedID else { return nil }
        return originalSaveConflicts[id]
    }

    func performOriginalSaveConflictAction(_ action: OriginalSaveConflictAction, conflictID: UUID) {
        guard selectedOriginalSaveConflict?.id == conflictID else { return }
        switch action {
        case .compare: requestOriginalComparison()
        case .saveCopy: requestSaveCopy()
        }
    }

    private var unverifiedOriginalSaves: [UUID: String] = [:]
    var selectedOriginalSaveWarning: String? {
        guard let id = tabs.selectedID else { return nil }
        return unverifiedOriginalSaves[id]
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
    var openRequest: UUID? { pendingOpen?.id }
    private enum OpenPhase { case choosing, reading }
    // Cancellation invalidates the request but keeps its slot and display language until the picker/read returns.
    private var activeOpen: (phase: OpenPhase, language: WorkspaceMenuLanguage)?
    var openOperationLanguage: WorkspaceMenuLanguage? { pendingOpen?.language ?? activeOpen?.language }
    private var pendingFolderCatalog: FolderCatalogRequest?
    private(set) var recentWorkspace: RecentWorkspaceStore.Record?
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
    struct FirstSaveRequest {
        let attempt: ScratchTabs.FirstSaveAttempt
        let language: WorkspaceMenuLanguage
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
    private var readingComparison: (id: UUID, language: WorkspaceMenuLanguage)?
    private(set) var comparisonReport: ComparisonReport?
    // Presentation only: unlike the sheet, this does not reserve the editing slot.
    private(set) var paneComparisonReport: ComparisonReport?
    private(set) var markdownPreview: MarkdownPreviewSnapshot?
    private(set) var bookPreviewRequest: BookPreviewRequest?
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
    private(set) var isLMode = false
    private(set) var isZenMode = false
    private var hiddenSidePanes: Set<SidePane>
    private var preferredSidePaneWidths: [SidePane: CGFloat] = [:]
    // One identity per right-pane presentation; nil until the layout reports it visible.
    private(set) var workspacePreviewPresentationID: UUID?
    // Scrolling updates only this live-tab state, not the editor or the open sheet.
    @ObservationIgnored private var markdownReadingPositions: [UUID: (revision: UInt64, blockIndex: Int, anchor: MarkdownReadingAnchor?)] = [:]
    private var sourceReveal: SourceReveal?
    private var pendingSourceReplacement: SourceReplacement?
    var readySourceReplacementID: UUID? { pendingSourceReplacement?.request.id }
    private(set) var lineJumpRequest: SourceNavigationRequest?
    private(set) var sourceSearchRequest: SourceNavigationRequest?
    @ObservationIgnored private var sourceSearchRunID: UUID?
    @ObservationIgnored private var sourceSearchReport: SourceSearchReport?
    private enum FileNotice {
        case ordinary(String)
        case blockedByComposition(String)
        case sourceReplacementRejected
        case nativeEditLimit(documentID: UUID, revision: UInt64, message: String)
        case originalSaved(documentID: UUID, revision: UInt64, message: String)
    }

    private var currentFileNotice: FileNotice?
    private(set) var fileNotice: String? {
        get {
            switch currentFileNotice {
            case .ordinary(let message), .blockedByComposition(let message): return message
            case .sourceReplacementRejected: return "対象の原稿や入力状態を確認できなかったため、置換していません。"
            case .nativeEditLimit(let id, let revision, let message), .originalSaved(let id, let revision, let message):
                guard let tab = tabs.selectedTab, tab.id == id, tab.document.revision == revision,
                      !tabs.isComposing else { return nil }
                return message
            case nil: return nil
            }
        }
        set { currentFileNotice = newValue.map(FileNotice.ordinary) }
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
    let assistSystemCoordinator: AssistGenerationCoordinator?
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
         onMenuLanguageChange: @escaping @MainActor () -> Void = {}) {
        tabs = ScratchTabs(source: source)
        self.recovery = recovery
        self.recoveryUnavailable = recoveryUnavailable
        self.assistSystemCoordinator = assistSystemCoordinator
        self.coreAIManagementAccess = coreAIManagementAccess
        self.bookCompositionStore = bookCompositionStore
        self.appearanceStore = appearanceStore
        self.recentWorkspaceStore = recentWorkspaceStore
        recentWorkspace = recentWorkspaceStore?.load()
        self.onMenuLanguageChange = onMenuLanguageChange
        hiddenSidePanes = appearanceStore?.loadHiddenSidePanes() ?? []
    }

    var comparisonRequestID: UUID? { comparisonRequest?.id }
    var comparisonOperationLanguage: WorkspaceMenuLanguage? { comparisonRequest?.language ?? readingComparison?.language }
    var isFinishingCancelledComparison: Bool { comparisonRequest == nil && readingComparison != nil }
    private var hasFolderCatalogOperation: Bool {
        folderCatalogRequest != nil || activeFolderReadID != nil || folderCatalogReport != nil || folderEntryOpening != nil
    }
    var isBusy: Bool { pendingDiscard != nil || hasExclusiveOperation }
    private var hasExclusiveOperation: Bool { comparisonReport != nil || hasOperationBesidesComparisonReport }
    private var hasOperationBesidesComparisonReport: Bool {
        openRequest != nil || activeOpen != nil || hasFolderCatalogOperation || isSavingOriginal ||
            firstSaveRequest != nil || saveCopyRequest != nil || exportRequest != nil ||
            comparisonRequest != nil || readingComparison != nil || markdownPreview != nil || bookPreviewRequest != nil ||
            assistReviewSample != nil || appliedAssistReview != nil || lineJumpRequest != nil || sourceSearchRequest != nil || appearanceSettingsRequest != nil ||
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

    func requestTabClose() {
        guard let window, window.isVisible, window.isKeyWindow, let id = prepareTabClose() else { return }
        presentTabDiscard(id, in: window)
    }

    /// Closes a clean tab or reserves the confirmation before any UI is presented.
    @discardableResult
    func prepareTabClose() -> UUID? {
        guard canRequestTabClose, case let .confirm(ticket) = tabs.requestCloseSelected() else { return nil }
        let request = TabDiscardRequest(ticket: ticket)
        pendingDiscard = request
        return request.id
    }

    func invalidateTabDiscard() { pendingDiscard = nil }

    private func presentTabDiscard(_ id: UUID, in window: NSWindow) {
        let alert = DraftDiscardAlert.make(scope: .tab, language: appearanceStore?.loadMenuLanguage() ?? .japanese,
                                           includesRecovery: recovery != nil)
        alert.beginSheetModal(for: window) { [weak self, weak window] result in
            guard let self else { return }
            let approved = result == .alertSecondButtonReturn && window != nil && window === self.window
            self.resolveTabDiscard(id, discard: approved)
        }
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

    var canEditSource: Bool {
        !isDiscarding && !hasFolderCatalogOperation && saveCopyRequest == nil && exportRequest == nil && comparisonRequest == nil &&
            readingComparison == nil && comparisonReport == nil && markdownPreview == nil && bookPreviewRequest == nil &&
            assistReviewSample == nil && appliedAssistReview == nil && lineJumpRequest == nil && sourceSearchRequest == nil && appearanceSettingsRequest == nil &&
            coreAIManagementRequest == nil
    }
    private var canStartPresentationAction: Bool {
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
        isLMode.toggle()
    }

    var canToggleZenMode: Bool {
        canStartPresentationAction && (isZenMode || tabs.selectedID != nil)
    }

    func toggleZenMode() {
        guard canToggleZenMode else { return }
        isZenMode.toggle()
        if isZenMode {
            retireDocumentsPanePresentation()
            retireMarkdownPanePresentation()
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
        case system, light, dark

        var title: String { menuTitle(in: .japanese) }

        func menuTitle(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .system: language.title("システム設定に従う", "Follow System Settings", "しすてむのせっていにしたがう")
            case .light: language.title("ライト", "Light", "らいと")
            case .dark: language.title("ダーク", "Dark", "だーく")
            }
        }
    }

    // The explicit window override is the only state. Effective appearance may be inherited.
    var appearance: Appearance {
        switch window?.appearance?.name {
        case .aqua: .light
        case .darkAqua: .dark
        default: .system
        }
    }

    struct AppearanceSettingsRequest: Identifiable {
        let id = UUID()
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

    func requestAppearanceSettings() {
        guard canRequestAppearanceSettings, let appearanceStore else { return }
        appearanceSettingsRequest = AppearanceSettingsRequest(
            initialChoice: appearance, initialReaderTextSize: readerTextSizeDefault,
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
        menuLanguage: WorkspaceMenuLanguage? = nil, resettingPreferences: Bool = false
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
        dismissAppearanceSettings(id)
        if language != request.initialMenuLanguage { onMenuLanguageChange() }
        return true
    }

    // Called while constructing a new window, before any editor interaction. Never writes preferences.
    func restoreAppearance() {
        guard let window, let appearanceStore else { return }
        Self.applyAppearance(appearanceStore.load(), to: window)
    }

    func setAppearance(_ choice: Appearance) {
        guard let window, canSetAppearance else { return }
        applyAndSaveAppearance(choice, to: window)
    }

    @discardableResult
    private func applyAndSaveAppearance(_ choice: Appearance, to window: NSWindow) -> Bool {
        guard Self.applyAppearance(choice, to: window) else { return false }
        appearanceStore?.save(choice)
        return true
    }

    @discardableResult
    private static func applyAppearance(_ choice: Appearance, to window: NSWindow) -> Bool {
        switch choice {
        case .system:
            window.appearance = nil
        case .light, .dark:
            let name: NSAppearance.Name = choice == .light ? .aqua : .darkAqua
            guard let appearance = NSAppearance(named: name) else { return false }
            window.appearance = appearance
        }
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

    func dismissBookPreview(_ id: UUID) {
        guard bookPreviewRequest?.id == id else { return }
        bookPreviewRequest = nil
        confirmedBookInput = nil
    }

    /// Reserve the confirmed book; selecting a new destination is a separate action on the parent window.
    func prepareBookEPUB(_ id: UUID) -> Bool {
        guard bookPreviewRequest?.id == id, exportRequest == nil, let book = confirmedBookInput else { return false }
        let request = ExportRequest(format: .epub, language: savedMenuLanguage, input: .book(book), phase: .waitingForBookMetadata)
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
        guard !isZenMode, showsSidePane(.preview), let presentationID = workspacePreviewPresentationID,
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

    private func captureSelectedMarkdownPreview(language: WorkspaceMenuLanguage) -> MarkdownPreviewSnapshot? {
        guard let selected = tabs.selectedTab else { return nil }
        let revision = selected.document.revision
        let resume: MarkdownReadingResume
        if let position = markdownReadingPositions[selected.id] {
            resume = position.revision == revision ? .sameRevision(position.blockIndex) : .changedRevision(position.anchor)
        } else {
            resume = .start
        }
        return MarkdownPreviewSnapshot(
            documentID: selected.id, revision: revision, title: Self.title(for: selected, language: language),
            source: selected.document.source, readingResume: resume, language: language
        )
    }

    func isMarkdownPreviewCurrent(_ snapshot: MarkdownPreviewSnapshot) -> Bool {
        guard let selected = tabs.selectedTab else { return false }
        return selected.id == snapshot.documentID && selected.document.revision == snapshot.revision
    }

    /// The pane's action is tied to the document and revision that offered it.
    func requestMarkdownPreview(fromPane revision: MarkdownPreviewRevision) {
        guard canOfferMarkdownPaneAction(for: revision) else { return }
        requestMarkdownPreview()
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
        guard markdownPreview == nil, bookPreviewRequest == nil, lineJumpRequest == nil, sourceSearchRequest == nil else { return nil }
        return sourceReveal?.id
    }

    func sourceRevealNeedsFocus(_ id: UUID, documentID: UUID) -> Bool {
        readySourceRevealID == id && sourceReveal?.documentID == documentID && sourceReveal?.focusesEditor == true
    }

    func requestBookReveal(_ id: UUID, chapterID: UUID, offset: Int) -> Bool {
        let changesTab = tabs.selectedID != chapterID
        guard bookPreviewRequest?.id == id, sourceReveal == nil, !tabs.isComposing, !hasNativeMarkedText,
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let input = confirmedBookInput, let revision = input.revisions[chapterID],
              let source = input.sources.first(where: { $0.id == chapterID })?.text,
              let tab = tabs.tabs.first(where: { $0.id == chapterID }), tab.document.revision == revision,
              SourceEquality.matches(tab.document.source, source), Self.isValidHeadingOffset(offset, in: source),
              tabs.select(chapterID) else { return false }
        sourceReveal = SourceReveal(id: id, documentID: chapterID, revision: revision, source: source,
                                    range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、見出しに移動していません。", focusesEditor: changesTab)
        dismissBookPreview(id)
        return true
    }

    func requestMarkdownReveal(_ previewID: UUID, offset: Int) -> Bool {
        guard let preview = markdownPreview, preview.id == previewID, sourceReveal == nil,
              !tabs.isComposing, !hasNativeMarkedText, let selected = tabs.selectedTab, selected.id == preview.documentID,
              selected.document.revision == preview.revision, Self.isValidHeadingOffset(offset, in: preview.source) else { return false }
        sourceReveal = SourceReveal(id: previewID, documentID: preview.documentID, revision: preview.revision,
                                    source: preview.source, range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、見出しに移動していません。")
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
        return tab.document.source.utf8.count <= 2 * 1024 * 1024
    }

    var canRequestLineJump: Bool { canOpenSourceNavigation }

    func requestLineJump() {
        guard canRequestLineJump, let tab = tabs.selectedTab else { return }
        sourceReveal = nil
        lineJumpRequest = SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision, title: Self.title(for: tab))
    }

    func dismissLineJump(_ id: UUID) {
        guard lineJumpRequest?.id == id else { return }
        lineJumpRequest = nil
    }

    func confirmLineJump(_ id: UUID, line: Int) -> Bool {
        guard let request = lineJumpRequest, request.id == id, matchesSourceNavigation(request),
              let tab = tabs.selectedTab,
              let offset = SourceLineLookup.utf16Offset(of: line, in: tab.document.source) else { return false }
        sourceReveal = SourceReveal(id: id, documentID: tab.id, revision: request.revision,
                                    source: tab.document.source, range: NSRange(location: offset, length: 0),
                                    changedNotice: "原稿が変わったため、指定の行に移動していません。")
        lineJumpRequest = nil
        return true
    }

    var canRequestSourceSearch: Bool { canOpenSourceNavigation }

    func requestSourceSearch() {
        guard canRequestSourceSearch, let tab = tabs.selectedTab else { return }
        sourceReveal = nil
        sourceSearchRequest = SourceNavigationRequest(documentID: tab.id, revision: tab.document.revision,
                                                     title: Self.title(for: tab))
    }

    private func matchesSourceNavigation(_ request: SourceNavigationRequest) -> Bool {
        !tabs.isComposing && !hasNativeMarkedText && tabs.selectedID == request.documentID &&
            tabs.selectedTab?.document.revision == request.revision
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
        guard !Task.isCancelled, let request = sourceSearchRequest, request.id == id,
              matchesSourceNavigation(request), let source = tabs.selectedTab?.document.source else { return nil }
        let runID = UUID()
        sourceSearchRunID = runID
        sourceSearchReport = nil
        let results = await scan(source, query)
        guard !Task.isCancelled, sourceSearchRunID == runID,
              sourceSearchRequest?.id == id, matchesSourceNavigation(request), let results else { return nil }
        let report = SourceSearchReport(id: runID, results: results)
        sourceSearchReport = report
        return report
    }

    @concurrent private nonisolated static func scanSource(_ source: String, for query: String) async -> SourceSearch.Results? {
        SourceSearch.search(query, in: source)
    }

    func selectSourceSearchMatch(_ id: UUID, reportID: UUID, matchID: Int) -> Bool {
        guard let request = sourceSearchRequest, request.id == id, matchesSourceNavigation(request),
              let tab = tabs.selectedTab, let report = sourceSearchReport, report.id == reportID,
              let match = report.results.matches.first(where: { $0.id == matchID }) else { return false }
        sourceReveal = SourceReveal(id: id, documentID: request.documentID, revision: request.revision,
                                    source: tab.document.source, range: match.range,
                                    changedNotice: "原稿が変わったため、検索結果に移動していません。")
        dismissSourceSearch(id)
        return true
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
              pendingSourceReplacement == nil,
              (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
              let report = sourceSearchReport, report.id == reportID,
              let source = tabs.selectedTab?.document.source, SourceSearch.canUseReplacement(text) else { return false }
        let matches: [SourceSearch.Match]
        switch scope {
        case .match(let matchID):
            guard let match = report.results.matches.first(where: { $0.id == matchID }) else { return false }
            matches = [match]
        case .all:
            guard !report.results.hasMore else { return false }
            matches = report.results.matches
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
            currentFileNotice = .sourceReplacementRejected
            return
        }
    }

    func cancelSourceNavigation() {
        pendingSourceReplacement = nil
        lineJumpRequest = nil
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
            fileNotice = reveal.changedNotice
            return nil
        }
        return reveal.range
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
        guard canOfferPaneOriginalComparison(for: revision) else { return }
        requestOriginalComparison(in: .pane)
    }

    func requestOriginalComparison() {
        requestOriginalComparison(in: .sheet)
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
        return invalidatePaneComparison()
    }

    private func retireMarkdownPanePresentation() {
        // An explicit close/reopen can happen before SwiftUI reports a layout change.
        if workspacePreviewPresentationID != nil { workspacePreviewPresentationID = UUID() }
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
              !hasOperationBesidesComparisonReport, tabs.canCreateTab, !hasNativeMarkedText,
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
        compare: @MainActor (SelectedTextFile, SelectedTextFile, String) async -> OriginalFileComparison
    ) async {
        guard let request = comparisonRequest, request.id == id, readingComparison == nil else { return }
        readingComparison = (id, request.language)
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
            guard let disk = try await readSelected(legacyEncoding), canFinishOriginalComparison(request) else { return }
            if let legacyEncoding, disk.format.encoding != .legacyJapanese(legacyEncoding) {
                throw SelectedTextFile.ReadError.invalidLegacyEncoding
            }
            let comparison = await compare(request.baseline, disk, request.draftSource)
            // Keep the read slot reserved through calculation, then revalidate before displaying it.
            guard canFinishOriginalComparison(request) else { return }
            let report = ComparisonReport(id: id, documentID: request.documentID,
                                          revision: request.revision, comparison: comparison, language: request.language,
                                          diskTabRejection: comparison.diskStatus == .modified
                                              ? EditorSourceAdmission.rejection(for: comparison.disk.source) : nil)
            switch request.presentation {
            case .sheet: comparisonReport = report
            case .pane: paneComparisonReport = report
            }
        } catch is CancellationError {
            // Cancelling the picker or the read must not publish a comparison.
        } catch {
            guard canFinishOriginalComparison(request) else { return }
            let language = request.language
            let prefix = language.title("比較先を読み取れませんでした。", "Could not read the file for comparison. ",
                                        "くらべるふぁいるをよみとれませんでした。")
            fileNotice = prefix + Self.readFailure(error, language: language)
        }
    }

    @concurrent private nonisolated static func compareOriginal(
        _ baseline: SelectedTextFile, _ disk: SelectedTextFile, _ draft: String
    ) async -> OriginalFileComparison {
        OriginalFileComparison(baseline: baseline, disk: disk, draftSource: draft)
    }

    private func canFinishOriginalComparison(_ request: ComparisonRequest) -> Bool {
        !Task.isCancelled && comparisonRequest?.id == request.id && validateComparisonSource(request)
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
    var canRequestFolderCatalog: Bool { !isBusy && folderInputIsCommitted && window?.attachedSheet == nil }

    var remembersWorkspace: Bool { recentWorkspaceStore != nil }
    var canRequestRecentWorkspace: Bool { recentWorkspace != nil && canRequestFolderCatalog && !isZenMode }

    func requestRecentWorkspace() {
        guard canRequestRecentWorkspace, let recentWorkspace else { return }
        enqueueFolderCatalog(.sidebarRecent(recentWorkspace))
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

    private func enqueueFolderCatalog(_ presentation: FolderCatalogPresentation) {
        fileNotice = nil
        exitNotice = nil
        pendingFolderCatalog = FolderCatalogRequest(presentation: presentation, language: savedMenuLanguage)
    }

    func folderCatalogLanguage(for id: UUID) -> WorkspaceMenuLanguage? {
        guard let request = pendingFolderCatalog, request.id == id else { return nil }
        return request.language
    }

    func folderCatalogPresentation(for id: UUID) -> FolderCatalogPresentation? {
        guard let request = pendingFolderCatalog, request.id == id else { return nil }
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
        sidebarRootAccess = nil
        sidebarFolderTrail = []
        sidebarFolderURLs = []
    }

    func clearFolderCatalog() {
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
        guard let report, report.id == reportID,
              folderEntryOpening == nil, activeFolderReadID == nil, canOpenFolderEntry,
              let entry = report.catalog.entries.first(where: { $0.id == entryID }) else { return false }
        // A modal list and its reselection are one flow. Sidebar rows can outlive a settings change.
        let language = sidebarPresentationID == nil ? report.language : savedMenuLanguage
        folderEntryOpening = FolderEntryOpening(catalog: report.catalog, entry: entry,
                                               sidebarPresentationID: sidebarPresentationID,
                                               sidebarReportID: sidebarPresentationID == nil ? nil : report.id,
                                               language: language,
                                               forEditing: sidebarPresentationID != nil && supportsEditableOriginals)
        return true
    }

    func startOpeningFolderEntry(_ id: UUID) {
        guard folderEntryOpening?.id == id, folderEntryOpening?.hasStarted == false,
              activeFolderReadID == nil, canOpenFolderEntry else { return }
        folderEntryOpening?.hasStarted = true
    }

    func cancelFolderEntry(_ id: UUID) {
        guard folderEntryOpening?.id == id else { return }
        folderEntryOpening = nil
    }

    func canReadFolderEntry(_ id: UUID) -> Bool {
        guard canOpenFolderEntry, let opening = folderEntryOpening,
              opening.id == id, opening.hasStarted else { return false }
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
                let file = try await opening.catalog.readEntry(opening.entry.id, from: access.url)
                result = FolderEntryRead(file: file, folderAccess: access)
            } else {
                result = try await read(opening)
            }
            guard let result, !Task.isCancelled, window === owner, canReadFolderEntry(id),
                  admitSourceToEditor(result.file.source, language: opening.language) else { return }
            if opening.forEditing, supportsEditableOriginals, owner != nil,
               let folderAccess = result.folderAccess,
               let url = opening.catalog.originalURL(for: opening.entry.id, in: folderAccess.url, reading: result.file) {
                openEditableOriginal(result.file, access: SelectedOpenAccess(validatedDescendant: url, retaining: folderAccess),
                                     language: opening.language)
            } else if tabs.openReadOnly(result.file) != nil, opening.forEditing {
                fileNotice = opening.language.title(
                    "原本の保存先を確認できなかったため、読み取り専用で開きました。編集するにはファイルを直接開くか、編集用コピーを作成してください。",
                    "Opened read-only because the original save location could not be verified. Open the file directly or make an editable copy.",
                    "もとのほぞんさきをかくにんできなかったため、よみとりせんようでひらきました。へんしゅうするには、ふぁいるをちょくせつひらくか、へんしゅうようのこぴーをつくってください。"
                )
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
                reason = Self.readFailure(error, language: language)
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
            activeFolderReadID = nil
            cancelFolderCatalog(id)
        }
        guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
        do {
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
                newRootAccess = access
                pickedRoot = true
                snapshot = try await SelectedFolderCatalog.read(from: access.url, includingSubfolders: true)
            case let .sidebarRecent(record):
                guard let store = recentWorkspaceStore, let owner = window, owner.attachedSheet == nil else { return }
                do {
                    (newRootAccess, snapshot) = try await store.read(record)
                } catch let reason as RecentWorkspaceStore.OpenError {
                    guard let reselectRecentRoot, window === owner, !Task.isCancelled, folderInputIsCommitted,
                          folderCatalogPresentation(for: id) != nil,
                          let access = try await reselectRecentRoot(reason), window === owner, !Task.isCancelled,
                          folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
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
            if pickedRoot, let store = recentWorkspaceStore, let access = newRootAccess {
                let record = try? await RecentWorkspaceStore.makeRecord(for: access.url, catalog: snapshot, scope: store.scope)
                guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
                store.save(record)
                recentWorkspace = record
                if record == nil {
                    fileNotice = request.language.title("フォルダを開きました。次回はフォルダを選び直してください。",
                                                        "Folder opened. Select it again next time.",
                                                        "ふぉるだをひらきました。つぎはふぉるだをえらびなおしてください。")
                }
            }
            let report = FolderCatalogReport(id: id, catalog: snapshot, language: request.language)
            switch request.presentation {
            case .sheet: folderCatalogReport = report
            case .sidebar, .sidebarRecent:
                if case .sidebarRecent = request.presentation { hiddenSidePanes.remove(.documents) }
                sidebarRootAccess = newRootAccess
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
            let limit = SelectedFolderCatalog.entryLimit
            let reason: String = switch error as? SelectedFolderCatalog.ScanError {
            case .tooManyEntries:
                language.title("直下に\(limit)件以下の項目があるフォルダを選んでください。",
                               "Choose a folder with at most \(limit) items directly inside it.",
                               "すぐしたにあるこうもくが\(limit)けんまでのふぉるだをえらんでください。")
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
            language.title("UTF-8換算で64 KiBを超える段落があるため、原稿タブに開けません。元の内容は変更していません。",
                           "This cannot open in a document tab because a paragraph exceeds 64 KiB in UTF-8. The source is unchanged.",
                           "UTF-8で64 KiBをこえるだんらくがあるため、げんこうたぶにひらけません。もとのないようはかえていません。")
        case .tooManyLines:
            language.title("10万行を超えるため、原稿タブに開けません。元の内容は変更していません。",
                           "This cannot open in a document tab because it exceeds 100,000 lines. The source is unchanged.",
                           "10まんぎょうをこえるため、げんこうたぶにひらけません。もとのないようはかえていません。")
        }
    }

    static func editorReplacementLimitNotice(_ rejection: EditorSourceAdmission.Rejection, language: WorkspaceMenuLanguage) -> String {
        switch rejection {
        case .paragraphTooLong:
            language.title("変更後の段落がUTF-8換算で64 KiBを超えるため、反映していません。変更を小さくするか、段落を分けてください。",
                           "The edit was not applied because a paragraph would exceed 64 KiB in UTF-8. Try a smaller change or split the paragraph.",
                           "へんこうごのだんらくがUTF-8で64 KiBをこえるため、はんえいしていません。へんこうをちいさくするか、だんらくをわけてください。")
        case .tooManyLines:
            language.title("変更後に10万行を超えるため、反映していません。変更を小さくするか、原稿を分けてください。",
                           "The edit was not applied because it would exceed 100,000 lines. Try a smaller change or split the document.",
                           "へんこうごに10まんぎょうをこえるため、はんえいしていません。へんこうをちいさくするか、げんこうをわけてください。")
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

    static func readFailure(_ error: Error, language: WorkspaceMenuLanguage = .japanese) -> String {
        switch error as? SelectedTextFile.ReadError {
        case .tooLarge:
            language.title("2 MiB以下のテキストを選んでください。", "Choose a text file of 2 MiB or less.", "2 MiBまでのてきすとをえらんでください。")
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
            language.title("このファイルの本文はまだダウンロードされていません。Mac上にあるファイルを選んでください。",
                           "The file’s contents have not been downloaded. Choose a file that is available on this Mac.",
                           "このふぁいるのほんぶんはまだだうんろーどされていません。このMacにあるふぁいるをえらんでください。")
        case .notRegularFile, .invalidLocation:
            language.title("通常のテキストファイルを選んでください。", "Choose a regular text file.", "ふつうのてきすとふぁいるをえらんでください。")
        case .accessDenied, nil:
            language.title("ファイルを読み取れません。リンク先ではなくファイルそのものを選び、アクセス権も確認してください。",
                           "Choose the file itself rather than a link, and check that you have permission to read it.",
                           "りんくではなくふぁいるそのものをえらび、よみとるけんげんがあるかたしかめてください。")
        }
    }
    var canSaveDocument: Bool { canSaveOriginal || canSaveNewDraft }

    private var canSaveNewDraft: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab else { return false }
        return !tab.isReadOnly && tab.originalSaveBaseline == nil
    }

    func requestDocumentSave() {
        if tabs.selectedTab?.originalSaveBaseline == nil {
            requestFirstSave()
        } else {
            requestOriginalSave()
        }
    }

    @discardableResult
    func requestFirstSave() -> UUID? {
        guard canSaveNewDraft, let id = tabs.selectedID, let attempt = tabs.prepareFirstSave(for: id) else { return nil }
        firstSaveRequest = FirstSaveRequest(attempt: attempt, language: savedMenuLanguage)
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
        guard firstSaveRequest?.id == id, !isWritingFirstSave else { return }
        firstSaveRequest = nil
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
        return tab.id == attempt.documentID && !tab.isReadOnly && tab.originalSaveBaseline == nil &&
            tab.document.revision == attempt.revision && SourceEquality.matches(tab.document.source, attempt.source)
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
        let language = request.language
        isWritingFirstSave = true
        defer {
            isWritingFirstSave = false
            firstSaveRequest = nil
        }
        func requireCurrentTarget() throws {
            try Task.checkCancellation()
            guard firstSaveWindowGeneration == generation, firstSaveRequest?.id == id, firstSaveTargetMatches(attempt) else {
                throw CancellationError()
            }
        }
        do {
            try requireCurrentTarget()
            if let draft = attempt.draft {
                try await recovery.checkpointBeforeOriginalSave(draft, revalidate: requireCurrentTarget)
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
                fileNotice = language.title("この版を復旧用に退避できなかったため、保存していません。",
                                            "Nothing was saved because this revision could not be protected for recovery.",
                                            "このばんをふっきゅうようにのこせなかったため、ほぞんしていません。")
            }
            return
        }
        do {
            let receipt = try await writer(attempt, access.url)
            guard firstSaveWindowGeneration == generation, firstSaveRequest?.id == id else { return }
            guard receipt.destination.absoluteString.utf8.elementsEqual(access.url.absoluteString.utf8),
                  tabs.recordFirstSave(attempt, receipt: receipt) else {
                fileNotice = language.title("新しいファイルの保存結果を確認できません。原稿はこのタブに残っています。保存先を確認してください。",
                                            "The new file could not be verified. Your draft is still open. Check the destination.",
                                            "あたらしいふぁいるのほぞんけっかをかくにんできません。げんこうはのこっています。ほぞんさきをかくにんしてください。")
                return
            }
            selectedOriginalAccess[attempt.documentID] = access
            copyWrittenRevisions[attempt.documentID] = nil
            let cleanupFailed: Bool
            if let draft = attempt.draft {
                do {
                    try await recovery.removeSavedCheckpoint(draft)
                    cleanupFailed = false
                } catch {
                    cleanupFailed = true
                }
            } else {
                cleanupFailed = false
            }
            guard firstSaveWindowGeneration == generation, selectedOriginalAccess[attempt.documentID] === access,
                  let tab = tabs.selectedTab, tab.id == attempt.documentID else { return }
            let laterInput = tabs.recoveryDraft(for: attempt.documentID) != nil || tabs.isComposing || hasNativeMarkedText
            var message = laterInput
                ? language.title("新しいファイルに保存しました。その後の入力は未保存です。",
                                 "Saved to a new file. Later input has not been saved.",
                                 "あたらしいふぁいるにほぞんしました。そのあとのにゅうりょくはまだほぞんしていません。")
                : language.title("新しいファイルに保存しました。", "Saved to a new file.", "あたらしいふぁいるにほぞんしました。")
            if cleanupFailed {
                message += language.title(" 保存した版の復旧記録が残っている場合があります。",
                                          " A recovery copy of the saved version may remain.",
                                          " ほぞんしたばんのふっきゅうきろくがのこっているばあいがあります。")
            }
            currentFileNotice = .originalSaved(documentID: attempt.documentID, revision: tab.document.revision, message: message)
        } catch is CancellationError {
            // Cancellation from the writer is only a pre-publication result.
        } catch {
            guard firstSaveWindowGeneration == generation else { return }
            fileNotice = language.title("原稿を保存できませんでした。", "Could not save the draft. ", "げんこうをほぞんできませんでした。")
                + Self.copyWriteFailure(error, language: language)
        }
    }

    /// A replacement changes the listed directory's version too. Refresh only the
    /// current matching list and never turn a confirmed save into a failed save.
    private func refreshSidebarAfterOriginalSave(_ baseline: SelectedTextFile, using access: SelectedOpenAccess) async -> Bool {
        guard let folder = access.listedParentURL, let report = sidebarFolderCatalog,
              report.catalog.identifiesParent(of: baseline) else { return false }
        let owner = window
        let parent = sidebarFolderTrail.dropLast().last
        let catalog = try? await report.catalog.refresh(from: folder)
        guard window === owner, sidebarFolderCatalog?.id == report.id else { return false }
        guard let catalog else { return true }
        let updated = FolderCatalogReport(id: UUID(), catalog: catalog, language: report.language)
        if let parent {
            return !replaceSidebarChildReport(updated, replacing: report, in: parent)
        }
        sidebarFolderTrail = [updated]
        return false
    }

    var canSaveOriginal: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab, selectedOriginalAccess[tab.id] != nil,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return tabs.recoveryDraft(for: tab.id) != nil
    }

    @discardableResult
    func requestOriginalSave(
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
            defer {
                originalSaveTask = nil
                canCancelOriginalSave = false
                originalSaveAttemptID = nil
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
                    fileNotice = language.title("この版を復旧用に退避できなかったため、原本は保存していません。",
                                                "Original not saved because this revision could not be protected for recovery.",
                                                "このばんをふっきゅうようにのこせなかったため、もとのふぁいるはほぞんしていません。")
                }
                return
            }
            // Cancellation is offered during recovery preparation only. A replacement may
            // already have committed by the time the writer returns.
            canCancelOriginalSave = false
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
                        let listRefreshFailed: Bool
                        if case .saved = receipt.outcome {
                            listRefreshFailed = await refreshSidebarAfterOriginalSave(attempt.baseline, using: access)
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
                        if listRefreshFailed {
                            message += language.title(" 一覧は更新できませんでした。左ペインで一覧を更新してください。",
                                                      " The folder list could not be refreshed. Refresh it in the sidebar.",
                                                      " いちらんをこうしんできませんでした。ひだりがわでいちらんをこうしんしてください。")
                        }
                        currentFileNotice = .originalSaved(documentID: id, revision: tab.document.revision, message: message)
                    }
                case .conflict:
                    originalSaveConflicts[id] = OriginalSaveConflict(id: attempt.id, language: language)
                case .unverifiedAfterReplacement(let directory):
                    originalSaveConflicts[id] = nil
                    let name = directory.lastPathComponent
                    unverifiedOriginalSaves[id] = language.title(
                        "置き換え後の原本を確認できないため、このタブからの原本保存を停止しました。原本と同じフォルダの「\(name)」に置き換え前のファイルが残っている場合があります。原本の版を比較してください。",
                        "Could not verify the original after replacement. Saving to it from this tab is disabled. The folder “\(name)” next to the original may contain the displaced file. Compare the original versions.",
                        "おきかえごのもとのふぁいるをかくにんできないため、このたぶからのもとのふぁいるへのほぞんをとめました。もとのふぁいるとおなじふぉるだの「\(name)」におきかえまえのふぁいるがのこっているばあいがあります。もとのふぁいるとくらべてください。"
                    )
                }
            } catch {
                guard window === owner else { return }
                if case .legacyJapanese = attempt.baseline.format.encoding,
                   error as? SelectedTextCopyWriter.WriteError == .invalidText {
                    let encoding = attempt.baseline.format.encoding.displayName(in: language)
                    fileNotice = language.title(
                        "\(encoding)で表せない文字、またはテキストとして扱えない文字があるため、原本に保存しませんでした。編集内容は残っています。必要なら文字コードを指定してUTF-8のコピーを保存してください。",
                        "The original was not saved because the draft contains characters that cannot be represented in \(encoding) or are not supported as text. Your edits are still open. If needed, choose UTF-8 when saving a copy.",
                        "\(encoding)であらわせないもじか、てきすととしてあつかえないもじがあるため、もとのふぁいるにほぞんしませんでした。へんしゅうはのこっています。ひつようなら UTF-8 をえらんでこぴーをほぞんしてください。"
                    )
                } else if error as? OriginalFileWriter.SaveError == .unsupportedMetadata {
                    fileNotice = language.title(
                        "原本の属性やアクセス権を置き換え先で保てないため、原本に保存しませんでした。編集内容は残っています。必要なら、原本を残したまま新しいファイルにコピーを保存してください。",
                        "The original was not saved because its metadata or access permissions could not be preserved in the replacement. Your edits are still open. If needed, save a copy to a new file and keep the original.",
                        "もとのふぁいるのぞくせいやあくせすけんをたもてないため、ほぞんしませんでした。へんしゅうはのこっています。ひつようなら、もとのふぁいるをのこしたまま、あたらしいふぁいるにこぴーをほぞんしてください。"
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
            language.title("保存時の文字コードで、BOMを含めて2 MiB以下の原稿だけ保存できます。",
                           "The draft must be 2 MiB or less in the selected encoding, including the BOM.",
                           "ほぞんするもじこーどで、BOMもふくめて2 MiBまでのげんこうをほぞんできます。")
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

    func requestExport(_ format: ExportFormat) {
        guard canExport, let selected = tabs.selectedTab else { return }
        exitNotice = nil
        fileNotice = nil
        exportRequest = ExportRequest(format: format, language: savedMenuLanguage, input: .document(
            id: selected.id, revision: selected.document.revision, source: selected.document.source
        ), phase: format == .epub ? .waitingForMetadata : .picking)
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

    func confirmEPUBMetadata(_ id: UUID, metadata: MarkdownEPUBExport.Metadata, cover: EPUBCover? = nil) -> Bool {
        guard let request = exportRequest, request.id == id, request.phase == .waitingForMetadata else { return false }
        guard validateExportSource(request) else { cancelEPUBMetadata(id); return false }
        exportRequest?.epubDetails = .init(metadata: metadata, cover: cover)
        exportRequest?.phase = .waitingForDestination
        return true
    }

    func cancelEPUBMetadata(_ id: UUID) {
        guard epubMetadataRequestID == id else { return }
        cancelExport(id)
    }

    func startPickingEPUBExport(_ id: UUID) {
        guard let request = exportRequest, request.id == id, request.waitsForDestination,
              request.epubDetails != nil, window?.attachedSheet == nil else { return }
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
            guard let details = request.epubDetails else { return }
            await renderAndWriteExport(request, to: destination, render: {
                try await operations.renderBookEPUB(book.sources, details.metadata, details.cover)
            }, write: operations.writeEPUB)
        case .document(_, _, let source):
            switch request.format {
            case .html:
                await renderAndWriteExport(request, to: destination, render: {
                    try await operations.renderHTML(source)
                }, write: operations.writeHTML)
            case .pdf:
                await renderAndWriteExport(request, to: destination, render: {
                    try await operations.renderPDF(source)
                }, write: operations.writePDF)
            case .epub:
                guard let details = request.epubDetails else { return }
                await renderAndWriteExport(request, to: destination, render: {
                    try await operations.renderEPUB(source, details.metadata, details.cover)
                }, write: operations.writeEPUB)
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
            fileNotice = language.title("\(name)を書き出しました。原稿と元のファイルはそのままです。",
                                        "Exported \(name). The draft and original file are unchanged.",
                                        "\(name)をかきだしました。げんこうともとのふぁいるはそのままです。")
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
        switch request.input {
        case .document(let id, let revision, _):
            if let selected = tabs.selectedTab, selected.id == id, selected.document.revision == revision { return true }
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
            return language.title("原稿が書き出しの上限（128 KiB）を超えています。",
                                  "The draft exceeds the 128 KiB export limit.",
                                  "げんこうがかきだしのじょうげん（128 KiB）をこえています。")
        case .unavailable(.tooManyBlocks), .unavailable(.tooComplex): return structureLimit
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
            let layoutLimit = language.title("原稿の描画範囲が書き出しの上限を超えています。",
                                             "The draft layout exceeds the export limit.",
                                             "げんこうをえがくはんいがかきだしのじょうげんをこえています。")
            if error is MarkdownPDFPaper.LayoutRejection { return layoutLimit }
            switch error as? MarkdownPDFExportError {
            case .documentTooLarge: return layoutLimit
            case .pdfTooLarge: return exportSizeLimit(format, language: language)
            case .timedOut:
                return language.title("PDFへの変換に時間がかかりすぎました。", "PDF conversion took too long.",
                                      "PDFへのへんかんにじかんがかかりすぎました。")
            case .renderingFailed, nil: break
            }
        }
        if format == .epub {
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
        language.title("生成した\(format.name)が書き出しの上限（16 MiB）を超えています。",
                       "The generated \(format.name) exceeds the 16 MiB export limit.",
                       "つくった\(format.name)がかきだしのじょうげん（16 MiB）をこえています。")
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

    func requestOpen(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil) {
        guard canAddTab else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: nil, language: savedMenuLanguage))
    }

    var supportsEditableOriginals: Bool { recovery != nil && !recoveryUnavailable }
    var canOpenForEditing: Bool { supportsEditableOriginals && canAddTab }

    func requestOpenForEditing(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil) {
        guard canOpenForEditing else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: nil,
                                language: savedMenuLanguage, forEditing: true))
    }

    func canAcceptDroppedFile(from documentID: UUID?) -> Bool {
        window != nil && tabs.selectedID == documentID && canAddTab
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
        _ id: UUID, read: (URL) async throws -> SelectedTextFile = { try await SelectedTextFile.read(from: $0) }
    ) async {
        guard isOpeningDroppedFile(id), let access = pendingOpen?.droppedAccess else { return }
        await finishOpen(id) { _ in
            guard beginOpenRead(id) else { return nil }
            let file = try await read(access.url)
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
        pendingOpen?.id == id && pendingOpen?.replacingTabID != nil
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
        _ request: UUID, read: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile?
    ) async {
        guard !isOpeningForEditing(request), !isOpeningDroppedFile(request) else { return }
        await finishOpen(request) { encoding in
            guard let file = try await read(encoding) else { return nil }
            return (file, nil)
        }
    }

    func openSelectedFileForEditing(
        _ request: UUID, choose: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedOpenAccess?
    ) async {
        guard isOpeningForEditing(request), supportsEditableOriginals else { return }
        let owner = window
        await finishOpen(request) { encoding in
            guard let access = try await choose(encoding), window === owner, beginOpenRead(request) else { return nil }
            let file: SelectedTextFile
            if let encoding {
                file = try await SelectedTextFile.read(from: access.url, legacyEncoding: encoding)
            } else {
                file = try await SelectedTextFile.read(from: access.url)
            }
            return (file, access)
        }
    }

    private func openEditableOriginal(_ file: SelectedTextFile, access: SelectedOpenAccess, language: WorkspaceMenuLanguage) {
        guard let id = tabs.openEditable(file) else {
            fileNotice = language.title("同じ原本がすでに開いているか、タブが上限に達しています。",
                                        "The original is already open for editing, or the tab limit has been reached.",
                                        "おなじもとのふぁいるがすでにひらいているか、たぶがいっぱいです。")
            return
        }
        selectedOriginalAccess[id] = access
    }

    private func finishOpen(
        _ request: UUID,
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
                  window === owner, canContinueOpen(request),
                  admitSourceToEditor(file.source, language: language) else { return }
            if pendingOpen.forEditing {
                guard let access, supportsEditableOriginals else { return }
                openEditableOriginal(file, access: access, language: language)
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
            } else if tabs.openReadOnly(file) == nil {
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
