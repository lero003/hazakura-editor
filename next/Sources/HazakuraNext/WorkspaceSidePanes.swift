import HazakuraNextCore
import SwiftUI

struct WorkspacePaneLayout {
    static let dividerWidth: CGFloat = 8
    private static let minimumEditorWidth: CGFloat = 360
    private static let twoPaneMinimumWidth: CGFloat = 640
    private static let threePaneMinimumWidth: CGFloat = 800
    private static let documentsBounds: ClosedRange<CGFloat> = 144...320
    private static let previewBounds: ClosedRange<CGFloat> = 220...1200

    let sidebarWidth: CGFloat?
    /// Whether the preview fits regardless of its visibility preference.
    let canShowPreview: Bool
    let previewWidth: CGFloat?
    let editorWidth: CGFloat
    private let documentsMaximum: CGFloat
    private let previewMaximum: CGFloat

    init(width: CGFloat, isFocused: Bool, showsDocuments: Bool = true, showsPreview: Bool = true,
         isPreviewOnly: Bool = false, preferredWidths: [WorkspaceSession.SidePane: CGFloat] = [:]) {
        let width = width.isFinite ? max(0, width) : 0
        let showsDocuments = !isFocused && showsDocuments && width >= Self.twoPaneMinimumWidth
        if isPreviewOnly && !isFocused {
            let documents = showsDocuments
                ? Self.clamp(preferredWidths[.documents] ?? min(256, width * 0.20), to: Self.documentsBounds) : 0
            let dividerSpace = showsDocuments ? Self.dividerWidth : 0
            let extra = max(0, width - dividerSpace - (showsDocuments ? Self.documentsBounds.lowerBound : 0))
            let documentsCapacity = showsDocuments ? Self.documentsBounds.upperBound - Self.documentsBounds.lowerBound : 0
            documentsMaximum = (showsDocuments ? Self.documentsBounds.lowerBound : 0) + min(documentsCapacity, extra)
            previewMaximum = Self.previewBounds.upperBound
            let actualDocuments = min(documents, documentsMaximum)
            sidebarWidth = showsDocuments ? actualDocuments : nil
            canShowPreview = true
            editorWidth = 0
            previewWidth = max(0, width - dividerSpace - actualDocuments)
            return
        }
        // Give the document list priority when both panes are requested. If it
        // is closed, the preview can use the same space as a single side pane.
        let previewMinimum = showsDocuments ? Self.threePaneMinimumWidth : Self.twoPaneMinimumWidth
        canShowPreview = !isFocused && width >= previewMinimum
        let showsPreview = canShowPreview && showsPreview
        let documents = showsDocuments
            ? Self.clamp(preferredWidths[.documents] ?? min(256, width * 0.20), to: Self.documentsBounds) : 0
        let preview = showsPreview
            ? Self.clamp(preferredWidths[.preview] ?? min(480, width * 0.375), to: Self.previewBounds) : 0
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
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool
    @State private var isHovered = false
    @State private var pointerFocused = false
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
        Color.clear
            .frame(width: WorkspacePaneLayout.dividerWidth)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($isDragging) { _, active, _ in active = true }
                    .onChanged { value in
                        pointerFocused = true
                        if dragOrigin == nil { dragOrigin = .active(width: width, workspaceWidth: workspaceWidth) }
                        if abs(value.translation.width) >= 2 {
                            resizeByDragging(value.translation.width)
                        }
                    }
                    .onEnded { value in
                        if abs(value.translation.width) >= 2 { resizeByDragging(value.translation.width) }
                        dragOrigin = nil
                    }
            )
            .onChange(of: isDragging) { if !isDragging { dragOrigin = nil } }
            .onHover { isHovered = $0 }
            .focusable(interactions: .edit)
            .focused($isFocused)
            .focusEffectDisabled()
            .onChange(of: isFocused) { _, focused in
                if !focused { pointerFocused = false }
            }
            .overlay {
                if isDragging || isHovered {
                    Capsule()
                        .fill(isDragging ? theme.accent : theme.borderStrong)
                        .frame(width: 3, height: 36)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isDragging || isHovered)
                }
                if isFocused && !pointerFocused {
                    Circle().fill(theme.accentStrong).frame(width: 6, height: 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                pointerFocused = false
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
            .workspaceControlDisabled(!session.canOfferTabBarActions)
    }

    private func adjustWidth(by delta: CGFloat) {
        guard let current = session.workspacePaneLayout(width: workspaceWidth).width(for: pane) else { return }
        session.resizeSidePane(pane, to: current + delta, workspaceWidth: workspaceWidth)
    }

    private func resizeByDragging(_ offset: CGFloat) {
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
    let points: CGFloat
    @Environment(\.hazakuraTheme) private var theme
    @State private var filterText = ""
    @FocusState private var filterFocused: Bool

    var body: some View {
        let language = session.savedMenuLanguage
        let workspaceTitle = language.title("ワークスペース", "Workspace", "わーくすぺーす")
        VStack(alignment: .leading, spacing: 0) {
            workspaceHeader(title: workspaceTitle, language: language)

            if let catalog = session.sidebarFolderCatalog?.catalog,
               catalog.entries.count + catalog.subfolders.count > 512 {
                // Native list reuse keeps the last row reachable after dragging the scroll thumb
                // across thousands of files, including rows with inline rename controls.
                List {
                    documentRows(language: language)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 1.5, leading: 8, bottom: 1.5, trailing: 8))
                        .listRowBackground(Color.clear)
                }
                .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 64) }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        documentRows(language: language)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 76)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(.system(size: points))
        .background(theme.navigation.opacity(0.07))
        .background(alignment: .bottom) {
            WorkspaceThemeIllustration(choice: session.paletteChoice,
                                       animate: session.writingOptions.themeAnimation && session.markdownPreview == nil)
                .frame(height: 168)
        }
        .clipped()
        .onChange(of: session.sidebarFolderCatalog?.id) { _, _ in
            filterText = ""
        }
        .workspaceControlDisabled(!session.canOfferTabBarActions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(workspaceTitle))
        .task(id: [session.sidebarFolderCatalog?.id, session.workspaceDocumentsPresentationID]) {
            guard let id = session.sidebarFolderCatalog?.id, let presentation = session.workspaceDocumentsPresentationID,
                  session.canReuseSidebarFolderAccess else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                await session.refreshVisibleSidebarIfChanged(reportID: id, presentationID: presentation)
            }
        }
    }

    @ViewBuilder
    private func workspaceHeader(title: String, language: WorkspaceMenuLanguage) -> some View {
        if session.sidebarFolderCatalog == nil {
            VStack(alignment: .leading, spacing: 8) {
                HazakuraSectionLabel(title: title, points: points - 1)
                Button {
                    session.requestFolderCatalog(in: .sidebar)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: points - 2))
                            .foregroundStyle(theme.mutedText)
                            .accessibilityHidden(true)
                        Text(language.title("フォルダを選ぶ…", "Choose Folder…", "ふぉるだをえらぶ…"))
                            .font(.system(size: points - 1))
                            .lineLimit(1)
                        Spacer(minLength: 3)
                    }
                    .foregroundStyle(theme.text)
                    .padding(.horizontal, 9)
                    .frame(minHeight: max(28, points + 14))
                    .workspaceToolSurface(radius: 10)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(language.title(
                    "選んだフォルダの直下の項目名を表示する。ファイルの内容は開くときに確認します。",
                    "List items directly in the selected folder. File contents are checked when you open a file.",
                    "えらんだふぉるだのすぐしたにあるなまえをひょうじします。ふぁいるのないようは、ひらくときにたしかめます。"
                ))
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
        } else {
            HStack(spacing: 6) {
                HazakuraSectionLabel(title: title, points: points - 1)
                Spacer(minLength: 4)
                HazakuraIconButton(
                    systemImage: "magnifyingglass",
                    label: language.quickOpenTitle,
                    help: language.title("原稿を名前で素早く開く (⌘P)", "Quick Open manuscript (⌘P)", "げんこうをなまえでひらく (⌘P)"),
                    isDisabled: !session.canRequestQuickOpen
                ) {
                    session.requestQuickOpen()
                }
                HazakuraIconButton(
                    systemImage: "folder",
                    label: language.title("フォルダを変更…", "Switch Folder…", "ふぉるだをかえる…"),
                    help: language.title("別のワークスペースフォルダを選ぶ…", "Choose another workspace folder…", "べつのわーくすぺーすふぉるだをえらぶ…")
                ) {
                    session.requestFolderCatalog(in: .sidebar)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder private func documentRows(language: WorkspaceMenuLanguage) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { session.openDocumentsExpanded },
                                            set: { session.setOpenDocumentsExpanded($0) })) {
            if session.tabs.tabs.isEmpty {
                Text(language.title("原稿がありません", "No Open Manuscripts", "げんこうがありません"))
                    .font(.system(size: points - 1))
                    .foregroundStyle(theme.faintText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
            }
            ForEach(session.tabs.tabs) { tab in
                documentButton(for: tab, language: language)
            }
        } label: {
            HStack(spacing: 6) {
                HazakuraSectionLabel(title: language.title("開いている原稿", "Open Manuscripts", "ひらいているげんこう"), points: points - 1)
                Text("\(session.tabs.tabs.count)")
                    .font(.system(size: max(10, points - 2.5), weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(theme.accentSoft.opacity(0.6), in: .capsule)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .padding(.horizontal, 5)
        .padding(.top, 6)

        if let report = session.sidebarFolderCatalog {
            let trimmedQuery = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
            let filteredSubfolders = trimmedQuery.isEmpty
                ? report.catalog.subfolders
                : report.catalog.subfolders.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }
            let filteredEntries = trimmedQuery.isEmpty
                ? report.catalog.entries
                : report.catalog.entries.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }

            folderHeader(report, language: language)
                .padding(.top, 12)
            if report.catalog.entries.count + report.catalog.subfolders.count >= 6 || !filterText.isEmpty {
                sidebarFilterBar(language: language)
            }
            if !session.canReuseSidebarFolderAccess {
                Button(language.title("一覧を更新…", "Refresh List…", "いちらんをこうしん…")) {
                    session.requestSidebarRefresh(reportID: report.id)
                }
                .buttonStyle(.borderless)
                .help(folderRefreshHint(language: language))
            }
            if session.sidebarFolderDepthLimitReached && !report.catalog.subfolders.isEmpty {
                Text(language.title(
                    "ここより深い階層を見るには、フォルダを選び直してください。",
                    "To go deeper, choose a folder again.",
                    "これよりふかいばしょをみるには、ふぉるだをえらびなおしてください。"
                ))
                .font(.system(size: points - 2))
                .foregroundStyle(theme.faintText)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(filteredSubfolders) { child in
                subfolderButton(child, reportID: report.id, language: language)
            }
            if report.catalog.entries.isEmpty && report.catalog.subfolders.isEmpty {
                Text(language.title(
                    "直下に原稿や子フォルダの候補がありません。",
                    "No eligible manuscripts or subfolders directly in this folder.",
                    "このふぉるだのすぐしたに、げんこうやこふぉるだのこうほがありません。"
                ))
                .font(.system(size: points - 2))
                .foregroundStyle(theme.faintText)
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .fixedSize(horizontal: false, vertical: true)
            } else if !trimmedQuery.isEmpty && filteredEntries.isEmpty && filteredSubfolders.isEmpty {
                Text(language.title("一致する項目がありません", "No matching items", "みつかりませんでした"))
                    .font(.system(size: points - 2))
                    .foregroundStyle(theme.faintText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
            }
            if let presentationID = session.workspaceDocumentsPresentationID {
                ForEach(filteredEntries) { entry in
                    let row = folderEntryButton(entry, reportID: report.id, presentationID: presentationID, language: language)
                        .contextMenu {
                            CopyFilePathAction(path: session.sidebarPath(named: entry.name, reportID: report.id), language: language)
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

    private func sidebarFilterBar(language: WorkspaceMenuLanguage) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: max(10, points - 3)))
                .foregroundStyle(filterFocused ? theme.accent : theme.faintText)
                .accessibilityHidden(true)
            TextField(
                language.title("絞り込み…", "Filter…", "しぼりこみ…"),
                text: $filterText
            )
            .textFieldStyle(.plain)
            .focused($filterFocused)
            .font(.system(size: max(11, points - 1.5)))
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: max(11, points - 2)))
                        .foregroundStyle(theme.faintText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(language.title("絞り込みをクリア", "Clear filter", "しぼりこみをけす"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(theme.surface.opacity(filterFocused ? 0.85 : 0.6), in: .rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(filterFocused ? theme.accent.opacity(0.75) : theme.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
    }

    private func folderHeader(_ report: WorkspaceSession.FolderCatalogReport, language: WorkspaceMenuLanguage) -> some View {
        let folderLabel = language.folderLabel(for: report.catalog.folderName)
        return HStack(alignment: .firstTextBaseline) {
            if session.canReturnToSidebarParent {
                let back = language.title("親フォルダに戻る", "Back to Parent Folder", "おやのふぉるだにもどる")
                HazakuraIconButton(systemImage: "chevron.backward", label: back, help: back) {
                    session.returnToSidebarParent(from: report.id)
                }
            }
            FolderHeading(session: session, reportID: report.id, presentationID: session.workspaceDocumentsPresentationID,
                          title: folderLabel, points: points)
                .id([report.id, session.workspaceDocumentsPresentationID])
            Spacer(minLength: 4)
            if session.canReuseSidebarFolderAccess {
                HazakuraIconButton(systemImage: "arrow.clockwise",
                                   label: language.title("一覧を再読み込み", "Reload List", "いちらんをよみなおす"),
                                   help: language.title("このフォルダの一覧は自動更新されます。クリックして今すぐ再読み込みします。",
                                                        "This folder updates automatically. Click to reload now.",
                                                        "いちらんはじどうでかわります。くりっくするといまよみなおします。")) {
                    session.requestSidebarRefresh(reportID: report.id)
                }
            }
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
        SidebarHoverContainer(isSelected: false, hoverColor: theme.hover, selectedColor: .clear) {
            Button {
                session.requestSidebarSubfolder(reportID: reportID, childID: child.id)
            } label: {
                Label {
                    Text(verbatim: child.name).lineLimit(1).truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder").foregroundStyle(theme.mutedText).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: max(26, points + 10))
                .padding(.horizontal, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .contextMenu { CopyFilePathAction(path: session.sidebarPath(named: child.name, reportID: reportID), language: language) }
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
        let isImage = LocalImagePreview.supportsDocument(named: entry.name)
        let entryPath = session.sidebarPath(named: entry.name, reportID: reportID)
        let isAlreadyOpen = entryPath != nil && session.tabs.tabs.contains { session.fullPath(for: $0.id) == entryPath }
        return SidebarHoverContainer(isSelected: false, hoverColor: theme.hover, selectedColor: .clear) {
            Button {
                session.prepareSidebarFolderEntry(reportID: reportID, presentationID: presentationID, entryID: entry.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: Self.sidebarIconName(for: entry.name, isImage: isImage))
                        .font(.system(size: points * 0.84, weight: .regular))
                        .foregroundStyle(isAlreadyOpen ? theme.accent : theme.faintText)
                        .accessibilityHidden(true)
                    Text(verbatim: entry.name)
                        .font(.system(size: points, weight: isAlreadyOpen ? .medium : .regular))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if isAlreadyOpen {
                        Circle()
                            .fill(theme.accent.opacity(0.75))
                            .frame(width: 4.5, height: 4.5)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: max(26, points + 10))
                .padding(.horizontal, 7)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .help(entry.name)
        .accessibilityHint(Text(folderEntryHint(isImage: isImage, language: language)))
        .workspaceControlDisabled(!session.canOfferSidebarFolderEntry(entry))
    }

    private static func sidebarIconName(for filename: String, isImage: Bool) -> String {
        if isImage { return "photo" }
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdx": return "doc.richtext"
        case "html", "htm", "css", "scss", "less", "js", "mjs", "cjs", "jsx",
             "ts", "mts", "cts", "tsx", "swift", "rs", "py", "rb", "go",
             "sh", "zsh", "bash", "sql", "c", "h", "cpp", "cc", "hpp", "java", "kt", "kts":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "jsonc", "yaml", "yml", "toml", "xml":
            return "curlybraces"
        default:
            return "doc.text"
        }
    }

    private func folderEntryHint(isImage: Bool, language: WorkspaceMenuLanguage) -> String {
        let open: String
        if isImage {
            open = language.title("画像をプレビューします。", "Previews the image.", "がぞうをぷれびゅーします。")
        } else if session.supportsEditableOriginals {
            open = language.title("対応するテキストを編集用に開きます。", "Opens supported text for editing.",
                             "よめるてきすとをへんしゅうようにひらきます。")
        } else {
            open = language.title("対応するテキストを読み取り専用で開きます。", "Opens supported text read-only.",
                             "よめるてきすとをよみとりせんようでひらきます。")
        }
        guard !session.canReuseSidebarFolderAccess else { return open }
        return language.title("同じフォルダを選び直してください。", "Choose the same folder again. ",
                              "おなじふぉるだをえらびなおしてください。") + open
    }

    private func documentButton(for tab: ScratchTabs.Tab, language: WorkspaceMenuLanguage) -> some View {
        let selected = session.tabs.selectedID == tab.id
        let title = session.tabDisplayTitle(for: tab, in: language)
        return SidebarHoverContainer(isSelected: selected, hoverColor: theme.hover, selectedColor: theme.accentSoft) {
            Button {
                session.selectTab(tab.id)
            } label: {
                HStack(spacing: 6) {
                    if tab.isReadOnly {
                        Image(systemName: "lock")
                            .foregroundStyle(theme.mutedText)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: title)
                        .font(.system(size: points, weight: selected ? .medium : .regular))
                        .foregroundStyle(theme.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if tab.isDirty {
                        Circle()
                            .fill(theme.accent)
                            .frame(width: 4.5, height: 4.5)
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(minHeight: max(28, points + 11))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .overlay(alignment: .leading) {
            if selected {
                Capsule()
                    .fill(theme.accent)
                    .frame(width: 2.5)
                    .padding(.vertical, 5)
                    .padding(.leading, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contextMenu { CopyFilePathAction(path: session.fullPath(for: tab.id), language: language) }
        .help(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityLabel(Text(verbatim: WorkspaceSession.tabAccessibilityLabel(for: tab, title: title, in: language)))
    }
}

private struct SidebarHoverContainer<Content: View>: View {
    let isSelected: Bool
    let hoverColor: Color
    let selectedColor: Color
    @ViewBuilder let content: () -> Content
    @State private var isHovered = false

    var body: some View {
        content()
            .background(
                isSelected ? selectedColor : (isHovered ? hoverColor : .clear),
                in: .rect(cornerRadius: 7)
            )
            .onHover { isHovered = $0 }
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
    @State private var rowIsHovered = false
    @FocusState private var renameIsFocused: Bool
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
                        .opacity(rowIsHovered || renameIsFocused || newName != nil ? 1 : 0)
                        .frame(width: 22, height: 24)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .focused($renameIsFocused)
                .accessibilityLabel(Text(language.title("「\(entry.name)」の名前を変更", "Rename “\(entry.name)”",
                                                        "「\(entry.name)」のなまえをかえる")))
                .help(title)
                .workspaceControlDisabled(!available || newName != nil)
            }
            .contentShape(.rect)
            .onHover { rowIsHovered = $0 }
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

private struct FolderHeading: View {
    let session: WorkspaceSession
    let reportID: UUID
    let presentationID: UUID?
    let title: String
    let points: CGFloat
    @Environment(\.hazakuraTheme) private var theme
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        let language = session.savedMenuLanguage
        let create = language.title("このフォルダに新規原稿…", "New Manuscript in Folder…", "このふぉるだにしんきげんこう…")
        Text(verbatim: title)
            .font(.system(size: points, weight: .medium))
            .foregroundStyle(theme.mutedText)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityAddTraits(.isHeader)
            .help(title)
            .contextMenu {
                Menu("OKF v0.2") {
                    ForEach(OKFAction.allCases, id: \.self) { action in
                        Button(action.title(language)) { session.requestOKF(action) }
                    }
                }.disabled(!session.canRequestOKF)
                Button(create) {
                    name = ""
                    isNaming = true
                }
                .disabled(presentationID == nil || !session.canRequestFolderCatalog)
            }
            .alert(create, isPresented: $isNaming) {
                TextField(language.title("ファイル名（例：原稿.md）", "Filename (e.g. draft.md)", "ふぁいるめい（れい：げんこう.md）"), text: $name)
                Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) {}
                Button(language.title("作成先を確認…", "Confirm Folder…", "つくるばしょをかくにん…")) {
                    if let presentationID {
                        _ = session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: name)
                    }
                }
                .disabled(!SelectedFolderCatalog.isValidNewMarkdownName(name))
            }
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
    @Environment(\.hazakuraTheme) private var theme
    let previewTextSize: CGFloat
    @State private var state = WorkspaceMarkdownPaneState()
    private var followsEdits: Bool { session.writingOptions.livePreview }
    @State private var readerPosition: WorkspaceSession.MarkdownPaneReadingPosition?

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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(theme.paper)
        .onChange(of: followsEdits) {
            session.discardWorkspaceImage()
            refreshInitialPreviewIfNeeded()
        }
        .onChange(of: state.outdatedSnapshotID(in: session)) { state.removeOutdatedSnapshot(in: session) }
        .onChange(of: report?.id) { _, id in
            if id != nil { readerPosition = nil }
        }
        .onChange(of: session.tabs.selectedID) { _, selectedID in
            if readerPosition?.revision.documentID != selectedID { readerPosition = nil }
        }
        // Show the selected manuscript as soon as the pane can render it. Live following
        // remains an explicit choice; this only fills the first/selected-document view.
        .task(id: session.tabs.selectedID) {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            refreshInitialPreviewIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { note in
            if note.object as? NSWindow === session.window { refreshInitialPreviewIfNeeded() }
        }
        .onChange(of: session.canOfferTabBarActions) { _, isAvailable in
            if isAvailable { refreshInitialPreviewIfNeeded() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("右ペイン", "Right Pane", "みぎのぺいん"))
    }

    private func preview(language: WorkspaceMenuLanguage) -> some View {
        let current = state.currentSnapshot(in: session)
        let revision = session.markdownPreviewRevision
        let canOfferAction = revision.map { session.canOfferMarkdownPaneAction(for: $0) } ?? false
        let documentTitle = session.tabs.selectedTab.map { WorkspaceSession.title(for: $0, language: language) }
        let isHTML = session.tabs.selectedTab.flatMap {
            let name = $0.originalSaveBaseline?.name ?? $0.selectedFile?.name ?? $0.copyOrigin?.name
            return name.map { ["html", "htm"].contains(($0 as NSString).pathExtension.lowercased()) }
        } == true
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 6) {
                Text(language.title("プレビュー", "Preview", "ぷれびゅー"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityValue(Text(verbatim: documentTitle ?? ""))
                    .help(Text(verbatim: documentTitle ?? ""))
                if isHTML {
                    Text("HTML")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(theme.accentStrong)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(theme.accentSoft.opacity(0.75), in: .capsule)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 4)
                if !followsEdits {
                    HazakuraIconButton(systemImage: "arrow.clockwise", label: language.title("更新", "Refresh", "こうしん"),
                                       help: language.title("選択中の確定原稿を表示します", "Show the selected manuscript’s committed text.",
                                                            "えらんだげんこうのかくていしたほんぶんをひょうじします。"),
                                       isDisabled: current != nil || !canOfferAction) {
                        if let revision { state.refresh(for: revision, in: session) }
                    }
                }
                HazakuraIconButton(systemImage: "arrow.left.arrow.right",
                                   label: language.compareOriginal,
                                   help: language.title("原本と手元の本文の行差分を、このペインに表示します",
                                                        "Show line differences between the original and your draft here.",
                                                        "もとのげんこうとてもとのほんぶんのぎょうのちがいを、ここにひょうじします。"),
                                   isDisabled: revision.map { !session.canOfferPaneOriginalComparison(for: $0) } ?? true) {
                    if let revision { session.requestOriginalComparison(fromPane: revision) }
                }
                HazakuraToolbarButton(title: language.title("読書", "Reader", "どくしょ"), systemImage: "book",
                                   isDisabled: !canOfferAction) {
                    if let revision { session.requestMarkdownPreview(fromPane: revision, position: readerPosition) }
                }
                .help(language.openInReaderTitle)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)

            Divider().opacity(0.5)

            if followsEdits, let revision = session.markdownPreviewRevision {
                WorkspaceLiveMarkdownPane(revision: revision, session: session, language: language,
                                          textSize: previewTextSize,
                                          preservesSoftBreaks: session.writingOptions.previewSoftBreaks,
                                          readerPosition: $readerPosition)
                    .id(WorkspaceLiveMarkdownPreview.presentationID(for: revision))
            } else if followsEdits {
                previewPlaceholder(language: language, text: language.title(
                    "表示する原稿がありません。", "No manuscript to show.", "ひょうじするげんこうがありません。"
                ), canRefresh: false)
            } else if let snapshot = current, let revision {
                WorkspaceMarkdownPaneBody(snapshot: snapshot, revision: revision, session: session, language: language,
                                          textSize: previewTextSize,
                                          preservesSoftBreaks: session.writingOptions.previewSoftBreaks,
                                          readerPosition: $readerPosition)
                    .id(snapshot.id)
            } else {
                let emptyText = state.needsRefresh || state.snapshot != nil
                    ? language.title("原稿が変わりました。「更新」で確定原稿を表示します。",
                                     "The manuscript changed. Choose Refresh to preview the committed text.",
                                     "げんこうがかわりました。「こうしん」でかくていしたげんこうをひょうじします。")
                    : language.title("「更新」で選択中の確定原稿を表示します。",
                                     "Choose Refresh to preview the selected manuscript’s committed text.",
                                     "「こうしん」で、えらんだげんこうのかくていしたほんぶんをひょうじします。")
                previewPlaceholder(language: language, text: emptyText, canRefresh: canOfferAction)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("Markdownプレビュー", "Markdown Preview", "Markdownぷれびゅー"))
    }

    private func refreshInitialPreviewIfNeeded() {
        guard !followsEdits, session.paneComparisonReport == nil,
              let revision = session.markdownPreviewRevision,
              state.currentSnapshot(in: session) == nil,
              session.canOfferMarkdownPaneAction(for: revision) else { return }
        state.refresh(for: revision, in: session)
    }

    private func previewPlaceholder(language: WorkspaceMenuLanguage, text: String, canRefresh: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.text")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(theme.faintText)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
                .fixedSize(horizontal: false, vertical: true)
            if canRefresh, let revision = session.markdownPreviewRevision {
                HazakuraToolbarButton(title: language.title("更新", "Refresh", "こうしん"), systemImage: "arrow.clockwise") {
                    state.refresh(for: revision, in: session)
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.paper)
        .accessibilityElement(children: .contain)
    }
}

private struct WorkspaceOriginalComparisonPane: View {
    let report: WorkspaceSession.ComparisonReport
    let session: WorkspaceSession
    @Environment(\.hazakuraTheme) private var theme
    @State private var mode: Mode = .lines

    private enum Mode: Hashable { case lines, summary }

    var body: some View {
        let language = report.language
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(language.originalComparisonHeading)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Text(language.title("比較時点の読み取り専用表示", "Read-only comparison snapshot",
                                        "くらべたときのよみとりせんようひょうじ"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.faintText)
                }
                Spacer(minLength: 4)
                HazakuraIconButton(systemImage: "xmark", label: language.title("比較を閉じる", "Close Comparison",
                                                                                "くらべるがめんをとじる"),
                                   help: language.title("比較を閉じてMarkdownプレビューに戻る",
                                                        "Close the comparison and return to Markdown preview.",
                                                        "くらべるがめんをとじて、Markdown のぷれびゅーにもどります。"),
                                   isDisabled: !session.canOfferTabBarActions) {
                    session.dismissPaneComparison(report.id)
                }
            }
            if report.comparison.diskStatus == .differentIdentity {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.warning)
                        .accessibilityHidden(true)
                    Text(language.title("選んだファイルは原本と識別情報が異なります。",
                                        "The selected file has a different identity from the original.",
                                        "えらんだふぁいるは、もとのふぁいるとしきべつじょうほうがちがいます。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Picker(language.title("比較の表示方法", "Comparison View", "くらべかた"), selection: $mode) {
                Text(language.title("行の差分", "Line Diff", "ぎょうのちがい")).tag(Mode.lines)
                Text(language.title("バイト比較", "Bytes", "ばいとのちがい")).tag(Mode.summary)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Rectangle().fill(theme.border).frame(height: 1)
            switch mode {
            case .lines:
                ComparisonLineDiffPane(comparison: report.comparison, compact: true,
                                       initialPair: report.initialPaneDiffPair, language: language)
            case .summary:
                ScrollView { OriginalComparisonSummary(comparison: report.comparison, language: language) }
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private extension WorkspaceSession.MarkdownPreviewSnapshot {
    func renderForPane(preservesSoftBreaks: Bool) async throws -> MarkdownPreview.Result {
        try await MarkdownPreview.renderForWorkspacePreview(
            source, isHTMLDocument: isHTMLDocument,
            preservesSoftBreaks: preservesSoftBreaks, includesLinkDestinations: true
        )
    }
}

@MainActor
struct WorkspaceLiveMarkdownPreview {
    struct PresentationID: Hashable {
        let pane: UUID
        let document: UUID
    }

    let revision: WorkspaceSession.MarkdownPreviewRevision
    let preservesSoftBreaks: Bool
    var isHTMLDocument: Bool = false
    let result: MarkdownPreview.Result

    static func presentationID(for revision: WorkspaceSession.MarkdownPreviewRevision) -> PresentationID {
        PresentationID(pane: revision.presentationID, document: revision.documentID)
    }

    static func load(for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession,
                     preservesSoftBreaks: Bool = false) async -> Self? {
        await load(for: revision, in: session, preservesSoftBreaks: preservesSoftBreaks,
                   wait: { try await Task.sleep(for: .milliseconds(300)) })
    }

    static func load(
        for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession,
        preservesSoftBreaks: Bool = false,
        wait: @MainActor () async throws -> Void,
        render: (@MainActor (String) async throws -> MarkdownPreview.Result)? = nil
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
            if let render { result = try await render(snapshot.source) }
            else { result = try await snapshot.renderForPane(preservesSoftBreaks: preservesSoftBreaks) }
        } catch is CancellationError {
            return nil
        } catch {
            result = .unavailable(.parseFailed)
        }
        guard !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return nil }
        return Self(revision: revision, preservesSoftBreaks: preservesSoftBreaks, isHTMLDocument: snapshot.isHTMLDocument, result: result)
    }
}

private struct WorkspaceLiveMarkdownPane: View {
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    let preservesSoftBreaks: Bool
    @Binding var readerPosition: WorkspaceSession.MarkdownPaneReadingPosition?
    @Environment(\.hazakuraTheme) private var theme
    @State private var output: WorkspaceLiveMarkdownPreview?

    private struct RenderKey: Equatable {
        let revision: WorkspaceSession.MarkdownPreviewRevision
        let mayRender: Bool
        let preservesSoftBreaks: Bool
    }

    var body: some View {
        let mayRender = session.canOfferMarkdownPaneAction(for: revision)
        let isCurrent = output?.revision == revision && session.markdownPreviewRevision == revision
        ZStack {
            if let output {
                // Keep the last typeset page visible while its replacement is prepared.
                WorkspaceMarkdownResultView(result: output.result, revision: output.revision, session: session,
                                            language: language, textSize: textSize, isHTMLDocument: output.isHTMLDocument,
                                            readerPosition: $readerPosition)
                    .allowsHitTesting(isCurrent)
                    .accessibilityHidden(!isCurrent)
            }
            if output == nil {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(language.title("確定した原稿のプレビューを待っています…",
                                        "Waiting to preview the committed text…",
                                        "かくていしたげんこうのぷれびゅーをまっています…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.faintText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: RenderKey(revision: revision, mayRender: mayRender, preservesSoftBreaks: preservesSoftBreaks), priority: .userInitiated) {
            guard mayRender, output?.revision != revision || output?.preservesSoftBreaks != preservesSoftBreaks else { return }
            // A marked-text composition or a temporary AppKit lock can clear between the
            // view update and the load. Retry a few times instead of leaving the pane
            // waiting until some unrelated state changes.
            for attempt in 0..<3 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .milliseconds(200 * attempt)) } catch { return }
                }
                guard !Task.isCancelled, output?.revision != revision || output?.preservesSoftBreaks != preservesSoftBreaks,
                      session.canRenderLiveMarkdownPreview(for: revision) else { continue }
                if let rendered = await WorkspaceLiveMarkdownPreview.load(for: revision, in: session, preservesSoftBreaks: preservesSoftBreaks) {
                    guard !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return }
                    output = rendered
                    return
                }
            }
        }
    }
}

private struct WorkspaceMarkdownPaneBody: View {
    let snapshot: WorkspaceSession.MarkdownPreviewSnapshot
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    let preservesSoftBreaks: Bool
    @Binding var readerPosition: WorkspaceSession.MarkdownPaneReadingPosition?
    @State private var result: MarkdownPreview.Result?

    var body: some View {
        Group {
            if let result {
                WorkspaceMarkdownResultView(result: result, revision: revision, session: session,
                                            language: language, textSize: textSize, isHTMLDocument: snapshot.isHTMLDocument,
                                            readerPosition: $readerPosition)
            } else {
                ProgressView(language.title("プレビューを作成しています…", "Preparing preview…", "ぷれびゅーをつくっています…"))
            }
        }
        .task(id: preservesSoftBreaks, priority: .userInitiated) {
            do {
                guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
                let rendered = try await snapshot.renderForPane(preservesSoftBreaks: preservesSoftBreaks)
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

private extension WorkspaceMenuLanguage {
    var openInReaderTitle: String {
        title("読書表示で開く", "Open in Reader", "どくしょひょうじでひらく")
    }
}

private extension MarkdownPreview.Block {
    var nativePaneTable: MarkdownPreview.Table? {
        isHiddenInWorkspacePane || paneHTML != nil ? nil : table
    }
}

private struct WorkspaceMarkdownResultView: View {
    let result: MarkdownPreview.Result
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    var isHTMLDocument: Bool = false
    @Binding var readerPosition: WorkspaceSession.MarkdownPaneReadingPosition?
    @Environment(\.hazakuraTheme) private var theme
    @State private var visibleBlock: Int?

    var body: some View {
        switch result {
        case .rendered(let blocks) where blocks.isEmpty:
            previewMessage(language.title("表示する本文がありません。", "There is no text to display.",
                                          "ひょうじするほんぶんがありません。"),
                           symbol: "doc.text")
        case .rendered(let blocks) where isHTMLDocument && blocks.count == 1:
            if let html = blocks[0].paneHTML {
                WorkspaceHTMLFragmentView(fragment: html, revision: revision, session: session,
                                          points: textSize, isFullDocument: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                previewMessage(language.title("表示する本文がありません。", "There is no text to display.",
                                              "ひょうじするほんぶんがありません。"),
                               symbol: "doc.text")
            }
        case .rendered(let blocks):
            GeometryReader { geometry in
                let largestTable = blocks.lazy.compactMap(\.nativePaneTable).map(\.rows.count).max() ?? 0
                let hasTallTable = largestTable > 64
                let columnWidth = min(740, max(1, geometry.size.width - 52))
                let horizontalInset = max(26, (geometry.size.width - columnWidth) / 2)
                let tableViewport = max(1, geometry.size.width - 2 * horizontalInset)
                // Only very tall tables rely on the outer scroll view for horizontal scrolling
                // so normal tables stay self-contained without shifting surrounding prose.
                ScrollView(hasTallTable ? [.horizontal, .vertical] : .vertical) {
                    Group {
                        if largestTable > 32 {
                            // The table itself loads rows lazily. Measure the surrounding
                            // blocks so jumping to the bottom lands on the last paragraph.
                            VStack(alignment: .leading, spacing: 0) {
                                blockRows(blocks, columnWidth: columnWidth, tableViewport: tableViewport)
                            }
                            .scrollTargetLayout()
                        } else {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                blockRows(blocks, columnWidth: columnWidth, tableViewport: tableViewport)
                            }
                            .scrollTargetLayout()
                        }
                    }
                    .padding(.horizontal, horizontalInset)
                    .padding(.top, 26)
                    .padding(.bottom, 48)
                    .textSelection(.enabled)
                }
                // Reader only needs to know what is visible. A two-way scroll position
                // can keep requesting layout when an edit moves the tracked block.
                // Even a small visible slice counts for a table taller than the viewport.
                .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.001) { visible in
                    visibleBlock = visible.min()
                }
                .onChange(of: readingPosition(in: blocks.indices), initial: true) { _, position in
                    guard session.markdownPreviewRevision == revision, session.paneComparisonReport == nil else { return }
                    readerPosition = position
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if session.hasWorkspaceFigureForExport(for: revision) {
                    VStack(alignment: .leading, spacing: 5) {
                        figureExportButton(.html)
                        figureExportButton(.pdf)
                        figureExportButton(.epub)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.paper)
                    .overlay(alignment: .top) { Rectangle().fill(theme.border).frame(height: 1) }
                }
            }
        case .unavailable(.inputTooLarge), .unavailable(.tooManyBlocks), .unavailable(.tooComplex):
            previewMessage(language.title(
                "このペインのプレビュー上限を超えています。原文は編集ペインでも確認できます。",
                "This manuscript exceeds the side preview limit. You can still read the source in the editor.",
                "このぺいんのぷれびゅーのじょうげんをこえています。げんぶんはへんしゅうぺいんでもかくにんできます。"
            ), symbol: "exclamationmark.triangle", offersReader: true)
        case .unavailable(.parseFailed):
            previewMessage(language.title(
                "Markdownを読み取れませんでした。原文は編集ペインで確認できます。",
                "Could not parse the Markdown. You can still read the source in the editor.",
                "Markdownをよみとれませんでした。げんぶんはへんしゅうぺいんでかくにんできます。"
            ), symbol: "exclamationmark.triangle")
        }
    }

    private func blockRows(_ blocks: [MarkdownPreview.Block], columnWidth: CGFloat, tableViewport: CGFloat) -> some View {
        let visibleIndices = blocks.indices.filter { !blocks[$0].isHiddenInWorkspacePane }
        return ForEach(Array(visibleIndices.enumerated()), id: \.element) { offset, index in
            let previous = offset > 0 ? blocks[visibleIndices[offset - 1]] : nil
            let block = blocks[index]
            let isTable = block.nativePaneTable != nil
            let isTallTable = (block.nativePaneTable?.rows.count ?? 0) > 64
            WorkspaceMarkdownBlockRow(block: block, blockIndex: index, revision: revision,
                                      session: session, language: language, textSize: textSize,
                                      width: isTable ? tableViewport : columnWidth)
                .frame(width: isTallTable ? nil : columnWidth, alignment: .leading)
                .padding(.top, MarkdownPreviewBlockSpacing.topSpacing(before: block, previous: previous))
        }
    }

    private func readingPosition(in indices: Range<Int>) -> WorkspaceSession.MarkdownPaneReadingPosition? {
        // At the top (or before layout), preserve the Reader's existing resume point.
        guard let visibleBlock, visibleBlock > 0, indices.contains(visibleBlock) else { return nil }
        return .init(revision: revision, blockIndex: visibleBlock)
    }

    private func figureExportButton(_ format: WorkspaceSession.ExportFormat) -> some View {
        Button {
            session.requestWorkspaceFigureExport(format, for: revision)
        } label: {
            Text(language.title("図版を含めて\(format.name)を書き出す…", "Export \(format.name) with Figure…",
                                "ずはんをふくめて\(format.name)をかきだす…"))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!session.canExportWorkspaceFigure(for: revision))
    }

    private func previewMessage(_ text: String, symbol: String, offersReader: Bool = false) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(theme.faintText)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
                .fixedSize(horizontal: false, vertical: true)
            if offersReader {
                Button(language.openInReaderTitle) {
                    session.requestMarkdownPreview(fromPane: revision)
                }
                .buttonStyle(.bordered)
                .workspaceControlDisabled(!session.canOfferMarkdownPaneAction(for: revision))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

private struct WorkspaceMarkdownBlockRow: View {
    let block: MarkdownPreview.Block
    let blockIndex: Int
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    let width: CGFloat

    var body: some View {
        let fallback = MarkdownPreviewBlockView(block: block, panePoints: textSize, paneWidth: width,
                                              onOpenLink: { url in session.openPreviewLink(url, from: revision.documentID) },
                                              language: language)
        if let html = block.paneHTML {
            WorkspaceHTMLFragmentView(fragment: html, revision: revision, session: session, points: textSize)
        } else if let run = block.runs.first, let destination = run.imageDestination,
           let reference = ManuscriptImages.Reference(destination, manuscript: session.mediaBase(for: revision.documentID)),
           run.siblingImage == nil || reference.permits(session.imageOptions(for: reference, document: revision.documentID)) {
            ManuscriptImageRow(session: session, revision: revision, reference: reference, alt: run.imageAlt ?? "")
                .id(reference)
                .id(revision.documentID)
        } else if block.runs.count == 1, let run = block.runs.first, let leaf = run.siblingImage {
            let image = session.workspaceImage(for: revision, blockIndex: blockIndex, leaf: leaf)
            let caption = Text(verbatim: run.text)
            let canReuseImage = session.canReuseInsertedWorkspaceImage(leaf, for: revision)
            let buttonTitle = canReuseImage
                ? language.title("確認済みの画像を表示", "Show Confirmed Image", "たしかめた がぞうを ひょうじ")
                : language.title(session.savedMenuLanguage.interfaceText("画像を選んで表示…"), "Choose Image to Show…", "がぞうをえらんでひょうじ…")
            let buttonHint = canReuseImage
                ? language.title(
                    "画像を選び直さずに表示します。",
                    "Show the image without choosing it again.",
                    "がぞうを えらびなおさずに ひょうじします。"
                )
                : language.title(
                    "原稿と同じフォルダにある参照先の画像を選びます。",
                    "Choose the referenced image in the same folder as the manuscript.",
                    "げんこうとおなじふぉるだにある、さんしょうさきのがぞうをえらびます。"
                )
            VStack(alignment: .leading, spacing: 6) {
                if let image {
                    Image(image, scale: 1, label: caption)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 320)
                }
                fallback.accessibilityHidden(image != nil)
                Button(buttonTitle) {
                    session.requestWorkspaceImage(leaf, blockIndex: blockIndex, for: revision)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!session.canOfferWorkspaceImage(for: revision))
                .accessibilityValue(caption)
                .accessibilityHint(Text(buttonHint))
            }
            .accessibilityElement(children: .contain)
        } else {
            fallback
        }
    }
}

private struct ManuscriptImageRow: View {
    let session: WorkspaceSession
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let reference: ManuscriptImages.Reference
    let alt: String
    @State private var image: CGImage?
    @State private var failed = false
    @State private var selection = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image {
                Image(image, scale: 1, label: Text(verbatim: alt)).resizable().scaledToFit().frame(maxHeight: 320)
            } else {
                Label(alt.isEmpty ? session.savedMenuLanguage.interfaceText("画像") : alt, systemImage: "photo").foregroundStyle(.secondary)
                if case .local = reference {
                    Button(session.savedMenuLanguage.interfaceText("画像を選んで表示…")) { selection = true }
                        .disabled(selection || !session.canOfferMarkdownPaneAction(for: revision))
                }
                if failed { Text(session.savedMenuLanguage.interfaceText("画像を読み込めませんでした。")).font(.caption) }
            }
        }
        .task(id: reference.permits(session.imageOptions(for: reference, document: revision.documentID))) {
            image = nil
            failed = false
            do {
                let result = try await session.manuscriptImages.read(reference, for: revision.documentID, options: session.imageOptions(for: reference, document: revision.documentID))
                if !Task.isCancelled { image = result }
            } catch { if !Task.isCancelled { failed = true } }
        }
        .task(id: selection) {
            guard selection, let window = session.window else { return }
            defer { selection = false }
            do {
                let result = try await session.manuscriptImages.choose(reference, for: revision.documentID, in: window)
                if !Task.isCancelled, let result { image = result; failed = false }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct CopyFilePathAction: View {
    let path: String?
    let language: WorkspaceMenuLanguage

    var body: some View {
        if let path {
            Button(language.title("フルパスをコピー", "Copy Full Path", "ふるぱすをこぴー"), systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
    }
}
