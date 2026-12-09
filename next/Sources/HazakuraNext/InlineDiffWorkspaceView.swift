import HazakuraNextCore
import SwiftUI

/// In-window comparison surface rendered across the editor + preview panes when comparing
/// an original file or two open tabs.
struct InlineDiffWorkspaceView: View {
    enum Target {
        case original(WorkspaceSession.ComparisonReport)
        case tabs(WorkspaceSession.TabComparisonReport)
    }

    let session: WorkspaceSession
    let target: Target
    var fontSize: CGFloat = 14
    var onFontSizeChange: ((CGFloat) -> Void)? = nil
    @Environment(\.hazakuraTheme) private var theme

    enum OriginalViewMode: Hashable {
        case difference, versions
    }

    private struct OriginalDiffTaskKey: Hashable {
        let reportID: UUID
        let pair: ComparisonLineDiffPair
    }

    @State private var originalMode: OriginalViewMode = .difference
    @State private var pair: ComparisonLineDiffPair
    @State private var completedOriginalDiff: (reportID: UUID, pair: ComparisonLineDiffPair, result: LineDiff.Result)?
    @State private var showsOriginalDetails = false

    static func allowsReadingVersions(for target: Target) -> Bool {
        if case .original = target { return true }
        return false
    }

    init(
        session: WorkspaceSession,
        target: Target,
        fontSize: CGFloat = 14,
        onFontSizeChange: ((CGFloat) -> Void)? = nil
    ) {
        self.session = session
        self.target = target
        self.fontSize = fontSize
        self.onFontSizeChange = onFontSizeChange
        switch target {
        case .original(let report):
            _pair = State(initialValue: report.initialSheetDiffPair ?? report.initialPaneDiffPair)
        case .tabs:
            _pair = State(initialValue: .baselineToDraft)
        }
    }

    private var language: WorkspaceMenuLanguage {
        switch target {
        case .original(let report): return report.language
        case .tabs(let report): return report.language
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider().overlay(theme.border)
            diffContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if case .original(let report) = target, let rejection = report.diskTabRejection {
                Divider().overlay(theme.border)
                Text(verbatim: WorkspaceSession.editorAdmissionNotice(rejection, language: language))
                    .font(.callout)
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
        }
        .background(theme.paper)
        .onExitCommand(perform: close)
    }

    @ViewBuilder
    private var headerBar: some View {
        HStack(spacing: 12) {
            switch target {
            case .original(let report):
                VStack(alignment: .leading, spacing: 2) {
                    Text(language.originalComparisonHeading)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(language.title(
                        "読み取り専用・比較では原本の上書き権限を付与しません",
                        "Read-only comparison",
                        "よみとりせんよう"
                    ))
                    .font(.caption)
                    .foregroundStyle(theme.mutedText)
                }

                Picker("", selection: $originalMode) {
                    Text(language.title("行の差分", "Line Diff", "ぎょうのちがい")).tag(OriginalViewMode.difference)
                    Text(language.title("版ごとに読む", "Read by Version", "はんごとによむ")).tag(OriginalViewMode.versions)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 210)

                if originalMode == .difference {
                    Picker("", selection: $pair) {
                        ForEach(ComparisonLineDiffPair.allCases, id: \.self) { option in
                            Text(option.title(in: language)).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 360)
                }

                Button {
                    showsOriginalDetails.toggle()
                } label: {
                    Label(language.title("詳細", "Details", "しょうさい"), systemImage: "info.circle")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .popover(isPresented: $showsOriginalDetails, arrowEdge: .bottom) {
                    OriginalComparisonSummary(comparison: report.comparison, language: language)
                        .padding(16)
                        .frame(width: 420)
                }

                Spacer(minLength: 8)

                if report.comparison.diskStatus == .modified {
                    Button(language.title(
                        "ディスク版を別タブで開く",
                        "Open Disk Version",
                        "でぃすくばんをひらく"
                    )) {
                        session.openComparedDisk(report.id)
                    }
                    .controlSize(.small)
                    .disabled(!session.canOpenComparedDisk(report.id))
                }

            case .tabs(let report):
                VStack(alignment: .leading, spacing: 2) {
                    Text(language.title("タブの比較", "Tab Comparison", "たぶのくらべあわせ"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(verbatim: "\(report.beforeTitle)  →  \(report.afterTitle)")
                        .font(.caption)
                        .foregroundStyle(theme.mutedText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
            }

            Button(action: close) {
                Label(language.title("比較を閉じる", "Done", "とじる"), systemImage: "xmark")
            }
            .keyboardShortcut(.cancelAction)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.chrome)
    }

    @ViewBuilder
    private var diffContent: some View {
        switch target {
        case .original(let report):
            if originalMode == .versions {
                ComparisonVersionPreview(
                    baseline: report.comparison.baseline,
                    disk: report.comparison.disk,
                    draftSource: report.comparison.draftSource,
                    language: language
                )
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .id(report.id)
            } else {
                let currentPair = pair
                let taskKey = OriginalDiffTaskKey(reportID: report.id, pair: currentPair)
                let labels = sideLabels(for: currentPair)
                Group {
                    if let completedOriginalDiff,
                       completedOriginalDiff.reportID == report.id,
                       completedOriginalDiff.pair == currentPair {
                        SideBySideDiffPane(
                            result: completedOriginalDiff.result,
                            beforeLabel: labels.before,
                            afterLabel: labels.after,
                            language: language,
                            fontSize: fontSize,
                            onFontSizeChange: onFontSizeChange,
                            onReadByVersion: { originalMode = .versions }
                        )
                        .id(taskKey)
                    } else {
                        ProgressView(language.title("行の差分を計算しています…", "Comparing lines…", "ぎょうのちがいをしらべています…"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .task(id: taskKey) {
                    guard !Task.isCancelled, pair == currentPair,
                          completedOriginalDiff?.reportID != report.id || completedOriginalDiff?.pair != currentPair else { return }
                    let sources = currentPair.sources(in: report.comparison)
                    do {
                        let result = try await LineDiff.compare(before: sources.before, after: sources.after)
                        guard !Task.isCancelled, pair == currentPair else { return }
                        completedOriginalDiff = (report.id, currentPair, result)
                    } catch {
                        // Cancellation ends the task cleanly without publishing stale results.
                    }
                }
            }

        case .tabs(let report):
            SideBySideDiffPane(
                result: report.diff,
                beforeLabel: report.beforeTitle,
                afterLabel: report.afterTitle,
                language: language,
                fontSize: fontSize,
                onFontSizeChange: onFontSizeChange
            )
            .id(report.id)
        }
    }

    private func sideLabels(for pair: ComparisonLineDiffPair) -> (before: String, after: String) {
        switch pair {
        case .baselineToDisk:
            return (
                language.title("基準版", "Original", "きじゅんばん"),
                language.title("ディスク版", "Disk", "でぃすくばん")
            )
        case .baselineToDraft:
            return (
                language.title("基準版", "Original", "きじゅんばん"),
                language.title("編集版", "Draft", "へんしゅうばん")
            )
        case .diskToDraft:
            return (
                language.title("ディスク版", "Disk", "でぃすくばん"),
                language.title("編集版", "Draft", "へんしゅうばん")
            )
        }
    }

    private func close() {
        switch target {
        case .original(let report):
            session.dismissOriginalComparison(report.id)
        case .tabs(let report):
            session.dismissTabComparison(report.id)
        }
    }
}

/// Synchronized side-by-side (or responsive unified) diff renderer with inline character
/// emphasis, section breadcrumbs, collapsible unchanged context, and hunk navigation.
struct SideBySideDiffPane: View {
    enum LayoutPreference: Hashable {
        case sideBySide, unified
    }

    let result: LineDiff.Result
    let beforeLabel: String
    let afterLabel: String
    let language: WorkspaceMenuLanguage
    var initialLayout: LayoutPreference = .sideBySide
    var allowsPagingChangedLines = true
    var fontSize: CGFloat? = nil
    var onFontSizeChange: ((CGFloat) -> Void)? = nil
    var onReadByVersion: (() -> Void)? = nil

    @Environment(\.hazakuraTheme) private var theme
    @State private var layoutPreference: LayoutPreference
    @State private var expandedCollapseIDs: Set<String> = []
    @State private var showsAllContext = false
    @State private var activeHunkIndex = 0
    @State private var containerWidth: CGFloat = 900
    @State private var localFontSize: CGFloat = 14
    @State private var splitCache = DiffSplitCache()

    @MainActor
    private final class DiffSplitCache {
        private var cachedRows: [LineDiff.Row]?
        private var cachedSplit: [LineDiff.SplitRow] = []

        func splitRows(for rows: [LineDiff.Row]) -> [LineDiff.SplitRow] {
            if cachedRows == rows { return cachedSplit }
            let computed = LineDiff.splitRows(from: rows)
            cachedRows = rows
            cachedSplit = computed
            return computed
        }
    }

    init(
        result: LineDiff.Result,
        beforeLabel: String,
        afterLabel: String,
        language: WorkspaceMenuLanguage,
        initialLayout: LayoutPreference = .sideBySide,
        allowsPagingChangedLines: Bool = true,
        fontSize: CGFloat? = nil,
        onFontSizeChange: ((CGFloat) -> Void)? = nil,
        onReadByVersion: (() -> Void)? = nil
    ) {
        self.result = result
        self.beforeLabel = beforeLabel
        self.afterLabel = afterLabel
        self.language = language
        self.initialLayout = initialLayout
        self.allowsPagingChangedLines = allowsPagingChangedLines
        self.fontSize = fontSize
        self.onFontSizeChange = onFontSizeChange
        self.onReadByVersion = onReadByVersion
        _layoutPreference = State(initialValue: initialLayout)
        _localFontSize = State(initialValue: fontSize ?? 14)
    }

    private var activeFontSize: CGFloat {
        let raw = onFontSizeChange != nil ? (fontSize ?? localFontSize) : localFontSize
        return min(36, max(10, raw))
    }

    private func stepFontSize(_ delta: CGFloat) {
        let next = min(36, max(10, activeFontSize + delta))
        localFontSize = next
        onFontSizeChange?(next)
    }

    private var usesSideBySide: Bool {
        layoutPreference == .sideBySide && containerWidth >= 680
    }

    var body: some View {
        switch result {
        case .identical:
            statusNotice(
                symbol: "checkmark.circle",
                title: language.title("差分はありません。", "No differences found.", "ちがいはありません。")
            )
        case .rows(let rows) where rows.isEmpty:
            statusNotice(
                symbol: "checkmark.circle",
                title: language.title("差分はありません。", "No differences found.", "ちがいはありません。")
            )
        case .exceedsBudget:
            statusNotice(
                symbol: "exclamationmark.triangle",
                title: language.title(
                    "比較の上限を超えたため、行の差分を表示できません。",
                    "The comparison exceeds the limit for displaying line differences.",
                    "ひかくのじょうげんをこえたため、ぎょうのちがいをひょうじできません。"
                ),
                actionTitle: onReadByVersion != nil ? language.title(
                    "版ごとに原文を読む",
                    "Read Each Version",
                    "はんごとにげんぶんをよむ"
                ) : nil,
                action: onReadByVersion
            )
        case .rows(let rows):
            let split = splitCache.splitRows(for: rows)
            let contextRadius = showsAllContext ? split.count : 3
            let projected = LineDiff.displayItems(
                from: split,
                contextRadius: contextRadius,
                expandedCollapseIDs: expandedCollapseIDs
            )
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    toolbar(summary: projected.summary, hunkRowIDs: projected.hunkRowIDs, proxy: proxy)
                    Divider().overlay(theme.border)
                    if usesSideBySide {
                        sideBySideColumnHeaders
                        Divider().overlay(theme.border)
                    }
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(projected.items) { item in
                                displayItemView(item)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    containerWidth = width
                }
            }
        }
    }

    private func statusNotice(
        symbol: String,
        title: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(theme.accent)
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(theme.text)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func toolbar(
        summary: LineDiff.Summary,
        hunkRowIDs: [Int],
        proxy: ScrollViewProxy
    ) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                statPill("+\(summary.addedLines)", tint: theme.accent, background: theme.diffAddedBackground)
                statPill("−\(summary.removedLines)", tint: theme.danger, background: theme.diffRemovedBackground)
                if summary.modifiedLines > 0 {
                    statPill("~\(summary.modifiedLines)", tint: theme.warning, background: theme.warning.opacity(0.14))
                }
            }

            if !hunkRowIDs.isEmpty {
                Divider().frame(height: 14)
                HStack(spacing: 4) {
                    let clampedIndex = min(activeHunkIndex, hunkRowIDs.count - 1)
                    Button {
                        jumpToHunk(clampedIndex - 1, in: hunkRowIDs, proxy: proxy)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .help(language.title("前の変更箇所", "Previous Change", "まえのへんこう"))

                    Text("\(clampedIndex + 1) / \(hunkRowIDs.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(theme.mutedText)
                        .frame(minWidth: 38)

                    Button {
                        jumpToHunk(clampedIndex + 1, in: hunkRowIDs, proxy: proxy)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .help(language.title("次の変更箇所", "Next Change", "つぎのへんこう"))
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                Button {
                    stepFontSize(-1)
                } label: {
                    Image(systemName: "textformat.size.smaller")
                        .font(.caption)
                        .frame(width: 22, height: 22)
                }
                .disabled(activeFontSize <= 10)
                .help(language.title("文字を小さく", "Smaller Text", "もじをちいさく"))

                Text("\(Int(activeFontSize))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.mutedText)
                    .frame(minWidth: 20, alignment: .center)

                Button {
                    stepFontSize(1)
                } label: {
                    Image(systemName: "textformat.size.larger")
                        .font(.caption)
                        .frame(width: 22, height: 22)
                }
                .disabled(activeFontSize >= 36)
                .help(language.title("文字を大きく", "Larger Text", "もじをおおきく"))
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(theme.chrome.opacity(0.8), in: .rect(cornerRadius: 6))

            Toggle(isOn: $showsAllContext) {
                Text(showsAllContext
                     ? language.title("変更周辺のみ", "Context Only", "へんこうしゅうへん")
                     : language.title("全行を展開", "Expand All", "ぜんぎょうをてんかい"))
                    .font(.caption)
            }
            .toggleStyle(.button)
            .controlSize(.small)

            if containerWidth >= 680 {
                Picker("", selection: $layoutPreference) {
                    Text(language.title("並列", "Side by Side", "へいれつ")).tag(LayoutPreference.sideBySide)
                    Text(language.title("統合", "Unified", "とうごう")).tag(LayoutPreference.unified)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 120)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(theme.navigation.opacity(0.65))
    }

    private func statPill(_ text: String, tint: Color, background: Color) -> some View {
        Text(text)
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(background, in: .capsule)
    }

    private func jumpToHunk(_ targetIndex: Int, in hunkRowIDs: [Int], proxy: ScrollViewProxy) {
        guard !hunkRowIDs.isEmpty else { return }
        let count = hunkRowIDs.count
        let wrapped = (targetIndex % count + count) % count
        activeHunkIndex = wrapped
        withAnimation(.easeInOut(duration: 0.16)) {
            proxy.scrollTo("row-\(hunkRowIDs[wrapped])", anchor: .center)
        }
    }

    private var sideBySideColumnHeaders: some View {
        HStack(spacing: 0) {
            Text(beforeLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

            Rectangle().fill(theme.border).frame(width: 1)

            Text(afterLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(.caption.weight(.medium))
        .foregroundStyle(theme.mutedText)
        .background(theme.chrome.opacity(0.6))
    }

    @ViewBuilder
    private func displayItemView(_ item: LineDiff.DisplayItem) -> some View {
        switch item {
        case .section(_, let heading):
            HStack(spacing: 6) {
                Image(systemName: "number")
                    .font(.caption2)
                Text(heading)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(theme.mutedText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(theme.navigation.opacity(0.5))
            .overlay(alignment: .bottom) { Rectangle().fill(theme.border.opacity(0.6)).frame(height: 1) }

        case .collapsed(let id, _, let count):
            Button {
                expandedCollapseIDs.insert(id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "ellipsis")
                    Text(language.title("未変更の \(count) 行を展開", "Show \(count) unchanged lines", "へんこうなしの \(count) ぎょうをてんかい"))
                }
                .font(.caption)
                .foregroundStyle(theme.mutedText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(theme.hover.opacity(0.5))
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) { Rectangle().fill(theme.border.opacity(0.5)).frame(height: 1) }

        case .row(let row):
            if usesSideBySide {
                SideBySideSplitRowView(
                    row: row,
                    fontSize: activeFontSize,
                    allowsPaging: allowsPagingChangedLines && row.kind != .unchanged,
                    language: language
                )
                .id("row-\(row.id)")
            } else {
                UnifiedSplitRowView(
                    row: row,
                    fontSize: activeFontSize,
                    allowsPaging: allowsPagingChangedLines && row.kind != .unchanged,
                    language: language
                )
                .id("row-\(row.id)")
            }
        }
    }
}

private struct SideBySideSplitRowView: View {
    let row: LineDiff.SplitRow
    let fontSize: CGFloat
    let allowsPaging: Bool
    let language: WorkspaceMenuLanguage
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            DiffLineCell(
                lineNumber: row.beforeLine,
                text: row.beforeText,
                ending: row.beforeEnding,
                highlight: row.beforeHighlight,
                marker: leftMarker,
                fontSize: fontSize,
                background: leftBackground,
                highlightColor: theme.diffRemovedHighlight,
                showsEndingBadge: showsEndingDifference,
                allowsPaging: allowsPaging,
                language: language
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Rectangle().fill(theme.border).frame(width: 1)

            DiffLineCell(
                lineNumber: row.afterLine,
                text: row.afterText,
                ending: row.afterEnding,
                highlight: row.afterHighlight,
                marker: rightMarker,
                fontSize: fontSize,
                background: rightBackground,
                highlightColor: theme.diffAddedHighlight,
                showsEndingBadge: showsEndingDifference,
                allowsPaging: allowsPaging,
                language: language
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .bottom) {
            if row.kind != .unchanged {
                Rectangle().fill(theme.border.opacity(0.35)).frame(height: 1)
            }
        }
    }

    private var showsEndingDifference: Bool {
        guard let lhs = row.beforeEnding, let rhs = row.afterEnding else { return false }
        return lhs != rhs
    }

    private var leftMarker: String {
        switch row.kind {
        case .unchanged, .added: return ""
        case .removed, .modified: return "−"
        }
    }

    private var rightMarker: String {
        switch row.kind {
        case .unchanged, .removed: return ""
        case .added, .modified: return "+"
        }
    }

    private var leftBackground: Color {
        switch row.kind {
        case .removed, .modified: return theme.diffRemovedBackground
        case .added: return theme.navigation.opacity(0.28)
        case .unchanged: return .clear
        }
    }

    private var rightBackground: Color {
        switch row.kind {
        case .added, .modified: return theme.diffAddedBackground
        case .removed: return theme.navigation.opacity(0.28)
        case .unchanged: return .clear
        }
    }
}

private struct UnifiedSplitRowView: View {
    let row: LineDiff.SplitRow
    let fontSize: CGFloat
    let allowsPaging: Bool
    let language: WorkspaceMenuLanguage
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            if let beforeText = row.beforeText, row.kind != .added {
                DiffLineCell(
                    lineNumber: row.beforeLine,
                    text: beforeText,
                    ending: row.beforeEnding,
                    highlight: row.beforeHighlight,
                    marker: row.kind == .unchanged ? "·" : "−",
                    fontSize: fontSize,
                    background: row.kind == .unchanged ? .clear : theme.diffRemovedBackground,
                    highlightColor: theme.diffRemovedHighlight,
                    showsEndingBadge: row.beforeEnding != row.afterEnding && row.kind != .unchanged,
                    allowsPaging: allowsPaging,
                    language: language
                )
            }
            if let afterText = row.afterText, row.kind == .added || row.kind == .modified {
                DiffLineCell(
                    lineNumber: row.afterLine,
                    text: afterText,
                    ending: row.afterEnding,
                    highlight: row.afterHighlight,
                    marker: "+",
                    fontSize: fontSize,
                    background: theme.diffAddedBackground,
                    highlightColor: theme.diffAddedHighlight,
                    showsEndingBadge: row.beforeEnding != row.afterEnding,
                    allowsPaging: allowsPaging,
                    language: language
                )
            }
        }
    }
}

private struct DiffLineCell: View {
    private static let byteLimit = 1_024
    let lineNumber: Int?
    let text: String?
    let ending: LineDiff.Row.Ending?
    let highlight: LineDiff.UTF16Span?
    let marker: String
    let fontSize: CGFloat
    let background: Color
    let highlightColor: Color
    let showsEndingBadge: Bool
    let allowsPaging: Bool
    let language: WorkspaceMenuLanguage

    @Environment(\.hazakuraTheme) private var theme
    @State private var pageStart: String.Index?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: lineNumber.map(String.init) ?? "")
                .font(.system(size: max(10, fontSize - 2)).monospacedDigit())
                .foregroundStyle(theme.faintText)
                .frame(width: max(38, fontSize * 2.7), alignment: .trailing)

            Text(verbatim: marker)
                .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
                .foregroundStyle(markerColor)
                .frame(width: max(14, fontSize * 0.9), alignment: .center)

            lineBody
                .frame(maxWidth: .infinity, alignment: .leading)

            if showsEndingBadge, let ending {
                Text(endingBadge(ending))
                    .font(.caption2.monospaced())
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(theme.hover, in: .rect(cornerRadius: 3))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, max(3.5, fontSize * 0.25))
        .background(background)
    }

    private var markerColor: Color {
        switch marker {
        case "+": return theme.accent
        case "−": return theme.danger
        default: return theme.faintText
        }
    }

    @ViewBuilder
    private var lineBody: some View {
        if let text {
            let preview = BoundedTextPreview(source: text, byteLimit: Self.byteLimit, startingAt: pageStart)
            VStack(alignment: .leading, spacing: 2) {
                if preview.text.isEmpty {
                    Text(verbatim: " ")
                        .font(.system(size: fontSize, design: .monospaced))
                } else {
                    Text(styledText(preview.text, fullSource: text))
                        .font(.system(size: fontSize, design: .monospaced))
                        .lineSpacing(max(2, fontSize * 0.22))
                        .foregroundStyle(theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if allowsPaging, pageStart != nil || preview.nextPageStart != nil {
                    HStack(spacing: 8) {
                        if pageStart != nil {
                            Button(language.title("行頭に戻る", "Line Start", "ぎょうとうへ")) {
                                pageStart = nil
                            }
                        }
                        if let next = preview.nextPageStart {
                            Button(language.title("続きを見る", "More", "つづきをみる")) {
                                pageStart = next
                            }
                        }
                    }
                    .controlSize(.mini)
                }
            }
        } else {
            Text(verbatim: "")
                .font(.system(size: fontSize, design: .monospaced))
        }
    }

    private func styledText(_ visible: String, fullSource: String) -> AttributedString {
        var attributed = AttributedString(visible)
        guard let highlight, highlight.length > 0 else { return attributed }
        let baseOffset = pageStart.map { fullSource.utf16.distance(from: fullSource.startIndex, to: $0) } ?? 0
        let shifted = NSRange(location: highlight.location - baseOffset, length: highlight.length)
        let clamped = NSIntersectionRange(shifted, NSRange(location: 0, length: visible.utf16.count))
        guard clamped.length > 0,
              let swiftRange = Range(clamped, in: visible),
              let attrRange = Range(swiftRange, in: attributed) else {
            return attributed
        }
        attributed[attrRange].backgroundColor = highlightColor
        return attributed
    }

    private func endingBadge(_ ending: LineDiff.Row.Ending) -> String {
        switch ending {
        case .none: return "EOF"
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }
}
