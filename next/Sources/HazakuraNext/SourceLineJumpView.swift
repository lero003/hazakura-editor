import SwiftUI

struct SourceLineJumpView: View {
    let title: String
    let language: WorkspaceMenuLanguage
    let hasMarkedText: () -> Bool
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
                .onSubmit(performMove)
                .onChange(of: input) { rejected = false }
            Text(language.title("行番号は1以上の数字で入力してください（半角・全角）。",
                                "Enter a line number of 1 or greater. Both 25 and ２５ work.",
                                "ぎょうばんごうは1いじょうのすうじでにゅうりょくしてください（はんかく・ぜんかく）。"))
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
                Button(language.title("移動", "Go", "いどう"), action: performMove)
                    .buttonStyle(.borderedProminent)
                    .disabled(line == nil)
            }
        }
        .defaultFocus($isLineFieldFocused, true)
        .onExitCommand(perform: cancel)
        .padding(20)
        .frame(width: 380)
    }

    private var line: Int? { Self.lineNumber(from: input) }

    private func performMove() {
        guard !hasMarkedText(), let line else { return }
        rejected = !move(line)
    }

    nonisolated static func lineNumber(from input: String) -> Int? {
        var number = 0
        for (index, scalar) in input.unicodeScalars.enumerated() {
            guard index < 10 else { return nil }
            let digit: UInt32
            switch scalar.value {
            case 0x0030...0x0039: digit = scalar.value - 0x0030
            case 0xFF10...0xFF19: digit = scalar.value - 0xFF10
            default: return nil
            }
            number = number * 10 + Int(digit)
        }
        return number > 0 ? number : nil
    }
}
