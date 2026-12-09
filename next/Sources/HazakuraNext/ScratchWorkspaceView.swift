import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct ScratchWorkspaceView: View {
    let session: WorkspaceSession
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var viewModeNamespace
    @AppStorage("HazakuraEditorTextSize") private var editorTextSize = 14.0
    @AppStorage("HazakuraPreviewTextSizeLarge") private var legacyLargePreview = false
    @AppStorage("HazakuraPreviewPointSize") private var previewPoints: Double?
    @AppStorage("HazakuraWorkspacePointSize") private var workspacePoints = 13.0
    private var previewTextSize: Double { WorkspaceTextSizeControl.clamped(previewPoints ?? (legacyLargePreview ? 20 : 15)) }

    @State private var activeOpenPanel: OpenPanelPresentation?
    private var openPanel: NSOpenPanel? { activeOpenPanel?.panel }
    @State private var savePanel: NSSavePanel?
    @State private var rescueClosePrompt: RescueClosePrompt?
    @State private var rescueCloseAlert: NSAlert?
    @State private var sidebarTrashPrompt: SidebarTrashPrompt?
    @State private var statusCountResult: (id: StatusCountID, summary: StatusSourceSummary)?
    @State private var showsAssistGuide = false
    @State private var workspaceWidth: CGFloat?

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
        case firstSave(WorkspaceSession.FirstSaveRequest)
        case copy(WorkspaceSession.SaveCopyRequest)
        case assistRescue
        case export(WorkspaceSession.ExportFormat, WorkspaceMenuLanguage)
        case bookEPUB(WorkspaceMenuLanguage)
        case bookPDF(WorkspaceMenuLanguage)
    }
    private enum OpenPurpose {
        case open(SelectedTextFile.LegacyJapaneseEncoding?, WorkspaceMenuLanguage)
        case reopen(SelectedTextFile.LegacyJapaneseEncoding?, WorkspaceMenuLanguage)
        case compare(SelectedTextFile.LegacyJapaneseEncoding?)
    }

    private var openLanguage: WorkspaceMenuLanguage { session.openOperationLanguage ?? .japanese }
    private var materialTint: Double {
        switch session.writingOptions.materialStrength {
        case .clear: 0
        case .normal: 0.05
        case .quiet: 0.38
        case .off: 1
        }
    }

    private var theme: HazakuraTheme { HazakuraTheme(colorScheme: colorScheme, choice: session.paletteChoice) }
    private var selectedTab: ScratchTabs.Tab? { session.tabs.selectedTab }

    var body: some View {
        attachingSheets(to: workspaceContent.environment(\.workspaceIsComposing, session.tabs.isComposing))
    }

    private var workspaceContent: some View {
        let openID = session.openRequest
        let systemDocumentID = session.systemDocumentRequestID
        let folderID = session.folderCatalogRequest
        let quickOpenID = session.readyQuickOpenSelectionID
        let canReceiveSidebarTrash = folderID.map { session.canReceiveSidebarTrashSelection($0) } ?? false
        let folderOpening = session.folderEntryOpening
        let folderOpeningID = folderOpening?.hasStarted == true ? folderOpening?.id : nil
        let firstSaveID = session.firstSaveRequest?.id
        let saveID = session.saveCopyRequest?.id
        let exportID = session.exportPickerID
        let compareID = session.comparisonRequestID
        let tabComparisonID = session.tabComparisonRequestID
        return VStack(alignment: .leading, spacing: 0) {
            if session.isZenMode {
                focusedTabBar
            } else {
                primaryChrome
                if showsAssistGuide, let assist = session.localAssistController {
                    localAssistGuide(assist)
                }
            }
            GeometryReader { geometry in
                let layout = session.workspacePaneLayout(width: geometry.size.width)
                VStack(spacing: 0) {
                    if !session.isZenMode {
                        tabBar(showsTabs: true)
                    }
                    let showsInlineDiff = session.comparisonReport != nil || session.tabComparisonReport != nil
                    HStack(spacing: 0) {
                        if let width = layout.sidebarWidth {
                            WorkspaceOpenDocumentsPane(session: session, points: WorkspaceTextSizeControl.clamped(workspacePoints))
                                .frame(width: width)
                            WorkspacePaneDivider(pane: .documents, width: width, workspaceWidth: geometry.size.width,
                                                 session: session)
                        }
                        // Keep the editor in this slot at every width and in every display mode.
                        VStack(spacing: 0) {
                            if let searchRequest = session.sourceSearchRequest, layout.editorWidth > 0, !showsInlineDiff {
                                SourceSearchView(session: session, request: searchRequest)
                                    .id(searchRequest.id)
                            }
                            editors
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(width: showsInlineDiff ? 0 : layout.editorWidth)
                        .frame(maxHeight: .infinity)
                        .background(theme.paper)
                        .clipShape(.rect(cornerRadius: 11))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11)
                                .strokeBorder(theme.border, lineWidth: 1)
                                .overlay(alignment: .top) {
                                    RoundedRectangle(cornerRadius: 11)
                                        .fill(theme.paperTopHighlight)
                                        .frame(height: 1)
                                        .padding(.horizontal, 10)
                                }
                                .allowsHitTesting(false)
                        }
                        .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.16 : 0.04), radius: 2, y: 1)
                        .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.24 : 0.07), radius: 14, y: 5)
                        .opacity(!showsInlineDiff && layout.editorWidth > 0 ? 1 : 0)
                        .allowsHitTesting(!showsInlineDiff && layout.editorWidth > 0)
                        .accessibilityHidden(showsInlineDiff || layout.editorWidth == 0)

                        if let report = session.comparisonReport {
                            InlineDiffWorkspaceView(
                                session: session,
                                target: .original(report),
                                fontSize: CGFloat(WorkspaceTextSizeControl.clamped(editorTextSize)),
                                onFontSizeChange: { editorTextSize = WorkspaceTextSizeControl.clamped($0) }
                            )
                                .id(report.id)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(theme.paper)
                                .clipShape(.rect(cornerRadius: 11))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 11)
                                        .strokeBorder(theme.border, lineWidth: 1)
                                        .allowsHitTesting(false)
                                }
                                .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.16 : 0.04), radius: 2, y: 1)
                                .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.24 : 0.07), radius: 14, y: 5)
                        } else if let tabReport = session.tabComparisonReport {
                            InlineDiffWorkspaceView(
                                session: session,
                                target: .tabs(tabReport),
                                fontSize: CGFloat(WorkspaceTextSizeControl.clamped(editorTextSize)),
                                onFontSizeChange: { editorTextSize = WorkspaceTextSizeControl.clamped($0) }
                            )
                                .id(tabReport.id)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(theme.paper)
                                .clipShape(.rect(cornerRadius: 11))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 11)
                                        .strokeBorder(theme.border, lineWidth: 1)
                                        .allowsHitTesting(false)
                                }
                                .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.16 : 0.04), radius: 2, y: 1)
                                .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.24 : 0.07), radius: 14, y: 5)
                        } else if let width = layout.previewWidth {
                            if layout.editorWidth > 0 {
                                WorkspacePaneDivider(pane: .preview, width: width, workspaceWidth: geometry.size.width,
                                                     session: session)
                            }
                            WorkspaceMarkdownPane(session: session, previewTextSize: previewTextSize)
                                .id(session.workspacePreviewPresentationID)
                                .frame(width: width)
                                .background(theme.paper)
                                .clipShape(.rect(cornerRadius: 11))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 11)
                                        .strokeBorder(theme.border, lineWidth: 1)
                                        .overlay(alignment: .top) {
                                            RoundedRectangle(cornerRadius: 11)
                                                .fill(theme.paperTopHighlight)
                                                .frame(height: 1)
                                                .padding(.horizontal, 10)
                                        }
                                        .allowsHitTesting(false)
                                }
                                .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.16 : 0.04), radius: 2, y: 1)
                                .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.24 : 0.07), radius: 14, y: 5)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
                .onChange(of: geometry.size.width, initial: true) { _, width in
                    workspaceWidth = width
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
            transientNoticeBar
            if !session.isZenMode {
                statusBar
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .background {
            if reduceTransparency || contrast == .increased || session.writingOptions.materialStrength == .off {
                theme.windowBackground
            } else {
                WorkspaceWindowMaterial(strength: session.writingOptions.materialStrength)
                    .overlay(theme.navigation.opacity(materialTint))
                    .accessibilityHidden(true)
            }
            WorkspaceThemeWash(choice: session.paletteChoice,
                               animate: session.writingOptions.themeAnimation && session.markdownPreview == nil)
            editorTextSizeShortcuts
        }
        .disabled(session.markdownPreview != nil)
        .accessibilityHidden(session.markdownPreview != nil)
        .allowsHitTesting(session.markdownPreview == nil)
        .overlay {
            if let preview = session.markdownPreview {
                markdownReader(preview)
                    .id(preview.id)
                    .background(theme.windowBackground)
            }
        }
        .hazakuraTheme(colorScheme, choice: session.paletteChoice)
        .ignoresSafeArea(.container, edges: .top)
        .task(id: session.writingOptions.automaticBackups) {
            guard session.writingOptions.automaticBackups else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                await session.checkpointAutomaticBackup()
            }
        }
        .task(id: openID) {
            if let openID { await presentRequestedOpen(openID) }
        }
        .task(id: systemDocumentID) {
            if let systemDocumentID { await session.readSystemDocuments(systemDocumentID) }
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
                    }, reselectRecentRoot: { reason in
                        try await chooseSidebarRoot(folderID, reselecting: reason)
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
        .task(id: quickOpenID) {
            if let quickOpenID { await session.openQuickOpenSelection(quickOpenID) }
        }
        .task(id: firstSaveID) {
            if let firstSaveID { await saveToNewFile(firstSaveID) }
        }
        .task(id: saveID) {
            if let saveID {
                defer { session.cancelSaveCopy(saveID) }
                guard session.prepareSaveCopyDestination(saveID), let request = session.saveCopyRequest else { return }
                let purpose: SavePurpose = request.isAssistRescue ? .assistRescue : .copy(request)
                await withSelectedDestination(for: purpose) { destination in
                    defer { withExtendedLifetime(destination) {} }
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
                let purpose: SavePurpose
                if request.bookCount == nil {
                    purpose = .export(request.format, request.language)
                } else {
                    purpose = request.format == .pdf ? .bookPDF(request.language) : .bookEPUB(request.language)
                }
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
        .task(id: tabComparisonID) {
            if let tabComparisonID { await session.readTabComparison(tabComparisonID) }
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
            if let id = session.tabComparisonRequestID ?? session.tabComparisonReport?.id {
                session.dismissTabComparison(id)
            }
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
            .hazakuraSheet(choice: session.paletteChoice)
        }
    }

    private func attachingQuickOpenSheet<Content: View>(to content: Content) -> some View {
        let id = session.quickOpenRequest?.id
        return content.sheet(item: Binding(get: { session.quickOpenRequest }, set: { request in
            if request == nil, let id { session.dismissQuickOpen(id) }
        }), onDismiss: session.quickOpenSheetDidClose) { request in
            Group {
                if request.searchesContents {
                    WorkspaceSourceSearchView(session: session, request: request)
                } else {
                    WorkspaceQuickOpenView(session: session, request: request)
                }
            }
            .hazakuraSheet(choice: session.paletteChoice)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { event in
            if let window = event.object as? NSWindow, window === session.window {
                session.quickOpenSheetDidClose()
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
            .hazakuraSheet(choice: session.paletteChoice)
        }
    }

    private func attachingImagePreview<Content: View>(to content: Content) -> some View {
        let requestID = session.imagePreviewRequest?.id
        let reportID = session.imagePreviewReport?.id
        return content
            .task(id: requestID) {
                if let requestID { await presentImagePreview(requestID) }
            }
            .sheet(item: Binding(get: { session.imagePreviewReport }, set: { report in
                if report == nil, let reportID { session.dismissImagePreview(reportID) }
            })) { report in
                LocalImagePreviewSheet(report: report) { session.dismissImagePreview(report.id) }
                    .hazakuraSheet(choice: session.paletteChoice)
            }
            .onDisappear {
                if let id = requestID ?? reportID { session.dismissImagePreview(id) }
            }
    }

    private func attachingSavedHistorySheet<Content: View>(to content: Content) -> some View {
        let id = session.savedHistoryPanel?.id
        return content.sheet(item: Binding(get: { session.savedHistoryPanel }, set: { panel in
            if panel == nil, let id { session.dismissSavedHistory(id) }
        })) { panel in
            SavedVersionHistoryView(session: session, panel: panel)
                .id(panel.id)
                .hazakuraSheet(choice: session.paletteChoice)
        }
    }

    // Keep the modal modifier chain out of the editor expression's type-checking scope.
    private func attachingSheets<Content: View>(to content: Content) -> some View {
        let lineJumpID = session.lineJumpRequest?.id
        let headingJumpID = session.headingJumpRequest?.id
        let appearanceSettingsID = session.appearanceSettingsRequest?.id
        let bookID = session.bookPreviewRequest?.id
        let workspaceBookID = session.workspaceBookRequest?.id
        let epubMetadataID = session.epubMetadataRequestID
        let assistSampleID = session.assistReviewSample?.id
        let appliedAssistReviewID = session.appliedAssistReview?.id

        let withWorkspaceSheets = attachingQuickOpenSheet(to: attachingCoreAIManagementSheet(to: attachingFolderCatalogSheet(to: content)))
        let withComparisonSheets = attachingSavedHistorySheet(to: withWorkspaceSheets)
        return attachingImagePreview(to: withComparisonSheets)
        .sheet(item: Binding(get: { session.lineJumpRequest }, set: { request in
            if request == nil, let lineJumpID { session.dismissLineJump(lineJumpID) }
        })) { request in
            SourceLineJumpView(title: request.title, language: session.savedMenuLanguage,
                               hasMarkedText: { session.lineJumpHasMarkedText },
                               move: { session.confirmLineJump(request.id, line: $0) },
                               cancel: { session.cancelLineJump(request.id) })
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: { session.headingJumpRequest }, set: { request in
            if request == nil, let headingJumpID { session.dismissHeadingJump(headingJumpID) }
        })) { request in
            SourceHeadingJumpView(session: session, request: request)
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: { session.okfRequest }, set: { if $0 == nil { session.dismissOKF() } })) { request in
            OKFWorkspaceView(request: request, close: { session.dismissOKF() }, open: { url in
                guard let window = session.window, let sheet = window.attachedSheet else { return }
                session.dismissOKF()
                Task { @MainActor in
                    guard await panelDetached(sheet, window: window, isCurrent: { session.okfRequest == nil }) else { return }
                    let access = SelectedOpenAccess(validatedDescendant: url, retaining: request.root)
                    session.requestSystemDocumentOpen(SystemDocumentSelection(createdFile: access))
                }
            }).hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: { session.appearanceSettingsRequest }, set: { request in
            if request == nil, let appearanceSettingsID { session.dismissAppearanceSettings(appearanceSettingsID) }
        })) { request in
            AppearanceSettingsView(session: session, request: request, sizes: (editorTextSize, previewTextSize, workspacePoints)) { editor, preview, workspace in
                editorTextSize = editor
                previewPoints = preview
                workspacePoints = workspace
            }
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: { session.bookPreviewRequest }, set: { book in
            if book == nil, let bookID { session.dismissBookPreview(bookID) }
        })) { request in
            BookPreviewView(session: session, request: request, initialTextSize: session.readerTextSizeDefault)
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: { session.workspaceBookRequest }, set: { request in
            if request == nil, let workspaceBookID { session.dismissWorkspaceBook(workspaceBookID) }
        })) { request in
            WorkspaceBookReaderView(session: session, request: request, initialTextSize: session.readerTextSizeDefault)
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: {
            session.epubMetadataRequestID == nil ? nil : session.exportRequest
        }, set: { request in
            if request == nil, let epubMetadataID { session.dismissEPUBMetadata(epubMetadataID) }
        })) { request in
            EPUBMetadataSheet(language: request.language,
                              accept: { session.confirmEPUBMetadata(request.id, metadata: $0, cover: $1) },
                              cancel: { session.cancelEPUBMetadata(request.id) },
                              isCurrent: { session.epubMetadataRequestID == request.id })
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: { session.assistReviewSample }, set: { sample in
            if sample == nil, let assistSampleID { session.dismissAssistReviewSample(assistSampleID) }
        })) { _ in
            AssistReviewSampleView()
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(item: Binding(get: { session.appliedAssistReview }, set: { review in
            if review == nil, let appliedAssistReviewID { session.dismissAppliedAssistReview(appliedAssistReviewID) }
        })) { review in
            AppliedAssistReviewView(receipt: review.receipt)
                .hazakuraSheet(choice: session.paletteChoice)
        }
        .sheet(isPresented: Binding(get: { session.showsRecovery }, set: { session.showsRecovery = $0 })) {
            DraftRecoveryView(session: session, language: session.savedMenuLanguage)
                .hazakuraSheet(choice: session.paletteChoice)
        }
    }

    private func markdownReader(_ preview: WorkspaceSession.MarkdownPreviewSnapshot) -> MarkdownPreviewView {
        let previewID = preview.id
        let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
        if preview.includesWorkspaceImage {
            workspaceImage = { [session] index, leaf in
                session.workspaceImageForMarkdownReader(previewID, blockIndex: index, leaf: leaf)
            }
        } else {
            workspaceImage = nil
        }
        return MarkdownPreviewView(
            title: preview.title, source: preview.source, readingResume: preview.readingResume,
            initialTextSize: session.readerTextSizeDefault,
            preservesSoftBreaks: session.writingOptions.previewSoftBreaks,
            language: preview.language,
            isCurrent: { session.markdownPreview?.id == previewID },
            onClose: { session.dismissMarkdownPreview(previewID) },
            workspaceFigureIndex: preview.includesWorkspaceImage ? { [session] in
                session.workspaceImageIndexForMarkdownReader(previewID)
            } : nil,
            workspaceImage: workspaceImage,
            onOpenLink: { [session] url in
                session.openPreviewLink(url, from: preview.documentID, previewID: previewID)
            },
            rememberReadingBlock: { index, anchor in
                session.rememberMarkdownReadingPosition(index, previewID: preview.id, anchor: anchor)
            }
        ) { location in
            session.requestMarkdownReveal(preview.id, offset: location.utf16Offset)
        }
    }

    var banner: String {
        let exportRequest = session.exportRequest
        let comparisonLanguage = session.comparisonOperationLanguage
        let folderID = session.folderCatalogRequest
        let folderLanguage = folderID.flatMap { session.folderCatalogLanguage(for: $0) }
        let opening = session.folderEntryOpening
        if session.isFinishingCancelledOpen {
            return openLanguage.title(
                "読込みを中止しました。処理の終了を待っています…",
                "Reading canceled. Waiting for the operation to finish…",
                "よみこみをちゅうししました。しょりがおわるのをまっています…"
            )
        }
        if session.isFinishingCancelledExport, let request = exportRequest {
            return request.language.title(
                "書き出しを中止しました。生成処理の終了を待っています…",
                "Export canceled. Waiting for generation to finish…",
                "かきだしをちゅうししました。つくるしょりがおわるのをまっています…"
            )
        }
        if session.isFinishingCancelledComparison, let language = comparisonLanguage {
            return session.isCheckingOriginalDisk
                ? language.title("原本の確認を中止しました。処理の終了を待っています…",
                                 "Original check canceled. Waiting for the read to finish…",
                                 "げんぽんのかくにんをちゅうししました。よみとりがおわるのをまっています…")
                : language.title("比較を中止しました。処理の終了を待っています…",
                                 "Comparison canceled. Waiting for the operation to finish…",
                                 "ひかくをちゅうししました。しょりがおわるのをまっています…")
        }
        if session.isCheckingOriginalDisk, let language = comparisonLanguage {
            return language.title("原本の変更を確認しています…", "Checking the original for changes…", "げんぽんのへんこうをかくにんしています…")
        }
        if let request = session.imagePreviewRequest, session.imagePreviewReadingID == request.id {
            return request.language.title("画像を読み込んでいます…", "Reading image…", "がぞうをよみこんでいます…")
        }
        if let notice = session.fileCompositionNotice { return notice }
        if let language = session.systemDocumentLanguage {
            return session.systemDocumentRequestID != nil
                ? language.title("原稿を開いています…", "Opening manuscripts…", "げんこうをひらいています…")
                : language.title("読込みを中止しました。処理の終了を待っています…", "Reading canceled. Waiting for the operation to finish…", "よみこみをちゅうししました。しょりがおわるのをまっています…")
        }
        if session.openRequest != nil || session.readyQuickOpenSelectionID != nil {
            return (session.quickOpenSelectionLanguage ?? openLanguage)
                .title("ファイルを開いています…", "Opening file…", "ふぁいるをひらいています…")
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
            return session.savedMenuLanguage.title(session.savedMenuLanguage.interfaceText("原本に保存しています…"), "Saving to the original file…",
                                                   "もとのふぁいるにほぞんしています…")
        }
        if let request = session.firstSaveRequest { return newFileSaveProgress(request) }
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
                return language.title("\(request.format.name)の書き出し先を選んでください。", "Choose where to save the \(request.format.name).",
                                      "\(request.format.name) のかきだしさきをえらんでください。")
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
        if session.tabComparisonRequestID != nil {
            return session.savedMenuLanguage.title("タブの差分を計算しています…", "Comparing tabs…", "たぶのちがいをしらべています…")
        }
        if let notice = session.exitNotice {
            if let nativeEditLimit = session.nativeEditLimitNotice { return notice + "\n" + nativeEditLimit }
            return notice
        }
        if session.isDiscarding { return session.savedMenuLanguage.interfaceText("復旧記録を確認しています…") }
        if let notice = session.fileNotice { return notice }
        // Quiet states live in the status bar and document chrome. Only transient or
        // actionable conditions use the notice band above the workspace.
        return ""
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

    private func pendingExportActions(_ request: WorkspaceSession.ExportRequest) -> some View {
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
                    session.startPickingExportDestination(request.id)
                }
            }
            .disabled(session.tabs.isComposing)
            Button(language.title("中止", "Cancel", "ちゅうし")) { session.cancelExport(request.id) }
        }
    }

    private func presentRequestedOpen(_ id: UUID) async {
        if session.isOpeningLatestAfterConflict(id) {
            await session.openLatestAfterConflict(id)
        } else if session.isOpeningDroppedFile(id) {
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
                    panel.title = language.title("ファイルを開く", "Open File", "ふぁいるをひらく")
                    panel.message = language.title(
                        "原稿は編集用に、画像はプレビューで開きます。",
                        "Open a manuscript for editing or an image for viewing.",
                        "げんこうはへんしゅう、がぞうはぷれびゅーでひらきます。"
                    )
                }
                panel.prompt = language.title("開く", "Open", "ひらく")
                return try await chooseOpenAccess(panel) { session.isOpeningForEditing(id) }
            }
        } else {
            var displayURL: URL?
            await session.openSelectedFile(id, displayURL: { displayURL }) { encoding in
                let language = openLanguage
                let purpose: OpenPurpose = session.isReopeningFile(id) ? .reopen(encoding, language) : .open(encoding, language)
                return try await readThroughOpenPanel(for: purpose, openRequest: id, selectedURL: { displayURL = $0 }, beforeRead: {
                    session.beginOpenRead(id)
                }) { session.openRequest == id }
            }
        }
    }

    private func presentImagePreview(_ id: UUID) async {
        guard let request = session.imagePreviewRequest, request.id == id else { return }
        await session.openImagePreview(id, select: {
            try await chooseImagePreviewAccess(request)
        })
    }

    private func chooseImagePreviewAccess(_ request: WorkspaceSession.ImagePreviewRequest) async throws -> SelectedOpenAccess? {
        guard let window = session.window, window.isVisible else { return nil }
        let isCurrent = { session.imagePreviewRequest?.id == request.id && session.window === window && window.isVisible }
        let language = request.language
        let panel = NSOpenPanel()
        if request.isInsertion {
            panel.title = language.title("参照する画像を選ぶ", "Choose an Image to Reference", "さんしょうするがぞうをえらぶ")
            panel.message = language.title(
                "原稿と同じフォルダにあるPNGまたはJPEGを1枚選んでください。本文に画像参照を挿入し、選択範囲があれば置き換えます。原稿ファイルや画像は変更しません。",
                "Select one PNG or JPEG in the same folder as the manuscript. The reference will be inserted, replacing any selected text. The manuscript and image files won’t be changed.",
                "げんこうとおなじふぉるだにある PNG または JPEG を1まいえらんでください。ほんぶんにがぞうさんしょうをいれ、えらんだぶんがあればおきかえます。げんこうのふぁいるやがぞうはかえません。"
            )
            panel.prompt = language.title("参照を挿入", "Insert Reference", "さんしょうをいれる")
        } else if request.isWorkspaceImage {
            panel.title = language.title("本文に表示する画像を選ぶ", "Choose an Image for the Preview", "ほんぶんにひょうじするがぞうをえらぶ")
            panel.message = language.title(
                "原稿と同じフォルダにある、本文の参照と同じ名前のPNGまたはJPEGを1枚選んでください。原稿や画像は変更しません。",
                "Choose the PNG or JPEG in the manuscript’s folder with the name used in the reference. The manuscript and image won’t be modified.",
                "げんこうとおなじふぉるだにある、ほんぶんのさんしょうとおなじなまえの PNG または JPEG を1まいえらんでください。げんこうやがぞうはかえません。"
            )
            panel.prompt = language.title("画像を表示", "Show Image", "がぞうをひょうじ")
        } else {
            panel.title = language.title("見る画像を選ぶ", "Choose an Image to Preview", "みるがぞうをえらぶ")
            panel.message = language.title("PNG・JPEG・GIF・WebPをプレビューできます。",
                                           "Preview a PNG, JPEG, GIF, or WebP image.",
                                           "PNG・JPEG・GIF・WebPをぷれびゅーできます。")
            panel.prompt = language.title("画像を見る", "Preview Image", "がぞうをみる")
        }
        panel.allowedContentTypes = request.isInsertion || request.isWorkspaceImage ? [.png, .jpeg] : [.png, .jpeg, .gif, .webP]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false

        return try await withTaskCancellationHandler {
            try await chooseOpenAccess(panel, isCurrent: isCurrent)
        } onCancel: {
            Task { @MainActor in
                // A late task cancellation must not close a different open panel.
                if openPanel === panel { panel.cancel(nil) }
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
        for purpose: OpenPurpose, comparisonID: UUID? = nil, openRequest: UUID? = nil, selectedURL: (URL) -> Void = { _ in },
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
            selectedURL(url)
            if case .open(nil, _) = purpose, let openRequest, try await session.previewDocumentIfRequested(url, request: openRequest) { return nil }
            if let legacyEncoding {
                return try await SelectedTextFile.read(from: url, legacyEncoding: legacyEncoding)
            }
            return try await SelectedTextFile.read(from: url)
        } ?? nil
    }

    private func chooseSidebarRoot(_ id: UUID, reselecting reason: RecentWorkspaceStore.OpenError? = nil)
        async throws -> SelectedOpenAccess? {
        guard let language = session.folderCatalogLanguage(for: id) else { return nil }
        let panel = Self.makeInitialFolderPanel(language: language, sidebar: true)
        if let file = session.workspaceDocumentURL(for: id) {
            let parent = file.deletingLastPathComponent()
            panel.directoryURL = parent
            panel.title = language.title("原稿のフォルダを開く", "Open the Manuscript’s Folder", "げんこうのふぉるだをひらく")
            panel.message = language.title(
                "「\(parent.lastPathComponent)」を選ぶと、このフォルダをワークスペースとして記憶し、次回も原稿の編集・保存に使えます。キャンセルすると原稿だけを開きます。",
                "Choose “\(parent.lastPathComponent)” to remember this workspace for editing and saving. Cancel to open just the file.",
                "「\(parent.lastPathComponent)」をえらぶと、つぎもこのふぉるだでかいたりほぞんしたりできます。きゃんせるするとげんこうだけをひらきます。")
        } else if let reason {
            panel.title = language.title("ワークスペースを選び直す", "Choose the Workspace Again", "わーくすぺーすをえらびなおす")
            panel.message = switch reason {
            case .changed:
                language.title("前回のフォルダが移動したか、別のフォルダに変わりました。作業するフォルダを選んでください。",
                               "The last folder moved or was replaced. Select the folder you want to work in.",
                               "ぜんかいのふぉるだがいどうしたか、べつのふぉるだにかわりました。さぎょうするふぉるだをえらんでください。")
            case .expired:
                language.title("前回のフォルダが移動したか、記録を使えなくなりました。作業するフォルダを選んでください。",
                               "The last folder may have moved, or its saved reference is no longer usable. Select the folder you want to work in.",
                               "ぜんかいのふぉるだがいどうしたか、きろくをつかえなくなりました。さぎょうするふぉるだをえらんでください。")
            case .accessDenied:
                language.title("前回のフォルダにアクセスできません。作業するフォルダを選んでください。",
                               "The last folder cannot be accessed. Select the folder you want to work in.",
                               "ぜんかいのふぉるだをよめません。さぎょうするふぉるだをえらんでください。")
            }
        } else if session.remembersWorkspace {
            panel.message = language.title("このフォルダを記憶し、次回の起動時に前回のワークスペースを開きます。",
                                           "Remember this folder and reopen the last workspace on launch.",
                                           "このふぉるだをおぼえ、つぎのきどうでまえのわーくすぺーすをひらきます。")
        }
        return try await chooseOpenAccess(panel, isCurrent: {
            switch session.folderCatalogPresentation(for: id) {
            case .sidebar? where reason == nil, .sidebarRecent? where reason != nil: session.folderInputIsCommitted
            default: false
            }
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
        case .sidebar, .sidebarRecent:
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
            case .sidebar, .sidebarRecent, .sidebarCreate, .sidebarRename, .sidebarTrash: throw CancellationError()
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
        let result = try await WorkspaceSession.FolderEntryRead.read(opening, access: access)
        guard session.canReadFolderEntry(opening.id), session.window?.isVisible == true else { return nil }
        try Task.checkCancellation()
        return result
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
        // A new preview sheet can be ready while AppKit is still dismissing the picker.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while window.attachedSheet === panel || panel.sheetParent != nil {
            try Task.checkCancellation()
            guard isCurrent(), session.window === window, clock.now < deadline else { return nil }
            try await clock.sleep(for: .milliseconds(20))
        }
        guard window.attachedSheet == nil else { return nil }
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

    private func saveToNewFile(_ id: UUID) async {
        defer { session.cancelFirstSave(id) }
        guard let request = session.prepareFirstSaveDestination(id) else { return }
        await withSelectedDestination(for: .firstSave(request)) { access in
            await session.writeRequestedFirstSave(id, to: access)
        }
    }

    private func withSelectedDestination(for purpose: SavePurpose, write: @MainActor (SelectedOpenAccess) async -> Void) async {
        guard !Task.isCancelled, savePanel == nil,
              let window = session.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        switch purpose {
        case let .firstSave(request):
            let language = request.language
            let encodingName = request.attempt.encoding.displayName(in: language)
            if let priorOriginal = request.attempt.priorOriginal {
                panel.title = language.title("別名で保存", "Save As", "べつめいでほぞん")
                panel.message = language.title(
                    "\(encodingName)で新しいファイルに保存します。既存のファイルは上書きしません。このタブでは以後、⌘Sで新しいファイルに保存します。",
                    "Save as \(encodingName). Existing files won’t be overwritten. After saving, ⌘S in this tab will save to the new file.",
                    "\(encodingName)であたらしいふぁいるにほぞんします。いまあるふぁいるはうわがきしません。このたぶでは、つぎから⌘Sであたらしいふぁいるにほぞんします。"
                )
                if let code = session.unboundOriginalCode(for: request.attempt.documentID) {
                    panel.message = language.title(
                        "原本の保存先を確認できないため、別名で保存してください（\(code)）。原本はそのまま残ります。",
                        "Choose a new name to save your changes. The original location could not be verified (\(code)).",
                        "もとのほぞんさきをかくにんできないため、べつのなまえでほぞんしてください（\(code)）。"
                    )
                }
                panel.nameFieldStringValue = priorOriginal.name
            } else {
                panel.title = language.title("原稿を保存", "Save Draft", "げんこうをほぞん")
                panel.message = language.title("\(encodingName)で保存します。既存のファイルは置き換えません。",
                                               "Save as \(encodingName). Existing files won’t be replaced.",
                                               "\(encodingName)でほぞんします。いまあるふぁいるはおきかえません。")
                panel.nameFieldStringValue = language.title("名称未設定.md", "Untitled.md", "なまえなし.md")
            }
            panel.prompt = language.title("保存", "Save", "ほぞん")
            panel.allowedContentTypes = []
            panel.isExtensionHidden = false
        case let .copy(request):
            let language = request.language
            let encodingName = request.encoding.displayName(in: language)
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
        case let .bookPDF(language):
            panel.title = language.title("選んだ原稿を1冊のPDFに書き出す", "Export Selected Drafts as One PDF", "えらんだげんこうを1さつのPDFにかきだす")
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = language.title("本.pdf", "Book.pdf", "ほん.pdf")
            panel.allowedContentTypes = [.pdf]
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
        // or Save As transfers ownership to the same tab for subsequent saves, without a bookmark.
        let access = SelectedOpenAccess(url: destination)
        defer { withExtendedLifetime(access) {} }
        let language: WorkspaceMenuLanguage
        let isCurrent: () -> Bool
        let canChooseParent: () -> Bool
        switch purpose {
        case .firstSave(let request):
            language = request.language
            isCurrent = { session.firstSaveRequest?.id == request.id }
            canChooseParent = { session.prepareFirstSaveDestination(request.id) != nil }
        case .copy(let request):
            language = request.language
            isCurrent = { session.saveCopyRequest?.id == request.id }
            canChooseParent = { session.prepareSaveCopyDestination(request.id) }
        default:
            guard !Task.isCancelled, session.window === window, window.isVisible else { return }
            await write(access)
            return
        }
        guard await panelDetached(panel, window: window, isCurrent: isCurrent) else {
            if case .firstSave(let request) = purpose, !Task.isCancelled, session.window === window, window.isVisible,
               window.attachedSheet === panel || panel.sheetParent != nil {
                session.reportFirstSaveSheetDidNotDetach(request.id)
            }
            return
        }
        if let parent = await SelectedTextCopyWriter.firstSaveParentNeedingAccess(for: destination) {
            guard session.window === window, window.isVisible, canChooseParent() else { return }
            guard let folder = await chooseSaveFolder(parent, language: language, window: window, isCurrent: isCurrent) else { return }
            guard SelectedTextCopyWriter.matchesSaveParent(folder.url, of: destination) else {
                session.reportSaveFolderMismatch(language: language)
                return
            }
            guard !Task.isCancelled, session.window === window, window.isVisible, isCurrent() else { return }
            await write(SelectedOpenAccess(validatedDescendant: destination, retaining: folder))
            return
        }
        guard !Task.isCancelled, session.window === window, window.isVisible else { return }
        await write(access)
    }

    private func chooseSaveFolder(_ parent: URL, language: WorkspaceMenuLanguage, window: NSWindow,
                                  isCurrent: () -> Bool) async -> SelectedOpenAccess? {
        guard savePanel == nil, window.isKeyWindow, window.attachedSheet == nil, isCurrent() else { return nil }
        let folderPanel = NSOpenPanel()
        folderPanel.directoryURL = parent
        folderPanel.canChooseDirectories = true
        folderPanel.canChooseFiles = false
        folderPanel.canCreateDirectories = false
        folderPanel.allowsMultipleSelection = false
        folderPanel.resolvesAliases = false
        folderPanel.title = language.title("保存先のフォルダを許可", "Allow Access to the Save Folder", "ほぞんさきのふぉるだをきょか")
        folderPanel.message = language.title(
            "この原稿を安全に保存するため、「\(parent.lastPathComponent)」を選んでください。",
            "Choose “\(parent.lastPathComponent)” to allow safe saving of this manuscript.",
            "このげんこうをほぞんするため「\(parent.lastPathComponent)」をえらんでください。")
        folderPanel.prompt = language.title("このフォルダを使う", "Use This Folder", "このふぉるだをつかう")
        savePanel = folderPanel
        let answer = await folderPanel.beginSheetModal(for: window)
        if savePanel === folderPanel { savePanel = nil }
        guard answer == .OK, let selected = folderPanel.url else { return nil }
        let folder = SelectedOpenAccess(url: selected)
        guard await panelDetached(folderPanel, window: window, isCurrent: isCurrent) else { return nil }
        return folder
    }

    private func panelDetached(_ panel: NSWindow, window: NSWindow, isCurrent: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while window.attachedSheet === panel || panel.sheetParent != nil {
            guard !Task.isCancelled, session.window === window, window.isVisible, isCurrent(),
                  clock.now < deadline else { return false }
            do { try await clock.sleep(for: .milliseconds(20)) } catch { return false }
        }
        return !Task.isCancelled && session.window === window && window.isVisible && window.attachedSheet == nil && isCurrent()
    }

    private func grantOriginalSaveFolder(_ notice: WorkspaceSession.OriginalSaveFollowUpNotice) async {
        guard let window = session.window, let ticket = session.originalSaveFolderSelection(notice.id),
              let folder = await chooseSaveFolder(ticket.file.deletingLastPathComponent(), language: notice.language, window: window,
                  isCurrent: { session.originalSaveCopyNotice?.id == notice.id }) else { return }
        if let save = session.retryOriginalSave(ticket, folder: folder) { await save.value }
    }

    // MARK: - Primary chrome

    private var primaryChrome: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    paneToggle(.documents)
                    workspaceIdentity
                }
                Spacer(minLength: 0)
                viewModeSwitch
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if let assist = session.localAssistController {
                        localAssistButton(assist)
                    }
                    lModeToggleButton
                    primaryActions
                }
            }
        }
        .padding(.leading, 78)
        .padding(.trailing, 12)
        .frame(height: 42)
        .workspaceControlDisabled(!session.canOfferTabBarActions)
    }

    private var workspaceIdentity: some View {
        let language = session.savedMenuLanguage
        let folderName = session.sidebarFolderCatalog?.catalog.folderName
        let title = folderName ?? "Hazakura Editor"
        let isDirty = session.tabs.selectedTabIsDirty
        return HStack(spacing: 5) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(folderName != nil ? theme.text : theme.mutedText)
                .lineLimit(1)
                .truncationMode(.middle)
            if isDirty {
                Circle()
                    .fill(theme.accent)
                    .frame(width: 5, height: 5)
                    .accessibilityLabel(language.interfaceText("未保存の変更があります"))
            }
            if let tab = selectedTab, tab.isReadOnly {
                Image(systemName: "lock.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(theme.faintText)
                    .accessibilityLabel(language.interfaceText("読み取り専用"))
            }
        }
        .frame(maxWidth: 190, alignment: .leading)
        .contextMenu {
            if let tab = selectedTab {
                CopyFilePathAction(path: session.fullPath(for: tab.id), language: language)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var viewModeSwitch: some View {
        let layout = workspaceWidth.map { session.workspacePaneLayout(width: $0) }
        let isPreviewOnly = session.isPreviewOnly
        let previewVisible = !isPreviewOnly && layout?.previewWidth != nil
        let isEditorOnly = !isPreviewOnly && !previewVisible
        let opensReader = layout?.canShowPreview == false
        let language = session.savedMenuLanguage
        let showsLabels = (workspaceWidth ?? 1200) >= 960
        let readerTitle = language.title("リーダー", "Reader", "りーだー")
        let readerHelp = language.title("リーダーで原稿を読む", "Read the manuscript in Reader", "りーだーでげんこうをよむ")
        return HStack(spacing: 2) {
            modeSegment(
                title: language.title("本文", "Editor", "ほんぶん"),
                systemImage: "pencil",
                showsLabel: showsLabels,
                isOn: isEditorOnly,
                help: language.interfaceText("プレビューを閉じて編集面を広げる")
            ) {
                session.setWorkspaceDisplayMode(.editorOnly)
            }
            modeSegment(
                title: opensReader ? readerTitle : language.title("併記", "Split", "ならべる"),
                systemImage: opensReader ? "book" : "rectangle.split.2x1",
                showsLabel: showsLabels,
                isOn: previewVisible,
                help: opensReader ? readerHelp : language.interfaceText("右ペインにプレビューを表示する")
            ) {
                if opensReader {
                    session.requestMarkdownPreview()
                } else {
                    session.setWorkspaceDisplayMode(.split)
                }
            }
            .workspaceControlDisabled(layout == nil || (opensReader && !session.canPreviewMarkdown))
            modeSegment(
                title: language.title("プレビュー", "Preview", "ぷれびゅー"),
                systemImage: "doc.richtext",
                showsLabel: showsLabels,
                isOn: isPreviewOnly,
                help: language.title("本文を隠してプレビューを広く表示する", "Hide the editor and show a full-width preview", "ほんぶんをかくしてぷれびゅーをひろくひょうじする")
            ) {
                session.setWorkspaceDisplayMode(.previewOnly)
            }
            .workspaceControlDisabled(layout == nil)
        }
        .padding(2)
        .workspaceToolSurface()
        .fixedSize()
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.14), value: session.workspaceDisplayMode)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.interfaceText("編集とプレビューの表示"))
    }

    private func modeSegment(
        title: String,
        systemImage: String,
        showsLabel: Bool,
        isOn: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if showsLabel {
                    Label(title, systemImage: systemImage)
                        .font(.system(size: 12, weight: isOn ? .medium : .regular))
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                } else {
                    Label(title, systemImage: systemImage)
                        .labelStyle(.iconOnly)
                        .font(.system(size: 13, weight: isOn ? .medium : .regular))
                        .frame(width: 34, height: 26)
                }
            }
            .foregroundStyle(isOn ? theme.text : theme.mutedText)
            .background {
                if isOn {
                    Capsule()
                        .fill(theme.accentSoft)
                        .matchedGeometryEffect(id: "activeViewMode", in: viewModeNamespace)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
        .help(help)
    }

    private var lModeToggleButton: some View {
        let language = session.savedMenuLanguage
        let active = session.isLMode
        let showsText = (workspaceWidth ?? 1200) >= 1040
        let label = language.title("えるモード", "L Mode", "えるもーど")
        return Button {
            session.toggleLMode()
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: "L")
                    .font(.system(size: 13.5, weight: .bold, design: .serif))
                if showsText {
                    Text(language.title("モード", "Mode", "もーど"))
                        .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                }
            }
            .foregroundStyle(active ? theme.accentStrong : theme.mutedText)
            .padding(.horizontal, showsText ? 9 : 8)
            .frame(height: 28)
            .background(active ? theme.accentSoft : theme.surface.opacity(0.65), in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(active ? theme.accent.opacity(0.45) : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .workspaceControlDisabled(!session.canToggleLMode || !session.canOfferTabBarActions)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? [.isSelected] : [])
        .help(language.title("えるモード（⌘⇧L）— 原稿の左右に余白を取り、読み書きに適した表示に切り替えます",
                             "L Mode (⌘⇧L) — Adds generous margins and reading typography for focused writing.",
                             "えるもーど（⌘⇧L）— げんこうのさゆうによはくをとり、よみかきしやすいひょうじにします。"))
    }

    private func localAssistButton(_ assist: WorkspaceAssistController) -> some View {
        let language = session.savedMenuLanguage
        let enabled = session.writingOptions.localAssistEnabled
        return Button {
            if !enabled, session.canRequestAppearanceSettings {
                session.requestAppearanceSettings(opensAssist: true)
            } else {
                showsAssistGuide = !assist.openPanel()
            }
        } label: {
            Label(language.title("推敲", "Assist", "すいこう"), systemImage: "sparkles")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .accessibilityLabel("Local Assist")
        .help(language.title("Local Assist で選択範囲を推敲", "Refine the selection with Local Assist", "えらんだぶんをととのえる"))
    }

    private func localAssistGuide(_ assist: WorkspaceAssistController) -> some View {
        let language = session.savedMenuLanguage
        return HStack(spacing: 10) {
            Image(systemName: "sparkles").accessibilityHidden(true)
            if assist.canStop {
                Button(language.title("候補の生成を中止", "Stop generating", "こうほづくりをやめる")) {
                    showsAssistGuide = false
                    assist.stop()
                }
            } else {
                Text(language.title("本文を選択して「推敲」をクリックしてください。",
                                    "Select text and click Assist.", "ほんぶんをえらんで、すいこうをおしてください。"))
            }
            Spacer()
            Button(language.title("推敲の設定…", "Assist Settings…", "すいこうのせってい…")) {
                showsAssistGuide = false
                session.requestAppearanceSettings(opensAssist: true)
            }
            .workspaceControlDisabled(!session.canRequestAppearanceSettings)
            Button { showsAssistGuide = false } label: { Image(systemName: "xmark") }
                .accessibilityLabel(language.title("閉じる", "Close", "とじる"))
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
    }

    private var primaryActions: some View {
        HStack(spacing: 4) {
            openMenu
            HazakuraToolbarButton(
                title: session.isSavingOriginal ? session.savedMenuLanguage.interfaceText("保存中…") : session.savedMenuLanguage.interfaceText("保存"),
                systemImage: "square.and.arrow.down", iconOnly: true,
                emphasized: session.tabs.selectedTabIsDirty,
                isDisabled: !session.canSaveDocument || !session.canOfferTabBarActions
            ) {
                session.requestDocumentSave()
            }
            .help(session.savedMenuLanguage.interfaceText("この原稿を保存（⌘S）"))

            exportMenu

            Rectangle()
                .fill(theme.border)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 2)

            textSizeMenu
            overflowMenu
        }
        .padding(.horizontal, 4)
        .workspaceToolSurface()
    }

    private var openMenu: some View {
        let language = session.savedMenuLanguage
        return Menu {
            Button(session.supportsEditableOriginals
                   ? language.title("ファイルを開く…", "Open File…", "ふぁいるをひらく…")
                   : language.title("読み取り専用で開く…", "Open Read-Only…", "よみとりせんようでひらく…")) {
                if session.supportsEditableOriginals {
                    session.requestOpenForEditing()
                } else {
                    session.requestOpen()
                }
            }
            .disabled(session.supportsEditableOriginals ? !session.canOpenForEditing : !session.canAddTab)
            Button(language.title("ワークスペースフォルダを開く…", "Open Workspace Folder…",
                                 "わーくすぺーすふぉるだをひらく…")) {
                session.requestFolderCatalog(in: .sidebar)
            }
            .disabled(!session.canRequestFolderCatalog)
            Button(language.quickOpenTitle, action: session.requestQuickOpen)
                .disabled(!session.canRequestQuickOpen)
            if let recent = session.recentWorkspace {
                Button(language.recentWorkspaceTitle(name: recent.name), action: session.requestRecentWorkspace)
                    .disabled(!session.canRequestRecentWorkspace)
            }
        } label: {
            ToolbarMenuIconLabel(systemImage: "folder", size: 14, width: 34, height: 30,
                                 label: language.title("開く", "Open", "ひらく"), tint: theme.text)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .workspaceControlDisabled(!session.canOfferTabBarActions)
        .help(language.title("原稿ファイルまたはワークスペースフォルダを開く",
                             "Open a manuscript file or a workspace folder.",
                             "げんこうふぁいる、またはわーくすぺーすふぉるだをひらく"))
    }

    private var exportMenu: some View {
        Menu {
            Button("HTML…") { session.requestExport(.html) }
            Button("PDF…") { session.requestExport(.pdf) }
            Button("EPUB…") { session.requestExport(.epub) }
        } label: {
            ToolbarMenuIconLabel(systemImage: "square.and.arrow.up", size: 14, width: 34, height: 30,
                                 label: session.savedMenuLanguage.title("書き出す", "Export", "かきだす"), tint: theme.text)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .workspaceControlDisabled(!session.canExport || !session.canOfferTabBarActions)
        .help(session.savedMenuLanguage.interfaceText("EPUB / PDF / HTML を書き出す"))
    }

    // MARK: - Transient notices

    @ViewBuilder
    private var transientNoticeBar: some View {
        let message = banner
        let imagePreviewNotice = session.imagePreviewNotice
        let hasDetails = imagePreviewNotice != nil
            || session.selectedOriginalSaveWarning != nil
            || session.selectedOriginalSaveConflict != nil
            || session.assistSystemNotice != nil
            || session.hasUnconfirmedAssistEdit
            || session.recoveryUnavailable
            || session.recovery?.failure != nil
        if !message.isEmpty || hasDetails {
            VStack(alignment: .leading, spacing: 5) {
                if !message.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: noticeSymbol(for: message))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(noticeTint(for: message))
                            .accessibilityHidden(true)
                        Text(message)
                            .font(.system(size: 12))
                            .foregroundStyle(theme.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        bannerActions
                    }
                }
                if let imagePreviewNotice {
                    noticeRow(imagePreviewNotice, symbol: "exclamationmark.triangle", tint: theme.warning)
                }
                if let warning = session.selectedOriginalSaveWarning {
                    VStack(alignment: .leading, spacing: 4) {
                        noticeRow(warning.message, symbol: "exclamationmark.triangle", tint: theme.warning)
                        HazakuraInlineAction(title: warning.language.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…"),
                                             isDisabled: !session.canRequestUnverifiedOriginalSaveCopy) {
                            session.requestUnverifiedOriginalSaveCopy(warning.id)
                        }
                    }
                } else if let conflict = session.selectedOriginalSaveConflict {
                    VStack(alignment: .leading, spacing: 4) {
                        noticeRow(conflict.language.title(
                            "保存前の照合で一致を確認できず、原本は置き換えていません。手元の原稿はそのまま編集できます。",
                            "The pre-save check did not match. The original was not replaced. You can keep editing your draft.",
                            "ほぞんまえのかくにんでいっちしなかったため、もとのふぁいるはおきかえていません。てもとのげんこうはそのままへんしゅうできます。"
                        ), symbol: "exclamationmark.triangle", tint: theme.warning)
                        HStack(spacing: 4) {
                            HazakuraInlineAction(title: conflict.language.compareOriginal) {
                                performOriginalSaveConflictAction(.compare, conflictID: conflict.id)
                            }
                            HazakuraInlineAction(title: conflict.language.saveAsTitle) {
                                performOriginalSaveConflictAction(.saveAs, conflictID: conflict.id)
                            }
                            .disabled(!session.canSaveAs)
                            HazakuraInlineAction(title: conflict.language.title("最新版を別タブで編集", "Edit Latest in New Tab", "さいしんばんをべつのたぶでへんしゅう")) {
                                performOriginalSaveConflictAction(.openLatest, conflictID: conflict.id)
                            }
                        }
                        .disabled(!session.canOfferTabBarActions)
                    }
                }
                if let assistNotice = session.assistSystemNotice {
                    HStack {
                        noticeRow(assistNotice, symbol: "text.badge.checkmark", tint: theme.accent)
                        let close = session.savedMenuLanguage.title("推敲メッセージを閉じる", "Dismiss proofreading message", "おしらせをとじる")
                        HazakuraIconButton(systemImage: "xmark", label: close, help: close) {
                            session.assistSystemNotice = nil
                        }
                    }
                }
                if session.hasUnconfirmedAssistEdit {
                    assistRescueActions
                }
                if session.recoveryUnavailable {
                    noticeRow("復旧用の保存先を利用できません。この起動中の原稿は退避されません。",
                              symbol: "exclamationmark.triangle", tint: theme.warning)
                } else if let failure = session.recovery?.failure {
                    HStack(spacing: 4) {
                        noticeRow(failure, symbol: "exclamationmark.triangle", tint: theme.warning)
                        HazakuraInlineAction(title: "復旧用の退避を再試行",
                                             isDisabled: !session.canOfferRecoveryCheckpointRetry) {
                            session.retryRecoveryCheckpoints()
                        }
                        .help("確定済みの原稿の退避だけをやり直します。原稿ファイルには保存しません。")
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(theme.accentSoft.opacity(colorScheme == .dark ? 0.55 : 0.42))
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.border).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var bannerActions: some View {
        if let request = session.imagePreviewRequest, session.imagePreviewReadingID == request.id {
            HazakuraInlineAction(title: request.language.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                guard session.imagePreviewReadingID == request.id, let window = session.window,
                      window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
                session.dismissImagePreview(request.id)
            }
        } else if let saveAttemptID = session.cancellableOriginalSaveID {
            let language = session.savedMenuLanguage
            HazakuraInlineAction(title: language.title("保存準備を中止", "Cancel Save Preparation", "ほぞんのじゅんびをちゅうし")) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelOriginalSave(saveAttemptID)
            }
        } else if let quickOpenID = session.readyQuickOpenSelectionID, let language = session.quickOpenSelectionLanguage {
            HazakuraInlineAction(title: language.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                session.cancelQuickOpenSelection(quickOpenID)
            }
        } else if let id = session.systemDocumentRequestID, let language = session.systemDocumentLanguage {
            HazakuraInlineAction(title: language.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                session.cancelSystemDocumentOpen(id)
            }
        } else if let readID = session.cancellableOpenReadID {
            HazakuraInlineAction(title: openLanguage.title("読込みを中止", "Cancel Reading", "よみこみをちゅうし")) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelOpenRead(readID)
            }
        } else if let folderID = session.folderCatalogRequest, !session.isCreatingSidebarMarkdown,
                  !session.hasSidebarRenameRequest, !session.hasSidebarTrashRequest {
            let language = session.folderCatalogLanguage(for: folderID) ?? .japanese
            HazakuraInlineAction(title: language.title("中止", "Cancel", "ちゅうし")) {
                guard session.folderCatalogRequest == folderID else { return }
                session.cancelFolderCatalog(folderID)
                openPanel?.cancel(nil)
            }
        } else if let folderOpening = session.folderEntryOpening {
            let language = folderOpening.language
            if !folderOpening.hasStarted {
                HazakuraInlineAction(title: language.title("同じフォルダを選び直す…", "Choose the Same Folder Again…",
                                                           "おなじふぉるだをえらびなおす…"),
                                     isDisabled: !session.canStartPreparedFolderEntry(folderOpening.id)) {
                    guard let window = session.window, window.isVisible, window.isKeyWindow,
                          window.attachedSheet == nil else { return }
                    session.startOpeningFolderEntry(folderOpening.id)
                }
            }
            HazakuraInlineAction(title: language.title("中止", "Cancel", "ちゅうし")) {
                guard session.folderEntryOpening?.id == folderOpening.id else { return }
                session.cancelFolderEntry(folderOpening.id)
                openPanel?.cancel(nil)
            }
        } else if let request = session.exportRequest, request.waitsForBookMetadata || request.waitsForDestination {
            pendingExportActions(request)
        } else if let renderID = session.cancellableExportRenderID, let request = session.exportRequest {
            HazakuraInlineAction(title: request.language.title("書き出しを中止", "Cancel Export", "かきだしをちゅうし")) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelExportRendering(renderID)
            }
        } else if let compareID = session.comparisonRequestID,
                  let language = session.originalComparisonLanguage(for: compareID) {
            let title = session.isCheckingOriginalDisk
                ? language.title("原本の確認を中止", "Cancel Original Check", "げんぽんのかくにんをちゅうし")
                : language.title("比較を中止", "Cancel Comparison", "ひかくをちゅうし")
            HazakuraInlineAction(title: title) {
                guard let window = session.window, window.isVisible, window.isKeyWindow,
                      window.attachedSheet == nil else { return }
                session.cancelOriginalComparison(compareID)
            }
        } else if let tabComparisonID = session.tabComparisonRequestID {
            let language = session.savedMenuLanguage
            HazakuraInlineAction(title: language.title("比較を中止", "Cancel Comparison", "ひかくをちゅうし")) {
                guard session.tabComparisonRequestID == tabComparisonID else { return }
                session.dismissTabComparison(tabComparisonID)
            }
        } else if session.exitNotice == nil, let target = session.recoveryCopyTarget {
            HazakuraInlineAction(title: session.savedMenuLanguage.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…"),
                                 isDisabled: !session.canSaveCopy) {
                session.requestRecoveryCopy(target)
            }
        } else if session.exitNotice == nil, let notice = session.originalSaveAsNotice {
            HazakuraInlineAction(title: notice.language.saveAsTitle, isDisabled: !session.canSaveAs) {
                session.requestOriginalSaveAs(notice.id)
            }
        } else if session.exitNotice == nil, let notice = session.originalSaveCopyNotice {
            HazakuraInlineAction(title: notice.language.title("フォルダを許可して保存…", "Allow Folder and Save…", "ふぉるだをきょかしてほぞん…"),
                                 isDisabled: !session.canSaveOriginal) {
                Task { await grantOriginalSaveFolder(notice) }
            }
            HazakuraInlineAction(title: notice.language.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…"),
                                 isDisabled: !session.canRequestOriginalSaveCopy) {
                session.requestOriginalSaveCopy(notice.id)
            }
        } else if session.exitNotice == nil, let notice = session.originalSaveFinderNotice {
            HazakuraInlineAction(title: notice.language.title("原本の場所をFinderで表示", "Show Original Location in Finder",
                                                               "もとのばしょをFinderでひょうじ"),
                                 isDisabled: !session.canRevealOriginalSaveInFinder) {
                session.revealOriginalSaveInFinder(notice.id)
            }
        } else if session.exitNotice == nil, let export = session.completedExport {
            HazakuraInlineAction(title: export.language.title("Finderで表示", "Show in Finder", "Finderでひょうじ"),
                                 isDisabled: !session.canRevealExport) {
                guard let window = session.window, window.isVisible, window.isKeyWindow else { return }
                session.revealExport(export.id)
            }
        } else if session.exitNotice == nil, let change = session.reopenedDiskChange {
            HazakuraInlineAction(title: change.language.title("確認したディスク版と比較…", "Compare with Checked Disk Version…",
                                                              "かくにんしたでぃすくばんとくらべる…"),
                                 isDisabled: !session.canOfferOriginalComparison) {
                guard let window = session.window, window.isVisible, window.isKeyWindow else { return }
                session.requestReopenedDiskComparison(change.id)
            }
        }
    }

    private func noticeRow(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private func noticeSymbol(for message: String) -> String {
        message.contains("できません") || message.contains("失敗") || message.contains("変わりました")
            ? "exclamationmark.triangle" : "info.circle"
    }

    private func noticeTint(for message: String) -> Color {
        noticeSymbol(for: message) == "exclamationmark.triangle" ? theme.warning : theme.accent
    }

    // MARK: - Status bar

    private struct StatusCountID: Equatable {
        let tabID: UUID
        let revision: UInt64

        init(_ tab: ScratchTabs.Tab) {
            tabID = tab.id
            revision = tab.document.revision
        }
    }

    private struct StatusSourceSummary: Sendable {
        let bytes: Int
        let characters: Int
        let lines: Int
        let lineEndings: SelectedTextFile.LineEndings
    }

    private static let asynchronousStatusThreshold = 256 * 1024

    private var statusBar: some View {
        let tab = selectedTab
        let immediateBytes = tab.flatMap { Self.immediateStatusByteCount($0.document.source) }
        let countID = tab.flatMap { tab -> StatusCountID? in
            if let immediateBytes, immediateBytes < Self.asynchronousStatusThreshold { return nil }
            return StatusCountID(tab)
        }
        let summary = statusCountResult.flatMap { $0.id == countID ? $0.summary : nil }
        return HStack(spacing: 10) {
            Circle()
                .fill(statusStateColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(statusStateText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(theme.statusText)
                .lineLimit(1)
            if let recoveryStatus = session.selectedRecoveryStatus {
                statusSeparator
                Image(systemName: recoveryStatus == .checkpointed ? "checkmark.circle" : "clock")
                    .font(.system(size: 10))
                    .foregroundStyle(recoveryStatus == .checkpointed ? theme.statusText : theme.warning)
                Text(recoveryStatus == .checkpointed ? session.savedMenuLanguage.interfaceText("この版は復旧用に退避済み") : session.savedMenuLanguage.interfaceText("復旧用の退避は未確認"))
                    .font(.system(size: 10))
                    .foregroundStyle(theme.statusText)
                    .lineLimit(1)
                    .help(session.savedMenuLanguage.interfaceText("原稿ファイルへの保存とは別に、復旧用の退避があることを示します。"))
            }
            if let copyStatus = session.selectedCopySaveStatus {
                statusSeparator
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9.5))
                Text(copyStatus == .currentRevision ? session.savedMenuLanguage.interfaceText("この版のコピーを作成済み") : session.savedMenuLanguage.interfaceText("以前の版のコピーを作成済み"))
                    .font(.system(size: 10))
                    .foregroundStyle(theme.statusText)
                    .lineLimit(1)
                    .help(session.savedMenuLanguage.interfaceText("コピーを作成した時点の記録です。保存先のファイルが現在も同じ状態かは確認しません。"))
            }
            Spacer(minLength: 8)
            if let tab {
                let source = tab.document.source
                Text(documentTypeLabel(for: tab))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(theme.accentSoft.opacity(0.65), in: .rect(cornerRadius: 4))
                if let bytes = immediateBytes ?? summary?.bytes {
                    statusSeparator
                    Text(shortByteCount(bytes))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(theme.statusText)
                }
                statusSeparator
                if let summary {
                    statusCountLabels(characters: summary.characters, lines: summary.lines)
                } else if countID == nil {
                    statusCountLabels(characters: source.count, lines: SourceLineLookup.lineCount(in: source))
                } else {
                    Text(session.savedMenuLanguage.title("文字・行を集計中", "Counting text…", "もじとぎょうをかぞえています"))
                        .font(.system(size: 11))
                        .foregroundStyle(theme.statusText)
                }
                statusSeparator
                Text(selectedFormatDescription(for: tab, detectedEndings: countID == nil
                    ? detectedLineEndings(source) : summary?.lineEndings))
                    .font(.system(size: 10.5))
                    .foregroundStyle(theme.statusText)
            } else {
                Text(session.savedMenuLanguage.interfaceText("タブがありません"))
                    .font(.system(size: 11))
                    .foregroundStyle(theme.statusText)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 26)
        .background(.thinMaterial)
        .overlay(alignment: .top) {
            Rectangle().fill(theme.border.opacity(0.6)).frame(height: 1)
                .allowsHitTesting(false)
        }
        .help(statusStateText)
        .task(id: countID, priority: .utility) {
            if let countID { await updateStatusCounts(for: countID) }
        }
    }

    @ViewBuilder
    private func statusCountLabels(characters: Int, lines: Int) -> some View {
        Text(session.savedMenuLanguage.title("\(characters.formatted()) 文字", "\(characters.formatted()) characters", "\(characters.formatted()) もじ"))
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(theme.statusText)
        statusSeparator
        Text(session.savedMenuLanguage.title("\(lines) 行", "\(lines) lines", "\(lines) ぎょう"))
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(theme.statusText)
        if characters >= 100 {
            let minutes = max(1, Int(ceil(Double(characters) / 500.0)))
            statusSeparator
            Text(session.savedMenuLanguage.title("約 \(minutes)分", "~\(minutes) min", "やく \(minutes)ふん"))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(theme.statusText)
                .help(session.savedMenuLanguage.title("約500文字／分で換算した読了時間の目安です。",
                                                      "Estimated reading time at roughly 500 characters per minute.",
                                                      "やく500もじ／ふんでけいさんしたよみおわるめやすです。"))
        }
    }

    private static func immediateStatusByteCount(_ source: String) -> Int? {
        // Native UTF-8 has a byte count; AppKit-backed UTF-16 may need a full traversal to get it.
        guard source.isContiguousUTF8 || source.utf16.count < asynchronousStatusThreshold else { return nil }
        return source.utf8.count
    }

    private func tabFilename(for tab: ScratchTabs.Tab) -> String? {
        tab.originalSaveBaseline?.name ?? tab.selectedFile?.name ?? tab.copyOrigin?.name
    }

    private func isMarkdownSyntaxTarget(for tab: ScratchTabs.Tab) -> Bool {
        Self.isMarkdownSyntaxFilename(tabFilename(for: tab))
    }

    static func isMarkdownSyntaxFilename(_ filename: String?) -> Bool {
        guard let name = filename else { return true }
        let ext = (name as NSString).pathExtension.lowercased()
        return ext.isEmpty || ["md", "markdown", "mdx"].contains(ext)
    }

    private func documentTypeLabel(for tab: ScratchTabs.Tab) -> String {
        guard let name = tabFilename(for: tab) else { return "Markdown" }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "", "md", "markdown", "mdx": return "Markdown"
        case "js", "mjs", "cjs", "jsx": return "JavaScript"
        case "ts", "mts", "cts", "tsx": return "TypeScript"
        case "json", "jsonc": return "JSON"
        case "html", "htm": return "HTML"
        case "css", "scss", "less": return "CSS"
        case "yml", "yaml": return "YAML"
        case "toml": return "TOML"
        case "xml", "svg": return "XML"
        case "swift": return "Swift"
        case "rs": return "Rust"
        case "py": return "Python"
        case "rb": return "Ruby"
        case "go": return "Go"
        case "sh", "zsh", "bash": return "Shell"
        case "sql": return "SQL"
        case "c", "h", "cpp", "cc", "hpp": return "C/C++"
        case "java": return "Java"
        case "kt", "kts": return "Kotlin"
        default: return "Text"
        }
    }

    private func updateStatusCounts(for id: StatusCountID) async {
        guard statusCountResult?.id != id else { return }
        do {
            try await Task.sleep(for: .milliseconds(150))
            guard !session.isZenMode, let tab = selectedTab, StatusCountID(tab) == id else { return }
            let summary = try await Self.collectStatusCounts(tab.document.source)
            guard !Task.isCancelled, !session.isZenMode, selectedTab.map(StatusCountID.init) == id else { return }
            statusCountResult = (id, summary)
        } catch {
            // Sleep and collection only throw on cancellation.
        }
    }

    @concurrent private nonisolated static func collectStatusCounts(_ source: String) async throws -> StatusSourceSummary {
        try Task.checkCancellation()
        var characters = 0
        var crlf = 0
        var lf = 0
        var cr = 0
        for character in source {
            characters += 1
            // Like SourceLineLookup: CRLF (one Character), bare CR and bare LF are the only breaks.
            switch character {
            case "\r\n": crlf += 1
            case "\n": lf += 1
            case "\r": cr += 1
            default: break
            }
            if characters.isMultiple(of: 4_096) { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        let bytes = source.utf8.count
        try Task.checkCancellation()
        return StatusSourceSummary(bytes: bytes, characters: characters, lines: 1 + crlf + lf + cr,
                                   lineEndings: classifiedLineEndings(crlf: crlf, lf: lf, cr: cr))
    }

    private var statusSeparator: some View {
        Rectangle()
            .fill(theme.borderStrong.opacity(0.7))
            .frame(width: 1, height: 10)
    }

    private func newFileSaveProgress(_ request: WorkspaceSession.FirstSaveRequest) -> String {
        if request.attempt.priorOriginal != nil {
            return request.language.title("別名で保存しています…", "Saving as a new file…", "べつめいでほぞんしています…")
        }
        return request.language.title("原稿を保存しています…", "Saving the draft…", "げんこうをほぞんしています…")
    }

    private var statusStateText: String {
        if session.isDiscarding { return session.savedMenuLanguage.interfaceText("復旧記録を確認しています…") }
        if session.isSavingOriginal { return session.savedMenuLanguage.interfaceText("原本に保存しています…") }
        if let request = session.firstSaveRequest { return newFileSaveProgress(request) }
        if session.saveCopyRequest != nil { return session.savedMenuLanguage.interfaceText("コピーを保存しています…") }
        guard let tab = selectedTab else { return session.savedMenuLanguage.interfaceText(session.savedMenuLanguage.interfaceText("タブがありません")) }
        if tab.isReadOnly {
            return tab.isComparisonSnapshot ? session.savedMenuLanguage.interfaceText("読み取り専用 — 比較時のディスク版") : session.savedMenuLanguage.interfaceText("読み取り専用 — 開いた時点の原文")
        }
        if session.tabs.selectedTabIsDirty { return session.savedMenuLanguage.interfaceText("未保存の変更があります") }
        if session.unboundOriginalCode(for: tab.id) != nil { return session.savedMenuLanguage.interfaceText("変更なし") }
        if tab.originalSaveBaseline != nil { return session.savedMenuLanguage.interfaceText("原本に保存済み") }
        return session.savedMenuLanguage.interfaceText("新しい原稿")
    }

    private var statusStateColor: Color {
        guard let tab = selectedTab else { return theme.faintText }
        if tab.isReadOnly { return theme.faintText }
        if session.tabs.selectedTabIsDirty { return theme.warning }
        if session.isSavingOriginal || session.firstSaveRequest != nil || session.saveCopyRequest != nil {
            return theme.accent
        }
        return theme.statusText
    }

    private func shortByteCount(_ bytes: Int) -> String {
        if bytes < 1_024 { return "\(bytes) B" }
        let kib = Double(bytes) / 1_024
        if kib < 1_024 { return String(format: "%.1f KB", kib) }
        return String(format: "%.1f MB", kib / 1_024)
    }

    private func selectedFormatDescription(
        for tab: ScratchTabs.Tab, detectedEndings: @autoclosure () -> SelectedTextFile.LineEndings?
    ) -> String {
        let file = tab.selectedFile ?? tab.originalSaveBaseline
        let encoding = file?.format.encoding ?? tab.copyOrigin?.format.encoding
        let encodingName = encoding.map(shortEncodingName) ?? "UTF-8"
        guard let lineEndings = Self.statusLineEndings(for: tab, detectedEndings: detectedEndings()) else { return encodingName }
        let endingName: String = switch lineEndings {
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        case .mixed: "改行混在"
        case .none: "改行なし"
        }
        return "\(endingName) · \(encodingName)"
    }

    static func statusLineEndings(
        for tab: ScratchTabs.Tab, detectedEndings: @autoclosure () -> SelectedTextFile.LineEndings?
    ) -> SelectedTextFile.LineEndings? {
        // The on-disk format is still the save baseline, not the draft's current line endings.
        if let snapshot = tab.selectedFile { return snapshot.format.lineEndings }
        if !tab.isDirty, let baseline = tab.originalSaveBaseline { return baseline.format.lineEndings }
        return detectedEndings()
    }

    private func shortEncodingName(_ encoding: SelectedTextFile.Encoding) -> String {
        switch encoding {
        case .utf8: "UTF-8"
        case .utf8BOM: "UTF-8 BOM"
        case .utf16LE: "UTF-16 LE"
        case .utf16BE: "UTF-16 BE"
        case .legacyJapanese(.shiftJIS): "Shift-JIS"
        case .legacyJapanese(.eucJP): "EUC-JP"
        }
    }

    private func detectedLineEndings(_ source: String) -> SelectedTextFile.LineEndings {
        var crlf = 0
        var lf = 0
        var cr = 0
        var previousWasCR = false
        for scalar in source.unicodeScalars {
            switch scalar.value {
            case 0x0D:
                cr += 1
                previousWasCR = true
            case 0x0A:
                if previousWasCR { crlf += 1; cr -= 1 } else { lf += 1 }
                previousWasCR = false
            default:
                previousWasCR = false
            }
        }
        return Self.classifiedLineEndings(crlf: crlf, lf: lf, cr: cr)
    }

    private nonisolated static func classifiedLineEndings(crlf: Int, lf: Int, cr: Int) -> SelectedTextFile.LineEndings {
        switch (crlf > 0, lf > 0, cr > 0) {
        case (true, false, false): return .crlf
        case (false, true, false): return .lf
        case (false, false, true): return .cr
        case (false, false, false): return .none
        default: return .mixed
        }
    }

    // MARK: - Tab strip

    private struct ScrollingTabStrip<TabButton: View, NewTabButton: View>: View {
        let session: WorkspaceSession
        let accent: Color
        let tabButton: (ScratchTabs.Tab) -> TabButton
        let newTabButton: NewTabButton

        @Namespace private var viewportSpace
        @State private var viewport: CGSize = .zero
        @State private var tabFrames: [UUID: CGRect] = [:]
        @GestureState private var drag: TabDrag?

        private struct TabDrag {
            let id: UUID
            let location: CGPoint
        }

        private struct Reveal: Equatable {
            let selectedID: UUID?
            let orderedIDs: [UUID]
        }

        var body: some View {
            let tabs = session.tabs.tabs
            let reveal = Reveal(selectedID: session.tabs.selectedID, orderedIDs: tabs.map(\.id))
            let canReorder = session.canReorderTabs
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 2) {
                        ForEach(tabs) { tab in
                            tabButton(tab)
                                .highPriorityGesture(reorderGesture(for: tab.id), isEnabled: canReorder)
                                .onGeometryChange(for: CGRect.self) { [viewportSpace] in
                                    $0.frame(in: .named(viewportSpace))
                                } action: {
                                    tabFrames[tab.id] = $0
                                }
                                .id(tab.id)
                        }
                        newTabButton
                    }
                    .padding(.trailing, 6)
                }
                .scrollIndicators(.hidden)
                .coordinateSpace(.named(viewportSpace))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
                .overlay {
                    if canReorder, let drag, let target = dropTarget(for: drag) {
                        Capsule()
                            .fill(accent)
                            .frame(width: 2, height: target.frame.height - 6)
                            .position(x: min(max(target.after ? target.frame.maxX : target.frame.minX, 1), viewport.width - 1),
                                      y: target.frame.midY)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .onChange(of: reveal, initial: true) { _, current in
                    tabFrames = tabFrames.filter { current.orderedIDs.contains($0.key) }
                    // Reveal only as far as necessary without moving editor focus or scroll.
                    if let id = current.selectedID { proxy.scrollTo(id) }
                }
            }
        }

        private func reorderGesture(for id: UUID) -> some Gesture {
            DragGesture(minimumDistance: 8, coordinateSpace: .named(viewportSpace))
                .updating($drag) { value, drag, _ in
                    drag = TabDrag(id: id, location: value.location)
                }
                .onEnded { value in
                    guard session.canReorderTabs, session.window?.isKeyWindow == true,
                          let target = dropTarget(for: TabDrag(id: id, location: value.location)) else { return }
                    session.moveTab(id, relativeTo: target.id, after: target.after)
                }
        }

        private func dropTarget(for drag: TabDrag) -> (id: UUID, frame: CGRect, after: Bool)? {
            // Frames may extend outside a horizontally scrolled viewport.
            guard CGRect(origin: .zero, size: viewport).contains(drag.location) else { return nil }
            for tab in session.tabs.tabs where tab.id != drag.id {
                if let frame = tabFrames[tab.id], frame.contains(drag.location) {
                    return (tab.id, frame, drag.location.x >= frame.midX)
                }
            }
            return nil
        }
    }

    private var scrollingTabStrip: some View {
        ScrollingTabStrip(session: session, accent: theme.accent, tabButton: tabButton(for:), newTabButton: newTabButton)
    }

    private func tabBar(showsTabs: Bool) -> some View {
        HStack(spacing: 6) {
            if showsTabs {
                scrollingTabStrip
            } else {
                Spacer(minLength: 0)
            }

            if session.tabs.selectedTab?.isReadOnly == true {
                HazakuraIconButton(systemImage: "doc.on.doc", label: session.savedMenuLanguage.interfaceText("編集用コピーを開く"),
                                   isDisabled: !session.tabs.canCreateTab) {
                    session.makeEditableCopy()
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .workspaceControlDisabled(!session.canOfferTabBarActions)
    }

    private var textSizeMenu: some View {
        WorkspaceTextSizeControl(editor: $editorTextSize,
                                 preview: Binding(get: { previewTextSize }, set: { previewPoints = $0 }),
                                 workspace: $workspacePoints, language: session.savedMenuLanguage)
    }

    private var newTabButton: some View {
        let language = session.savedMenuLanguage
        let title = language.title("新規原稿", "New Draft", "あたらしいげんこう")
        return WorkspaceNewTabButton(title: title, isDisabled: !session.canAddTab) {
            session.newTab()
        }
        .help(language.title("新しい原稿をタブで開く（⌘T）", "Open a new draft in a tab (⌘T)",
                             "あたらしいげんこうをたぶでひらく（⌘T）"))
    }

    private func paneToggle(_ pane: WorkspaceSession.SidePane) -> some View {
        let language = session.savedMenuLanguage
        let layout = workspaceWidth.map { session.workspacePaneLayout(width: $0) }
        let visible = layout?.width(for: pane) != nil
        let title: String = switch (pane, visible) {
        case (.documents, true): language.title("左ペインを閉じる", "Hide Left Pane", "ひだりぺいんをとじる")
        case (.documents, false): language.title("左ペインを開く", "Show Left Pane", "ひだりぺいんをひらく")
        case (.preview, true): language.title("右ペインを閉じる", "Hide Right Pane", "みぎぺいんをとじる")
        case (.preview, false): language.title("右ペインを開く", "Show Right Pane", "みぎぺいんをひらく")
        }
        return HazakuraIconButton(systemImage: pane == .documents ? "sidebar.left" : "sidebar.right",
                                  label: title, isOn: visible, isDisabled: !session.canToggleSidePane) {
            if pane == .preview, !visible, layout?.canShowPreview == false, layout?.sidebarWidth != nil {
                session.toggleSidePane(.documents)
            }
            if visible || !session.showsSidePane(pane) { session.toggleSidePane(pane) }
        }
    }


    private var editorTextSizeShortcuts: some View {
        Group {
            Button("") { editorTextSize = WorkspaceTextSizeControl.clamped(editorTextSize - 1) }
                .keyboardShortcut("-", modifiers: .command)
            Button("") { editorTextSize = 14 }
                .keyboardShortcut("0", modifiers: .command)
            Button("") { editorTextSize = WorkspaceTextSizeControl.clamped(editorTextSize + 1) }
                .keyboardShortcut("=", modifiers: .command)
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private var overflowMenu: some View {
        Menu {
            if selectedTab?.copyOrigin != nil || selectedTab?.originalSaveBaseline != nil {
                Button(session.savedMenuLanguage.compareOriginal) {
                    session.requestOriginalComparison()
                }
            }
            if session.tabs.tabs.count >= 2, let fromID = session.tabs.selectedID {
                tabComparisonMenu(fromID: fromID)
            }
            Button(session.savedMenuLanguage.title("読書表示で開く", "Open in Reader", "どくしょひょうじでひらく")) {
                session.requestMarkdownPreview()
            }
            .workspaceControlDisabled(!session.canPreviewMarkdown)
            Button {
                session.toggleLMode()
            } label: {
                if session.isLMode {
                    Label(session.savedMenuLanguage.title("えるモード", "L Mode", "えるもーど"), systemImage: "checkmark")
                } else {
                    Text(session.savedMenuLanguage.title("えるモード", "L Mode", "えるもーど"))
                }
            }
            .workspaceControlDisabled(!session.canToggleLMode)
            Button {
                session.toggleZenMode()
            } label: {
                if session.isZenMode {
                    Label(session.savedMenuLanguage.title("集中表示", "Focus View", "しゅうちゅうひょうじ"), systemImage: "checkmark")
                } else {
                    Text(session.savedMenuLanguage.title("集中表示", "Focus View", "しゅうちゅうひょうじ"))
                }
            }
            .workspaceControlDisabled(!session.canToggleZenMode)
            if selectedTab != nil || session.canSaveCopy {
                Divider()
                if let tab = selectedTab {
                    CopyFilePathAction(path: session.fullPath(for: tab.id), language: session.savedMenuLanguage)
                }
                if session.canSaveCopy {
                    Button(session.savedMenuLanguage.title("コピーを保存…", "Save a Copy…", "こぴーをほぞん…")) {
                        session.requestSaveCopy()
                    }
                }
            }
            if session.canRequestAppearanceSettings {
                Divider()
                Button(session.savedMenuLanguage.interfaceText("設定…"), systemImage: "gearshape") {
                    session.requestAppearanceSettings()
                }
            }
        } label: {
            ToolbarMenuIconLabel(systemImage: "ellipsis", size: 12.5, width: 26, height: 24,
                                 label: session.savedMenuLanguage.interfaceText("その他の操作"),
                                 tint: theme.mutedText, weight: .semibold)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(session.savedMenuLanguage.interfaceText("その他の操作"))
        .accessibilityLabel(session.savedMenuLanguage.interfaceText("その他の操作"))
    }

    private func tabComparisonMenu(fromID: UUID) -> some View {
        let language = session.savedMenuLanguage
        let otherTabs = session.tabs.tabs.filter { $0.id != fromID }
        return Menu(language.compareWithTab) {
            ForEach(otherTabs) { tab in
                Button(session.tabDisplayTitle(for: tab, in: language)) {
                    guard session.canCompareTabs, session.tabs.selectedID == fromID else { return }
                    session.requestTabComparison(with: tab.id)
                }
            }
        }
        .workspaceControlDisabled(!session.canCompareTabs)
    }

    @Environment(\.colorSchemeContrast) private var tabContrast

    private func tabButton(for tab: ScratchTabs.Tab) -> some View {
        let isSelected = session.tabs.selectedID == tab.id
        let language = session.savedMenuLanguage
        let title = session.tabDisplayTitle(for: tab, in: language)
        let closeTitle = language.title("「\(title)」を閉じる", "Close \(title)", "「\(title)」をとじる")
        return WorkspaceTabButton(
            title: title,
            accessibilityLabel: WorkspaceSession.tabAccessibilityLabel(for: tab, title: title, in: language),
            closeTitle: closeTitle,
            isSelected: isSelected,
            isReadOnly: tab.isReadOnly,
            isDirty: tab.isDirty,
            increasedContrast: tabContrast == .increased,
            canClose: session.canRequestTabClose,
            onSelect: { session.selectTab(tab.id) },
            onClose: { session.requestTabClose(tab.id) }
        )
        .contextMenu {
            CopyFilePathAction(path: session.fullPath(for: tab.id), language: language)
        }
    }

    private var focusedTabBar: some View {
        HStack(spacing: 9) {
            if let tab = selectedTab {
                let language = session.savedMenuLanguage
                let title = session.tabDisplayTitle(for: tab, in: language)
                Text(verbatim: title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityLabel(Text(verbatim: WorkspaceSession.tabAccessibilityLabel(for: tab, title: title, in: language)))
                    .help(title)
                if tab.isReadOnly {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(theme.faintText)
                        .accessibilityHidden(true)
                }
            } else {
                Text(session.savedMenuLanguage.interfaceText("タブがありません"))
                    .font(.system(size: 12))
                    .foregroundStyle(theme.mutedText)
            }
            Spacer(minLength: 8)
            textSizeMenu
            HazakuraToolbarButton(title: session.savedMenuLanguage.interfaceText("集中表示を終了"), systemImage: "arrow.down.right.and.arrow.up.left",
                                  isDisabled: !session.canOfferTabBarActions) {
                guard session.isZenMode else { return }
                session.toggleZenMode()
            }
        }
        .padding(.leading, 92)
        .padding(.trailing, 16)
        .frame(height: 44)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 1)
        }
    }

    private enum ReadyNativeEdit {
        case sourceReplacement(UUID)
        case savedHistoryRestore(UUID)
    }

    private func nativeEditHandler(_ edit: ReadyNativeEdit?, documentID: UUID) -> (@MainActor (NSTextView) -> Void)? {
        guard let edit else { return nil }
        // TextKit invokes this only when the active editor is back in the key window without a sheet.
        return { editor in
            switch edit {
            case .sourceReplacement(let id):
                session.performSourceReplacement(id, documentID: documentID, in: editor)
            case .savedHistoryRestore(let id):
                session.performSavedHistoryRestore(id, documentID: documentID, in: editor)
            }
        }
    }

    private var editors: some View {
        // A resumed tab joins on first selection and then keeps the same ForEach identity.
        // Inactive mounted editors retain native selection, scroll geometry and undo.
        let replacementID = session.readySourceReplacementID
        let restoreID = session.readySavedHistoryRestoreID
        let nativeEdit = replacementID.map(ReadyNativeEdit.sourceReplacement) ?? restoreID.map(ReadyNativeEdit.savedHistoryRestore)
        let revealID = session.readySourceRevealID
        let isFocusLayout = session.isLMode || session.isZenMode
        return ZStack {
            ForEach(session.editorTabs) { tab in
                let id = tab.id
                let isSelected = session.tabs.selectedID == id
                let isMarkdown = isMarkdownSyntaxTarget(for: tab)
                let onEditorReady = isSelected ? nativeEditHandler(nativeEdit, documentID: id) : nil
                TextKitEditor(
                    initialText: tab.document.source,
                    documentID: id,
                    isActive: isSelected && session.markdownPreview == nil && !session.isPreviewOnly && session.comparisonReport == nil && session.tabComparisonReport == nil,
                    isReadOnly: tab.isReadOnly,
                    isFocusLayout: isFocusLayout,
                    textSize: CGFloat(WorkspaceTextSizeControl.clamped(editorTextSize)),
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
                .restoringInitialPosition { [source = tab.document.source] in
                    session.takeInitialEditorPosition(for: id, source: source)
                }
                .displayPreferences(.init(
                    wraps: session.writingOptions.wraps,
                    invisibles: session.writingOptions.invisibleCharacters,
                    spelling: session.writingOptions.spelling,
                    tabWidth: session.writingOptions.tabWidth,
                    focusSize: session.writingOptions.focusSize,
                    typewriter: session.writingOptions.typewriter,
                    syntaxHighlighting: session.writingOptions.syntaxHighlighting && isMarkdown,
                    smartEditing: session.writingOptions.smartEditing && isMarkdown,
                    ink: NSColor(theme.text),
                    accentInk: NSColor(theme.accent),
                    mutedInk: NSColor(theme.mutedText),
                    codeInk: NSColor(theme.editorCodeInk)
                ))
                .onNativeEditLimitExceeded { session.reportNativeEditLimit($0, for: id) }
                .overlay {
                    if isSelected, !tab.isReadOnly, tab.document.source.isEmpty,
                       session.canEditSource, !session.tabs.isComposing {
                        let language = session.savedMenuLanguage
                        VStack(spacing: 8) {
                            Image(systemName: "pencil.line")
                                .font(.system(size: 20, weight: .light))
                                .foregroundStyle(theme.accent.opacity(0.6))
                            Text(language.title("ここをクリックして書き始める", "Click here to start writing",
                                                "ここをくりっくしてかきはじめる"))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(theme.mutedText)
                            Text(language.title("⌘O でファイルを開く · ⌘T で新しいタブ",
                                                "⌘O to open a file · ⌘T for a new tab",
                                                "⌘O でふぁいるをひらく · ⌘T であたらしいたぶ"))
                                .font(.system(size: 11.5))
                                .foregroundStyle(theme.faintText)
                        }
                        .allowsHitTesting(false)
                    }
                }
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
                VStack(spacing: 10) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 32, weight: .ultraLight))
                        .foregroundStyle(theme.accent.opacity(0.7))
                        .accessibilityHidden(true)
                    Text(language.title("タブがありません", "No Open Tabs", "たぶがありません"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(theme.text)
                    Text(language.title("原稿ファイルを1つドロップするか、新規タブ（⌘T）を開いてください。",
                                        "Drop one file here or open a new tab (⌘T).",
                                        "げんこうふぁいるをひとつどろっぷするか、あたらしいたぶ（⌘T）をひらいてください。"))
                        .font(.system(size: 12))
                        .foregroundStyle(theme.mutedText)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .allowsHitTesting(false)
            }
        }
    }
}

private struct ToolbarMenuIconLabel: View {
    let systemImage: String
    let size: CGFloat
    let width: CGFloat
    let height: CGFloat
    let label: String
    let tint: Color
    var weight: Font.Weight = .regular
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Label(label, systemImage: systemImage)
            .labelStyle(.iconOnly)
            .font(.system(size: size, weight: weight))
            .foregroundStyle(tint)
            .frame(width: width, height: height)
            .background(hovering ? theme.hover : .clear, in: .capsule)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}

private struct WorkspaceNewTabButton: View {
    let title: String
    let isDisabled: Bool
    let action: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "plus")
                .labelStyle(.iconOnly)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 26)
                .foregroundStyle(hovering ? theme.text : theme.mutedText)
                .background(hovering ? theme.hover : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
        .workspaceControlDisabled(isDisabled)
    }
}

private struct WorkspaceTabButton: View {
    let title: String
    let accessibilityLabel: String
    let closeTitle: String
    let isSelected: Bool
    let isReadOnly: Bool
    let isDirty: Bool
    let increasedContrast: Bool
    let canClose: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onSelect) {
                HStack(spacing: 6) {
                    Image(systemName: isReadOnly ? "lock" : "doc.text")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(isSelected ? theme.accent : theme.faintText)
                        .accessibilityHidden(true)
                    Text(verbatim: title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? theme.text : theme.mutedText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isDirty {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 4.5, height: 4.5)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, 5)
                .frame(maxWidth: 220, minHeight: 26)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
            .help(title)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(theme.mutedText)
                    .opacity(isSelected || hovering ? 0.92 : 0.45)
                    .frame(width: 22, height: 26)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(closeTitle)
            .help(closeTitle)
            .workspaceControlDisabled(!canClose)
        }
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 7)
                    .fill(theme.paper)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(increasedContrast ? theme.borderStrong : theme.border, lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                    .overlay(alignment: .bottom) {
                        Capsule()
                            .fill(theme.accent.opacity(0.45))
                            .frame(height: 1.5)
                            .padding(.horizontal, 14)
                            .padding(.bottom, 1)
                            .allowsHitTesting(false)
                    }
                    .shadow(color: Color.black.opacity(theme.colorScheme == .dark ? 0.2 : 0.05), radius: 2, y: 1)
            } else if hovering {
                RoundedRectangle(cornerRadius: 7)
                    .fill(theme.hover)
            }
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovering)
    }
}
