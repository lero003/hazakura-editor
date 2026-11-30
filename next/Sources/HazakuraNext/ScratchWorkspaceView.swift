import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct ScratchWorkspaceView: View {
    let session: WorkspaceSession
    @State private var activeOpenPanel: OpenPanelPresentation?
    private var openPanel: NSOpenPanel? { activeOpenPanel?.panel }
    @State private var savePanel: NSSavePanel?
    @State private var rescueClosePrompt: RescueClosePrompt?
    @State private var rescueCloseAlert: NSAlert?
    @State private var sidebarTrashPrompt: SidebarTrashPrompt?

    @MainActor
    private final class SidebarTrashPrompt {
        let id: UUID
        let window: NSWindow
        var sheet: NSWindow?

        init(id: UUID, window: NSWindow) {
            self.id = id
            self.window = window
        }
    }

    private struct OpenPanelPresentation {
        let panel: NSOpenPanel
        let comparisonID: UUID?
        let folderEntryID: UUID?
    }

    private struct RescueClosePrompt: Identifiable {
        let id = UUID()
        let receiptID: UUID
        let windowID: ObjectIdentifier
    }

    private enum SavePurpose {
        case firstSave(UUID, SelectedTextFile.Encoding, WorkspaceMenuLanguage)
        case copy(SelectedTextFile.Encoding, WorkspaceMenuLanguage)
        case assistRescue
        case export(WorkspaceSession.ExportFormat, WorkspaceMenuLanguage)
        case bookEPUB(WorkspaceMenuLanguage)
    }
    private enum OpenPurpose {
        case open(SelectedTextFile.LegacyJapaneseEncoding?, WorkspaceMenuLanguage)
        case reopen(SelectedTextFile.LegacyJapaneseEncoding?, WorkspaceMenuLanguage)
        case compare(SelectedTextFile.LegacyJapaneseEncoding?)
    }

    private var openLanguage: WorkspaceMenuLanguage { session.openOperationLanguage ?? .japanese }

    var body: some View {
        attachingSheets(to: workspaceContent)
    }

    private var workspaceContent: some View {
        let openID = session.openRequest
        let folderID = session.folderCatalogRequest
        let canReceiveSidebarTrash = folderID.map { session.canReceiveSidebarTrashSelection($0) } ?? false
        let folderOpening = session.folderEntryOpening
        let folderOpeningID = folderOpening?.hasStarted == true ? folderOpening?.id : nil
        let firstSaveID = session.firstSaveRequest?.id
        let saveID = session.saveCopyRequest?.id
        let exportID = session.exportPickerID
        let compareID = session.comparisonRequestID
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(banner)
                    if let saveAttemptID = session.cancellableOriginalSaveID {
                        let language = session.savedMenuLanguage
                        Button(language.title("保存準備を中止", "Cancel Save Preparation", "ほぞんのじゅんびをちゅうし")) {
                            guard let window = session.window, window.isVisible, window.isKeyWindow,
                                  window.attachedSheet == nil else { return }
                            session.cancelOriginalSave(saveAttemptID)
                        }
                    } else if let readID = session.cancellableOpenReadID {
                        Button(openLanguage.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                            guard let window = session.window, window.isVisible, window.isKeyWindow,
                                  window.attachedSheet == nil else { return }
                            session.cancelOpenRead(readID)
                        }
                    } else if let folderID, !session.isCreatingSidebarMarkdown,
                              !session.hasSidebarRenameRequest, !session.hasSidebarTrashRequest {
                        let language = session.folderCatalogLanguage(for: folderID) ?? .japanese
                        Button(language.title("中止", "Cancel", "ちゅうし")) {
                            guard session.folderCatalogRequest == folderID else { return }
                            session.cancelFolderCatalog(folderID)
                            openPanel?.cancel(nil)
                        }
                    } else if let folderOpening {
                        let language = folderOpening.language
                        if !folderOpening.hasStarted {
                            let title = language.title("同じフォルダを選び直す…", "Choose the Same Folder Again…",
                                                       "おなじふぉるだをえらびなおす…")
                            Button(title) {
                                guard let window = session.window, window.isVisible, window.isKeyWindow,
                                      window.attachedSheet == nil else { return }
                                session.startOpeningFolderEntry(folderOpening.id)
                            }
                            .disabled(!session.canOpenFolderEntry)
                        }
                        Button(language.title("中止", "Cancel", "ちゅうし")) {
                            guard session.folderEntryOpening?.id == folderOpening.id else { return }
                            session.cancelFolderEntry(folderOpening.id)
                            openPanel?.cancel(nil)
                        }
                    } else if let request = session.exportRequest, request.waitsForBookMetadata || request.waitsForDestination {
                        epubExportActions(request)
                    } else if let renderID = session.cancellableExportRenderID, let request = session.exportRequest {
                        Button(request.language.title("書き出しを中止", "Cancel Export", "かきだしをちゅうし")) {
                            guard let window = session.window, window.isVisible, window.isKeyWindow,
                                  window.attachedSheet == nil else { return }
                            session.cancelExportRendering(renderID)
                        }
                    } else if let compareID, let language = session.originalComparisonLanguage(for: compareID) {
                        Button(language.title("比較を中止", "Cancel Comparison", "ひかくをちゅうし")) {
                            guard let window = session.window, window.isVisible, window.isKeyWindow,
                                  window.attachedSheet == nil else { return }
                            session.cancelOriginalComparison(compareID)
                        }
                    }
                }
                if let warning = session.selectedOriginalSaveWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                } else if let conflict = session.selectedOriginalSaveConflict {
                    originalSaveConflictActions(conflict)
                }
                if let notice = session.assistSystemNotice {
                    Label(notice, systemImage: "text.badge.checkmark")
                }
                if session.hasUnconfirmedAssistEdit {
                    assistRescueActions
                }
                if let status = session.selectedCopySaveStatus {
                    let language = session.savedMenuLanguage
                    let title = status == .currentRevision
                        ? language.title("この版のコピーを作成済み", "Copy saved for this version", "このばんのこぴーをほぞんずみ")
                        : language.title("以前の版のコピーを作成済み", "Copy saved for an earlier version", "まえのばんのこぴーをほぞんずみ")
                    Label(title, systemImage: "doc.on.doc")
                        .help(language.title(
                            "コピーを作成した時点の記録です。保存先のファイルが現在も同じ状態かは確認しません。",
                            "This records which version was copied. It does not check the saved file.",
                            "こぴーをつくったときのきろくです。いまのふぁいるはかくにんしません。"
                        ))
                }
                if let status = session.selectedRecoveryStatus {
                    switch status {
                    case .checkpointed:
                        Label("この版は復旧用に退避済み", systemImage: "checkmark.circle")
                            .help("原稿ファイルへの保存とは別です。")
                    case .unconfirmed:
                        Label("この版の復旧用退避は未確認", systemImage: "clock")
                    }
                }
                if session.recoveryUnavailable {
                    Label("復旧用の保存先を利用できません。この起動中の原稿は退避されません。", systemImage: "exclamationmark.triangle")
                } else if let failure = session.recovery?.failure {
                    Label(failure, systemImage: "exclamationmark.triangle")
                    Button("復旧用の退避を再試行") { session.retryRecoveryCheckpoints() }
                        .disabled(!session.canOfferRecoveryCheckpointRetry)
                        .help("確定済みの原稿の退避だけをやり直します。原稿ファイルには保存しません。")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(12)
            GeometryReader { geometry in
                let layout = session.workspacePaneLayout(width: geometry.size.width)
                VStack(spacing: 0) {
                    if session.isZenMode {
                        focusedTabBar
                    } else {
                        tabBar(showsTabs: layout.sidebarWidth == nil)
                    }
                    Divider()
                    HStack(spacing: 0) {
                        if let width = layout.sidebarWidth {
                            WorkspaceOpenDocumentsPane(session: session).frame(width: width)
                            WorkspacePaneDivider(pane: .documents, width: width, workspaceWidth: geometry.size.width,
                                                 session: session)
                        }
                        // Keep the editor in this slot at every width and in every display mode.
                        editors.frame(width: layout.editorWidth).frame(maxHeight: .infinity)
                        if let width = layout.previewWidth {
                            WorkspacePaneDivider(pane: .preview, width: width, workspaceWidth: geometry.size.width,
                                                 session: session)
                            WorkspaceMarkdownPane(session: session)
                                .id(session.workspacePreviewPresentationID)
                                .frame(width: width)
                        }
                    }
                }
                .onChange(of: layout.sidebarWidth != nil, initial: true) {
                    if let id = session.workspaceDocumentsLayoutChanged(width: geometry.size.width),
                       let presentation = activeOpenPanel, presentation.folderEntryID == id {
                        presentation.panel.cancel(nil)
                    }
                    dismissStaleSidebarTrashPrompt()
                }
                .onChange(of: layout.previewWidth != nil, initial: true) {
                    if let id = session.workspacePreviewLayoutChanged(width: geometry.size.width),
                       let presentation = activeOpenPanel, presentation.comparisonID == id {
                        presentation.panel.cancel(nil)
                    }
                }
            }
        }
        .frame(minWidth: 450, minHeight: 300)
        .task(id: openID) {
            if let openID { await presentRequestedOpen(openID) }
        }
        .task(id: folderID) {
            if let folderID {
                if session.hasSidebarTrashRequest {
                    await presentSidebarTrash(folderID)
                } else if session.hasSidebarRenameRequest {
                    await session.renameSidebarEntry(folderID, chooseParent: { try await chooseParentForSidebarRename(folderID) })
                } else if case let .sidebarCreate(folder, parent, name, _)? = session.folderCatalogPresentation(for: folderID) {
                    await pickFolderForMarkdownCreation(folderID, folder: folder.catalog, parent: parent?.catalog, name: name)
                } else {
                    await session.readFolderCatalog(folderID, chooseSidebarRoot: {
                        try await chooseSidebarRoot(folderID)
                    }) {
                        try await pickFolderCatalog(folderID)
                    }
                }
            }
        }
        .task(id: folderOpeningID) {
            if let folderOpeningID {
                await session.readPreparedFolderEntry(folderOpeningID) { try await pickFolderForEntry($0) }
            }
        }
        .task(id: firstSaveID) {
            if let firstSaveID { await saveNewDraft(firstSaveID) }
        }
        .task(id: saveID) {
            if let saveID {
                defer { session.cancelSaveCopy(saveID) }
                guard session.prepareSaveCopyDestination(saveID), let request = session.saveCopyRequest else { return }
                let purpose: SavePurpose = request.isAssistRescue ? .assistRescue : .copy(request.encoding, request.language)
                await withSelectedDestination(for: purpose) { destination in
                    await session.writeRequestedCopy(saveID, to: destination.url)
                }
            }
        }
        .task(id: rescueClosePrompt?.id) { [rescueClosePrompt] in
            if let rescueClosePrompt { await confirmAssistRescueClose(rescueClosePrompt) }
        }
        .task(id: exportID) {
            if let exportID {
                defer { session.cancelExport(exportID) }
                guard let request = session.exportDestinationRequest(exportID) else { return }
                let purpose: SavePurpose = request.bookCount == nil
                    ? .export(request.format, request.language) : .bookEPUB(request.language)
                await withSelectedDestination(for: purpose) { destination in
                    await session.writeRequestedExport(exportID, to: destination.url)
                }
            }
        }
        .task(id: compareID) {
            if let compareID {
                await session.readOriginalComparison(compareID) { encoding in
                    try await readThroughOpenPanel(for: .compare(encoding), comparisonID: compareID, beforeRead: {
                        session.canReadComparisonSelection(compareID)
                    }) { session.comparisonRequestID == compareID }
                }
            }
        }
        .onChange(of: canReceiveSidebarTrash) {
            dismissStaleSidebarTrashPrompt()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let prompt = sidebarTrashPrompt, let keyWindow = notification.object as? NSWindow,
                  keyWindow !== prompt.window else { return }
            if let sheet = prompt.sheet, keyWindow === sheet || keyWindow.sheetParent === sheet { return }
            dismissSidebarTrashPrompt(prompt)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            if let prompt = sidebarTrashPrompt { dismissSidebarTrashPrompt(prompt) }
        }
        .onDisappear {
            if let prompt = sidebarTrashPrompt { dismissSidebarTrashPrompt(prompt) }
            let open = openPanel
            let save = savePanel
            if let id = session.openRequest { session.cancelOpen(id) }
            session.clearFolderCatalog()
            if let id = session.comparisonRequestID { session.cancelOriginalComparison(id) }
            if let id = session.comparisonReport?.id { session.dismissOriginalComparison(id) }
            session.workspaceDocumentsLayoutChanged(width: nil)
            session.workspacePreviewLayoutChanged(width: nil)
            if let id = session.markdownPreview?.id { session.dismissMarkdownPreview(id) }
            session.cancelSourceNavigation()
            if let id = session.bookPreviewRequest?.id { session.dismissBookPreview(id) }
            if let id = session.appearanceSettingsRequest?.id { session.dismissAppearanceSettings(id) }
            if let id = session.coreAIManagementRequest?.id { session.dismissCoreAIManagement(id) }
            if let id = session.assistReviewSample?.id { session.dismissAssistReviewSample(id) }
            if let id = session.appliedAssistReview?.id { session.dismissAppliedAssistReview(id) }
            if let id = session.exportRequest?.id { session.cancelExport(id) }
            let alertWindow = rescueCloseAlert?.window
            rescueClosePrompt = nil
            rescueCloseAlert = nil
            if let alertWindow, let parent = alertWindow.sheetParent, parent.attachedSheet === alertWindow {
                parent.endSheet(alertWindow, returnCode: .alertFirstButtonReturn)
            }
            activeOpenPanel = nil
            savePanel = nil
            open?.cancel(nil)
            save?.cancel(nil)
        }
    }

    private func attachingFolderCatalogSheet<Content: View>(to content: Content) -> some View {
        let folderReportID = session.folderCatalogReport?.id
        return content.sheet(item: Binding(get: { session.folderCatalogReport }, set: { report in
            if report == nil, let folderReportID { session.dismissFolderCatalogReport(folderReportID) }
        })) { report in
            FolderCatalogView(catalog: report.catalog, language: report.language, canChoose: session.canOpenFolderEntry) { entryID in
                session.prepareFolderEntry(reportID: report.id, entryID: entryID)
            }
        }
    }

    private func attachingCoreAIManagementSheet<Content: View>(to content: Content) -> some View {
        let id = session.coreAIManagementRequest?.id
        return content.sheet(item: Binding(get: { session.coreAIManagementRequest }, set: { request in
            if request == nil, let id { session.dismissCoreAIManagement(id) }
        })) { request in
            CoreAIModelManagementView(management: request.management, language: request.language) {
                session.dismissCoreAIManagement(request.id)
            }
        }
    }

    // Keep the modal modifier chain out of the editor expression's type-checking scope.
    private func attachingSheets<Content: View>(to content: Content) -> some View {
        let reportID = session.comparisonReport?.id
        let sourceSearchID = session.sourceSearchRequest?.id
        let lineJumpID = session.lineJumpRequest?.id
        let previewID = session.markdownPreview?.id
        let appearanceSettingsID = session.appearanceSettingsRequest?.id
        let bookID = session.bookPreviewRequest?.id
        let epubMetadataID = session.epubMetadataRequestID
        let assistSampleID = session.assistReviewSample?.id
        let appliedAssistReviewID = session.appliedAssistReview?.id

        return attachingCoreAIManagementSheet(to: attachingFolderCatalogSheet(to: content)).sheet(item: Binding(get: { session.comparisonReport }, set: { report in
            if report == nil, let reportID { session.dismissOriginalComparison(reportID) }
        })) { report in
            OriginalFileComparisonView(session: session, report: report)
        }
        .sheet(item: Binding(get: { session.sourceSearchRequest }, set: { request in
            if request == nil, let sourceSearchID { session.dismissSourceSearch(sourceSearchID) }
        })) { request in
            SourceSearchView(session: session, request: request)
        }
        .sheet(item: Binding(get: { session.lineJumpRequest }, set: { request in
            if request == nil, let lineJumpID { session.dismissLineJump(lineJumpID) }
        })) { request in
            SourceLineJumpView(title: request.title, move: { session.confirmLineJump(request.id, line: $0) },
                               cancel: { session.dismissLineJump(request.id) })
        }
        .sheet(item: Binding(get: { session.markdownPreview }, set: { preview in
            if preview == nil, let previewID { session.dismissMarkdownPreview(previewID) }
        })) { preview in
            markdownPreviewSheet(preview)
        }
        .sheet(item: Binding(get: { session.appearanceSettingsRequest }, set: { request in
            if request == nil, let appearanceSettingsID { session.dismissAppearanceSettings(appearanceSettingsID) }
        })) { request in
            AppearanceSettingsView(session: session, request: request)
        }
        .sheet(item: Binding(get: { session.bookPreviewRequest }, set: { book in
            if book == nil, let bookID { session.dismissBookPreview(bookID) }
        })) { request in
            BookPreviewView(session: session, request: request, initialTextSize: session.readerTextSizeDefault)
        }
        .sheet(item: Binding(get: {
            session.epubMetadataRequestID == nil ? nil : session.exportRequest
        }, set: { request in
            if request == nil, let epubMetadataID { session.cancelEPUBMetadata(epubMetadataID) }
        })) { request in
            EPUBMetadataSheet(language: request.language,
                              accept: { session.confirmEPUBMetadata(request.id, metadata: $0, cover: $1) },
                              cancel: { session.cancelEPUBMetadata(request.id) },
                              isCurrent: { session.epubMetadataRequestID == request.id })
        }
        .sheet(item: Binding(get: { session.assistReviewSample }, set: { sample in
            if sample == nil, let assistSampleID { session.dismissAssistReviewSample(assistSampleID) }
        })) { _ in
            AssistReviewSampleView()
        }
        .sheet(item: Binding(get: { session.appliedAssistReview }, set: { review in
            if review == nil, let appliedAssistReviewID { session.dismissAppliedAssistReview(appliedAssistReviewID) }
        })) { review in
            AppliedAssistReviewView(receipt: review.receipt)
        }
        .sheet(isPresented: Binding(get: { session.showsRecovery }, set: { session.showsRecovery = $0 })) {
            DraftRecoveryView(session: session)
        }
    }

    private func markdownPreviewSheet(_ preview: WorkspaceSession.MarkdownPreviewSnapshot) -> MarkdownPreviewView {
        MarkdownPreviewView(
            title: preview.title, source: preview.source, readingResume: preview.readingResume,
            initialTextSize: session.readerTextSizeDefault, language: preview.language,
            isCurrent: { session.markdownPreview?.id == preview.id },
            rememberReadingBlock: { index, anchor in
                session.rememberMarkdownReadingPosition(index, previewID: preview.id, anchor: anchor)
            }
        ) { location in
            session.requestMarkdownReveal(preview.id, offset: location.utf16Offset)
        }
    }

    var banner: String {
        let isComposing = session.tabs.isComposing
        let exportRequest = session.exportRequest
        let comparisonLanguage = session.comparisonOperationLanguage
        let folderID = session.folderCatalogRequest
        let folderLanguage = folderID.flatMap { session.folderCatalogLanguage(for: $0) }
        let opening = session.folderEntryOpening
        let compositionLanguage = exportRequest?.language ?? comparisonLanguage ?? folderLanguage ?? opening?.language ?? openLanguage
        let compositionNotice = compositionLanguage.title(
            "タブ操作や終了の前に、変換を確定またはキャンセルしてください。",
            "Confirm or cancel text composition before using tabs or quitting.",
            "たぶのそうさやしゅうりょうのまえに、へんかんをかくていするか、とりけしてください。"
        )
        if session.isFinishingCancelledOpen {
            let waitingNotice = openLanguage.title(
                "読込みを中止しました。処理の終了を待っています…",
                "Reading canceled. Waiting for the operation to finish…",
                "よみこみをちゅうししました。しょりがおわるのをまっています…"
            )
            return isComposing ? "\(waitingNotice)\n\(compositionNotice)" : waitingNotice
        }
        if session.isFinishingCancelledExport, let request = exportRequest {
            let waitingNotice = request.language.title(
                "書き出しを中止しました。生成処理の終了を待っています…",
                "Export canceled. Waiting for generation to finish…",
                "かきだしをちゅうししました。つくるしょりがおわるのをまっています…"
            )
            return isComposing ? "\(waitingNotice)\n\(compositionNotice)" : waitingNotice
        }
        if session.isFinishingCancelledComparison, let language = comparisonLanguage {
            let waitingNotice = language.title("比較を中止しました。処理の終了を待っています…",
                                               "Comparison canceled. Waiting for the operation to finish…",
                                               "ひかくをちゅうししました。しょりがおわるのをまっています…")
            return isComposing ? "\(waitingNotice)\n\(compositionNotice)" : waitingNotice
        }
        if isComposing { return session.fileCompositionNotice ?? compositionNotice }
        if session.openRequest != nil {
            return openLanguage.title("ファイルを開いています…", "Opening file…", "ふぁいるをひらいています…")
        }
        if session.hasSidebarMarkdownCreationRequest, let language = folderLanguage {
            return session.isCreatingSidebarMarkdown
                ? language.title("空の原稿を作成しています…", "Creating an empty manuscript…", "からのげんこうをつくっています…")
                : language.title("フォルダを選び直して作成先を確認してください。",
                                 "Choose the folder again to confirm where to create the manuscript.",
                                 "ふぉるだをえらびなおして、つくるばしょをかくにんしてください。")
        }
        if session.hasSidebarRenameRequest, let language = folderLanguage {
            return language.title("名前を変更しています…", "Renaming file…", "なまえをかえています…")
        }
        if session.hasSidebarTrashRequest, let language = folderLanguage {
            return language.title("ゴミ箱への移動手続き中…", "Move to Trash in Progress…", "ごみばこへうつすてつづきちゅう…")
        }
        if folderID != nil {
            return (folderLanguage ?? .japanese).title(
                "フォルダの直下を確認しています…",
                "Checking the folder’s immediate contents…",
                "ふぉるだのすぐしたをかくにんしています…"
            )
        }
        if let opening {
            let language = opening.language
            if opening.hasStarted {
                return language.title("選んだ原稿を確認しています…", "Checking the selected manuscript…",
                                      "えらんだげんこうをかくにんしています…")
            }
            let name = opening.entry.name
            return language.title(
                "「\(name)」を開くには、一覧を取得したフォルダを選び直してください。",
                "To open “\(name)”, select the same folder you chose for the list.",
                "「\(name)」をひらくには、いちらんをとったふぉるだをえらびなおしてください。"
            )
        }
        if session.isSavingOriginal {
            return session.savedMenuLanguage.title("原本に保存しています…", "Saving to the original file…",
                                                   "もとのふぁいるにほぞんしています…")
        }
        if let request = session.firstSaveRequest {
            return request.language.title("原稿を保存しています…", "Saving the draft…", "げんこうをほぞんしています…")
        }
        if let request = session.saveCopyRequest {
            return request.language.title("新しいファイルにコピーを保存しています…", "Saving a copy as a new file…",
                                          "あたらしいふぁいるにこぴーをほぞんしています…")
        }
        if let request = exportRequest {
            let language = request.language
            if request.waitsForBookMetadata, let count = request.bookCount {
                return language.title(
                    "選んだ\(count)件の原稿を1冊のEPUBにまとめます。",
                    "The \(count) selected drafts will be combined into one EPUB.",
                    "えらんだ \(count) けんのげんこうを、1さつの EPUB にまとめます。"
                )
            }
            if session.epubMetadataRequestID == request.id {
                return language.title("EPUBの書誌情報を確認してください。", "Review the EPUB book details.",
                                      "EPUB のほんのじょうほうをかくにんしてください。")
            }
            if request.waitsForDestination {
                return language.title("EPUBの書き出し先を選んでください。", "Choose where to save the EPUB.",
                                      "EPUB のかきだしさきをえらんでください。")
            }
            let formatName = request.format.name
            if request.isChoosingDestination {
                return language.title("\(formatName)の書き出し先を選択中です…", "Choosing an export location for \(formatName)…",
                                      "\(formatName) のかきだしさきをえらんでいます…")
            }
            if session.cancellableExportRenderID == request.id {
                return language.title("書き出し用の\(formatName)を生成しています…", "Generating \(formatName) for export…",
                                      "かきだしようの \(formatName) をつくっています…")
            }
            return language.title("新しいファイルに\(formatName)を書き出しています…", "Exporting \(formatName) to a new file…",
                                  "あたらしいふぁいるに \(formatName) をかきだしています…")
        }
        if let language = comparisonLanguage {
            return language.title("原本を比較しています…", "Comparing with the original…", "げんぽんとくらべています…")
        }
        if let notice = session.exitNotice {
            if let nativeEditLimit = session.nativeEditLimitNotice { return notice + "\n" + nativeEditLimit }
            return notice
        }
        if session.isDiscarding { return "復旧記録を確認しています…" }
        if let notice = session.fileNotice { return notice }
        if let tab = session.tabs.selectedTab, tab.isReadOnly {
            return tab.isComparisonSnapshot
                ? "読み取り専用 — 比較時のディスク版です。比較後の変更は反映されません。"
                : "読み取り専用 — 開いた時点の原文です。編集用コピーは別のタブに作れます。"
        }
        if session.tabs.selectedTab?.originalSaveBaseline != nil {
            return session.savedMenuLanguage.title(
                "原本を編集中 — ⌘Sで原本に保存、⌘⇧Sで新しいファイルにコピーを保存します。",
                "Editing the original — press ⌘S to save to it or ⌘⇧S to save a copy as a new file.",
                "もとのふぁいるをへんしゅうちゅう — ⌘S でもとのふぁいるにほぞん、⌘⇧S であたらしいふぁいるにこぴーをほぞんします。"
            )
        }
        return "原稿は新しいファイルにコピーを保存できます。元のファイルには書き込みません。"
    }

    private func originalSaveConflictActions(_ conflict: WorkspaceSession.OriginalSaveConflict) -> some View {
        let language = conflict.language
        return VStack(alignment: .leading, spacing: 4) {
            Label(language.title(
                "保存前の照合で一致を確認できず、原本は置き換えていません。手元の原稿はそのまま編集できます。",
                "The pre-save check did not match. The original was not replaced. You can keep editing your draft.",
                "ほぞんまえのかくにんでいっちしなかったため、もとのふぁいるはおきかえていません。てもとのげんこうはそのままへんしゅうできます。"
            ), systemImage: "exclamationmark.triangle")
            HStack {
                Button(language.title("原本の版を比較…", "Compare Original Versions…", "げんぽんのばんをくらべる…")) {
                    performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
                }
                Button(language.title("新しいファイルにコピーを保存…", "Save a Copy as a New File…", "あたらしいふぁいるにこぴーをほぞん…")) {
                    performOriginalSaveConflictAction(.saveCopy, conflictID: conflict.id)
                }
            }
            .disabled(!session.canOfferTabBarActions)
        }
    }

    private func performOriginalSaveConflictAction(_ action: WorkspaceSession.OriginalSaveConflictAction, conflictID: UUID) {
        guard let window = session.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        session.performOriginalSaveConflictAction(action, conflictID: conflictID)
    }

    private var assistRescueActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Assist採用後の本文を確認できていません。元に戻すか、救出用のコピーを保存してください。",
                  systemImage: "exclamationmark.triangle")
            HStack {
                Button("本文の救出コピーを保存…") {
                    guard let window = session.window, window.isVisible, window.isKeyWindow else { return }
                    session.requestAssistRescueCopy()
                }
                if session.hasAssistRescueReceipt {
                    Button("救出内容を確認して閉じる…") {
                        guard rescueClosePrompt == nil, let window = session.window,
                              window.isVisible, window.isKeyWindow else { return }
                        guard let receiptID = session.currentAssistRescueReceiptID() else {
                            session.exitNotice = "救出後の本文を照合できません。変換を確定または取り消し、必要なら救出コピーを保存し直してください。"
                            return
                        }
                        rescueClosePrompt = RescueClosePrompt(receiptID: receiptID, windowID: ObjectIdentifier(window))
                    }
                }
            }
            .disabled(!session.canOfferAssistRescue || rescueClosePrompt != nil)
        }
    }

    private func confirmAssistRescueClose(_ prompt: RescueClosePrompt) async {
        defer {
            if rescueClosePrompt?.id == prompt.id { rescueClosePrompt = nil }
        }
        guard !Task.isCancelled, rescueClosePrompt?.id == prompt.id, rescueCloseAlert == nil,
              let window = session.window, ObjectIdentifier(window) == prompt.windowID,
              window.isVisible, window.isKeyWindow,
              session.currentAssistRescueReceiptID() == prompt.receiptID,
              let title = session.assistRescueTargetTitle else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "「\(title)」のタブを閉じますか？"
        alert.informativeText = "必要な本文が救出コピーにあることを確認した場合だけ閉じてください。このタブの編集履歴は失われますが、救出コピーと復旧記録は変更しません。"
        let cancel = alert.addButton(withTitle: "キャンセル")
        cancel.keyEquivalent = "\u{1B}"
        let close = alert.addButton(withTitle: "確認してタブを閉じる")
        close.keyEquivalent = ""
        close.hasDestructiveAction = true
        rescueCloseAlert = alert
        defer {
            if rescueCloseAlert === alert { rescueCloseAlert = nil }
        }
        let answer = await alert.beginSheetModal(for: window)
        let approved = answer == .alertSecondButtonReturn
        if approved {
            // The modal response can arrive before AppKit finishes detaching the sheet.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        guard !Task.isCancelled, rescueClosePrompt?.id == prompt.id, rescueCloseAlert === alert,
              session.window === window, window.isVisible else { return }
        if approved, window.attachedSheet != nil || alert.window.sheetParent != nil {
            session.exitNotice = "確認画面の終了を確かめられなかったため、タブは閉じていません。"
            return
        }
        session.completeAssistRescueCloseConfirmation(prompt.receiptID, approved: approved)
    }

    private func epubExportActions(_ request: WorkspaceSession.ExportRequest) -> some View {
        let language = request.language
        let actionTitle = request.waitsForBookMetadata
            ? language.title("書誌情報を入力…", "Enter Book Details…", "ほんのじょうほうをいれる…")
            : language.title("書き出し先を選ぶ…", "Choose Export Location…", "かきだしさきをえらぶ…")
        return HStack {
            Button(actionTitle) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                if request.waitsForBookMetadata {
                    session.startBookExportMetadata(request.id)
                } else {
                    session.startPickingEPUBExport(request.id)
                }
            }
            .disabled(session.tabs.isComposing)
            Button(language.title("中止", "Cancel", "ちゅうし")) { session.cancelExport(request.id) }
        }
    }

    private func presentRequestedOpen(_ id: UUID) async {
        if session.isOpeningDroppedFile(id) {
            await session.readDroppedFile(id)
        } else if session.isOpeningForEditing(id) {
            await session.openSelectedFileForEditing(id) { encoding in
                let language = openLanguage
                let panel = Self.makeTextFilePanel()
                if let encoding {
                    let name = encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"
                    panel.title = language.title("\(name)で編集する原稿を選ぶ", "Choose a File to Edit as \(name)",
                                                 "\(name) でへんしゅうするげんこうをえらぶ")
                    panel.message = language.title(
                        "選んだ原稿を\(name)で開きます。⌘Sで原本に保存するときも、この文字コードを使います。",
                        "The selected file will open as \(name). Save (⌘S) writes to the original using the same encoding.",
                        "えらんだげんこうを \(name) でひらきます。⌘S でもとのふぁいるにほぞんするときも、おなじもじこーどをつかいます。"
                    )
                } else {
                    panel.title = language.title("編集する原稿を選ぶ", "Choose a File to Edit", "へんしゅうするげんこうをえらぶ")
                    panel.message = language.title(
                        "選んだ原稿を編集できます。原本への保存は「原本に保存」（⌘S）を選んだときだけ行います。",
                        "The selected file will open for editing. To write changes to it, choose Save to Original (⌘S).",
                        "えらんだげんこうをへんしゅうできます。もとのふぁいるには「もとのふぁいるにほぞん」（⌘S）をえらんだときだけかきこみます。"
                    )
                }
                panel.prompt = language.title("開く", "Open", "ひらく")
                return try await chooseOpenAccess(panel) { session.isOpeningForEditing(id) }
            }
        } else {
            await session.openSelectedFile(id) { encoding in
                let language = openLanguage
                let purpose: OpenPurpose = session.isReopeningFile(id) ? .reopen(encoding, language) : .open(encoding, language)
                return try await readThroughOpenPanel(for: purpose, beforeRead: {
                    session.beginOpenRead(id)
                }) { session.openRequest == id }
            }
        }
    }

    private static func makeTextFilePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        // File type labels come from names and metadata. The bounded reader decides
        // whether the explicitly chosen bytes may be opened as text.
        panel.allowedContentTypes = []
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false
        return panel
    }

    private func readThroughOpenPanel(
        for purpose: OpenPurpose, comparisonID: UUID? = nil,
        beforeRead: () -> Bool = { true }, isCurrent: () -> Bool
    ) async throws -> SelectedTextFile? {
        let panel = Self.makeTextFilePanel()
        let legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?
        switch purpose {
        case let .compare(encoding):
            legacyEncoding = encoding
            guard let comparisonID, let language = session.originalComparisonLanguage(for: comparisonID) else { return nil }
            panel.title = language.title("比較する原本を選ぶ", "Choose the Original to Compare", "くらべるもとのげんこうをえらぶ")
            if let encoding {
                let name = encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"
                panel.message = language.title("比較する原本を選び直してください。開いたときと同じ\(name)で読み取ります。",
                                               "Select the original again. It will be read using \(name), the same encoding used to open it.",
                                               "くらべるもとのげんこうをえらびなおしてください。ひらいたときとおなじ \(name) でよみとります。")
            } else {
                panel.message = language.title("基準版と比べるファイルを選び直してください。ファイルは読み取るだけです。",
                                               "Select the file to compare with the baseline. The file will not be modified.",
                                               "きじゅんばんとくらべるふぁいるをえらびなおしてください。ふぁいるはよみとるだけです。")
            }
            panel.prompt = language.title("比較", "Compare", "くらべる")
        case let .reopen(encoding, language):
            legacyEncoding = encoding
            let name = encoding.map { $0 == .shiftJIS ? "Shift-JIS" : "EUC-JP" }
                ?? language.title("UTF-8／BOM付きUTF-16", "UTF-8 or UTF-16 with a BOM", "UTF-8／BOMつきUTF-16")
            panel.title = language.title(
                "読み直す原本を選ぶ", "Choose the Original to Reopen", "よみなおすもとのげんこうをえらぶ"
            )
            panel.message = language.title(
                "開いたときと同じ版のファイルを選び直してください。\(name)で読み取ります。",
                "Select the same version of the original file again. It will be read using \(name).",
                "ひらいたときとおなじばんのふぁいるをえらびなおしてください。\(name) でよみとります。"
            )
            panel.prompt = language.title("読み直す", "Reopen", "よみなおす")
        case let .open(encoding, language):
            legacyEncoding = encoding
            if let encoding {
                let name = encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"
                panel.title = language.title(
                    "\(name)で開く原稿を選ぶ", "Choose a File to Open with \(name)", "\(name) でひらくげんこうをえらぶ"
                )
                panel.message = language.title(
                    "今回選ぶファイルだけを\(name)として読み取り専用で開きます。",
                    "Only the file you select now will be opened read-only using \(name).",
                    "こんかいえらぶふぁいるだけを \(name) でよみとりせんようでひらきます。"
                )
            } else {
                panel.title = language.title("読み取り専用で開く原稿を選ぶ", "Choose a File to Open Read-Only", "よみとりせんようでひらくげんこうをえらぶ")
                panel.message = language.title(
                    "選んだファイルを読み取り専用で開きます。元のファイルには書き込みません。",
                    "The selected file will open read-only. The original file won’t be modified.",
                    "えらんだふぁいるをよみとりせんようでひらきます。もとのふぁいるにはかきこみません。"
                )
            }
        }
        return try await withChosenOpenURL(panel, comparisonID: comparisonID, isCurrent: isCurrent) { url in
            guard beforeRead() else { throw CancellationError() }
            if let legacyEncoding {
                return try await SelectedTextFile.read(from: url, legacyEncoding: legacyEncoding)
            }
            return try await SelectedTextFile.read(from: url)
        }
    }

    private func chooseSidebarRoot(_ id: UUID) async throws -> SelectedOpenAccess? {
        guard let language = session.folderCatalogLanguage(for: id) else { return nil }
        return try await chooseOpenAccess(Self.makeInitialFolderPanel(language: language, sidebar: true), isCurrent: {
            guard case .sidebar? = session.folderCatalogPresentation(for: id) else { return false }
            return session.folderInputIsCommitted
        })
    }

    private static func makeInitialFolderPanel(language: WorkspaceMenuLanguage, sidebar: Bool) -> NSOpenPanel {
        let panel = makeFolderPanel()
        panel.title = language.title("一覧を確認するフォルダを選ぶ", "Choose a Folder to List", "いちらんをみるふぉるだをえらぶ")
        panel.message = sidebar ? language.title(
            "直下の一覧を表示し、このウィンドウで選択中のフォルダへのアクセスを保持します。本文は原稿を選ぶまで読み込みません。",
            "List items directly in the folder and keep access while it is selected in this window. File contents are read only when you choose a file.",
            "すぐしたのいちらんをだし、このまどでえらんでいるあいだは、ふぉるだにあくせすできます。ほんぶんは、ふぁいるをえらぶまでよみこみません。"
        ) : language.title(
            "選んだフォルダの直下にある候補名だけを確認します。本文は開きません。",
            "Only the names of eligible items directly in the selected folder will be listed. No file contents will be read.",
            "えらんだふぉるだのすぐしたにあるこうほのなまえだけをかくにんします。ほんぶんはひらきません。"
        )
        panel.prompt = language.title("一覧を確認", "Show List", "いちらんをみる")
        return panel
    }

    private func pickFolderCatalog(_ id: UUID) async throws -> SelectedFolderCatalog? {
        guard let presentation = session.folderCatalogPresentation(for: id) else { return nil }
        let language = session.folderCatalogLanguage(for: id) ?? .japanese
        let panel: NSOpenPanel
        switch presentation {
        case let .sidebarChild(parent, child):
            // A listed directory can be a Finder package. Its identity is still
            // checked by readSubfolder after the user explicitly reselects it.
            panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
            let name = child.name
            let parentName = language.folderLabel(for: parent.catalog.folderName)
            panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
            panel.message = language.title(
                "「\(name)」の一覧を表示するには、子ではなく親の「\(parentName)」を選び直してください。",
                "To list the contents of “\(name)”, select its parent folder “\(parentName)” again, not the subfolder.",
                "「\(name)」のいちらんをみるには、こではなく、おやの「\(parentName)」をえらびなおしてください。"
            )
            panel.prompt = language.title("子フォルダの一覧を表示", "List Subfolder Contents", "こふぉるだのいちらんをみる")
        case let .sidebarChildRefresh(parent, child):
            panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
            let name = language.folderLabel(for: child.catalog.folderName)
            let parentName = language.folderLabel(for: parent.catalog.folderName)
            panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
            panel.message = language.title(
                "「\(name)」の一覧を更新するには、親の「\(parentName)」を選び直してください。本文は開きません。",
                "To refresh the list for “\(name)”, select its parent folder “\(parentName)” again. No file contents will be read.",
                "「\(name)」のいちらんをこうしんするには、おやの「\(parentName)」をえらびなおしてください。ほんぶんはひらきません。"
            )
            panel.prompt = language.title("一覧を更新", "Refresh List", "いちらんをこうしん")
        case let .sidebarRootRefresh(root):
            panel = Self.makeFolderPanel()
            let name = language.folderLabel(for: root.catalog.folderName)
            panel.title = language.title("更新するフォルダを選び直す", "Reselect the Folder to Refresh",
                                        "こうしんするふぉるだをえらびなおす")
            panel.message = language.title(
                "同じ「\(name)」を選ぶと、直下の一覧を更新します。原稿の本文は開きません。",
                "Select the same folder, “\(name)”, to refresh the list of items directly in it. No file contents will be read.",
                "おなじ「\(name)」をえらぶと、ふぉるだのすぐしたのいちらんをこうしんします。げんこうのほんぶんはひらきません。"
            )
            panel.prompt = language.title("一覧を更新", "Refresh List", "いちらんをこうしん")
        case .sidebarCreate, .sidebarRename, .sidebarTrash:
            return nil
        case .sheet:
            panel = Self.makeInitialFolderPanel(language: language, sidebar: false)
        case .sidebar:
            return nil // The session takes ownership of this selection separately.
        }
        return try await withChosenOpenURL(panel, isCurrent: {
            session.folderCatalogPresentation(for: id) != nil && session.folderInputIsCommitted
        }) { url in
            switch presentation {
            case .sheet: try await SelectedFolderCatalog.read(from: url)
            case let .sidebarRootRefresh(root): try await root.catalog.refresh(from: url)
            case let .sidebarChildRefresh(parent, child): try await parent.catalog.refreshSubfolder(child.catalog, from: url)
            case let .sidebarChild(parent, child): try await parent.catalog.readSubfolder(child.id, from: url)
            case .sidebar, .sidebarCreate, .sidebarRename, .sidebarTrash: throw CancellationError()
            }
        }
    }

    private func chooseParentForSidebarRename(_ id: UUID) async throws -> SelectedOpenAccess? {
        guard case let .sidebarRename(folder, parent?, entry, name, _)? = session.folderCatalogPresentation(for: id),
              let language = session.folderCatalogLanguage(for: id) else { return nil }
        let parentName = language.folderLabel(for: parent.catalog.folderName)
        let folderName = language.folderLabel(for: folder.catalog.folderName)
        let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
        panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
        panel.message = language.title(
            "親の「\(parentName)」を選び直すと、子の「\(folderName)」にある「\(entry.name)」を「\(name)」に変更します。",
            "Select the parent folder “\(parentName)” again to rename “\(entry.name)” in its subfolder “\(folderName)” to “\(name)”.",
            "おやの「\(parentName)」をえらびなおすと、こふぉるだ「\(folderName)」の「\(entry.name)」を「\(name)」にかえます。"
        )
        panel.prompt = language.title("親フォルダを選択", "Select Parent Folder", "おやのふぉるだをえらぶ")
        // AppKit may still attach this panel when its completion runs. Detach
        // this panel only; the session rejects any other attached sheet.
        defer { if panel.sheetParent != nil { panel.orderOut(nil) } }
        return try await chooseOpenAccess(panel, isCurrent: {
            session.canReceiveSidebarRenameSelection(id) && session.window?.isVisible == true
        })
    }

    private func presentSidebarTrash(_ id: UUID) async {
        guard session.folderCatalogRequest == id, sidebarTrashPrompt == nil,
              let window = session.window, let language = session.folderCatalogLanguage(for: id),
              case let .sidebarTrash(folder, parent, entry, _)? = session.folderCatalogPresentation(for: id) else {
            session.cancelFolderCatalog(id)
            return
        }
        let prompt = SidebarTrashPrompt(id: id, window: window)
        sidebarTrashPrompt = prompt
        defer { dismissSidebarTrashPrompt(prompt) }
        await session.trashSidebarEntry(id, confirm: {
            await confirmSidebarTrash(prompt, entry: entry.name,
                                      folder: language.folderLabel(for: folder.catalog.folderName), language: language)
        }, chooseParent: {
            guard let parent else { return nil }
            return try await chooseParentForSidebarTrash(prompt, entry: entry.name,
                                                         folder: language.folderLabel(for: folder.catalog.folderName),
                                                         parent: language.folderLabel(for: parent.catalog.folderName),
                                                         language: language)
        })
    }

    private func sidebarTrashPromptIsCurrent(_ prompt: SidebarTrashPrompt) -> Bool {
        guard !Task.isCancelled, sidebarTrashPrompt === prompt, session.window === prompt.window,
              prompt.window.isVisible, session.canReceiveSidebarTrashSelection(prompt.id),
              let width = prompt.window.contentView?.bounds.width else { return false }
        return session.workspacePaneLayout(width: width).sidebarWidth != nil
    }

    private func dismissStaleSidebarTrashPrompt() {
        if let prompt = sidebarTrashPrompt, !sidebarTrashPromptIsCurrent(prompt) {
            dismissSidebarTrashPrompt(prompt)
        }
    }

    private func dismissSidebarTrashPrompt(_ prompt: SidebarTrashPrompt) {
        guard sidebarTrashPrompt === prompt else { return }
        sidebarTrashPrompt = nil
        guard let sheet = prompt.sheet, sheet.sheetParent === prompt.window,
              prompt.window.attachedSheet === sheet else { return }
        if let panel = sheet as? NSOpenPanel {
            if openPanel === panel { activeOpenPanel = nil }
            panel.cancel(nil)
        } else {
            prompt.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
    }

    private func confirmSidebarTrash(_ prompt: SidebarTrashPrompt, entry: String, folder: String,
                                     language: WorkspaceMenuLanguage) async -> Bool {
        let window = prompt.window
        guard sidebarTrashPromptIsCurrent(prompt), window.isKeyWindow, window.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = language.title("「\(entry)」をゴミ箱に移動しますか？", "Move “\(entry)” to the Trash?",
                                           "「\(entry)」をごみばこにうつしますか？")
        alert.informativeText = language.title(
            "「\(folder)」にあるこのファイルだけをゴミ箱に移動します。完全には削除しません。",
            "Only this file in “\(folder)” will be moved to the Trash. It will not be permanently deleted.",
            "「\(folder)」にあるこのふぁいるだけをごみばこにうつします。かんぜんにはけしません。"
        )
        let cancel = alert.addButton(withTitle: language.title("キャンセル", "Cancel", "とりけす"))
        let move = alert.addButton(withTitle: language.title("ゴミ箱に移動", "Move to Trash", "ごみばこにうつす"))
        move.hasDestructiveAction = true
        let sheet = alert.window
        // Cancel is the default and handles Escape, in every menu language.
        sheet.defaultButtonCell = cancel.cell as? NSButtonCell
        cancel.keyEquivalent = "\u{1B}"
        move.keyEquivalent = ""
        prompt.sheet = sheet
        defer { prompt.sheet = nil }
        let answer = await alert.beginSheetModal(for: window)
        guard answer == .alertSecondButtonReturn else { return false }
        return await sidebarTrashSheetDidDetach(sheet, from: prompt)
    }

    private func chooseParentForSidebarTrash(_ prompt: SidebarTrashPrompt, entry: String, folder: String,
                                             parent: String, language: WorkspaceMenuLanguage) async throws -> SelectedOpenAccess? {
        guard sidebarTrashPromptIsCurrent(prompt) else { return nil }
        let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
        panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
        panel.message = language.title(
            "親の「\(parent)」を選び直すと、子フォルダ「\(folder)」にある「\(entry)」をゴミ箱に移動します。",
            "Select the parent folder “\(parent)” again to move “\(entry)” in its subfolder “\(folder)” to the Trash.",
            "おやの「\(parent)」をえらびなおすと、こふぉるだ「\(folder)」の「\(entry)」をごみばこにうつします。"
        )
        panel.prompt = language.title("親フォルダを選択", "Select Parent Folder", "おやのふぉるだをえらぶ")
        prompt.sheet = panel
        defer { prompt.sheet = nil }
        let access: SelectedOpenAccess?
        do {
            // An open panel can still be onscreen when its selection callback returns.
            defer { if panel.sheetParent === prompt.window { panel.orderOut(nil) } }
            access = try await chooseOpenAccess(panel, isCurrent: { sidebarTrashPromptIsCurrent(prompt) })
        }
        guard let access, await sidebarTrashSheetDidDetach(panel, from: prompt) else { return nil }
        return access
    }

    private func sidebarTrashSheetDidDetach(_ sheet: NSWindow, from prompt: SidebarTrashPrompt) async -> Bool {
        // Let AppKit finish removing its sheet before another sheet or the write can begin.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        return sidebarTrashPromptIsCurrent(prompt) && prompt.window.isKeyWindow &&
            prompt.window.attachedSheet == nil && sheet.sheetParent == nil
    }

    private func pickFolderForMarkdownCreation(
        _ id: UUID, folder: SelectedFolderCatalog, parent: SelectedFolderCatalog?, name: String
    ) async {
        guard let language = session.folderCatalogLanguage(for: id) else { return }
        let folderName = language.folderLabel(for: folder.folderName)
        await session.createSidebarMarkdown(id) { useSelection in
            let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: parent != nil)
            if let parent {
                let parentName = language.folderLabel(for: parent.folderName)
                panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
                panel.message = language.title(
                    "親の「\(parentName)」を選び直すと、子の「\(folderName)」の直下に空の「\(name)」を作成します。既存の項目は置き換えません。",
                    "Select the parent folder “\(parentName)” again to create an empty “\(name)” in its subfolder “\(folderName)”. Existing items won’t be replaced.",
                    "おやの「\(parentName)」をえらびなおすと、こふぉるだ「\(folderName)」のすぐしたに、からの「\(name)」をつくります。すでにあるこうもくはおきかえません。"
                )
            } else {
                panel.title = language.title("作成先のフォルダを選び直す", "Choose the Destination Folder Again", "つくるばしょのふぉるだをえらびなおす")
                panel.message = language.title(
                    "「\(folderName)」を選び直すと、空の「\(name)」を作成します。既存の項目は置き換えません。",
                    "Select “\(folderName)” again to create an empty “\(name)”. Existing items won’t be replaced.",
                    "「\(folderName)」をえらびなおすと、からの「\(name)」をつくります。すでにあるこうもくはおきかえません。"
                )
            }
            panel.prompt = language.title("空の原稿を作成", "Create Empty Manuscript", "からのげんこうをつくる")
            // The session records publication separately; a cancelled or stale picker
            // result must not undo or reinterpret a completed write.
            let _: Void? = try? await withChosenOpenURL(panel, isCurrent: {
                session.canReceiveSidebarMarkdownSelection(id) && session.window?.isVisible == true
            }, read: useSelection)
        }
    }

    private func pickFolderForEntry(_ opening: WorkspaceSession.FolderEntryOpening) async throws -> WorkspaceSession.FolderEntryRead? {
        let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: opening.isFromSidebar)
        let language = opening.language
        let name = opening.entry.name
        panel.title = language.title("一覧を取得したフォルダを選び直す", "Choose the Folder You Listed Again",
                                    "いちらんをとったふぉるだをえらびなおす")
        panel.message = opening.forEditing ? language.title(
            "「\(name)」を編集用に開くには、先ほどと同じフォルダを選んでください。開くだけでは原本を変更しません。",
            "Choose the same folder to open “\(name)” for editing. Opening it does not change the original.",
            "「\(name)」をへんしゅうようにひらくには、さきほどとおなじふぉるだをえらんでください。ひらくだけではもとのふぁいるはかわりません。"
        ) : language.title(
            "「\(name)」の内容を確認し、対応するテキストなら読み取り専用で開きます。先ほどと同じフォルダを選んでください。",
            "Choose the same folder to check “\(name)” and open it read-only if it is supported text.",
            "「\(name)」のないようをたしかめ、よめるてきすとならよみとりせんようでひらきます。さきほどとおなじふぉるだをえらんでください。"
        )
        panel.prompt = language.title("ファイルを開く", "Open File", "ふぁいるをひらく")
        guard let access = try await chooseOpenAccess(panel, folderEntryID: opening.id, isCurrent: {
            session.canReadFolderEntry(opening.id) && session.window?.isVisible == true
        }) else { return nil }
        defer { withExtendedLifetime(access) {} }
        let file = try await opening.catalog.readEntry(opening.entry.id, from: access.url)
        guard session.canReadFolderEntry(opening.id), session.window?.isVisible == true else { return nil }
        try Task.checkCancellation()
        return .init(file: file, folderAccess: opening.forEditing ? access : nil)
    }

    static func makeFolderPanel(treatsPackagesAsDirectories: Bool = false) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canCreateDirectories = false
        panel.treatsFilePackagesAsDirectories = treatsPackagesAsDirectories
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false
        // Changing package treatment can update both selection flags in recent macOS versions.
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        return panel
    }

    private func chooseOpenAccess(
        _ panel: NSOpenPanel, comparisonID: UUID? = nil, folderEntryID: UUID? = nil,
        isCurrent: () -> Bool
    ) async throws -> SelectedOpenAccess? {
        guard !Task.isCancelled, isCurrent(), openPanel == nil, let window = session.window,
              window.isKeyWindow, window.attachedSheet == nil else { return nil }
        activeOpenPanel = OpenPanelPresentation(panel: panel, comparisonID: comparisonID, folderEntryID: folderEntryID)
        let answer = await panel.beginSheetModal(for: window)
        if openPanel === panel { activeOpenPanel = nil }
        guard answer == .OK, let url = panel.url else { return nil }
        // Own the panel's grant before any stale or cancelled callback can exit.
        let access = SelectedOpenAccess(url: url)
        guard isCurrent(), session.window === window else { return nil }
        try Task.checkCancellation()
        return access
    }

    private func withChosenOpenURL<Result>(
        _ panel: NSOpenPanel, comparisonID: UUID? = nil, folderEntryID: UUID? = nil,
        isCurrent: () -> Bool, read: (URL) async throws -> Result
    ) async throws -> Result? {
        guard let window = session.window,
              let access = try await chooseOpenAccess(panel, comparisonID: comparisonID, folderEntryID: folderEntryID,
                                                      isCurrent: isCurrent) else { return nil }
        // Read-only and folder operations borrow the grant only for this operation.
        defer { withExtendedLifetime(access) {} }
        guard session.window === window, isCurrent() else { return nil }
        try Task.checkCancellation()
        let result = try await read(access.url)
        guard session.window === window, isCurrent() else { return nil }
        try Task.checkCancellation()
        return result
    }

    private func saveNewDraft(_ id: UUID) async {
        defer { session.cancelFirstSave(id) }
        guard let request = session.prepareFirstSaveDestination(id) else { return }
        await withSelectedDestination(for: .firstSave(id, request.attempt.encoding, request.language)) { access in
            await session.writeRequestedFirstSave(id, to: access)
        }
    }

    private func withSelectedDestination(for purpose: SavePurpose, write: @MainActor (SelectedOpenAccess) async -> Void) async {
        guard !Task.isCancelled, savePanel == nil,
              let window = session.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        switch purpose {
        case let .firstSave(_, encoding, language):
            let encodingName = encoding.displayName(in: language)
            panel.title = language.title("原稿を保存", "Save Draft", "げんこうをほぞん")
            panel.message = language.title("\(encodingName)で保存します。既存のファイルは置き換えません。",
                                           "Save as \(encodingName). Existing files won’t be replaced.",
                                           "\(encodingName)でほぞんします。いまあるふぁいるはおきかえません。")
            panel.prompt = language.title("保存", "Save", "ほぞん")
            panel.nameFieldStringValue = language.title("名称未設定.md", "Untitled.md", "なまえなし.md")
            panel.allowedContentTypes = []
            panel.isExtensionHidden = false
        case let .copy(encoding, language):
            let encodingName = encoding.displayName(in: language)
            panel.title = language.title("原稿のコピーを保存", "Save a Copy", "げんこうのこぴーをほぞん")
            panel.message = language.title(
                "\(encodingName)で保存します。既存のファイルは置き換えません。新しいファイル名を選んでください。",
                "Save as \(encodingName). Choose a new filename. Existing files won’t be replaced.",
                "\(encodingName)でほぞんします。あたらしいふぁいるめいをえらんでください。いまあるふぁいるはおきかえません。"
            )
            panel.prompt = language.title("コピーを保存", "Save Copy", "こぴーをほぞん")
            panel.nameFieldStringValue = "原稿-コピー.md"
            panel.allowedContentTypes = []
            panel.isExtensionHidden = false
        case .assistRescue:
            panel.title = "本文の救出コピーを保存"
            panel.message = "保持中の本文をBOM付きUTF-8で保存します。既存ファイルは置き換えません。保存してもタブは閉じません。"
            panel.prompt = "救出コピーを保存"
            panel.nameFieldStringValue = "原稿-救出.md"
            panel.allowedContentTypes = [.plainText] + [UTType(filenameExtension: "md")].compactMap { $0 }
        case let .export(.html, language):
            panel.title = language.title("HTMLを書き出す", "Export HTML", "HTML をかきだす")
            panel.message = language.title(
                "確定済みの原稿からHTMLを作ります。既存のファイルは置き換えません。",
                "Create HTML from the confirmed draft text. Existing files won’t be replaced.",
                "かくていしたげんこうから HTML をつくります。いまあるふぁいるはおきかえません。"
            )
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = "原稿.html"
            panel.allowedContentTypes = [.html]
        case let .export(.pdf, language):
            panel.title = language.title("PDFを書き出す", "Export PDF", "PDF をかきだす")
            panel.message = language.title(
                "確定済みの原稿からPDFを作ります。既存のファイルは置き換えません。",
                "Create a PDF from the confirmed draft text. Existing files won’t be replaced.",
                "かくていしたげんこうから PDF をつくります。いまあるふぁいるはおきかえません。"
            )
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = "原稿.pdf"
            panel.allowedContentTypes = [.pdf]
        case let .export(.epub, language), let .bookEPUB(language):
            guard let epub = UTType(filenameExtension: "epub") else { return }
            let isBook = if case .bookEPUB = purpose { true } else { false }
            panel.title = isBook
                ? language.title("選んだ原稿を1冊のEPUBに書き出す", "Export Selected Drafts as One EPUB",
                                 "えらんだげんこうを1さつの EPUB にかきだす")
                : language.title("EPUBを書き出す", "Export EPUB", "EPUB をかきだす")
            panel.message = isBook
                ? language.title(
                    "選んだ原稿を読んだ順にまとめます。既存のファイルは置き換えません。",
                    "Combine the selected drafts in reading order. Existing files won’t be replaced.",
                    "えらんだげんこうをよんだじゅんにまとめます。いまあるふぁいるはおきかえません。"
                )
                : language.title(
                    "確定済みの原稿から章と目次付きのEPUBを作ります。既存のファイルは置き換えません。",
                    "Create an EPUB with chapters and a table of contents from the confirmed draft text. Existing files won’t be replaced.",
                    "かくていしたげんこうから、しょうともくじがある EPUB をつくります。いまあるふぁいるはおきかえません。"
                )
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = isBook ? "選んだ原稿.epub" : "原稿.epub"
            panel.allowedContentTypes = [epub]
        }
        panel.canCreateDirectories = false
        savePanel = panel
        let answer = await panel.beginSheetModal(for: window)
        if savePanel === panel { savePanel = nil }
        guard answer == .OK, let destination = panel.url else { return }
        // Balance the panel's implicit scope. Copy/export borrow it; a verified first save
        // transfers ownership to the same tab for subsequent saves, without a bookmark.
        let access = SelectedOpenAccess(url: destination)
        if case let .firstSave(id, _, _) = purpose {
            // AppKit can deliver OK before finishing the sheet animation. Wait for
            // observed detachment, never for a guessed number of main-queue turns.
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(2))
            while window.attachedSheet === panel || panel.sheetParent != nil {
                guard !Task.isCancelled, session.window === window, window.isVisible,
                      session.firstSaveRequest?.id == id else { return }
                guard clock.now < deadline else {
                    session.reportFirstSaveSheetDidNotDetach(id)
                    return
                }
                do { try await clock.sleep(for: .milliseconds(20)) } catch { return }
            }
        }
        guard !Task.isCancelled, session.window === window, window.isVisible else { return }
        await write(access)
        withExtendedLifetime(access) {}
    }

    private func tabBar(showsTabs: Bool) -> some View {
        HStack(spacing: 8) {
            if showsTabs {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(session.tabs.tabs) { tab in
                            tabButton(for: tab)
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
            }
            Menu {
                ForEach(WorkspaceSession.SidePane.allCases, id: \.self) { pane in
                    Toggle(isOn: Binding(get: { session.showsSidePane(pane) }, set: { visible in
                        if visible != session.showsSidePane(pane) { session.toggleSidePane(pane) }
                    })) {
                        Text(pane.title)
                    }
                }
            } label: {
                Label("ペインの表示", systemImage: "rectangle.split.3x1").labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .help("ウィンドウ幅に応じて表示するペインを選ぶ")
            if session.recovery != nil {
                Button {
                    session.requestRecovery()
                } label: {
                    Label("原稿を復元", systemImage: "clock.arrow.circlepath")
                        .labelStyle(.iconOnly)
                }
                .help("退避された原稿を確認する")
            }

            openFileButton

            if session.tabs.selectedTab?.isReadOnly == true {
                Button {
                    session.makeEditableCopy()
                } label: {
                    Label("編集用コピーを開く", systemImage: "doc.on.doc").labelStyle(.iconOnly)
                }
                .help("元のファイルを変更せず、別のタブで編集する")
                .disabled(!session.tabs.canCreateTab)
            } else {
                let language = session.savedMenuLanguage
                Button {
                    session.requestSaveCopy()
                } label: {
                    Label(language.title("コピーを保存", "Save a Copy", "こぴーをほぞん"), systemImage: "square.and.arrow.down")
                        .labelStyle(.iconOnly)
                }
                .help(language.title(
                    "原稿を新しいファイルに保存（⌘⇧S）",
                    "Save the draft as a new file (⌘⇧S)",
                    "げんこうをあたらしいふぁいるにほぞん（⌘⇧S）"
                ))
                .disabled(session.tabs.selectedTab?.isReadOnly != false)
                if session.tabs.selectedTab?.copyOrigin != nil || session.tabs.selectedTab?.originalSaveBaseline != nil {
                    Button {
                        session.requestOriginalComparison()
                    } label: {
                        Label(session.savedMenuLanguage.compareOriginal, systemImage: "arrow.left.arrow.right").labelStyle(.iconOnly)
                    }
                    .help(session.savedMenuLanguage.title("ファイルを選び直し、基準版・ディスク版・編集版を比較する",
                                                          "Select the file again to compare the baseline, disk, and edited versions.",
                                                          "ふぁいるをえらびなおし、きじゅんばん・いまのふぁいる・へんしゅうしたげんこうをくらべます。"))
                }
            }

            Button {
                session.requestMarkdownPreview()
            } label: {
                Label("Markdownプレビュー", systemImage: "doc.richtext").labelStyle(.iconOnly)
            }
            .help("選択中の原稿を読み取り専用でプレビューする")
            .disabled(session.tabs.selectedTab == nil)

            Button {
                session.newTab()
            } label: {
                Label("新規タブ", systemImage: "plus")
                    .labelStyle(.iconOnly)
            }
            .help("新規タブ（⌘T、最大\(ScratchTabs.limit)件）")
            .disabled(!session.tabs.canCreateTab)

            Button {
                session.requestTabClose()
            } label: {
                Label("選択中のタブを閉じる", systemImage: "xmark")
                    .labelStyle(.iconOnly)
            }
            .help("選択中のタブを閉じる")
            .disabled(session.tabs.selectedID == nil)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .disabled(!session.canOfferTabBarActions)
    }

    private var openFileButton: some View {
        let language = session.savedMenuLanguage
        let editable = session.supportsEditableOriginals
        let title = editable ? language.title("開く…", "Open…", "ひらく…") : language.openFile
        let help = editable
            ? language.title("テキストを編集用に開く（⌘O）", "Open a text file for editing (⌘O)", "てきすとをへんしゅうようにひらく（⌘O）")
            : language.title("テキストを読み取り専用で開く（⌘O）", "Open a text file as read-only (⌘O)", "てきすとをよみとりせんようでひらく（⌘O）")
        return Button {
            if editable {
                session.requestOpenForEditing()
            } else {
                session.requestOpen()
            }
        } label: {
            Label(title, systemImage: "folder").labelStyle(.iconOnly)
        }
        .help(help)
        .disabled(!session.tabs.canCreateTab)
    }

    private func tabButton(for tab: ScratchTabs.Tab) -> some View {
        let isSelected = session.tabs.selectedID == tab.id
        let title = WorkspaceSession.title(for: tab)
        return Button {
            session.selectTab(tab.id)
        } label: {
            HStack(spacing: 4) {
                if tab.isReadOnly { Image(systemName: "lock").accessibilityHidden(true) }
                Text(verbatim: title).lineLimit(1)
            }
            .frame(maxWidth: 180)
        }
        .buttonStyle(.bordered)
        .tint(isSelected ? Color.accentColor : nil)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityValue(tab.isReadOnly ? "読み取り専用" : "")
        .disabled(isSelected)
    }

    private var focusedTabBar: some View {
        HStack(spacing: 8) {
            if let tab = session.tabs.selectedTab {
                let title = WorkspaceSession.title(for: tab)
                Label {
                    Text(verbatim: title)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: tab.isReadOnly ? "lock" : "doc.text")
                        .accessibilityHidden(true)
                }
                .help(title)
                .accessibilityValue(tab.isReadOnly ? "読み取り専用" : "")
            } else {
                Text("タブがありません")
            }
            Spacer(minLength: 8)
            Button("集中表示を終了") {
                guard session.isZenMode else { return }
                session.toggleZenMode()
            }
            .disabled(!session.canOfferTabBarActions)
            .layoutPriority(1)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    private func sourceReplacementHandler(_ id: UUID?, documentID: UUID) -> (@MainActor (NSTextView) -> Void)? {
        guard let id else { return nil }
        return { editor in session.performSourceReplacement(id, documentID: documentID, in: editor) }
    }

    private var editors: some View {
        // Do not conditionally rebuild the editor when it loses selection. AppKit retains
        // the document's cursor, scroll geometry and undo manager while it is inactive.
        let replacementID = session.readySourceReplacementID
        let revealID = session.readySourceRevealID
        let isLMode = session.isLMode
        return ZStack {
            ForEach(session.tabs.tabs) { tab in
                let id = tab.id
                let isSelected = session.tabs.selectedID == id
                let onEditorReady = sourceReplacementHandler(replacementID, documentID: id)
                TextKitEditor(
                    initialText: tab.document.source,
                    documentID: id,
                    isActive: isSelected,
                    isReadOnly: tab.isReadOnly,
                    isFocusLayout: isLMode,
                    canEdit: { session.canEditSource },
                    onCompositionChange: { session.tabs.setComposing($0, in: id) },
                    focusesSourceReveal: revealID.map { session.sourceRevealNeedsFocus($0, documentID: id) } ?? false,
                    revealSourceSelection: { editorSource in
                        guard let revealID else { return nil }
                        return session.takeSourceReveal(revealID, documentID: id, editorSource: editorSource)
                    },
                    onEditorReady: onEditorReady,
                    canAcceptFileDrop: { session.canAcceptDroppedFile(from: id) },
                    onFileDrop: { session.requestDroppedFile($0, from: id) }
                ) { source in
                    session.applyCommittedSource(source, to: id)
                }
                .onNativeEditLimitExceeded { session.reportNativeEditLimit($0, for: id) }
                .opacity(isSelected ? 1 : 0)
                .allowsHitTesting(isSelected)
                .accessibilityHidden(!isSelected)
                .zIndex(isSelected ? 1 : 0)
            }
            if session.tabs.tabs.isEmpty {
                let language = session.savedMenuLanguage
                EditorFileDropTarget(
                    canAcceptFileDrop: { session.canAcceptDroppedFile(from: nil) },
                    onFileDrop: { session.requestDroppedFile($0, from: nil) }
                )
                ContentUnavailableView {
                    Label(language.title("タブがありません", "No Open Tabs", "たぶがありません"), systemImage: "doc.text")
                } description: {
                    Text(language.title("原稿ファイルを1つドロップするか、新規タブを開いてください。",
                                        "Drop one file here or open a new tab.",
                                        "げんこうふぁいるをひとつどろっぷするか、あたらしいたぶをひらいてください。"))
                }
                .allowsHitTesting(false)
            }
        }
    }
}
