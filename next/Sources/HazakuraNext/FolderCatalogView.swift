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
            Text(language.title("フォルダのファイル一覧", "Files in Folder", "ふぉるだのふぁいるいちらん"))
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: language.folderLabel(for: catalog.folderName))
                .font(.headline)
                .lineLimit(2)
            Text(language.title(
                "一覧は自動更新されません。1件選び、同じフォルダを選び直してください。対応するテキストだけを読み取り専用で開きます。",
                "This list doesn’t update automatically. Choose a file, then select the same folder again. Only supported text opens read-only.",
                "いちらんはじどうでこうしんしません。1けんえらび、おなじふぉるだをえらびなおしてください。よめるてきすとだけをよみとりせんようでひらきます。"
            ))
            .foregroundStyle(.secondary)
            Group {
                if catalog.entries.isEmpty {
                    ContentUnavailableView(
                        language.title("候補がありません", "No Eligible Files", "こうほがありません"),
                        systemImage: "doc.text",
                        description: Text(language.title(
                            "隠し項目やリンクを除き、直下に表示できるファイルがありません。",
                            "No files directly in this folder can be listed. Hidden items and symbolic links are excluded.",
                            "かくしこうもくやりんくをのぞき、すぐしたにひょうじできるふぁいるがありません。"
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
                Button(language.title("このファイルを選ぶ", "Choose This File", "このふぁいるをえらぶ")) {
                    if let selectedID { choose(selectedID) }
                }
                .disabled(!canChoose || selectedID == nil)
            }
        }
        .padding(20)
        .frame(width: 540, height: 420)
    }
}
