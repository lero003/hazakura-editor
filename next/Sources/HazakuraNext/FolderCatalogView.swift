import Foundation
import HazakuraNextCore
import SwiftUI

/// Displays one scan and lets the user reserve one entry without retaining folder access.
struct FolderCatalogView: View {
    let catalog: SelectedFolderCatalog
    let language: WorkspaceMenuLanguage
    let canChoose: Bool
    let choose: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: Data?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language.title("フォルダの原稿一覧", "Manuscripts in Folder", "ふぉるだのげんこういちらん"))
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: language.folderLabel(for: catalog.folderName))
                .font(.headline)
                .lineLimit(2)
            Text(language.title(
                "一覧は自動更新されません。原稿を1件選び、続けて同じフォルダを選び直すと、読み取り専用で開けます。",
                "This list doesn’t update automatically. Choose a manuscript, then select the same folder again to open it read-only.",
                "いちらんはじどうでこうしんしません。げんこうを1けんえらび、おなじふぉるだをえらびなおすと、よみとりせんようでひらけます。"
            ))
            .foregroundStyle(.secondary)
            Group {
                if catalog.entries.isEmpty {
                    ContentUnavailableView(
                        language.title("候補がありません", "No Eligible Files", "こうほがありません"),
                        systemImage: "doc.text",
                        description: Text(language.title(
                            "直下の .md、.markdown、.txt が対象です。",
                            "Only .md, .markdown, and .txt files directly in this folder are listed.",
                            "ふぉるだのすぐしたにある .md、.markdown、.txt がたいしょうです。"
                        ))
                    )
                } else {
                    List(selection: $selectedID) {
                        ForEach(catalog.entries) { entry in
                            Text(verbatim: entry.name)
                                .tag(entry.id)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                if !canChoose {
                    Text(language.title(
                        "新しいタブを開ける状態で、一覧を取り直してください。",
                        "Scan the folder again when you can open a new tab.",
                        "あたらしいたぶをひらけるときに、いちらんをとりなおしてください。"
                    ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button(language.title("閉じる", "Close", "とじる")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(language.title("この原稿を選ぶ", "Choose This Manuscript", "このげんこうをえらぶ")) {
                    if let selectedID { choose(selectedID) }
                }
                .disabled(!canChoose || selectedID == nil)
            }
        }
        .padding(20)
        .frame(width: 540, height: 420)
    }
}
