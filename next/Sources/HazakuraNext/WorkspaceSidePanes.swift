import HazakuraNextCore
import SwiftUI

struct WorkspacePaneLayout {
    static let dividerWidth: CGFloat = 8
    private static let minimumEditorWidth: CGFloat = 360
    private static let twoPaneMinimumWidth: CGFloat = 640
    private static let threePaneMinimumWidth: CGFloat = 800
    private static let documentsBounds: ClosedRange<CGFloat> = 144...320
    private static let previewBounds: ClosedRange<CGFloat> = 220...520

    let sidebarWidth: CGFloat?
    let previewWidth: CGFloat?
    let editorWidth: CGFloat
    private let documentsMaximum: CGFloat
    private let previewMaximum: CGFloat

    init(width: CGFloat, isFocused: Bool, showsDocuments: Bool = true, showsPreview: Bool = true,
         preferredWidths: [WorkspaceSession.SidePane: CGFloat] = [:]) {
        let width = width.isFinite ? max(0, width) : 0
        // Give the document list priority when both panes are requested. If it
        // is closed, the preview can use the same space as a single side pane.
        let showsDocuments = !isFocused && showsDocuments && width >= Self.twoPaneMinimumWidth
        let previewMinimum = showsDocuments ? Self.threePaneMinimumWidth : Self.twoPaneMinimumWidth
        let showsPreview = !isFocused && showsPreview && width >= previewMinimum
        let documents = showsDocuments
            ? Self.clamp(preferredWidths[.documents] ?? min(220, width * 0.23), to: Self.documentsBounds) : 0
        let preview = showsPreview
            ? Self.clamp(preferredWidths[.preview] ?? min(360, width * 0.32), to: Self.previewBounds) : 0
        let documentsMin = showsDocuments ? Self.documentsBounds.lowerBound : 0
        let previewMin = showsPreview ? Self.previewBounds.lowerBound : 0
        let dividers = (showsDocuments ? Self.dividerWidth : 0) + (showsPreview ? Self.dividerWidth : 0)
        let extra = max(0, width - dividers - Self.minimumEditorWidth - documentsMin - previewMin)
        let documentsCapacity = showsDocuments ? Self.documentsBounds.upperBound - documentsMin : 0
        let previewCapacity = showsPreview ? Self.previewBounds.upperBound - previewMin : 0
        // Split the flexible space so dragging one divider cannot move the other
        // pane's width. Redistribute any share above the other pane's hard cap.
        documentsMaximum = documentsMin + min(documentsCapacity, max(extra / 2, extra - previewCapacity))
        previewMaximum = previewMin + min(previewCapacity, max(extra / 2, extra - documentsCapacity))
        let actualDocuments = min(documents, documentsMaximum)
        let actualPreview = min(preview, previewMaximum)
        sidebarWidth = showsDocuments ? actualDocuments : nil
        previewWidth = showsPreview ? actualPreview : nil
        editorWidth = width - dividers - actualDocuments - actualPreview
    }

    func width(for pane: WorkspaceSession.SidePane) -> CGFloat? {
        pane == .documents ? sidebarWidth : previewWidth
    }

    /// Adjust just one visible pane, using the room left by the current layout.
    func resizedWidth(for pane: WorkspaceSession.SidePane, proposed: CGFloat) -> CGFloat? {
        guard proposed.isFinite, width(for: pane) != nil else { return nil }
        let bounds = pane == .documents ? Self.documentsBounds : Self.previewBounds
        let maximum = pane == .documents ? documentsMaximum : previewMaximum
        return Self.clamp(proposed, to: bounds.lowerBound...maximum)
    }

    private static func clamp(_ width: CGFloat, to bounds: ClosedRange<CGFloat>) -> CGFloat {
        min(bounds.upperBound, max(bounds.lowerBound, width))
    }
}

struct WorkspacePaneDivider: View {
    let pane: WorkspaceSession.SidePane
    let width: CGFloat
    let workspaceWidth: CGFloat
    let session: WorkspaceSession
    @FocusState private var isFocused: Bool
    @GestureState private var isDragging = false
    @State private var dragOrigin: DragOrigin?

    private enum DragOrigin {
        case active(width: CGFloat, workspaceWidth: CGFloat)
        case refused
    }

    private var direction: CGFloat { pane == .documents ? 1 : -1 }
    var body: some View {
        let language = session.savedMenuLanguage
        let label = pane == .documents
            ? language.title("原稿一覧の幅", "Manuscript List Width", "げんこういちらんのはば")
            : language.title("プレビューの幅", "Preview Width", "ぷれびゅーのはば")
        let help = pane == .documents
            ? language.title("ドラッグまたは左右キーで\(label)を調整",
                             "Drag or use the Left and Right Arrow keys to adjust the manuscript list width.",
                             "どらっぐするか、ひだり・みぎきーでげんこういちらんのはばをかえます。")
            : language.title("ドラッグまたは左右キーで\(label)を調整",
                             "Drag or use the Left and Right Arrow keys to adjust the preview width.",
                             "どらっぐするか、ひだり・みぎきーでぷれびゅーのはばをかえます。")
        let points = Int(width.rounded())
        Rectangle()
            .fill(Color.clear)
            .overlay {
                Rectangle()
                    .fill(isFocused ? Color.accentColor : Color(nsColor: .separatorColor))
                    .frame(width: isFocused ? 3 : 1)
            }
            .frame(width: WorkspacePaneLayout.dividerWidth)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .updating($isDragging) { _, active, _ in active = true }
                    .onChanged { resizeByDragging($0.translation.width) }
                    .onEnded { _ in dragOrigin = nil }
            )
            .onChange(of: isDragging) { if !isDragging { dragOrigin = nil } }
            .focusable(interactions: .edit)
            .focused($isFocused)
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                let movement: CGFloat = press.key == .leftArrow ? -16 : 16
                adjustWidth(by: direction * movement)
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityValue(language.title("\(points) ポイント", "\(points) points", "\(points) ぽいんと"))
            .accessibilityAdjustableAction { adjustment in
                switch adjustment {
                case .increment: adjustWidth(by: 16)
                case .decrement: adjustWidth(by: -16)
                @unknown default: break
                }
            }
            .help(help)
            .disabled(!session.canOfferTabBarActions)
    }

    private func adjustWidth(by delta: CGFloat) {
        guard let current = session.workspacePaneLayout(width: workspaceWidth).width(for: pane) else { return }
        session.resizeSidePane(pane, to: current + delta, workspaceWidth: workspaceWidth)
    }

    private func resizeByDragging(_ offset: CGFloat) {
        if dragOrigin == nil { dragOrigin = .active(width: width, workspaceWidth: workspaceWidth) }
        guard case let .active(start, viewport) = dragOrigin else { return }
        guard viewport == workspaceWidth,
              session.resizeSidePane(pane, to: start + direction * offset, workspaceWidth: viewport) else {
            dragOrigin = .refused
            return
        }
    }
}

struct WorkspaceOpenDocumentsPane: View {
    let session: WorkspaceSession

    var body: some View {
        let language = session.savedMenuLanguage
        let workspaceTitle = language.title("ワークスペース", "Workspace", "わーくすぺーす")
        VStack(alignment: .leading, spacing: 8) {
            Text(workspaceTitle)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Button {
                session.requestFolderCatalog(in: .sidebar)
            } label: {
                Label(language.title("フォルダを選ぶ…", "Choose Folder…", "ふぉるだをえらぶ…"), systemImage: "folder")
            }
            .help(language.title(
                "選んだフォルダの直下の項目名を表示する。ファイルの内容は開くときに確認します。",
                "List items directly in the selected folder. File contents are checked when you open a file.",
                "えらんだふぉるだのすぐしたにあるなまえをひょうじします。ふぁいるのないようは、ひらくときにたしかめます。"
            ))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Text(language.title("開いている原稿", "Open Manuscripts", "ひらいているげんこう"))
                        .font(.subheadline.weight(.medium))
                        .accessibilityAddTraits(.isHeader)
                    if session.tabs.tabs.isEmpty {
                        Text(language.title("原稿がありません", "No Open Manuscripts", "げんこうがありません"))
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.tabs.tabs) { tab in
                        documentButton(for: tab, language: language)
                    }
                    if let report = session.sidebarFolderCatalog {
                        Divider().padding(.vertical, 4)
                        folderHeader(report, language: language)
                        Button {
                            session.requestSidebarRefresh(reportID: report.id)
                        } label: {
                            let title = session.canReuseSidebarRootAccess
                                ? language.title("一覧を更新", "Refresh List", "いちらんをこうしん")
                                : language.title("一覧を更新…", "Refresh List…", "いちらんをこうしん…")
                            Label(title, systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.plain)
                        .help(folderRefreshHint(language: language))
                        if session.canReturnToSidebarParent {
                            Button {
                                session.returnToSidebarParent(from: report.id)
                            } label: {
                                Label(language.title("親フォルダに戻る", "Back to Parent Folder", "おやのふぉるだにもどる"),
                                      systemImage: "arrow.up")
                            }
                            .buttonStyle(.plain)
                        }
                        if let presentationID = session.workspaceDocumentsPresentationID {
                            SidebarMarkdownCreation(session: session, reportID: report.id, presentationID: presentationID)
                                .id([report.id, presentationID])
                        }
                        if session.sidebarFolderDepthLimitReached && !report.catalog.subfolders.isEmpty {
                            Text(language.title(
                                "ここより深い階層を見るには、フォルダを選び直してください。",
                                "To go deeper, choose a folder again.",
                                "これよりふかいばしょをみるには、ふぉるだをえらびなおしてください。"
                            ))
                            .font(.callout).foregroundStyle(.secondary)
                        }
                        ForEach(report.catalog.subfolders) { child in
                            subfolderButton(child, reportID: report.id, language: language)
                        }
                        if report.catalog.entries.isEmpty && report.catalog.subfolders.isEmpty {
                            Text(language.title(
                                "直下に原稿や子フォルダの候補がありません。",
                                "No eligible manuscripts or subfolders directly in this folder.",
                                "このふぉるだのすぐしたに、げんこうやこふぉるだのこうほがありません。"
                            ))
                            .font(.callout).foregroundStyle(.secondary)
                        }
                        if let presentationID = session.workspaceDocumentsPresentationID {
                            ForEach(report.catalog.entries) { entry in
                                let row = folderEntryButton(entry, reportID: report.id, presentationID: presentationID, language: language)
                                    .contextMenu {
                                        if session.canOfferSidebarTrash(reportID: report.id, presentationID: presentationID, entry: entry) {
                                            Button(language.title("ゴミ箱に移動…", "Move to Trash…", "ごみばこにいどう…"), role: .destructive) {
                                                guard let window = session.window, window.isVisible, window.isKeyWindow,
                                                      window.attachedSheet == nil else { return }
                                                session.requestSidebarTrash(reportID: report.id, presentationID: presentationID,
                                                                            entryID: entry.id)
                                            }
                                        }
                                    }
                                if (session.canReuseSidebarRootAccess || session.canReturnToSidebarParent), entry.supportsRename {
                                    SidebarRenameRow(session: session, entry: entry, reportID: report.id,
                                                     presentationID: presentationID, language: language, row: row)
                                        .id(SidebarRenameRowIdentity(reportID: report.id, presentationID: presentationID,
                                                                     entryID: entry.id))
                                } else {
                                    row
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.25))
        .disabled(!session.canOfferTabBarActions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(workspaceTitle))
    }

    private func folderHeader(_ report: WorkspaceSession.FolderCatalogReport, language: WorkspaceMenuLanguage) -> some View {
        let folderLabel = language.folderLabel(for: report.catalog.folderName)
        return HStack(alignment: .firstTextBaseline) {
            Text(verbatim: folderLabel)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
                .help(folderLabel)
            Spacer(minLength: 4)
            Button {
                session.dismissSidebarFolderCatalog(report.id)
            } label: {
                Label(language.title("フォルダの一覧を閉じる", "Close Folder List", "ふぉるだのいちらんをとじる"),
                      systemImage: "xmark").labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help(language.title(
                "フォルダの一覧を閉じる（原稿は閉じません）",
                "Close the folder list without closing any manuscripts.",
                "ふぉるだのいちらんをとじます。げんこうはとじません。"
            ))
        }
    }

    private func subfolderButton(_ child: SelectedFolderCatalog.Subfolder, reportID: UUID,
                                 language: WorkspaceMenuLanguage) -> some View {
        Button {
            session.requestSidebarSubfolder(reportID: reportID, childID: child.id)
        } label: {
            Label {
                Text(verbatim: child.name).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: "folder").accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(child.name)
        .accessibilityHint(Text(session.canReuseSidebarFolderAccess
            ? language.title("このフォルダ内の一覧を表示します。",
                             "Lists the contents of this folder.",
                             "このふぉるだのないようのいちらんをひょうじします。")
            : language.title("一覧を表示するには、続けて親フォルダを選び直します。",
                             "Choose the parent folder again to list this subfolder’s contents.",
                             "いちらんをみるには、つづけておやのふぉるだをえらびなおします。")))
        .disabled(session.sidebarFolderDepthLimitReached)
    }

    private func folderRefreshHint(language: WorkspaceMenuLanguage) -> String {
        if session.canReuseSidebarFolderAccess {
            return language.title("選択中のフォルダの直下だけを更新します。本文は読み込みません。",
                                  "Refresh only the items directly in the selected folder. No file contents will be read.",
                                  "えらんでいるふぉるだのすぐしただけをこうしんします。ほんぶんはよみこみません。")
        }
        if session.canReturnToSidebarParent {
            return language.title("親フォルダを選び直し、表示中の一覧だけを更新します。",
                                  "Choose the parent folder again to refresh only this list.",
                                  "おやのふぉるだをえらびなおし、ひょうじちゅうのいちらんだけをこうしんします。")
        }
        return language.title("同じフォルダを選び直し、直下の一覧だけを更新します。",
                              "Choose the same folder again to refresh only the items directly in it.",
                              "おなじふぉるだをえらびなおし、すぐしたのいちらんだけをこうしんします。")
    }

    private func folderEntryButton(_ entry: SelectedFolderCatalog.Entry, reportID: UUID, presentationID: UUID,
                                   language: WorkspaceMenuLanguage) -> some View {
        Button {
            session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id)
        } label: {
            Label {
                Text(verbatim: entry.name).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: "doc").accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(entry.name)
        .accessibilityHint(Text(folderEntryHint(language: language)))
        .disabled(!session.tabs.canCreateTab)
    }

    private func folderEntryHint(language: WorkspaceMenuLanguage) -> String {
        let open = session.supportsEditableOriginals
            ? language.title("対応するテキストを編集用に開きます。", "Opens supported text for editing.",
                             "よめるてきすとをへんしゅうようにひらきます。")
            : language.title("対応するテキストを読み取り専用で開きます。", "Opens supported text read-only.",
                             "よめるてきすとをよみとりせんようでひらきます。")
        guard !session.canReuseSidebarFolderAccess else { return open }
        return language.title("同じフォルダを選び直してください。", "Choose the same folder again. ",
                              "おなじふぉるだをえらびなおしてください。") + open
    }

    private func documentButton(for tab: ScratchTabs.Tab, language: WorkspaceMenuLanguage) -> some View {
        let selected = session.tabs.selectedID == tab.id
        let title = WorkspaceSession.title(for: tab, language: language)
        return Button {
            session.selectTab(tab.id)
        } label: {
            Label {
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: tab.isReadOnly ? "lock" : "doc.text")
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityValue(Text(tab.isReadOnly ? language.title("読み取り専用", "Read-only", "よみとりせんよう") : ""))
        .disabled(selected)
    }
}

// Reset rename input when the list changes without giving sibling rows the same identity.
private struct SidebarRenameRowIdentity: Hashable {
    let reportID: UUID
    let presentationID: UUID
    let entryID: Data
}

private struct SidebarRenameRow<Row: View>: View {
    let session: WorkspaceSession
    let entry: SelectedFolderCatalog.Entry
    let reportID: UUID
    let presentationID: UUID
    let language: WorkspaceMenuLanguage
    let row: Row
    @State private var newName: String?
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        let available = session.canOfferSidebarRename(reportID: reportID, presentationID: presentationID, entry: entry)
        let title = language.title("名前を変更…", "Rename…", "なまえをかえる…")
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                row
                Button {
                    guard session.canRequestFolderCatalog, available else { return }
                    newName = entry.name
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(language.title("「\(entry.name)」の名前を変更", "Rename “\(entry.name)”",
                                                        "「\(entry.name)」のなまえをかえる")))
                .help(title)
                .disabled(!available || newName != nil)
            }
            if let name = newName {
                TextField(language.title("新しい名前", "New Name", "あたらしいなまえ"), text: Binding(
                    get: { newName ?? "" }, set: { if newName != nil { newName = $0 } }
                ))
                .focused($nameIsFocused)
                .onAppear { nameIsFocused = true }
                .onExitCommand {
                    guard nameIsFocused, session.folderInputIsCommitted else { return }
                    closeNameField()
                }
                Button(language.title("変更する", "Rename", "なまえをかえる")) {
                    guard let currentName = newName,
                          session.requestSidebarRename(reportID: reportID, presentationID: presentationID,
                                                       entryID: entry.id, name: currentName) else { return }
                    closeNameField()
                }
                .disabled(!available || !entry.acceptsRename(to: name) || entry.id.elementsEqual(name.utf8))
                Button(language.title("キャンセル", "Cancel", "とりけす"), action: closeNameField)
            }
        }
    }

    private func closeNameField() {
        nameIsFocused = false
        newName = nil
    }
}

private struct SidebarMarkdownCreation: View {
    let session: WorkspaceSession
    let reportID: UUID
    let presentationID: UUID
    @State private var isNaming = false
    @State private var name = ""
    @FocusState private var nameIsFocused: Bool

    var body: some View {
        let language = session.savedMenuLanguage
        if isNaming {
            VStack(alignment: .leading, spacing: 4) {
                TextField(language.title("ファイル名（例：原稿.md）", "Name (e.g. draft.md)", "ふぁいるめい（れい：げんこう.md）"),
                          text: $name)
                    .accessibilityLabel(Text(language.title("作成するMarkdownのファイル名", "New Markdown File Name",
                                                           "つくる Markdown のふぁいるめい")))
                    .focused($nameIsFocused)
                    .onExitCommand {
                        guard nameIsFocused, !session.hasNativeMarkedText else { return }
                        closeNameField()
                    }
                Button(language.title("作成先を確認…", "Confirm Folder…", "つくるばしょをかくにん…")) {
                    guard session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: name) else { return }
                    closeNameField()
                }
                .disabled(!SelectedFolderCatalog.isValidNewMarkdownName(name))
                Button(language.title("キャンセル", "Cancel", "とりけす"), action: closeNameField)
            }
            .onAppear { nameIsFocused = true }
        } else {
            Button {
                guard session.canRequestFolderCatalog else { return }
                isNaming = true
            } label: {
                Label(language.title("空の原稿を作成…", "Create Empty Manuscript…", "からのげんこうをつくる…"),
                      systemImage: "doc.badge.plus")
            }
            .buttonStyle(.plain)
            .help(language.title(
                "このフォルダに空のMarkdownファイルを作成する",
                "Create an empty Markdown file in this folder.",
                "このふぉるだに、からの Markdown ふぁいるをつくります。"
            ))
        }
    }

    private func closeNameField() {
        nameIsFocused = false
        name = ""
        isNaming = false
    }
}

@MainActor
struct WorkspaceMarkdownPaneState {
    private var captured: (snapshot: WorkspaceSession.MarkdownPreviewSnapshot, revision: WorkspaceSession.MarkdownPreviewRevision)?
    private(set) var needsRefresh = false

    var snapshot: WorkspaceSession.MarkdownPreviewSnapshot? { captured?.snapshot }

    func currentSnapshot(in session: WorkspaceSession) -> WorkspaceSession.MarkdownPreviewSnapshot? {
        guard let captured, session.markdownPreviewRevision == captured.revision else { return nil }
        return captured.snapshot
    }

    mutating func refresh(for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession) {
        guard currentSnapshot(in: session) == nil,
              let snapshot = session.captureManualMarkdownPanePreview(for: revision) else { return }
        captured = (snapshot, revision)
        needsRefresh = false
    }

    func outdatedSnapshotID(in session: WorkspaceSession) -> UUID? {
        currentSnapshot(in: session) == nil ? snapshot?.id : nil
    }

    mutating func removeOutdatedSnapshot(in session: WorkspaceSession) {
        guard outdatedSnapshotID(in: session) != nil else { return }
        captured = nil
        needsRefresh = true
    }
}

struct WorkspaceMarkdownPane: View {
    let session: WorkspaceSession
    @State private var state = WorkspaceMarkdownPaneState()
    @State private var followsEdits = false

    var body: some View {
        let report = session.paneComparisonReport
        let language = report?.language ?? session.savedMenuLanguage
        Group {
            if let report {
                WorkspaceOriginalComparisonPane(report: report, session: session)
                    .id(report.id)
            } else {
                preview(language: language)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.outdatedSnapshotID(in: session)) { state.removeOutdatedSnapshot(in: session) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("右ペイン", "Right Pane", "みぎのぺいん"))
    }

    private func preview(language: WorkspaceMenuLanguage) -> some View {
        let current = state.currentSnapshot(in: session)
        let revision = session.markdownPreviewRevision
        let canOfferAction = revision.map { session.canOfferMarkdownPaneAction(for: $0) } ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(language.title("プレビュー", "Preview", "ぷれびゅー"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if !followsEdits {
                    Button(language.title("更新", "Refresh", "こうしん")) {
                        if let revision { state.refresh(for: revision, in: session) }
                    }
                    .accessibilityLabel(language.title("右のMarkdownプレビューを更新", "Refresh Right Markdown Preview",
                                                       "みぎの Markdown ぷれびゅーをこうしん"))
                    .disabled(current != nil || !canOfferAction)
                }
            }
            Toggle(language.title("編集に追随", "Follow Edits", "へんしゅうにあわせてこうしん"),
                   isOn: Binding(get: { followsEdits }, set: { enabled in
                guard let revision, session.canRenderLiveMarkdownPreview(for: revision) else { return }
                state = WorkspaceMarkdownPaneState()
                followsEdits = enabled
            }))
            .disabled(!canOfferAction)
            .help(language.title(
                "入力が確定し、編集が落ち着いてからプレビューを更新する",
                "Update the preview after input is committed and editing pauses.",
                "にゅうりょくがかくていし、へんしゅうがひとだんらくしてから、ぷれびゅーをこうしんします。"
            ))
            Button(language.title("読書表示で開く…", "Open in Reader…", "どくしょひょうじでひらく…")) {
                if let revision { session.requestMarkdownPreview(fromPane: revision) }
            }
            .disabled(!canOfferAction)
            .help(language.title(
                "選択中の確定原稿を読み取り専用で開き、目次・章・本文検索を使う",
                "Open the selected manuscript’s committed text read-only, with a table of contents, chapters, and text search.",
                "えらんだげんこうのかくていしたほんぶんを、よみとりせんようでひらきます。もくじ・しょう・ほんぶんのけんさくがつかえます。"
            ))
            Button(language.compareOriginal) {
                if let revision { session.requestOriginalComparison(fromPane: revision) }
            }
            .disabled(revision.map { !session.canOfferPaneOriginalComparison(for: $0) } ?? true)
            .help(language.title("原本を選び直し、このペインに行差分を表示する",
                                 "Select the original again to show line differences in this pane.",
                                 "もとのげんこうをえらびなおし、ここにぎょうのちがいをひょうじします。"))
            Divider()
            if followsEdits, let revision = session.markdownPreviewRevision {
                WorkspaceLiveMarkdownPane(revision: revision, session: session, language: language)
                    .id(revision)
            } else if followsEdits {
                Text(language.title("表示する原稿がありません。", "No manuscript to show.", "ひょうじするげんこうがありません。"))
                    .font(.callout).foregroundStyle(.secondary)
            } else if let snapshot = current, let revision {
                if let title = session.markdownPaneTitle(for: revision, language: language) {
                    Text(verbatim: title).font(.callout).lineLimit(1)
                }
                WorkspaceMarkdownPaneBody(snapshot: snapshot, revision: revision, session: session, language: language)
                    .id(snapshot.id)
            } else {
                Text(state.needsRefresh || state.snapshot != nil
                    ? language.title("原稿が変わりました。「更新」で確定原稿を表示します。",
                                     "The manuscript changed. Choose Refresh to preview the committed text.",
                                     "げんこうがかわりました。「こうしん」でかくていしたげんこうをひょうじします。")
                    : language.title("「更新」で選択中の確定原稿を表示します。",
                                     "Choose Refresh to preview the selected manuscript’s committed text.",
                                     "「こうしん」で、えらんだげんこうのかくていしたほんぶんをひょうじします。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("Markdownプレビュー", "Markdown Preview", "Markdownぷれびゅー"))
    }
}

private struct WorkspaceOriginalComparisonPane: View {
    let report: WorkspaceSession.ComparisonReport
    let session: WorkspaceSession
    @State private var mode: Mode = .lines

    private enum Mode: Hashable { case lines, summary }

    var body: some View {
        let language = report.language
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(language.originalComparisonHeading)
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button {
                    session.dismissPaneComparison(report.id)
                } label: {
                    Label(language.title("比較を閉じる", "Close Comparison", "くらべるがめんをとじる"), systemImage: "xmark")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(language.title("比較を閉じてMarkdownプレビューに戻る", "Close the comparison and return to Markdown preview.",
                                     "くらべるがめんをとじて、Markdown のぷれびゅーにもどります。"))
                .disabled(!session.canOfferTabBarActions)
            }
            Text(language.title("比較時点の読み取り専用表示", "Read-only comparison snapshot", "くらべたときのよみとりせんようひょうじ"))
                .font(.caption).foregroundStyle(.secondary)
            if report.comparison.diskStatus == .differentIdentity {
                Label {
                    Text(language.title("選んだファイルは原本と識別情報が異なります。",
                                        "The selected file has a different identity from the original.",
                                        "えらんだふぁいるは、もとのふぁいるとしきべつじょうほうがちがいます。"))
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange).accessibilityHidden(true)
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            }
            Picker(language.title("比較の表示方法", "Comparison View", "くらべかた"), selection: $mode) {
                Text(language.title("行の差分", "Line Diff", "ぎょうのちがい")).tag(Mode.lines)
                Text(language.title("バイト比較", "Bytes", "ばいとのちがい")).tag(Mode.summary)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Divider()
            switch mode {
            case .lines:
                ComparisonLineDiffPane(comparison: report.comparison, compact: true, language: language)
            case .summary:
                ScrollView { OriginalComparisonSummary(comparison: report.comparison, language: language) }
            }
        }
    }
}

@MainActor
struct WorkspaceLiveMarkdownPreview {
    let result: MarkdownPreview.Result

    static func load(for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession) async -> Self? {
        await load(for: revision, in: session, wait: { try await Task.sleep(for: .milliseconds(300)) }, render: { source in
            try await MarkdownPreview.render(source)
        })
    }

    static func load(
        for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession,
        wait: @MainActor () async throws -> Void,
        render: @MainActor (String) async throws -> MarkdownPreview.Result
    ) async -> Self? {
        guard !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return nil }
        let snapshot: WorkspaceSession.MarkdownPreviewSnapshot
        do {
            try await wait()
            guard !Task.isCancelled, let captured = session.captureLiveMarkdownPreview(for: revision) else { return nil }
            snapshot = captured
        } catch {
            return nil
        }
        let result: MarkdownPreview.Result
        do {
            result = try await render(snapshot.source)
        } catch is CancellationError {
            return nil
        } catch {
            result = .unavailable(.parseFailed)
        }
        guard !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return nil }
        return Self(result: result)
    }
}

private struct WorkspaceLiveMarkdownPane: View {
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    @State private var output: WorkspaceLiveMarkdownPreview?

    var body: some View {
        let mayRender = session.canOfferMarkdownPaneAction(for: revision)
        VStack(alignment: .leading, spacing: 8) {
            if let output, session.markdownPreviewRevision == revision {
                if let title = session.markdownPaneTitle(for: revision, language: language) {
                    Text(verbatim: title).font(.callout).lineLimit(1)
                }
                WorkspaceMarkdownResultView(result: output.result, language: language)
            } else {
                Text(language.title("確定した原稿のプレビューを待っています…",
                                    "Waiting to preview the committed text…",
                                    "かくていしたげんこうのぷれびゅーをまっています…"))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: mayRender, priority: .userInitiated) {
            guard mayRender, output == nil,
                  let rendered = await WorkspaceLiveMarkdownPreview.load(for: revision, in: session),
                  !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return }
            output = rendered
        }
    }
}

private struct WorkspaceMarkdownPaneBody: View {
    let snapshot: WorkspaceSession.MarkdownPreviewSnapshot
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    @State private var result: MarkdownPreview.Result?

    var body: some View {
        Group {
            if let result {
                WorkspaceMarkdownResultView(result: result, language: language)
            } else {
                ProgressView(language.title("プレビューを作成しています…", "Preparing preview…", "ぷれびゅーをつくっています…"))
            }
        }
        .task(priority: .userInitiated) {
            do {
                guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
                let rendered = try await MarkdownPreview.render(snapshot.source)
                guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
                result = rendered
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
                result = .unavailable(.parseFailed)
            }
        }
    }
}

private struct WorkspaceMarkdownResultView: View {
    let result: MarkdownPreview.Result
    let language: WorkspaceMenuLanguage

    var body: some View {
        switch result {
        case .rendered(let blocks) where blocks.isEmpty:
            Text(language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
                .foregroundStyle(.secondary)
        case .rendered(let blocks):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks.indices, id: \.self) { index in
                        MarkdownPreviewBlockView(block: blocks[index], language: language)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
        case .unavailable(.inputTooLarge), .unavailable(.tooManyBlocks), .unavailable(.tooComplex):
            Text(language.title(
                "原稿がプレビューの上限を超えています。原文は編集ペインで確認できます。",
                "The manuscript exceeds the preview limits. You can still read the source in the editor.",
                "げんこうがぷれびゅーのじょうげんをこえています。げんぶんはへんしゅうぺいんでかくにんできます。"
            ))
            .foregroundStyle(.secondary)
        case .unavailable(.parseFailed):
            Text(language.title(
                "Markdownを読み取れませんでした。原文は編集ペインで確認できます。",
                "Could not parse the Markdown. You can still read the source in the editor.",
                "Markdownをよみとれませんでした。げんぶんはへんしゅうぺいんでかくにんできます。"
            ))
            .foregroundStyle(.secondary)
        }
    }
}
