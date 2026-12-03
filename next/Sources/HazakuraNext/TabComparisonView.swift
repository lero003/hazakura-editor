import SwiftUI

struct TabComparisonView: View {
    @Environment(\.dismiss) private var dismiss
    let report: WorkspaceSession.TabComparisonReport
    private var language: WorkspaceMenuLanguage { report.language }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(language.title("タブの比較", "Tab Comparison", "たぶのくらべあわせ"))
                    .font(.title2)
                    .accessibilityAddTraits(.isHeader)
                Text(language.title(
                    "未保存の編集も含めて、比較時点の本文を比べます。原稿は変更しません。",
                    "Compares the text in both tabs, including unsaved edits. No changes are made.",
                    "まだほぞんしていないへんしゅうもふくめて、くらべたときのほんぶんをつかいます。げんこうはかえません。"
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 4) {
                comparisonSide(language.title("比較元", "From", "もと"), title: report.beforeTitle)
                comparisonSide(language.title("比較先", "To", "さき"), title: report.afterTitle)
            }
            Divider()
            LineDiffView(result: report.diff, language: language, showsReadByVersionHint: false,
                         allowsPagingChangedLines: true)
                .id(report.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            Button(language.title("閉じる", "Close", "とじる")) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 620, height: 500)
    }

    private func comparisonSide(_ side: String, title: String) -> some View {
        HStack(spacing: 8) {
            Text(side)
                .foregroundStyle(.secondary)
                .fixedSize()
            Text(verbatim: title)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(title)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}
