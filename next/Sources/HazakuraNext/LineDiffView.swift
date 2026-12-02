import HazakuraNextCore
import SwiftUI

struct LineDiffView: View {
    let result: LineDiff.Result
    var compact = false
    let language: WorkspaceMenuLanguage
    var showsReadByVersionHint = true
    @Environment(\.hazakuraTheme) private var theme
    @State private var showsChangedLinesOnly = false

    var body: some View {
        switch result {
        case .identical:
            emptyState
        case .rows(let rows) where rows.isEmpty:
            emptyState
        case .exceedsBudget:
            notice(language.title(
                "比較の上限を超えたため、行の差分を表示できません。",
                "The comparison exceeds the limit for displaying line differences.",
                "ひかくの じょうげんを こえたため、ぎょうの ちがいを ひょうじできません。"
            ))
        case .rows(let rows):
            let visibleRows = !compact && showsChangedLinesOnly ? LineDiff.changedRows(in: rows) : rows
            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        ForEach(visibleRows) { row in
                            DiffRow(row: row, compact: compact, language: language)
                        }
                    } header: {
                        if !compact { diffHeader }
                    }
                }
            }
            .background(theme.paper, in: .rect(cornerRadius: 8))
            .clipShape(.rect(cornerRadius: 8))
        }
    }

    private var emptyState: some View {
        notice(language.title("行の差分はありません。", "No line differences.", "ぎょうの ちがいは ありません。"))
    }

    private func notice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message).fontWeight(.medium)
            if !compact && showsReadByVersionHint {
                Text(language.title(
                    "各版の本文を確認するには「版ごとに読む」に戻ってください。",
                    "Return to “Read by Version” to see the text of each version.",
                    "それぞれの ほんぶんを よむには「はんごとによむ」に もどってください。"
                ))
                .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(12)
    }

    private var diffHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(
                language.title("変更行のみ", "Changed Lines Only", "へんこうした ぎょうだけ"),
                isOn: $showsChangedLinesOnly
            )
            .toggleStyle(.checkbox)
            .controlSize(.small)
            .padding(.horizontal, Columns.inset)
            .padding(.top, 6)

            columnHeaders
        }
        .background(theme.navigation)
    }

    private var columnHeaders: some View {
        HStack(spacing: Columns.spacing) {
            Text(language.title("差", "±", "さ")).frame(width: Columns.marker)
            Text(Side.before.title(in: language)).frame(width: Columns.lineNumber, alignment: .trailing)
            Text(Side.after.title(in: language)).frame(width: Columns.lineNumber, alignment: .trailing)
            Text(language.title("本文", "Text", "ほんぶん")).frame(maxWidth: .infinity, alignment: .leading)
            Text(language.title("改行", "Ending", "かいぎょう")).frame(width: Columns.ending, alignment: .trailing)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, Columns.inset)
        .padding(.vertical, 6)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.border).frame(height: 1) }
        .accessibilityHidden(true)
    }

    private enum Columns {
        static let marker: CGFloat = 18
        static let lineNumber: CGFloat = 52
        static let ending: CGFloat = 48
        static let spacing: CGFloat = 8
        static let inset: CGFloat = 10
    }

    private enum Side {
        case before, after

        func title(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .before: language.title("比較元", "From", "もと")
            case .after: language.title("比較先", "To", "さき")
            }
        }
    }

    private struct DiffRow: View {
        private static let byteLimit = 1_024
        let row: LineDiff.Row
        let compact: Bool
        let language: WorkspaceMenuLanguage

        var body: some View {
            Group {
                if compact {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: Columns.spacing) {
                            mark
                            lineNumber(row.beforeLine, side: .before)
                            Text(verbatim: "→").accessibilityHidden(true)
                            lineNumber(row.afterLine, side: .after)
                            Spacer(minLength: 0)
                            ending
                        }
                        content
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: Columns.spacing) {
                        mark.frame(width: Columns.marker)
                        lineNumber(row.beforeLine, side: .before)
                        lineNumber(row.afterLine, side: .after)
                        content
                        ending.frame(width: Columns.ending, alignment: .trailing)
                    }
                }
            }
            .padding(.horizontal, Columns.inset)
            .padding(.vertical, 4)
            .background(rowBackground)
            .accessibilityElement(children: .combine)
        }

        private var mark: some View {
            Text(verbatim: marker)
                .font(.callout.monospaced().weight(.semibold))
                .accessibilityLabel(Text(kindLabel))
        }

        private var ending: some View {
            let label = endingLabel
            return Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text(language.title("改行：\(label)", "Line ending: \(label)", "かいぎょう：\(label)")))
        }

        private var content: some View {
            let preview = BoundedTextPreview(source: row.text, byteLimit: Self.byteLimit)
            return VStack(alignment: .leading, spacing: 2) {
                if preview.isTruncated {
                    Text(truncationNotice(isEmpty: preview.text.isEmpty))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !preview.isTruncated && preview.text.isEmpty {
                    Text(language.title("（空行）", "(Empty line)", "（からのぎょう）"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if !preview.text.isEmpty {
                    Text(verbatim: preview.text)
                        .font(.system(.callout, design: .monospaced))
                        .fixedSize(horizontal: false, vertical: true)
                    if preview.text.unicodeScalars.contains(where: { $0.value == 0xFEFF }) {
                        Text(language.title(
                            "表示範囲の本文に不可視文字 U+FEFF があります。",
                            "The displayed text contains the invisible character U+FEFF.",
                            "ひょうじした ほんぶんに みえない もじ U+FEFF が あります。"
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        private func truncationNotice(isEmpty: Bool) -> String {
            if isEmpty {
                return language.title(
                    "先頭の文字が表示上限を超えています。",
                    "The first character exceeds the display limit.",
                    "さいしょの もじが ひょうじの じょうげんを こえています。"
                )
            }
            return language.title(
                "先頭のみ表示（最大 \(Self.byteLimit) バイト）",
                "Showing only the start (up to \(Self.byteLimit) bytes).",
                "さいしょの ぶぶんだけ ひょうじ（さいだい \(Self.byteLimit) ばいと）"
            )
        }

        private func lineNumber(_ number: Int?, side: Side) -> some View {
            Text(verbatim: number.map { String($0) } ?? "—")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: compact, vertical: false)
                .frame(width: compact ? nil : Columns.lineNumber, alignment: .trailing)
                .accessibilityLabel(Text(lineNumberLabel(number, side: side)))
        }

        private func lineNumberLabel(_ number: Int?, side: Side) -> String {
            let label = side.title(in: language)
            if let number {
                return language.title("\(label)：\(number) 行目", "\(label): line \(number)", "\(label)：\(number) ぎょうめ")
            }
            return language.title("\(label)：該当行なし", "\(label): no matching line", "\(label)：あてはまる ぎょうなし")
        }

        private var marker: String {
            switch row.kind {
            case .unchanged: "·"
            case .removed: "−"
            case .added: "+"
            }
        }

        private var kindLabel: String {
            switch row.kind {
            case .unchanged: language.title("変更なし", "Unchanged", "へんこうなし")
            case .removed: language.title("削除された行", "Removed line", "けされた ぎょう")
            case .added: language.title("追加された行", "Added line", "くわえられた ぎょう")
            }
        }

        private var rowBackground: Color {
            switch row.kind {
            case .unchanged: .clear
            case .removed: .red.opacity(0.10)
            case .added: .green.opacity(0.10)
            }
        }

        private var endingLabel: String {
            switch row.ending {
            case .none: language.title("なし", "None", "なし")
            case .lf: "LF"
            case .crlf: "CRLF"
            case .cr: "CR"
            }
        }
    }
}

struct BoundedTextPreview {
    let text: String
    let isTruncated: Bool

    init(source: String, byteLimit: Int) {
        let bytes = source.utf8
        guard var end = bytes.index(bytes.startIndex, offsetBy: max(0, byteLimit), limitedBy: bytes.endIndex),
              end != bytes.endIndex else {
            text = source
            isTruncated = false
            return
        }
        // Include the scalar at the cut for at most four bytes of lookahead.
        // If that scalar belongs to the preceding character, drop that character too.
        repeat {
            bytes.formIndex(after: &end)
        } while end != bytes.endIndex && (bytes[end] & 0b1100_0000) == 0b1000_0000
        var prefix = String(decoding: bytes[..<end], as: UTF8.self)
        prefix.removeLast()
        text = prefix
        isTruncated = true
    }
}
