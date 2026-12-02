import SwiftUI

struct SourceLineJumpView: View {
    let title: String
    let language: WorkspaceMenuLanguage
    let move: (Int) -> Bool
    let cancel: () -> Void
    @State private var input = ""
    @State private var rejected = false
    @FocusState private var isLineFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language.title("原文の行へ移動", "Go to Source Line", "げんぶんのぎょうへいどう"))
                .font(.headline)
            Text(verbatim: title).lineLimit(1).foregroundStyle(.secondary)
            TextField(language.title("行番号", "Line Number", "ぎょうばんごう"),
                      text: $input, prompt: Text(language.title("例：25", "e.g. 25", "れい：25")))
                .focused($isLineFieldFocused)
                .onChange(of: input) { rejected = false }
            Text(language.title("行番号は1以上の半角数字で入力してください。",
                                "Enter a line number of 1 or greater using digits 0–9.",
                                "ぎょうばんごうは1いじょうのはんかくすうじでにゅうりょくしてください。"))
                .font(.callout)
                .foregroundStyle(.secondary)
            if rejected {
                Text(language.title("指定の行に移動できません。行番号と原稿を確認してください。",
                                    "Couldn’t go to that line. Check the line number and draft.",
                                    "していのぎょうにいどうできません。ぎょうばんごうとげんこうをかくにんしてください。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(language.title("キャンセル", "Cancel", "きゃんせる"), action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(language.title("移動", "Go", "いどう")) {
                    guard let line else { return }
                    rejected = !move(line)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(line == nil)
            }
        }
        .defaultFocus($isLineFieldFocused, true)
        .padding(20)
        .frame(width: 380)
    }

    private var line: Int? {
        guard (1...10).contains(input.utf8.count), input.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(input), number > 0 else { return nil }
        return number
    }
}
