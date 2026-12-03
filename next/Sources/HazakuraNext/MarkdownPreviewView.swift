import CoreGraphics
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

struct MarkdownPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var revealRejected = false
    @State private var isClosing = false

    private let title: String
    private let source: String
    private let readingResume: MarkdownReadingResume
    private let initialTextSize: MarkdownReaderTextSize
    private let language: WorkspaceMenuLanguage
    private let isCurrent: () -> Bool
    private let workspaceFigureIndex: (() -> Int?)?
    private let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
    private let rememberReadingBlock: (Int, MarkdownReadingAnchor?) -> Void
    private let reveal: (MarkdownPreview.HeadingLocation) -> Bool

    private enum Phase {
        case loading
        case rendered(blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline, chapters: MarkdownReaderChapters,
                      resume: MarkdownReadingResume.Resolution)
        case plainSource
        case unavailable(MarkdownPreview.Limit)
        case cancelled
    }

    init(
        title: String, source: String, readingResume: MarkdownReadingResume, initialTextSize: MarkdownReaderTextSize,
        language: WorkspaceMenuLanguage, isCurrent: @escaping () -> Bool,
        workspaceFigureIndex: (() -> Int?)? = nil,
        workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)? = nil,
        rememberReadingBlock: @escaping (Int, MarkdownReadingAnchor?) -> Void,
        reveal: @escaping (MarkdownPreview.HeadingLocation) -> Bool
    ) {
        self.title = title
        self.source = source
        self.readingResume = readingResume
        self.initialTextSize = initialTextSize
        self.language = language
        self.isCurrent = isCurrent
        self.workspaceFigureIndex = workspaceFigureIndex
        self.workspaceImage = workspaceImage
        self.rememberReadingBlock = rememberReadingBlock
        self.reveal = reveal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            if revealRejected { revealWarning }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            closeButton
        }
        .padding(20)
        .frame(width: 620, height: 500)
        // A fresh sheet owns one immutable snapshot and its render task.
        .task(priority: .userInitiated) { await render() }
    }

    private var header: some View {
        let heading = language.title("Markdownプレビュー", "Markdown Preview", "Markdownぷれびゅー")
        let prefix = language.title("対象：", "Manuscript: ", "たいしょう：")
        let introduction = language.title(
            "開いた時点の確定済みの原稿を読み取り専用で表示します。見出し、強調、引用、リスト、コードなどに対応しています。",
            "This read-only preview shows the manuscript as it was when you opened it. It supports headings, emphasis, quotes, lists, and code.",
            "ひらいたときのかくていしたげんこうを、よみとりせんようでひょうじします。みだし、きょうちょう、いんよう、りすと、こーどなどをひょうじできます。"
        )
        let safetyNote = if workspaceImage != nil {
            language.title(
                "右プレビューで表示済みの画像1枚を引き継ぎます。リンクは文字のまま表示し、参照先の読み込みやHTMLの実行は行いません。",
                "The Reader can show the one image already visible in the side preview. Links stay as text; the Reader does not load referenced files or run HTML.",
                "みぎのぷれびゅーでひょうじしたがぞうを1まいひきつぎます。りんくはもじのままひょうじし、さんしょうさきのよみこみやHTMLのじっこうはしません。"
            )
        } else {
            language.title(
                "リンクは文字として表示し、開きません。画像や参照先のファイルは読み込まず、HTMLは実行しません。未対応の箇所は注記または文字で表示します。",
                "Links appear as text and do not open. The preview does not load images or referenced files or run HTML. Unsupported content appears as notes or text.",
                "りんくはもじでひょうじし、ひらきません。がぞうやさんしょうさきのふぁいるはよみこまず、HTMLはじっこうしません。たいおうしていないところは、ちゅうきやもじでひょうじします。"
            )
        }
        return VStack(alignment: .leading, spacing: 5) {
            Text(heading)
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: "\(prefix)\(title)")
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            if case .plainSource = phase {
                Text(language.title(
                    "Markdownプレビューの上限を超えたため、開いた時点の確定済み原稿を装飾なしの原文で表示します（読み取り専用）。",
                    "The manuscript exceeds a Markdown preview limit. Showing the original snapshot without formatting (read-only).",
                    "Markdownぷれびゅーのじょうげんをこえたため、ひらいたときのかくていしたげんこうを、かざりなしのげんぶんでひょうじします（よみとりせんよう）。"
                ))
            } else {
                Text(introduction)
                Text(safetyNote)
            }
        }
        .font(.callout)
    }

    private var closeButton: some View {
        let label = language.title("閉じる", "Close", "とじる")
        let accessibilityLabel = language.title("Markdownプレビューを閉じる", "Close Markdown Preview", "Markdownぷれびゅーをとじる")
        return Button(label, action: close)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel(accessibilityLabel)
            .frame(maxWidth: .infinity, alignment: .trailing)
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
        case .rendered(let blocks, let outline, let chapters, let resume):
            renderedContent(blocks: blocks, outline: outline, chapters: chapters, resume: resume)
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
                                 chapters: MarkdownReaderChapters, resume: MarkdownReadingResume.Resolution) -> some View {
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
                blocks: blocks, outline: outline, chapters: chapters, readingBlockIndex: resume.blockIndex,
                initialTextSize: initialTextSize, language: language,
                workspaceFigureIndex: workspaceFigureIndex, workspaceImage: workspaceImage,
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
        dismiss()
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
            let projection = try await MarkdownPreview.renderForReader(source, includesSiblingImages: workspaceImage != nil)
            guard !Task.isCancelled, !isClosing, isCurrent() else { return }
            switch projection {
            case .rendered(let blocks):
                let outline = MarkdownPreviewOutline(blocks: blocks)
                outcome = .rendered(blocks: blocks, outline: outline,
                                    chapters: MarkdownReaderChapters(blocks: blocks, outline: outline),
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
    let blocks: [MarkdownPreview.Block]
    let outline: MarkdownPreviewOutline
    let chapters: MarkdownReaderChapters
    let language: WorkspaceMenuLanguage
    let workspaceFigureIndex: (() -> Int?)?
    let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
    let rememberReadingBlock: (Int) -> Void
    let readerIsCurrent: () -> Bool
    let reveal: (MarkdownPreview.HeadingLocation) -> Void
    @State private var showsOutline = false
    @State private var viewport = Viewport(mode: .full)
    @State private var readingBlock: Int
    @State private var pageJumpID = UUID()
    @State private var prefersSpread = false
    @State private var textSize: MarkdownReaderTextSize
    @State private var position: ScrollPosition
    @State private var showsSearch = false
    @State private var searchQuery = ""
    @State private var searchRequest: MarkdownReaderSearch.Request?
    @State private var searchResult: MarkdownReaderSearch.Result?
    @State private var searchSelection = 0
    @FocusState private var searchFieldFocused: Bool

    private enum ReadingMode: Equatable {
        case full, chapter(Int), pages
    }

    private struct Viewport: Identifiable {
        let id = UUID()
        let mode: ReadingMode

        var chapterIndex: Int? {
            if case .chapter(let index) = mode { return index }
            return nil
        }
    }

    init(
        blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline, chapters: MarkdownReaderChapters,
        readingBlockIndex: Int?, initialTextSize: MarkdownReaderTextSize, language: WorkspaceMenuLanguage,
        workspaceFigureIndex: (() -> Int?)?,
        workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?,
        rememberReadingBlock: @escaping (Int) -> Void,
        readerIsCurrent: @escaping () -> Bool, reveal: @escaping (MarkdownPreview.HeadingLocation) -> Void
    ) {
        self.blocks = blocks
        self.outline = outline
        self.chapters = chapters
        self.language = language
        self.workspaceFigureIndex = workspaceFigureIndex
        self.workspaceImage = workspaceImage
        self.rememberReadingBlock = rememberReadingBlock
        self.readerIsCurrent = readerIsCurrent
        self.reveal = reveal
        _textSize = State(initialValue: initialTextSize)
        if let readingBlockIndex, blocks.indices.contains(readingBlockIndex) {
            _readingBlock = State(initialValue: readingBlockIndex)
            _position = State(initialValue: ScrollPosition(id: readingBlockIndex, anchor: .top))
        } else {
            _readingBlock = State(initialValue: blocks.startIndex)
            _position = State(initialValue: ScrollPosition(idType: Int.self))
        }
    }

    private var selectedChapterIndex: Int? { viewport.chapterIndex }

    private var userPositionedBlock: Int? {
        position.isPositionedByUser ? position.viewID(type: Int.self) : nil
    }

    private func blockRange(for viewport: Viewport) -> Range<Int> {
        viewport.chapterIndex.map { chapters.chapters[$0].range } ?? blocks.indices
    }

    private func captureScrollReadingBlock() {
        // The scroll binding may have updated before its onChange callback runs.
        if viewport.mode != .pages, let latest = userPositionedBlock,
           latest != readingBlock, blockRange(for: viewport).contains(latest) {
            recordReadingBlock(latest)
        }
    }

    private func showChapterReading(_ enabled: Bool) {
        guard readerIsCurrent() else { return }
        captureScrollReadingBlock()
        let target = enabled ? chapters.chapterIndex(containing: readingBlock) : nil
        changeViewport(to: target.map(ReadingMode.chapter) ?? .full, startingAt: readingBlock)
    }

    private func togglePageReading() {
        guard readerIsCurrent() else { return }
        captureScrollReadingBlock()
        changeViewport(to: viewport.mode == .pages ? .full : .pages, startingAt: readingBlock)
    }

    private func changeTextSize(_ size: MarkdownReaderTextSize) {
        guard readerIsCurrent(), size != textSize else { return }
        captureScrollReadingBlock()
        textSize = size
        if viewport.mode != .pages {
            // Reopen the scroll viewport at its current block, not its old pixel offset.
            viewport = Viewport(mode: viewport.mode)
            position = ScrollPosition(id: readingBlock, anchor: .top)
        }
    }

    private func jump(to blockIndex: Int) {
        guard readerIsCurrent(), blocks.indices.contains(blockIndex) else { return }
        let target: ReadingMode
        switch viewport.mode {
        case .full: target = .full
        case .chapter: target = chapters.chapterIndex(containing: blockIndex).map(ReadingMode.chapter) ?? .full
        case .pages:
            target = .pages
            // A second explicit jump to the same block can still reset a page's scroll.
            pageJumpID = UUID()
        }
        changeViewport(to: target, startingAt: blockIndex)
        recordReadingBlock(blockIndex)
    }

    private func changeViewport(to mode: ReadingMode, startingAt blockIndex: Int) {
        if viewport.mode != mode {
            // New scroll views start with a block they can display, even after page mode.
            viewport = Viewport(mode: mode)
            position = ScrollPosition(id: blockIndex, anchor: .top)
        } else if mode != .pages {
            position.scrollTo(id: blockIndex, anchor: .top)
        }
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
        let displayedViewport = viewport
        let displayedSize = textSize
        VStack(alignment: .leading, spacing: 8) {
            readingControls
            MarkdownReaderTextSizePicker(language: language, selection: Binding(get: { textSize }, set: { size in changeTextSize(size) }))
            if showsSearch {
                searchControls
            }
            if let selectedChapterIndex {
                chapterNavigation(at: selectedChapterIndex)
            }
            HStack(alignment: .top, spacing: 10) {
                if showsOutline {
                    outlineList { entry in jump(to: entry.id) }
                        .frame(width: 195)
                    Divider()
                }
                if displayedViewport.mode == .pages {
                    MarkdownReaderPagePane(
                        blocks: blocks, readingBlock: readingBlock, jumpID: pageJumpID, activeSearchBlock: activeSearchBlock,
                        isCurrent: { viewport.id == displayedViewport.id && textSize == displayedSize && readerIsCurrent() },
                        jump: jump(to:), reveal: reveal, textSize: displayedSize, language: language,
                        workspaceFigureIndex: workspaceFigureIndex, workspaceImage: workspaceImage, prefersSpread: $prefersSpread
                    )
                    .id(displayedViewport.id)
                } else {
                    previewBody(for: displayedViewport)
                        .id(displayedViewport.id)
                }
            }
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

    private var readingControls: some View {
        let outlineLabel = showsOutline ? language.title("目次を隠す", "Hide Contents", "もくじをかくす")
                                        : language.title("目次を表示", "Show Contents", "もくじをひょうじ")
        let searchLabel = showsSearch ? language.title("検索を閉じる", "Close Search", "けんさくをとじる") : searchText
        let fullText = language.title("全文を表示", "Show Full Text", "ぜんぶんをひょうじ")
        let chapterLabel = selectedChapterIndex == nil ? language.title("章ごとに読む", "Read by Chapter", "しょうごとによむ") : fullText
        let pageLabel = viewport.mode == .pages ? fullText : language.title("ページで読む", "Read by Page", "ぺーじでよむ")
        let chapterHint = language.title(
            "見出しレベル1・2で区切る章表示に切り替えます。章表示中は全文に戻ります。",
            "Switch between full text and chapters based on level 1 and 2 headings.",
            "みだしのれべる1・2でくぎるしょうひょうじにきりかえます。しょうひょうじちゅうはぜんぶんにもどります。"
        )
        let pageHint = language.title(
            "本文を1ページずつ読みます。ページ表示中は全文に戻ります。",
            "Read one page at a time, or return to the full text from page view.",
            "ほんぶんを1ぺーじずつよみます。ぺーじひょうじちゅうはぜんぶんにもどります。"
        )
        return HStack(spacing: 12) {
            if !outline.entries.isEmpty {
                Button {
                    showsOutline.toggle()
                } label: {
                    Label(outlineLabel, systemImage: "list.bullet.indent")
                }
            }
            Button {
                showsSearch.toggle()
                if !showsSearch {
                    searchFieldFocused = false
                    searchQuery = ""
                    clearSearchResult()
                }
            } label: {
                Label(searchLabel, systemImage: "magnifyingglass")
            }
            Spacer()
            Button(chapterLabel) { showChapterReading(selectedChapterIndex == nil) }
                .help(chapterHint)
            Button(pageLabel, action: togglePageReading)
                .help(pageHint)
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

    private func chapterNavigation(at index: Int) -> some View {
        let chapter = chapters.chapters[index]
        let number = index + 1
        let total = chapters.chapters.count
        let count = language.title("\(number) / \(total) 章", "Chapter \(number) of \(total)", "\(number) / \(total) しょう")
        let previous = language.title("前へ", "Previous", "まえへ")
        let next = language.title("次へ", "Next", "つぎへ")
        let previousChapter = language.title("前の章へ", "Previous Chapter", "まえのしょうへ")
        let nextChapter = language.title("次の章へ", "Next Chapter", "つぎのしょうへ")
        return HStack(spacing: 8) {
            Button(previous, systemImage: "chevron.left") { jumpToChapter(index - 1) }
                .labelStyle(.iconOnly)
                .accessibilityLabel(previousChapter)
                .disabled(index == chapters.chapters.startIndex)
            HStack(spacing: 8) {
                Text(count).monospacedDigit()
                chapterTitle(chapter)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            Button(next, systemImage: "chevron.right") { jumpToChapter(index + 1) }
                .labelStyle(.iconOnly)
                .accessibilityLabel(nextChapter)
                .disabled(index + 1 == chapters.chapters.endIndex)
        }
    }

    private var emptyHeading: String {
        language.title("（見出しの本文なし）", "(No heading text)", "（みだしのほんぶんなし）")
    }

    private func chapterTitle(_ chapter: MarkdownReaderChapters.Chapter) -> Text {
        if let heading = chapter.heading {
            return heading.title.isEmpty ? Text(emptyHeading) : Text(verbatim: heading.title)
        }
        let title = chapters.chapters.count > 1 ? language.title("冒頭", "Beginning", "はじめ")
                                               : language.title("本文", "Text", "ほんぶん")
        return Text(title)
    }

    private func jumpToChapter(_ index: Int) {
        guard chapters.chapters.indices.contains(index) else { return }
        jump(to: chapters.chapters[index].range.lowerBound)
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

    private func previewBody(for displayedViewport: Viewport) -> some View {
        let range = blockRange(for: displayedViewport)
        let activeSearchBlock = self.activeSearchBlock
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                // Keep global block IDs even when only one chapter is visible.
                ForEach(range, id: \.self) { index in
                    MarkdownReaderScrollRow(
                        block: blocks[index], blockIndex: index, isSearchResult: index == activeSearchBlock,
                        readerIsCurrent: readerIsCurrent, workspaceImage: workspaceImage,
                        reveal: reveal, textSize: textSize, language: language
                    )
                }
            }
            .scrollTargetLayout()
            .padding(12)
        }
        .scrollPosition(Binding(
            get: { position },
            set: { next in
                // Ignore feedback from a scroll view being replaced during a chapter change.
                if viewport.id == displayedViewport.id { position = next }
            }
        ), anchor: .top)
        .onChange(of: userPositionedBlock) { _, blockIndex in
            guard viewport.id == displayedViewport.id,
                  let blockIndex, blockIndex != readingBlock, range.contains(blockIndex) else { return }
            recordReadingBlock(blockIndex)
        }
        .frame(maxWidth: .infinity)
        .background(theme.paper, in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("プレビュー本文", "Preview Text", "ぷれびゅーほんぶん"))
    }
}

/// Render the single-document scroll row without acquiring image access.
private struct MarkdownReaderScrollRow: View {
    let block: MarkdownPreview.Block
    let blockIndex: Int
    let isSearchResult: Bool
    let readerIsCurrent: () -> Bool
    let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
    let reveal: (MarkdownPreview.HeadingLocation) -> Void
    let textSize: MarkdownReaderTextSize
    let language: WorkspaceMenuLanguage

    var body: some View {
        if let workspaceImage, block.runs.count == 1,
           let run = block.runs.first, let leaf = run.siblingImage, readerIsCurrent(),
           let image = workspaceImage(blockIndex, leaf) {
            MarkdownReaderWorkspaceFigure(image: image, fallback: run.text, isSearchResult: isSearchResult)
        } else {
            MarkdownReaderBlockRow(block: block, isSearchResult: isSearchResult, reveal: reveal,
                                   textSize: textSize, language: language)
        }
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
    var language: WorkspaceMenuLanguage = .japanese

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownPreviewBlockView(block: block, textSize: textSize, language: language)
                .accessibilityAddTraits(isSearchResult ? [.isSelected] : [])
            if let reveal, let location = block.headingLocation {
                Button(language.title("原文の\(location.line)行目へ", "Go to Source Line \(location.line)",
                                      "げんぶんの\(location.line)ぎょうめへ")) { reveal(location) }
                    .font(.callout)
                    .accessibilityHint(language.title(
                        "プレビューを閉じて、この見出しの原文を表示します。",
                        "Closes this view and shows the source for this heading.",
                        "このがめんをとじて、このみだしのげんぶんをひょうじします。"
                    ))
            }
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

struct MarkdownPreviewBlockView: View {
    let block: MarkdownPreview.Block
    var textSize: MarkdownReaderTextSize = .standard
    var panePoints: CGFloat?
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
        case .heading, .paragraph:
            Text(styledText(block.runs, baseFont: baseFont))
                .lineSpacing(isHeading ? 2 : 7)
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
                .fill(theme.border)
                .frame(height: 1)
                .padding(.vertical, 7)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(annotations.divider)
        case .table:
            if let table = block.table {
                if let panePoints {
                    let minWidth = CGFloat(table.rows.first?.count ?? 1) * panePoints * 4
                    ViewThatFits(in: .horizontal) {
                        tableGrid(table).frame(minWidth: minWidth)
                        ScrollView(.horizontal) { tableGrid(table).frame(width: minWidth) }
                    }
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
                        let runs = table.rows[row][column]
                        let isHeader = row == 0
                        Text(styledText(runs, baseFont: isHeader ? fonts.calloutFont.weight(.semibold) : fonts.calloutFont))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background {
                                Rectangle().fill(isHeader ? theme.accentSoft : theme.paper)
                            }
                            .accessibilityLabel(Text(verbatim: runs.isEmpty ? annotations.emptyCell : runs.map(\.text).joined()))
                            .accessibilityAddTraits(isHeader ? .isHeader : [])
                    }
                }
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
            if run.code { font = font.monospaced() }
            if run.strong { font = font.bold() }
            if run.emphasis { font = font.italic() }
            fragment.swiftUI.font = font
            if run.strikethrough { fragment.swiftUI.strikethroughStyle = .single }
            text.append(fragment)
        }
    }
}
