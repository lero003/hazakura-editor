import HazakuraNextCore
import SwiftUI

struct WorkspaceQuickOpenView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.QuickOpenRequest
    @Environment(\.hazakuraTheme) private var theme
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
            HStack(spacing: 8) {
                Text(language.quickOpenTitle)
                    .font(.headline)
                    .foregroundStyle(theme.text)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.system(size: 10.5))
                        .foregroundStyle(theme.mutedText)
                        .accessibilityHidden(true)
                    Text(verbatim: request.folderName)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.mutedText)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(theme.navigation, in: .capsule)
                .overlay {
                    Capsule().strokeBorder(theme.border, lineWidth: 1).allowsHitTesting(false)
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isQueryFocused ? theme.accent : theme.mutedText)
                    .accessibilityHidden(true)
                TextField(language.title("ファイル名やフォルダ名", "File or folder name", "ふぁいるやふぉるだのなまえ"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.text)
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
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.mutedText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(language.title("検索語を消す", "Clear Search", "けんさくごをけす"))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(theme.surface, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(isQueryFocused ? theme.borderStrong : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            if let snapshot {
                if snapshot.isPartial {
                    Text(language.title("一部のフォルダだけを調べました。見つからない場合は、目的のフォルダを選び直してください。",
                                        "Only part of this folder tree was searched. If a file is missing, select its folder and try again.",
                                        "ふぉるだのいちぶをしらべました。みつからないときは、そのふぉるだをえらびなおしてください。"))
                        .font(.callout).foregroundStyle(theme.mutedText)
                }
                if matches?.hasMore == true {
                    Text(language.title("先頭の\(hits.count)件を表示しています。名前を絞り込んでください。",
                                        "Showing the first \(hits.count) results. Refine the name to see more.",
                                        "さいしょの\(hits.count)けんをひょうじしています。なまえをしぼってください。"))
                        .font(.callout).foregroundStyle(theme.mutedText)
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
        .frame(width: 510)
        .task { await session.scanQuickOpen(request.id) }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text).font(.callout).foregroundStyle(theme.mutedText)
            .frame(maxWidth: .infinity).frame(height: 210)
    }

    private func results(_ hits: [WorkspaceQuickOpen.Hit], selection: UUID?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(hits) { hit in
                        let isSelected = hit.id == selection
                        let parent = hit.parentPath.isEmpty
                            ? language.title("直下", "Top level", "ちょっか") : hit.parentPath + "/"
                        Button { open(hit) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: fileIconName(for: hit.name))
                                    .font(.system(size: 12))
                                    .foregroundStyle(isSelected ? theme.accentStrong : theme.mutedText)
                                    .frame(width: 14)
                                    .accessibilityHidden(true)
                                Text(verbatim: hit.name)
                                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                                    .foregroundStyle(isSelected ? theme.accentStrong : theme.text)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(verbatim: parent)
                                    .font(.system(size: 11))
                                    .foregroundStyle(theme.mutedText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(isSelected ? theme.paper.opacity(0.8) : theme.navigation.opacity(0.6),
                                                in: .rect(cornerRadius: 4))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 6).fill(theme.accentSoft)
                                }
                            }
                            .overlay(alignment: .leading) {
                                if isSelected {
                                    Capsule()
                                        .fill(theme.accent)
                                        .frame(width: 2.5, height: 14)
                                        .padding(.leading, 2)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(verbatim: "\(hit.name), \(parent)"))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .id(hit.id)
                    }
                }
                .padding(4)
            }
            .background(theme.surface.opacity(0.6), in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .onChange(of: selection) { if let selection { proxy.scrollTo(selection) } }
        }
        .frame(height: 220)
    }

    private func fileIconName(for name: String) -> String {
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "md", "markdown", "mdx": return "doc.richtext"
        case "html", "htm", "css", "js", "ts", "tsx", "jsx", "swift", "rs", "py", "sh", "zsh":
            return "chevron.left.forwardslash.chevron.right"
        case "json", "yaml", "yml", "toml", "xml", "plist":
            return "curlybraces"
        default:
            return "doc.text"
        }
    }

    private func open(_ hit: WorkspaceQuickOpen.Hit) {
        session.chooseQuickOpenHit(request.id, hitID: hit.id, query: query)
    }

    private func close() {
        session.cancelQuickOpen(request.id)
    }
}
