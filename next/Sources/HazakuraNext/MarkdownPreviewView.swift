import CoreGraphics
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

struct MarkdownPreviewView: View {
    @Environment(\.hazakuraTheme) private var theme
    private let onClose: () -> Void
    @State private var phase = Phase.loading
    @State private var revealRejected = false
    @State private var isClosing = false

    private let title: String
    private let source: String
    private let readingResume: MarkdownReadingResume
    private let initialTextSize: MarkdownReaderTextSize
    private let preservesSoftBreaks: Bool
    private let language: WorkspaceMenuLanguage
    private let isCurrent: () -> Bool
    private let workspaceFigureIndex: (() -> Int?)?
    private let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
    private let onOpenLink: ((URL) -> Void)?
    private let rememberReadingBlock: (Int, MarkdownReadingAnchor?) -> Void
    private let reveal: (MarkdownPreview.HeadingLocation) -> Bool

    private enum Phase {
        case loading
        case rendered(blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline,
                      resume: MarkdownReadingResume.Resolution)
        case plainSource
        case unavailable(MarkdownPreview.Limit)
        case cancelled
    }

    init(
        title: String, source: String, readingResume: MarkdownReadingResume, initialTextSize: MarkdownReaderTextSize,
        preservesSoftBreaks: Bool = true,
        language: WorkspaceMenuLanguage, isCurrent: @escaping () -> Bool, onClose: @escaping () -> Void,
        workspaceFigureIndex: (() -> Int?)? = nil,
        workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)? = nil,
        onOpenLink: ((URL) -> Void)? = nil,
        rememberReadingBlock: @escaping (Int, MarkdownReadingAnchor?) -> Void,
        reveal: @escaping (MarkdownPreview.HeadingLocation) -> Bool
    ) {
        self.title = title
        self.source = source
        self.readingResume = readingResume
        self.initialTextSize = initialTextSize
        self.preservesSoftBreaks = preservesSoftBreaks
        self.language = language
        self.onClose = onClose
        self.isCurrent = isCurrent
        self.workspaceFigureIndex = workspaceFigureIndex
        self.workspaceImage = workspaceImage
        self.onOpenLink = onOpenLink
        self.rememberReadingBlock = rememberReadingBlock
        self.reveal = reveal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if case .rendered = phase {
                // Rendered reading pane supplies its own unified slim top bar.
            } else {
                HStack {
                    header
                    Spacer()
                    closeButton
                }
                .padding(.horizontal, 20)
                .padding(.top, 26)
                .padding(.bottom, 12)
                Divider()
            }
            if revealRejected {
                revealWarning
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.windowBackground)
        // Each reader presentation owns one immutable snapshot and its render task.
        .task(priority: .userInitiated) { await render() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(language.title("読書モード", "Reader", "どくしょもーど"))
                .font(.caption)
            Text(verbatim: title)
                .font(.title2)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            if case .plainSource = phase {
                Text(language.title("長い原稿のため原文を表示しています。", "Showing plain text for this long manuscript.",
                                    "ながいげんこうのためげんぶんをひょうじしています。"))
                    .font(.callout)
            }
        }
    }

    private var closeButton: some View {
        Button(language.title("編集に戻る", "Return to Editor", "へんしゅうにもどる"), action: close)
            .keyboardShortcut(.cancelAction)
    }

    private var revealWarning: some View {
        let message = language.title(
            "原文の位置を確認できなかったため、移動していません。",
            "Could not verify the source location. No jump was made.",
            "げんぶんのばしょをかくにんできなかったため、いどうしていません。"
        )
        return Label(message, systemImage: "info.circle").font(.callout)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            loadingNotice
        case .cancelled:
            notice(language.title("プレビューの作成を中止しました。", "Preview creation was canceled.", "ぷれびゅーをつくるのをちゅうししました。"))
        case .unavailable(let limit):
            notice(unavailableMessage(for: limit))
        case .plainSource:
            TextKitEditor(initialText: source, isReadOnly: true, canEdit: { false }, onChange: { _ in })
                .accessibilityLabel(language.title("原文（読み取り専用）", "Source (Read Only)", "げんぶん（よみとりせんよう）"))
        case .rendered(let blocks, let outline, let resume):
            renderedContent(blocks: blocks, outline: outline, resume: resume)
        }
    }

    private var loadingNotice: some View {
        let progress = language.title("プレビューを作成しています…", "Preparing preview…", "ぷれびゅーをつくっています…")
        let hint = language.title("「閉じる」または Esc キーで中止できます。", "Choose Close or press Esc to cancel.", "「とじる」または Esc きーでちゅうしできます。")
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(progress)
            Text(hint).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private func unavailableMessage(for limit: MarkdownPreview.Limit) -> String {
        switch limit {
        case .parseFailed:
            language.title(
                "Markdownを読み取れなかったため、プレビューを表示できません。原文は元の画面で確認できます。",
                "Could not parse the Markdown to display a preview. You can still read the source in the editor.",
                "Markdownをよみとれなかったため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        case .inputTooLarge:
            language.title(
                "原稿の大きさが上限を超えたため、プレビューを表示できません。原文は元の画面で確認できます。",
                "The manuscript exceeds the preview size limit. You can still read the source in the editor.",
                "げんこうがおおきすぎるため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        case .tooManyBlocks:
            language.title(
                "表示する項目数が上限を超えたため、プレビューを表示できません。原文は元の画面で確認できます。",
                "The manuscript has too many blocks to preview. You can still read the source in the editor.",
                "ひょうじするこうもくがおおすぎるため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        case .tooComplex:
            language.title(
                "文書の構造が複雑すぎるため、プレビューを表示できません。原文は元の画面で確認できます。",
                "The manuscript structure is too complex to preview. You can still read the source in the editor.",
                "げんこうのつくりがふくざつすぎるため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        }
    }

    @ViewBuilder
    private func renderedContent(blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline,
                                 resume: MarkdownReadingResume.Resolution) -> some View {
        if resume == .unavailable {
            let message = language.title(
                "原稿が変わり、前の読書位置を特定できなかったため、先頭から表示します。",
                "The manuscript changed and your last reading position couldn’t be found. Showing it from the beginning.",
                "げんこうがかわり、まえによんでいたばしょがわからなかったため、はじめからひょうじします。"
            )
            Label(message, systemImage: "info.circle").font(.callout)
        }
        if blocks.isEmpty {
            notice(language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
        } else {
            MarkdownPreviewReadingPane(
                title: title,
                blocks: blocks, outline: outline, readingBlockIndex: resume.blockIndex,
                initialTextSize: initialTextSize, language: language,
                workspaceFigureIndex: workspaceFigureIndex, workspaceImage: workspaceImage,
                onOpenLink: onOpenLink,
                onClose: close,
                rememberReadingBlock: { index in
                    rememberReadingBlock(index, MarkdownReadingAnchor.capture(blockIndex: index, in: blocks))
                },
                readerIsCurrent: { !isClosing && isCurrent() }
            ) { location in
                if reveal(location) { close() }
                else { revealRejected = true }
            }
        }
    }

    private func close() {
        isClosing = true
        if case .loading = phase { phase = .cancelled }
        onClose()
    }

    private func notice(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .padding(12)
    }

    private func render() async {
        guard !Task.isCancelled, !isClosing, isCurrent(), case .loading = phase else { return }
        let outcome: Phase
        do {
            let projection = try await MarkdownPreview.renderForReader(
                source, includesSiblingImages: workspaceImage != nil,
                preservesSoftBreaks: preservesSoftBreaks, includesLinkDestinations: onOpenLink != nil
            )
            guard !Task.isCancelled, !isClosing, isCurrent() else { return }
            switch projection {
            case .rendered(let blocks):
                let outline = MarkdownPreviewOutline(blocks: blocks)
                outcome = .rendered(blocks: blocks, outline: outline,
                                    resume: readingResume.resolve(in: blocks))
            case .unavailable(let limit):
                switch limit {
                case .inputTooLarge, .tooManyBlocks, .tooComplex:
                    outcome = await Self.admitsPlainSource(source) ? .plainSource : .unavailable(limit)
                case .parseFailed:
                    outcome = .unavailable(limit)
                }
            }
        } catch is CancellationError {
            outcome = .cancelled
        } catch {
            outcome = .unavailable(.parseFailed)
        }
        // Dismissing the sheet cancels the task; also suppress publication during dismissal.
        guard !Task.isCancelled, !isClosing, isCurrent(), case .loading = phase else { return }
        phase = outcome
    }

    @concurrent
    private nonisolated static func admitsPlainSource(_ source: String) async -> Bool {
        let byteLimit = 16 * 1024 * 1024
        guard !Task.isCancelled, source.utf8.prefix(byteLimit + 1).count <= byteLimit else { return false }
        return EditorSourceAdmission.rejection(for: source) == nil
    }
}

private struct MarkdownPreviewReadingPane: View {
    @Environment(\.hazakuraTheme) private var theme
    let title: String
    let blocks: [MarkdownPreview.Block]
    let outline: MarkdownPreviewOutline
    let language: WorkspaceMenuLanguage
    let workspaceFigureIndex: (() -> Int?)?
    let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
    let onOpenLink: ((URL) -> Void)?
    let onClose: () -> Void
    let rememberReadingBlock: (Int) -> Void
    let readerIsCurrent: () -> Bool
    let reveal: (MarkdownPreview.HeadingLocation) -> Void
    @State private var showsOutline = false
    @State private var readingBlock: Int
    @State private var pageJumpID = UUID()
    @State private var prefersSpread = false
    @State private var textSize: MarkdownReaderTextSize
    @State private var showsTypographyPopover = false
    @State private var showsSearch = false
    @State private var searchQuery = ""
    @State private var searchRequest: MarkdownReaderSearch.Request?
    @State private var searchResult: MarkdownReaderSearch.Result?
    @State private var searchSelection = 0
    @FocusState private var searchFieldFocused: Bool

    init(
        title: String,
        blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline,
        readingBlockIndex: Int?, initialTextSize: MarkdownReaderTextSize, language: WorkspaceMenuLanguage,
        workspaceFigureIndex: (() -> Int?)?,
        workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?,
        onOpenLink: ((URL) -> Void)?,
        onClose: @escaping () -> Void,
        rememberReadingBlock: @escaping (Int) -> Void,
        readerIsCurrent: @escaping () -> Bool, reveal: @escaping (MarkdownPreview.HeadingLocation) -> Void
    ) {
        self.title = title
        self.blocks = blocks
        self.outline = outline
        self.language = language
        self.workspaceFigureIndex = workspaceFigureIndex
        self.workspaceImage = workspaceImage
        self.onOpenLink = onOpenLink
        self.onClose = onClose
        self.rememberReadingBlock = rememberReadingBlock
        self.readerIsCurrent = readerIsCurrent
        self.reveal = reveal
        _textSize = State(initialValue: initialTextSize)
        if let readingBlockIndex, blocks.indices.contains(readingBlockIndex) {
            _readingBlock = State(initialValue: readingBlockIndex)
        } else {
            _readingBlock = State(initialValue: blocks.startIndex)
        }
    }

    private func toggleSearch() {
        showsSearch.toggle()
        if !showsSearch {
            searchFieldFocused = false
            searchQuery = ""
            clearSearchResult()
        }
    }

    private func closeSearch() {
        guard showsSearch else { return }
        showsSearch = false
        searchFieldFocused = false
        searchQuery = ""
        clearSearchResult()
    }

    private func jump(to blockIndex: Int) {
        guard readerIsCurrent(), blocks.indices.contains(blockIndex) else { return }
        pageJumpID = UUID()
        recordReadingBlock(blockIndex)
    }

    private func recordReadingBlock(_ blockIndex: Int) {
        guard readerIsCurrent() else { return }
        readingBlock = blockIndex
        rememberReadingBlock(blockIndex)
    }

    private var activeSearchBlock: Int? {
        guard case .matches(let matches) = searchResult, matches.indices.contains(searchSelection) else { return nil }
        return matches[searchSelection]
    }

    private func submitSearch() {
        clearSearchResult()
        searchRequest = MarkdownReaderSearch.Request(query: searchQuery)
    }

    private func clearSearchResult() {
        searchRequest = nil
        searchResult = nil
        searchSelection = 0
    }

    private func moveSearchSelection(by step: Int) {
        guard case .matches(let matches) = searchResult else { return }
        let next = searchSelection + step
        guard matches.indices.contains(next) else { return }
        searchSelection = next
        jump(to: matches[next])
    }

    var body: some View {
        let submitted = searchRequest
        let displayedSize = textSize
        VStack(alignment: .leading, spacing: 10) {
            readingTopBar
            if showsSearch {
                searchControls
                    .padding(.horizontal, 16)
            }
            HStack(alignment: .top, spacing: 12) {
                if showsOutline {
                    outlineList { entry in jump(to: entry.id) }
                        .frame(width: 210)
                        .background(theme.paper, in: .rect(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10).strokeBorder(theme.border, lineWidth: 1)
                        }
                }
                MarkdownReaderPagePane(
                    blocks: blocks, readingBlock: readingBlock, jumpID: pageJumpID, activeSearchBlock: activeSearchBlock,
                    isCurrent: { textSize == displayedSize && readerIsCurrent() },
                    jump: jump(to:), reveal: reveal, textSize: displayedSize, language: language,
                    workspaceFigureIndex: workspaceFigureIndex, workspaceImage: workspaceImage,
                    prefersSpread: $prefersSpread,
                    showsFooterSpreadToggle: false,
                    onOpenLink: onOpenLink,
                    onToggleSearch: {
                        if !showsSearch { showsSearch = true }
                        searchFieldFocused = true
                    },
                    onClose: {
                        if showsSearch { closeSearch() } else { onClose() }
                    },
                    onEscapeInTextField: closeSearch
                )
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .task(id: submitted?.id) {
            guard let submitted, submitted.isActive(searchRequest, readerIsCurrent: readerIsCurrent) else { return }
            guard let result = try? await MarkdownReaderSearch.search(submitted.query, in: blocks),
                  submitted.isActive(searchRequest, readerIsCurrent: readerIsCurrent) else { return }
            searchResult = result
            if case .matches(let matches) = result, let first = matches.first { jump(to: first) }
        }
    }

    private var searchText: String { language.title("本文を検索", "Search Text", "ほんぶんをけんさく") }

    private var readingTopBar: some View {
        let outlineLabel = showsOutline ? language.title("目次を隠す", "Hide Contents", "もくじをかくす")
                                        : language.title("目次を表示", "Show Contents", "もくじをひょうじ")
        let searchLabel = showsSearch ? language.title("検索を閉じる", "Close Search", "けんさくをとじる") : searchText
        return HStack(spacing: 12) {
            Button(action: onClose) {
                Label(language.title("編集に戻る", "Return to Editor", "へんしゅうにもどる"), systemImage: "chevron.backward")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)

            Text(verbatim: title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 8)

            if !outline.entries.isEmpty {
                HazakuraIconButton(systemImage: "list.bullet.indent", label: outlineLabel, isOn: showsOutline) {
                    showsOutline.toggle()
                }
            }
            HazakuraIconButton(systemImage: "magnifyingglass", label: searchLabel,
                               help: searchLabel + " (⌘F)", isOn: showsSearch) {
                toggleSearch()
            }
            HazakuraIconButton(systemImage: "textformat.size",
                               label: language.title("表示設定", "Display Settings", "ひょうじせってい"),
                               isOn: showsTypographyPopover) {
                showsTypographyPopover.toggle()
            }
            .popover(isPresented: $showsTypographyPopover, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    MarkdownReaderTextSizePicker(language: language, selection: Binding(
                        get: { textSize }, set: { if readerIsCurrent() { textSize = $0 } }
                    ))
                    Toggle(language.title("見開き表示", "Two-Page Spread", "みひらきひょうじ"),
                           isOn: Binding(get: { prefersSpread }, set: { enabled in
                               guard readerIsCurrent() else { return }
                               prefersSpread = enabled
                           }))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                .padding(14)
                .frame(minWidth: 220)
            }
        }
        .padding(.leading, 82)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 1)
        }
    }

    private var searchControls: some View {
        let label = language.title("プレビュー本文の検索", "Search Preview Text", "ぷれびゅーほんぶんのけんさく")
        return VStack(alignment: .leading, spacing: 4) {
            searchInput
            searchStatus
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var searchInput: some View {
        let label = language.title("検索", "Search", "けんさく")
        let hint = language.title(
            "開いた原稿の表示テキストを、章をまたいで検索します。",
            "Searches the displayed text of the open manuscript across chapters.",
            "ひらいたげんこうのひょうじされたもじを、しょうをまたいでけんさくします。"
        )
        return HStack(spacing: 8) {
            TextField(searchText, text: Binding(get: { searchQuery }, set: { query in
                guard !searchQuery.utf8.elementsEqual(query.utf8) else { return }
                searchQuery = query
                clearSearchResult()
            }))
            .focused($searchFieldFocused)
            .onAppear { searchFieldFocused = true }
            .onSubmit {
                if searchResult != nil { moveSearchSelection(by: 1) }
                else { submitSearch() }
            }
            Button(label, action: submitSearch)
                .disabled(searchRequest != nil && searchResult == nil)
                .accessibilityHint(hint)
        }
    }

    @ViewBuilder
    private var searchStatus: some View {
        switch searchResult {
        case .emptyQuery:
            Text(language.title("検索する語句を入力してください。", "Enter a search term.", "けんさくすることばをいれてください。"))
        case .queryTooLong:
            let limit = MarkdownReaderSearch.queryByteLimit
            Text(language.title(
                "検索語句が長すぎます（UTF-8で\(limit)バイトまで）。",
                "The search term is too long (limit: \(limit) UTF-8 bytes).",
                "けんさくすることばがながすぎます（UTF-8で\(limit)ばいとまで）。"
            ))
        case .matches(let matches) where matches.isEmpty:
            Text(language.title("一致する箇所はありません。", "No matches.", "いっちするところはありません。"))
        case .matches(let matches):
            matchNavigation(total: matches.count)
        case nil:
            if searchRequest != nil {
                ProgressView(language.title("検索中…", "Searching…", "けんさくちゅう…"))
            }
        }
    }

    private func matchNavigation(total: Int) -> some View {
        let number = searchSelection + 1
        let previous = language.title("前の一致へ", "Previous Match", "まえのいっちへ")
        let next = language.title("次の一致へ", "Next Match", "つぎのいっちへ")
        let count = language.title("一致した箇所：\(number) / \(total)", "Match \(number) of \(total)", "いっちしたところ：\(number) / \(total)")
        return HStack(spacing: 8) {
            Button(previous, systemImage: "chevron.up") { moveSearchSelection(by: -1) }
                .labelStyle(.iconOnly)
                .disabled(searchSelection == 0)
            Button(next, systemImage: "chevron.down") { moveSearchSelection(by: 1) }
                .labelStyle(.iconOnly)
                .disabled(number >= total)
            Text(count).monospacedDigit()
        }
    }

    private var emptyHeading: String {
        language.title("（見出しの本文なし）", "(No heading text)", "（みだしのほんぶんなし）")
    }

    private func outlineList(_ jump: @escaping (MarkdownPreviewOutline.Entry) -> Void) -> some View {
        let label = language.title("目次", "Table of Contents", "もくじ")
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                ForEach(outline.entries.enumerated(), id: \.element.id) { item in
                    outlineButton(item.element, number: item.offset + 1, jump: jump)
                }
            }
            .padding(6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func outlineButton(_ entry: MarkdownPreviewOutline.Entry, number: Int,
                               jump: @escaping (MarkdownPreviewOutline.Entry) -> Void) -> some View {
        let detail = if let line = entry.sourceLine {
            language.title("原文 \(line) 行目", "Source Line \(line)", "げんぶん \(line) ぎょうめ")
        } else {
            language.title("見出し \(number)", "Heading \(number)", "みだし \(number)")
        }
        let hint = language.title(
            "プレビュー本文の見出しに移動します。", "Jumps to this heading in the preview.", "ぷれびゅーほんぶんのみだしにいどうします。"
        )
        return Button {
            jump(entry)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: entry.title.isEmpty ? emptyHeading : entry.title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(2)
            .padding(.leading, CGFloat(entry.level - 1) * 7)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityLabel(outlineLabel(entry, number: number))
        .accessibilityHint(hint)
    }

    private func outlineLabel(_ entry: MarkdownPreviewOutline.Entry, number: Int) -> Text {
        let title = entry.title.isEmpty ? language.title("見出しの本文なし", "No heading text", "みだしのほんぶんなし") : entry.title
        let level = entry.level
        let description = if let line = entry.sourceLine {
            language.title(
                "見出し \(number)、レベル \(level)、\(title)、原文 \(line) 行目",
                "Heading \(number), level \(level), \(title), source line \(line)",
                "みだし \(number)、れべる \(level)、\(title)、げんぶん \(line) ぎょうめ"
            )
        } else {
            language.title("見出し \(number)、レベル \(level)、\(title)", "Heading \(number), level \(level), \(title)",
                           "みだし \(number)、れべる \(level)、\(title)")
        }
        return Text(verbatim: description)
    }

}

struct MarkdownReaderWorkspaceFigure: View {
    let image: CGImage
    let fallback: String
    var isSearchResult = false

    var body: some View {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(1, 320 / height)
        return labelledImage
            .resizable()
            .scaledToFit()
            .frame(maxWidth: width * scale, maxHeight: height * scale, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(isSearchResult ? [.isSelected] : [])
            .modifier(MarkdownReaderSearchHighlight(isSearchResult: isSearchResult))
    }

    private var labelledImage: Image {
        if let altText {
            Image(image, scale: 1, label: Text(verbatim: altText))
        } else {
            Image(decorative: image, scale: 1)
        }
    }

    private var altText: String? {
        // The projection preserves its text fallback for search and revocation. Strip only its image annotation.
        let prefix = "［画像："
        let scalars = fallback.unicodeScalars
        guard scalars.starts(with: prefix.unicodeScalars), scalars.last == "］" else { return nil }
        let alt = scalars.dropFirst(prefix.unicodeScalars.count).dropLast().filter { scalar in
            scalar != "\u{FFFC}" && !scalar.properties.isBidiControl &&
                (scalar.properties.isWhitespace || scalar.properties.generalCategory != .control)
        }
        let label = String(String.UnicodeScalarView(alt)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return label.isEmpty ? nil : label
    }
}

/// The whole text row, including actions whose height contributes to pagination.
struct MarkdownReaderBlockRow: View {
    let block: MarkdownPreview.Block
    let isSearchResult: Bool
    let reveal: ((MarkdownPreview.HeadingLocation) -> Void)?
    var textSize: MarkdownReaderTextSize = .standard
    var onOpenLink: ((URL) -> Void)? = nil
    var language: WorkspaceMenuLanguage = .japanese
    @Environment(\.hazakuraTheme) private var theme
    @State private var isHovering = false

    var body: some View {
        let revealTitle = block.headingLocation.map {
            language.title("原文の\($0.line)行目へ", "Go to Source Line \($0.line)", "げんぶんの\($0.line)ぎょうめへ")
        }
        MarkdownPreviewBlockView(block: block, textSize: textSize, onOpenLink: onOpenLink, language: language)
            .accessibilityAddTraits(isSearchResult ? [.isSelected] : [])
            .overlay(alignment: .topTrailing) {
                if let reveal, let location = block.headingLocation, isHovering, let revealTitle {
                    Button {
                        reveal(location)
                    } label: {
                        Image(systemName: "pencil.line")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.mutedText)
                            .padding(5)
                            .background(theme.surface.opacity(0.92), in: .capsule)
                            .overlay { Capsule().strokeBorder(theme.border, lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                    .help(revealTitle)
                    .accessibilityLabel(revealTitle)
                }
            }
            .onHover { isHovering = $0 }
            .contextMenu {
                if let reveal, let location = block.headingLocation, let revealTitle {
                    Button(revealTitle, systemImage: "pencil.line") { reveal(location) }
                }
            }
            .accessibilityAction(named: Text(revealTitle ?? "")) {
                if let reveal, let location = block.headingLocation { reveal(location) }
            }
            .modifier(MarkdownReaderSearchHighlight(isSearchResult: isSearchResult))
    }
}

private struct MarkdownReaderSearchHighlight: ViewModifier {
    @Environment(\.hazakuraTheme) private var theme
    let isSearchResult: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if isSearchResult {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(theme.accent, lineWidth: 2)
                    .padding(-4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct MarkdownPreviewAnnotations {
    let language: WorkspaceMenuLanguage

    var quote: String { language.title("引用", "Quote", "いんよう") }
    var divider: String { language.title("区切り線", "Divider", "くぎりせん") }
    var table: String { language.title("表", "Table", "ひょう") }
    var emptyCell: String { language.title("空欄", "Empty cell", "くうらん") }
    var markerSeparator: String { language.title("、", ", ", "、") }

    func listItem(_ marker: String) -> String {
        if marker == "•" { return language.title("箇条書きの項目", "Bullet item", "かじょうがきのこうもく") }
        return language.title("リスト項目：", "List item: ", "りすとこうもく：") + marker
    }

    func codeBlock(_ text: String) -> String {
        language.title("コードブロック：", "Code block: ", "こーどぶろっく：") + text
    }

    func unsupported(_ kind: MarkdownPreview.Unsupported) -> String {
        switch kind {
        case .table:
            language.title("この表は表示できません。", "This table cannot be displayed.", "このひょうはひょうじできません。")
        case .html:
            language.title("HTMLの表示には対応していません。", "HTML is not displayed.", "HTMLはひょうじしません。")
        case .other:
            language.title("このMarkdown記法には対応していません。", "This Markdown syntax is not supported.", "このMarkdownのかきかたにはたいおうしていません。")
        }
    }
}

struct MarkdownPreviewBlockSpacing {
    static func topSpacing(before block: MarkdownPreview.Block, previous: MarkdownPreview.Block?) -> CGFloat {
        guard let previous else { return 0 }
        if isSameList(block, previous) { return 5 }
        switch block.kind {
        case .heading(let level):
            return level <= 2 ? 24 : 18
        case .codeBlock, .table, .thematicBreak:
            return 16
        case .paragraph, .unsupported:
            if case .heading = previous.kind { return 8 }
            if previous.kind == .codeBlock || previous.kind == .table || previous.kind == .thematicBreak { return 16 }
            return 14
        }
    }

    private static func isSameList(_ block: MarkdownPreview.Block, _ previous: MarkdownPreview.Block) -> Bool {
        guard let currentID = listID(for: block), let previousID = listID(for: previous) else { return false }
        return currentID == previousID
    }

    private static func listID(for block: MarkdownPreview.Block) -> Int? {
        for container in block.containers.reversed() {
            if case .listItem(let item) = container { return item.listID }
        }
        return nil
    }
}

struct MarkdownPreviewBlockView: View {
    let block: MarkdownPreview.Block
    var textSize: MarkdownReaderTextSize = .standard
    var panePoints: CGFloat?
    var paneWidth: CGFloat?
    var onOpenLink: ((URL) -> Void)? = nil
    private var fonts: MarkdownBlockTypography { .init(points: panePoints ?? (textSize == .large ? 20 : 15)) }
    let language: WorkspaceMenuLanguage
    @Environment(\.hazakuraTheme) private var theme

    private var annotations: MarkdownPreviewAnnotations { .init(language: language) }
    private var isQuote: Bool {
        block.containers.contains {
            if case .quote = $0 { return true }
            return false
        }
    }
    private var isHeading: Bool {
        if case .heading = block.kind { return true }
        return false
    }

    var body: some View {
        if case .heading(let level) = block.kind {
            row
                .accessibilityHeading(accessibilityLevel(for: level))
                .accessibilityAddTraits(.isHeader)
        } else {
            row
        }
    }

    private var row: some View {
        let markers = containerMarkers
        return VStack(alignment: .leading, spacing: 4) {
            // Keep room for the body even for heavily nested items.
            if markers.count > 3 { markerText(markers) }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !markers.isEmpty && markers.count <= 3 { markerText(markers) }
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, CGFloat(min(block.containers.count, 4)) * 12 + (isQuote ? 10 : 0))
        .padding(.horizontal, isQuote ? 10 : 0)
        .padding(.vertical, isQuote ? 7 : 0)
        .background(isQuote ? theme.accentSoft.opacity(0.58) : .clear, in: .rect(cornerRadius: 5))
        .overlay(alignment: .leading) {
            if isQuote {
                Capsule()
                    .fill(theme.accent)
                    .frame(width: 2.5)
                    .padding(.vertical, 5)
            }
        }
        .accessibilityElement(children: block.kind == .table ? .contain : .combine)
        .environment(\.openURL, OpenURLAction { url in
            onOpenLink?(url)
            return .handled
        })
    }

    private typealias ContainerMarker = (symbol: String, label: String)

    private var containerMarkers: [ContainerMarker] {
        // Keep the model's outside-to-inside order and each newly opened list marker.
        block.containers.compactMap { container in
            switch container {
            case .quote:
                ("│", annotations.quote)
            case .listItem(let item):
                item.marker.map { marker in (marker, annotations.listItem(marker)) }
            }
        }
    }

    private func markerText(_ markers: [ContainerMarker]) -> some View {
        let symbols = Text(verbatim: markers.map(\.symbol).joined(separator: " "))
        return Group {
            if panePoints != nil || textSize == .large { symbols.font(fonts.bodyFont) } else { symbols }
        }
        .monospacedDigit()
        .foregroundStyle(theme.accent.opacity(0.9))
        .accessibilityLabel(Text(verbatim: markers.map(\.label).joined(separator: annotations.markerSeparator)))
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .heading(let level):
            VStack(alignment: .leading, spacing: level <= 2 ? 6 : 0) {
                Text(styledText(block.runs, baseFont: baseFont))
                    .lineSpacing(max(2, fonts.points * 0.14))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(theme.text)
                if level == 1 {
                    Rectangle()
                        .fill(theme.accent.opacity(0.32))
                        .frame(height: 1.5)
                        .accessibilityHidden(true)
                } else if level == 2 {
                    Rectangle()
                        .fill(theme.border)
                        .frame(height: 1)
                        .accessibilityHidden(true)
                }
            }
        case .paragraph:
            Text(styledText(block.runs, baseFont: baseFont))
                .lineSpacing(max(6, fonts.points * 0.45))
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(theme.text)
        case .codeBlock:
            let text = plainText
            Text(verbatim: text)
                .font(fonts.codeFont)
                .foregroundStyle(theme.codeText)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.codeBackground, in: .rect(cornerRadius: 6))
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(theme.borderStrong.opacity(0.35), lineWidth: 1)
                }
                .accessibilityLabel(Text(verbatim: annotations.codeBlock(text)))
        case .thematicBreak:
            Rectangle()
                .fill(theme.borderStrong.opacity(0.7))
                .frame(height: 1)
                .padding(.vertical, 10)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(annotations.divider)
        case .table:
            if let table = block.table {
                if let paneWidth {
                    MarkdownPaneTable(table: table, points: fonts.calloutPoints,
                                      viewport: paneWidth - CGFloat(min(block.containers.count, 4)) * 12 - (isQuote ? 30 : 0),
                                      label: annotations.table) { runs, isHeader in
                        tableCell(runs, isHeader: isHeader)
                    }
                } else if table.rows.count > 32 {
                    MarkdownTableRows(table: table, widths: nil) { runs, isHeader in
                        tableCell(runs, isHeader: isHeader)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(annotations.table)
                } else {
                    tableGrid(table)
                }
            } else {
                unsupportedContent(.table)
            }
        case .unsupported(let kind):
            unsupportedContent(kind)
        }
    }

    private func tableGrid(_ table: MarkdownPreview.Table) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 1, verticalSpacing: 1) {
            ForEach(table.rows.indices, id: \.self) { row in
                GridRow(alignment: .top) {
                    ForEach(table.rows[row].indices, id: \.self) { column in
                        tableCell(table.rows[row][column], isHeader: row == 0)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .background(row == 0 ? theme.accentSoft : theme.paper)
            }
        }
        .padding(1)
        .background(theme.border)
        .overlay {
            RoundedRectangle(cornerRadius: 4).strokeBorder(theme.border, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(annotations.table)
    }

    private func tableCell(_ runs: [MarkdownPreview.Run], isHeader: Bool) -> some View {
        Text(styledText(runs, baseFont: isHeader ? fonts.calloutFont.weight(.semibold) : fonts.calloutFont))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .accessibilityLabel(Text(verbatim: runs.isEmpty ? annotations.emptyCell : runs.map(\.text).joined()))
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }

    private func unsupportedContent(_ kind: MarkdownPreview.Unsupported) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(annotations.unsupported(kind))
                .font(fonts.calloutFont.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            if !block.runs.isEmpty {
                Text(verbatim: plainText)
                    .font(fonts.calloutFont.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.navigation, in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6).strokeBorder(theme.border, lineWidth: 1)
        }
    }

    private var plainText: String { block.runs.map(\.text).joined() }

    private func accessibilityLevel(for level: Int) -> AccessibilityHeadingLevel {
        switch level {
        case 1: .h1
        case 2: .h2
        case 3: .h3
        case 4: .h4
        case 5: .h5
        default: .h6
        }
    }

    private var baseFont: Font {
        if case .heading(let level) = block.kind { return fonts.headingFont(level: level) }
        return fonts.bodyFont
    }

    private func styledText(_ runs: [MarkdownPreview.Run], baseFont: Font) -> AttributedString {
        runs.reduce(into: AttributedString()) { text, run in
            // Build from plain strings and allowlisted styles only, never parser attributes.
            var fragment = AttributedString(run.text)
            var font = baseFont
            if run.code {
                font = font.monospaced()
                fragment.swiftUI.backgroundColor = theme.accentSoft.opacity(0.45)
            }
            if run.strong { font = font.bold() }
            if run.emphasis { font = font.italic() }
            fragment.swiftUI.font = font
            if run.strikethrough { fragment.swiftUI.strikethroughStyle = .single }
            if onOpenLink != nil, let destination = run.linkDestination {
                fragment.link = destination
                fragment.swiftUI.foregroundColor = theme.accent
                fragment.swiftUI.underlineStyle = .single
            }
            text.append(fragment)
        }
    }
}

/// Intrinsic widths depend on cell contents and font size, not the current viewport.
@MainActor
final class MarkdownTableColumnMeasurement {
    private var cached: (table: MarkdownPreview.Table, points: CGFloat, widths: [CGFloat])?

    // Measure each column independently. Cap long prose so a notes column wraps,
    // without forcing short dates and numeric columns to take the same width.
    func widths(for table: MarkdownPreview.Table, points size: CGFloat) -> [CGFloat] {
        if let cached, cached.points == size, cached.table == table { return cached.widths }
        let maximumWidth = size * 22 + 18
        let headerFont = NSFont.systemFont(ofSize: size, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: size)
        var widths = Array(repeating: size * 3 + 18, count: table.rows.first?.count ?? 0)
        for (rowIndex, row) in table.rows.enumerated() {
            let font = rowIndex == 0 ? headerFont : bodyFont
            for (column, runs) in row.enumerated() where widths[column] < maximumWidth {
                let text = String(runs.lazy.flatMap(\.text).prefix(64)) as NSString
                let measured = ceil(text.size(withAttributes: [.font: font]).width)
                widths[column] = max(widths[column], min(maximumWidth, measured + 20))
            }
        }
        cached = (table, size, widths)
        return widths
    }
}

/// Rows share column widths, so the vertical preview can lay them out lazily.
private struct MarkdownPaneTable<Cell: View>: View {
    let table: MarkdownPreview.Table
    let points: CGFloat
    @State private var measurement = MarkdownTableColumnMeasurement()
    let viewport: CGFloat
    let label: String
    @ViewBuilder let cell: ([MarkdownPreview.Run], Bool) -> Cell

    var body: some View {
        let preferredWidths = measurement.widths(for: table, points: points)
        let contentWidth = preferredWidths.reduce(0, +)
        let borders = CGFloat(preferredWidths.count + 1)
        let scale = max(1, (viewport - borders) / max(1, contentWidth))
        let widths = preferredWidths.map { $0 * scale }
        MarkdownTableRows(table: table, widths: widths, cell: cell)
            .frame(width: max(viewport, contentWidth + borders))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: label))
    }
}

/// An explicit width preserves content-based columns in the workspace. In Reader,
/// equal flexible columns wrap to fit the page or spread without horizontal scrolling.
private struct MarkdownTableRows<Cell: View>: View {
    let table: MarkdownPreview.Table
    let widths: [CGFloat]?
    @ViewBuilder let cell: ([MarkdownPreview.Run], Bool) -> Cell
    @Environment(\.hazakuraTheme) private var theme

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 1) {
            ForEach(table.rows.indices, id: \.self) { index in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(table.rows[index].indices, id: \.self) { column in
                        if column > 0 {
                            Rectangle().fill(theme.border).frame(width: 1).accessibilityHidden(true)
                        }
                        cell(table.rows[index][column], index == 0)
                            .frame(width: widths?[column], alignment: .topLeading)
                            .frame(maxWidth: widths == nil ? .infinity : nil, alignment: .topLeading)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(index == 0 ? theme.accentSoft : theme.paper)
            }
        }
        .padding(1)
        .background(theme.border)
    }
}
