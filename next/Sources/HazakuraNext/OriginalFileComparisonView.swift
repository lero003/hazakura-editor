import HazakuraNextCore
import SwiftUI

struct OriginalFileComparisonView: View {
    let session: WorkspaceSession
    let report: WorkspaceSession.ComparisonReport
    private var comparison: OriginalFileComparison { report.comparison }
    private var language: WorkspaceMenuLanguage { report.language }
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode

    private enum Mode: Hashable { case versions, difference }

    init(session: WorkspaceSession, report: WorkspaceSession.ComparisonReport) {
        self.session = session
        self.report = report
        _mode = State(initialValue: report.initialSheetDiffPair == nil ? .versions : .difference)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(language.originalComparisonHeading)
                    .font(.title2)
                    .accessibilityAddTraits(.isHeader)
                Text(language.title(
                    "読み取り専用です。この比較では、原本の上書き権限は付与されません。",
                    "This comparison is read-only. It does not grant permission to overwrite the original file.",
                    "よみとりせんようです。くらべるだけでは、もとのふぁいるをうわがきするけんげんはつきません。"
                ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            OriginalComparisonSummary(comparison: comparison, language: language)
            Divider()
            Picker(language.title("比較の表示方法", "Comparison View", "くらべかた"), selection: $mode) {
                Text(language.title("版ごとに読む", "Read by Version", "はんごとによむ")).tag(Mode.versions)
                Text(language.title("行の差分を見る", "View Line Differences", "ぎょうのちがいをみる")).tag(Mode.difference)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Group {
                switch mode {
                case .versions:
                    ComparisonVersionPreview(
                        baseline: comparison.baseline, disk: comparison.disk,
                        draftSource: comparison.draftSource, language: language
                    )
                case .difference:
                    ComparisonLineDiffPane(comparison: comparison,
                                           initialPair: report.initialSheetDiffPair ?? .baselineToDraft,
                                           language: language)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            if let rejection = report.diskTabRejection {
                Text(verbatim: WorkspaceSession.editorAdmissionNotice(rejection, language: language))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if comparison.diskStatus == .modified {
                    Button(language.title(
                        "比較時のディスク版を別タブで開く",
                        "Open Compared Disk Version in New Tab",
                        "くらべたでぃすくばんをべつのたぶでひらく"
                    )) {
                        session.openComparedDisk(report.id)
                    }
                    .disabled(!session.canOpenComparedDisk(report.id))
                    .accessibilityHint(Text(language.title(
                        "読み取り専用のタブです。編集用コピーは変更しません。",
                        "Opens a read-only tab without changing your editable copy.",
                        "よみとりせんようのたぶです。へんしゅうようのこぴーはかわりません。"
                    )))
                }
                Spacer()
                Button(language.title("閉じる", "Close", "とじる")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 500)
    }
}

struct OriginalComparisonSummary: View {
    let comparison: OriginalFileComparison
    let language: WorkspaceMenuLanguage

    var body: some View {
        let before = comparison.baseline.format.encoding
        let selected = comparison.disk.format.encoding
        return VStack(alignment: .leading, spacing: 4) {
            Text(diskStatusLabel).fontWeight(.medium)
            if before != selected {
                let original = before.displayName(in: language)
                let disk = selected.displayName(in: language)
                Text(language.title(
                    "文字コードまたはBOMが異なります（基準版：\(original)、ディスク版：\(disk)）。",
                    "The text encoding or BOM differs (baseline: \(original); disk version: \(disk)).",
                    "もじこーどかBOMがちがいます（きじゅんばん：\(original)、でぃすくばん：\(disk)）。"
                ))
            }
            switch comparison.draftByteStatus {
            case .compared(let matchesBaseline, let matchesDisk):
                Text(language.title(
                    "編集版は、基準版の文字コードとBOMで保存した場合のバイト列で比較します。",
                    "The comparison uses the draft’s bytes as they would be saved with the original file’s text encoding and BOM.",
                    "へんしゅうばんは、きじゅんばんのもじこーどとBOMでほぞんしたばあいのばいとをくらべます。"
                ))
                    .foregroundStyle(.secondary)
                let original = matchLabel(matchesBaseline)
                let disk = matchLabel(matchesDisk)
                Text(language.title(
                    "編集版との比較：原文 \(original) ／ ディスク版 \(disk)",
                    "Draft comparison: original — \(original); disk version — \(disk)",
                    "へんしゅうばんとくらべたけっか：もとのげんこう \(original) ／ でぃすくばん \(disk)"
                ))
            case .tooLarge:
                Text(language.title(
                    "編集版は、基準版の文字コードとBOMで保存すると上限（10 MiB）を超えるため、バイト比較できません。",
                    "Saving the draft with the original file’s encoding and BOM would exceed the 10 MiB limit for byte comparison.",
                    "きじゅんばんのもじこーどとBOMでほぞんすると、へんしゅうばんが10 MiBをこえるため、ばいとをくらべられません。"
                ))
            case .unavailable:
                Text(language.title(
                    "編集版を基準版の保存形式でバイト列にできなかったため、バイト比較できません。",
                    "The draft can’t be compared byte for byte because it can’t be encoded in the original file’s format.",
                    "きじゅんばんのけいしきでは、へんしゅうばんをばいとにできなかったため、ばいとをくらべられません。"
                ))
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var diskStatusLabel: String {
        switch comparison.diskStatus {
        case .unchanged:
            language.title(
                "比較したディスク版は、基準版と一致します。",
                "The compared disk version matches the baseline.",
                "くらべたでぃすくばんは、きじゅんばんとおなじです。"
            )
        case .modified:
            language.title(
                "比較したディスク版は、基準版から変わっています。",
                "The compared disk version differs from the baseline.",
                "くらべたでぃすくばんは、きじゅんばんとちがいます。"
            )
        case .differentIdentity:
            language.title(
                "ファイルの識別情報が一致しません。原本が置き換わったのか、別のファイルを選択したのかは判別できません。",
                "The file identity differs. The original may have been replaced, or you may have selected a different file.",
                "ふぁいるのしきべつじょうほうがちがいます。もとのふぁいるがおきかわったのか、べつのふぁいるをえらんだのかはわかりません。"
            )
        }
    }

    private func matchLabel(_ matches: Bool) -> String {
        matches ? language.title("一致", "match", "おなじ") : language.title("不一致", "no match", "ちがう")
    }
}

enum ComparisonLineDiffPair: Hashable, CaseIterable {
    case baselineToDisk, baselineToDraft, diskToDraft

    func title(in language: WorkspaceMenuLanguage) -> String {
        switch self {
        case .baselineToDisk: language.title("基準版 → ディスク版", "Original → Disk", "きじゅんばん → でぃすくばん")
        case .baselineToDraft: language.title("基準版 → 編集版", "Original → Draft", "きじゅんばん → へんしゅうばん")
        case .diskToDraft: language.title("ディスク版 → 編集版", "Disk → Draft", "でぃすくばん → へんしゅうばん")
        }
    }

    func sources(in comparison: OriginalFileComparison) -> (before: String, after: String) {
        switch self {
        case .baselineToDisk: (comparison.baseline.source, comparison.disk.source)
        case .baselineToDraft: (comparison.baseline.source, comparison.draftSource)
        case .diskToDraft: (comparison.disk.source, comparison.draftSource)
        }
    }
}

struct ComparisonLineDiffPane: View {
    let comparison: OriginalFileComparison
    let compact: Bool
    let language: WorkspaceMenuLanguage
    @State private var pair: ComparisonLineDiffPair
    @State private var completed: (pair: ComparisonLineDiffPair, result: LineDiff.Result)?

    init(comparison: OriginalFileComparison, compact: Bool = false,
         initialPair: ComparisonLineDiffPair = .baselineToDraft, language: WorkspaceMenuLanguage) {
        self.comparison = comparison
        self.compact = compact
        self.language = language
        _pair = State(initialValue: initialPair)
    }

    var body: some View {
        let requestedPair = pair
        VStack(alignment: .leading, spacing: 8) {
            if compact {
                pairPicker.labelsHidden()
            } else {
                pairPicker
                Text(language.title(
                    "本文と改行を行ごとに比較します。文字コードとBOMの違いは上の比較結果を参照してください。",
                    "Compares text and line endings line by line. See the summary above for encoding and BOM differences.",
                    "ほんぶんとかいぎょうを、ぎょうごとにくらべます。もじこーどとBOMのちがいは、うえのけっかをみてください。"
                ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let completed, completed.pair == requestedPair {
                SideBySideDiffPane(
                    result: completed.result,
                    beforeLabel: language.title("比較元", "Before", "もと"),
                    afterLabel: language.title("比較先", "After", "さき"),
                    language: language,
                    initialLayout: compact ? .unified : .sideBySide
                )
                .id(requestedPair)
            } else {
                ProgressView(language.title("行の差分を計算しています…", "Comparing lines…", "ぎょうのちがいをしらべています…"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: requestedPair) {
            guard !Task.isCancelled, pair == requestedPair, completed?.pair != requestedPair else { return }
            let sources = requestedPair.sources(in: comparison)
            do {
                let result = try await LineDiff.compare(before: sources.before, after: sources.after)
                guard !Task.isCancelled, pair == requestedPair else { return }
                completed = (requestedPair, result)
            } catch {
                // The core throws only for cancellation; an old selection publishes nothing.
            }
        }
    }

    private var pairPicker: some View {
        let title = language.title("差分を取る版", "Versions to Compare", "くらべるはん")
        return Picker(title, selection: $pair) {
            ForEach(ComparisonLineDiffPair.allCases, id: \.self) { option in
                Text(option.title(in: language)).tag(option)
            }
        }
        .accessibilityLabel(Text(title))
    }
}

private struct ComparisonVersionPreview: View {
    let baseline: SelectedTextFile
    let disk: SelectedTextFile
    let draftSource: String
    let language: WorkspaceMenuLanguage
    @State private var version: Version = .baseline

    var body: some View {
        let file = selectedFile
        VStack(alignment: .leading, spacing: 12) {
            Picker(language.title("表示する版", "Version to Read", "よむはん"), selection: $version) {
                Text(language.title("基準版の原文", "Baseline", "きじゅんばんのげんぶん")).tag(Version.baseline)
                Text(language.title("比較時点のディスク版", "Disk Version at Comparison", "くらべたときのでぃすくばん")).tag(Version.disk)
                Text(language.title("比較時点の編集版", "Draft at Comparison", "くらべたときのへんしゅうばん")).tag(Version.draft)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let file {
                HStack {
                    Text(verbatim: file.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(file.name)
                    Spacer()
                    let ending = lineEndingsLabel(file.format.lineEndings)
                    Text(language.title("改行：\(ending)", "Line endings: \(ending)", "かいぎょう：\(ending)"))
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }

            ComparisonSourcePreview(source: file?.source ?? draftSource, language: language)
                .id(version)
        }
    }

    private var selectedFile: SelectedTextFile? {
        switch version {
        case .baseline: baseline
        case .disk: disk
        case .draft: nil
        }
    }

    private func lineEndingsLabel(_ lineEndings: SelectedTextFile.LineEndings) -> String {
        switch lineEndings {
        case .none: language.title("なし", "None", "なし")
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        case .mixed: language.title("混在", "Mixed", "いろいろ")
        }
    }

    private enum Version: Hashable {
        case baseline, disk, draft
    }
}

private struct ComparisonSourcePreview: View {
    @Environment(\.hazakuraTheme) private var theme
    private static let byteLimit = 16 * 1024
    private let text: String
    private let isTruncated: Bool
    private let language: WorkspaceMenuLanguage

    init(source: String, language: WorkspaceMenuLanguage) {
        let preview = BoundedTextPreview(source: source, byteLimit: Self.byteLimit)
        text = preview.text
        isTruncated = preview.isTruncated
        self.language = language
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isTruncated {
                Text(truncationNotice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                Group {
                    if !isTruncated && text.isEmpty {
                        Text(language.title("（本文なし）", "(No text)", "（ほんぶんなし）"))
                            .foregroundStyle(.secondary)
                    } else if !text.isEmpty {
                        Text(verbatim: text)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
            }
            .background(theme.paper, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(theme.border)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private var truncationNotice: String {
        if text.isEmpty {
            return language.title(
                "先頭の文字が表示上限を超えています。",
                "The first character exceeds the preview limit.",
                "さいしょのもじがおおきすぎて、ひょうじできません。"
            )
        }
        let limitKiB = Self.byteLimit / 1024
        return language.title(
            "本文の先頭のみ表示しています（最大 \(limitKiB) KiB）。",
            "Only the beginning of the text is shown (up to \(limitKiB) KiB).",
            "ほんぶんのはじめだけをひょうじしています（\(limitKiB) KiBまで）。"
        )
    }
}
