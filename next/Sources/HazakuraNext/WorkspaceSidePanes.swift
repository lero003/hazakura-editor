import HazakuraNextCore
import SwiftUI

struct WorkspacePaneLayout {
    let sidebarWidth: CGFloat?
    let previewWidth: CGFloat?

    init(width: CGFloat, isFocused: Bool, showsDocuments: Bool = true, showsPreview: Bool = true) {
        // Keep room for the editor before showing supplemental panes. At the minimum
        // window width the tab strip and the existing preview sheet are still available.
        sidebarWidth = !isFocused && showsDocuments && width >= 640 ? min(220, width * 0.23) : nil
        previewWidth = !isFocused && showsPreview && width >= 800 ? min(360, width * 0.32) : nil
    }
}

struct WorkspaceOpenDocumentsPane: View {
    let session: WorkspaceSession

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("開いている原稿")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if session.tabs.tabs.isEmpty {
                Text("原稿がありません").foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(session.tabs.tabs) { tab in
                        documentButton(for: tab)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.25))
        .disabled(!session.canOfferTabBarActions)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("開いている原稿の一覧")
    }

    private func documentButton(for tab: ScratchTabs.Tab) -> some View {
        let selected = session.tabs.selectedID == tab.id
        let title = WorkspaceSession.title(for: tab)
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
        .accessibilityValue(tab.isReadOnly ? "読み取り専用" : "")
        .disabled(selected)
    }
}

@MainActor
struct WorkspaceMarkdownPaneState {
    private(set) var snapshot: WorkspaceSession.MarkdownPreviewSnapshot?
    private(set) var needsRefresh = false

    func currentSnapshot(in session: WorkspaceSession) -> WorkspaceSession.MarkdownPreviewSnapshot? {
        guard let snapshot, session.isMarkdownPreviewCurrent(snapshot) else { return nil }
        return snapshot
    }

    mutating func refresh(in session: WorkspaceSession) {
        guard currentSnapshot(in: session) == nil, let captured = session.captureMarkdownPreview() else { return }
        snapshot = captured
        needsRefresh = false
    }

    func outdatedSnapshotID(in session: WorkspaceSession) -> UUID? {
        currentSnapshot(in: session) == nil ? snapshot?.id : nil
    }

    mutating func removeOutdatedSnapshot(in session: WorkspaceSession) {
        guard outdatedSnapshotID(in: session) != nil else { return }
        snapshot = nil
        needsRefresh = true
    }
}

struct WorkspaceMarkdownPane: View {
    let session: WorkspaceSession
    @State private var state = WorkspaceMarkdownPaneState()

    var body: some View {
        let current = state.currentSnapshot(in: session)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("プレビュー")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button("更新") { state.refresh(in: session) }
                    .accessibilityLabel("右のMarkdownプレビューを更新")
                    .disabled(current != nil || !session.canOfferTabBarActions || session.tabs.selectedID == nil)
            }
            Divider()
            if let snapshot = current {
                Text(verbatim: snapshot.title).font(.callout).lineLimit(1)
                WorkspaceMarkdownPaneBody(snapshot: snapshot, session: session)
                    .id(snapshot.id)
            } else {
                Text(state.needsRefresh || state.snapshot != nil
                    ? "原稿が変わりました。「更新」で確定原稿を表示します。"
                    : "「更新」で選択中の確定原稿を表示します。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.outdatedSnapshotID(in: session)) { state.removeOutdatedSnapshot(in: session) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("右のMarkdownプレビュー")
    }
}

private struct WorkspaceMarkdownPaneBody: View {
    let snapshot: WorkspaceSession.MarkdownPreviewSnapshot
    let session: WorkspaceSession
    @State private var result: MarkdownPreview.Result?

    var body: some View {
        Group {
            switch result {
            case nil:
                ProgressView("プレビューを作成しています…")
            case .rendered(let blocks) where blocks.isEmpty:
                Text("表示する本文がありません。").foregroundStyle(.secondary)
            case .rendered(let blocks):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(blocks.indices, id: \.self) { index in
                            MarkdownPreviewBlockView(block: blocks[index])
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
            case .unavailable(.inputTooLarge), .unavailable(.tooManyBlocks), .unavailable(.tooComplex):
                Text("原稿がプレビューの上限を超えています。原文は編集ペインで確認できます。")
                    .foregroundStyle(.secondary)
            case .unavailable(.parseFailed):
                Text("Markdownを読み取れませんでした。原文は編集ペインで確認できます。")
                    .foregroundStyle(.secondary)
            }
        }
        .task(priority: .userInitiated) {
            do {
                let rendered = try await MarkdownPreview.render(snapshot.source)
                guard !Task.isCancelled, session.isMarkdownPreviewCurrent(snapshot) else { return }
                result = rendered
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, session.isMarkdownPreviewCurrent(snapshot) else { return }
                result = .unavailable(.parseFailed)
            }
        }
    }
}
