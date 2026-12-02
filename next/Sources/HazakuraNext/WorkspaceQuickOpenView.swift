import HazakuraNextCore
import SwiftUI

struct WorkspaceQuickOpenView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.QuickOpenRequest
    @State private var query = ""
    @State private var selectedID: UUID?
    @FocusState private var isQueryFocused: Bool

    private var language: WorkspaceMenuLanguage { request.language }

    var body: some View {
        let snapshot = session.quickOpenSnapshot
        let matches = snapshot?.matches(query)
        let hits = matches?.hits ?? []
        let selection = hits.first(where: { $0.id == selectedID }) ?? hits.first
        VStack(alignment: .leading, spacing: 12) {
            Text(language.quickOpenTitle).font(.headline)
            Text(verbatim: request.folderName).lineLimit(1).foregroundStyle(.secondary)
            TextField(language.title("ファイル名やフォルダ名", "File or folder name", "ふぁいるやふぉるだのなまえ"), text: $query)
                .focused($isQueryFocused)
                .onChange(of: query) { selectedID = nil }
                .onSubmit { if let selection { open(selection) } }
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                    guard press.modifiers.isEmpty, !session.quickOpenHasMarkedText, !hits.isEmpty else { return .ignored }
                    let index = hits.firstIndex { $0.id == selection?.id } ?? 0
                    let next = min(hits.count - 1, max(0, index + (press.key == .upArrow ? -1 : 1)))
                    selectedID = hits[next].id
                    return .handled
                }
            if let snapshot {
                if snapshot.isPartial {
                    Text(language.title("一部のフォルダだけを調べました。見つからない場合は、目的のフォルダを選び直してください。",
                                        "Only part of this folder tree was searched. If a file is missing, select its folder and try again.",
                                        "ふぉるだのいちぶをしらべました。みつからないときは、そのふぉるだをえらびなおしてください。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if matches?.hasMore == true {
                    Text(language.title("先頭の\(hits.count)件を表示しています。名前を絞り込んでください。",
                                        "Showing the first \(hits.count) results. Refine the name to see more.",
                                        "さいしょの\(hits.count)けんをひょうじしています。なまえをしぼってください。"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                if hits.isEmpty {
                    message(language.title("一致するファイルはありません。", "No matching files.", "なまえがあうふぁいるはありません。"))
                } else {
                    results(hits, selection: selection?.id)
                }
            } else if session.quickOpenScanFailed {
                message(language.title("フォルダを確認できませんでした。ワークスペースを選び直してください。",
                                       "Could not read this folder. Select the workspace folder again.",
                                       "ふぉるだをかくにんできませんでした。ふぉるだをえらびなおしてください。"))
            } else {
                ProgressView(language.title("ファイル名を取得中…", "Listing file names…", "ふぁいるのなまえをしらべています…"))
                    .frame(maxWidth: .infinity).frame(height: 210)
            }
            HStack {
                Spacer()
                Button(language.title("閉じる", "Close", "とじる"), action: close)
                Button(language.title("開く", "Open", "ひらく")) { if let selection { open(selection) } }
                    .buttonStyle(.borderedProminent)
                    .disabled(selection == nil)
            }
        }
        .defaultFocus($isQueryFocused, true)
        // Let the field editor handle composition before Escape is sent as a responder command.
        .onExitCommand(perform: close)
        .padding(20)
        .frame(width: 490)
        .task { await session.scanQuickOpen(request.id) }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).frame(height: 210)
    }

    private func results(_ hits: [WorkspaceQuickOpen.Hit], selection: UUID?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(hits) { hit in
                        let parent = hit.parentPath.isEmpty
                            ? language.title("直下", "Top level", "ちょっか") : hit.parentPath + "/"
                        Button { open(hit) } label: {
                            HStack(spacing: 12) {
                                Text(verbatim: hit.name).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(verbatim: parent).font(.callout).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                if hit.id == selection { RoundedRectangle(cornerRadius: 5).fill(.tint.opacity(0.15)) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "\(hit.name), \(parent)"))
                        .accessibilityAddTraits(hit.id == selection ? .isSelected : [])
                        .id(hit.id)
                    }
                }
                .padding(3)
            }
            .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
        }
        .frame(height: 210)
    }

    private func open(_ hit: WorkspaceQuickOpen.Hit) {
        session.chooseQuickOpenHit(request.id, hitID: hit.id, query: query)
    }

    private func close() {
        session.cancelQuickOpen(request.id)
    }
}
