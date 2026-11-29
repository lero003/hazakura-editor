import HazakuraNextCore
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
    private let isCurrent: () -> Bool
    private let rememberReadingBlock: (Int, MarkdownReadingAnchor?) -> Void
    private let reveal: (MarkdownPreview.HeadingLocation) -> Bool

    private enum Phase {
        case loading
        case rendered(blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline, chapters: MarkdownReaderChapters,
                      resume: MarkdownReadingResume.Resolution)
        case unavailable(MarkdownPreview.Limit)
        case cancelled
    }

    init(
        title: String, source: String, readingResume: MarkdownReadingResume, initialTextSize: MarkdownReaderTextSize,
        isCurrent: @escaping () -> Bool,
        rememberReadingBlock: @escaping (Int, MarkdownReadingAnchor?) -> Void,
        reveal: @escaping (MarkdownPreview.HeadingLocation) -> Bool
    ) {
        self.title = title
        self.source = source
        self.readingResume = readingResume
        self.initialTextSize = initialTextSize
        self.isCurrent = isCurrent
        self.rememberReadingBlock = rememberReadingBlock
        self.reveal = reveal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            if revealRejected {
                Label("原文の位置を確認できなかったため、移動していません。", systemImage: "info.circle")
                    .font(.callout)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            Button("閉じる", action: close)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Markdownプレビューを閉じる")
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(width: 620, height: 500)
        // A fresh sheet owns one immutable snapshot and its render task.
        .task(priority: .userInitiated) { await render() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Markdownプレビュー")
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text("対象：\(Text(verbatim: title))")
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Text("開いた時点の確定済みの原稿を読み取り専用で表示します。見出し、強調、引用、リスト、コードなどに対応しています。")
            Text("リンクは文字として表示し、開きません。画像や参照先のファイルは読み込まず、HTMLは実行しません。未対応の箇所は注記または文字で表示します。")
        }
        .font(.callout)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            VStack(alignment: .leading, spacing: 6) {
                ProgressView("プレビューを作成しています…")
                Text("「閉じる」または Esc キーで中止できます。")
                    .foregroundStyle(.secondary)
            }
            .padding(12)
        case .cancelled:
            notice("プレビューの作成を中止しました。")
        case .unavailable(.parseFailed):
            notice("Markdownを読み取れなかったため、プレビューを表示できません。原文は元の画面で確認できます。")
        case .unavailable(.inputTooLarge):
            notice("原稿の大きさが上限を超えたため、プレビューを表示できません。原文は元の画面で確認できます。")
        case .unavailable(.tooManyBlocks):
            notice("表示する項目数が上限を超えたため、プレビューを表示できません。原文は元の画面で確認できます。")
        case .unavailable(.tooComplex):
            notice("文書の構造が複雑すぎるため、プレビューを表示できません。原文は元の画面で確認できます。")
        case .rendered(let blocks, let outline, let chapters, let resume):
            if resume == .unavailable {
                Label("原稿が変わり、前の読書位置を特定できなかったため、先頭から表示します。", systemImage: "info.circle")
                    .font(.callout)
            }
            if blocks.isEmpty {
                notice("表示する本文がありません。")
            } else {
                MarkdownPreviewReadingPane(
                    blocks: blocks, outline: outline, chapters: chapters, readingBlockIndex: resume.blockIndex,
                    initialTextSize: initialTextSize, rememberReadingBlock: { index in
                        rememberReadingBlock(index, MarkdownReadingAnchor.capture(blockIndex: index, in: blocks))
                    },
                    readerIsCurrent: { !isClosing && isCurrent() }
                ) { location in
                    if reveal(location) { close() }
                    else { revealRejected = true }
                }
            }
        }
    }

    private func close() {
        isClosing = true
        if case .loading = phase { phase = .cancelled }
        dismiss()
    }

    private func notice(_ message: LocalizedStringKey) -> some View {
        Text(message)
            .font(.callout)
            .padding(12)
    }

    private func render() async {
        guard !Task.isCancelled, !isClosing, isCurrent(), case .loading = phase else { return }
        let outcome: Phase
        do {
            switch try await MarkdownPreview.render(source, includesReadingAnchors: true) {
            case .rendered(let blocks):
                guard !Task.isCancelled, !isClosing, isCurrent() else { return }
                let outline = MarkdownPreviewOutline(blocks: blocks)
                outcome = .rendered(blocks: blocks, outline: outline,
                                    chapters: MarkdownReaderChapters(blocks: blocks, outline: outline),
                                    resume: readingResume.resolve(in: blocks))
            case .unavailable(let limit):
                outcome = .unavailable(limit)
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
}

private struct MarkdownPreviewReadingPane: View {
    let blocks: [MarkdownPreview.Block]
    let outline: MarkdownPreviewOutline
    let chapters: MarkdownReaderChapters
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
        readingBlockIndex: Int?, initialTextSize: MarkdownReaderTextSize, rememberReadingBlock: @escaping (Int) -> Void,
        readerIsCurrent: @escaping () -> Bool, reveal: @escaping (MarkdownPreview.HeadingLocation) -> Void
    ) {
        self.blocks = blocks
        self.outline = outline
        self.chapters = chapters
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
            HStack(spacing: 12) {
                if !outline.entries.isEmpty {
                    Button {
                        showsOutline.toggle()
                    } label: {
                        Label(showsOutline ? "目次を隠す" : "目次を表示", systemImage: "list.bullet.indent")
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
                    Label(showsSearch ? "検索を閉じる" : "本文を検索", systemImage: "magnifyingglass")
                }
                Spacer()
                Button(selectedChapterIndex == nil ? "章ごとに読む" : "全文を表示") {
                    showChapterReading(selectedChapterIndex == nil)
                }
                .help("見出しレベル1・2で区切る章表示に切り替えます。章表示中は全文に戻ります。")
                Button(viewport.mode == .pages ? "全文を表示" : "ページで読む", action: togglePageReading)
                    .help("本文を1ページずつ読みます。ページ表示中は全文に戻ります。")
            }
            MarkdownReaderTextSizePicker(selection: Binding(get: { textSize }, set: { size in changeTextSize(size) }))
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
                        jump: jump(to:), reveal: reveal, textSize: displayedSize, prefersSpread: $prefersSpread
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

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("本文を検索", text: Binding(get: { searchQuery }, set: { query in
                    guard !searchQuery.utf8.elementsEqual(query.utf8) else { return }
                    searchQuery = query
                    clearSearchResult()
                }))
                .focused($searchFieldFocused)
                .onAppear { searchFieldFocused = true }
                Button("検索", action: submitSearch)
                    .disabled(searchRequest != nil && searchResult == nil)
                    .accessibilityHint("開いた原稿の表示テキストを、章をまたいで検索します。")
            }
            switch searchResult {
            case .emptyQuery:
                Text("検索する語句を入力してください。")
            case .queryTooLong:
                Text("検索語句が長すぎます（UTF-8で\(MarkdownReaderSearch.queryByteLimit)バイトまで）。")
            case .matches(let matches) where matches.isEmpty:
                Text("一致する箇所はありません。")
            case .matches(let matches):
                HStack(spacing: 8) {
                    Button("前の一致へ", systemImage: "chevron.up") { moveSearchSelection(by: -1) }
                        .labelStyle(.iconOnly)
                        .disabled(searchSelection == 0)
                    Button("次の一致へ", systemImage: "chevron.down") { moveSearchSelection(by: 1) }
                        .labelStyle(.iconOnly)
                        .disabled(searchSelection + 1 >= matches.count)
                    Text("一致した箇所：\(searchSelection + 1) / \(matches.count)")
                        .monospacedDigit()
                }
            case nil:
                if searchRequest != nil { ProgressView("検索中…") }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("プレビュー本文の検索")
    }

    private func chapterNavigation(at index: Int) -> some View {
        let chapter = chapters.chapters[index]
        return HStack(spacing: 8) {
            Button("前へ", systemImage: "chevron.left") { jumpToChapter(index - 1) }
                .labelStyle(.iconOnly)
                .accessibilityLabel("前の章へ")
                .disabled(index == chapters.chapters.startIndex)
            HStack(spacing: 8) {
                Text("\(index + 1) / \(chapters.chapters.count) 章").monospacedDigit()
                chapterTitle(chapter)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            Button("次へ", systemImage: "chevron.right") { jumpToChapter(index + 1) }
                .labelStyle(.iconOnly)
                .accessibilityLabel("次の章へ")
                .disabled(index + 1 == chapters.chapters.endIndex)
        }
    }

    private func chapterTitle(_ chapter: MarkdownReaderChapters.Chapter) -> Text {
        if let heading = chapter.heading {
            return heading.title.isEmpty ? Text("（見出しの本文なし）") : Text(verbatim: heading.title)
        }
        return chapters.chapters.count > 1 ? Text("冒頭") : Text("本文")
    }

    private func jumpToChapter(_ index: Int) {
        guard chapters.chapters.indices.contains(index) else { return }
        jump(to: chapters.chapters[index].range.lowerBound)
    }

    private func outlineList(_ jump: @escaping (MarkdownPreviewOutline.Entry) -> Void) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                ForEach(outline.entries.enumerated(), id: \.element.id) { item in
                    let entry = item.element
                    Button {
                        jump(entry)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            if entry.title.isEmpty { Text("（見出しの本文なし）") }
                            else { Text(verbatim: entry.title) }
                            Group {
                                if let line = entry.sourceLine {
                                    Text("原文 \(line) 行目")
                                } else {
                                    Text("見出し \(item.offset + 1)")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .lineLimit(2)
                        .padding(.leading, CGFloat(entry.level - 1) * 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityLabel(outlineLabel(entry, number: item.offset + 1))
                    .accessibilityHint("プレビュー本文の見出しに移動します。")
                }
            }
            .padding(6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("目次")
    }

    private func outlineLabel(_ entry: MarkdownPreviewOutline.Entry, number: Int) -> Text {
        let title = entry.title.isEmpty ? Text("見出しの本文なし") : Text(verbatim: entry.title)
        if let line = entry.sourceLine {
            return Text("見出し \(number)、レベル \(entry.level)、\(title)、原文 \(line) 行目")
        }
        return Text("見出し \(number)、レベル \(entry.level)、\(title)")
    }

    private func previewBody(for displayedViewport: Viewport) -> some View {
        let range = blockRange(for: displayedViewport)
        let activeSearchBlock = self.activeSearchBlock
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                // Keep global block IDs even when only one chapter is visible.
                ForEach(range, id: \.self) { index in
                    MarkdownReaderBlockRow(block: blocks[index], isSearchResult: index == activeSearchBlock,
                                           reveal: reveal, textSize: textSize)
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
        .background(.background, in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("プレビュー本文")
    }
}

/// The whole reader row, including actions whose height contributes to pagination.
struct MarkdownReaderBlockRow: View {
    let block: MarkdownPreview.Block
    let isSearchResult: Bool
    let reveal: ((MarkdownPreview.HeadingLocation) -> Void)?
    var textSize: MarkdownReaderTextSize = .standard
    var language: WorkspaceMenuLanguage = .japanese

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarkdownPreviewBlockView(block: block, textSize: textSize)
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
        .overlay {
            if isSearchResult {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(-4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct MarkdownPreviewBlockView: View {
    let block: MarkdownPreview.Block
    var textSize: MarkdownReaderTextSize = .standard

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
        .padding(.leading, CGFloat(min(block.containers.count, 4)) * 12)
        .accessibilityElement(children: block.kind == .table ? .contain : .combine)
    }

    private typealias ContainerMarker = (symbol: String, label: String)

    private var containerMarkers: [ContainerMarker] {
        // Keep the model's outside-to-inside order and each newly opened list marker.
        block.containers.compactMap { container in
            switch container {
            case .quote:
                ("│", String(localized: "引用"))
            case .listItem(let item):
                item.marker.map { marker in
                    (marker, marker == "•" ? String(localized: "箇条書きの項目") : String(localized: "リスト項目：\(marker)"))
                }
            }
        }
    }

    private func markerText(_ markers: [ContainerMarker]) -> some View {
        let symbols = Text(verbatim: markers.map(\.symbol).joined(separator: " "))
        return Group {
            if textSize == .large { symbols.font(textSize.bodyFont) } else { symbols }
        }
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .accessibilityLabel(Text(verbatim: markers.map(\.label).joined(separator: "、")))
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .heading, .paragraph:
            Text(styledText(block.runs, baseFont: baseFont))
                .fixedSize(horizontal: false, vertical: true)
        case .codeBlock:
            let text = plainText
            Text(verbatim: text)
                .font(textSize.bodyFont.monospaced())
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
                .accessibilityLabel(Text("コードブロック：\(Text(verbatim: text))"))
        case .thematicBreak:
            Divider()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("区切り線")
        case .table:
            if let table = block.table {
                tableGrid(table)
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
                        Text(styledText(runs, baseFont: isHeader ? textSize.calloutFont.weight(.semibold) : textSize.calloutFont))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 3)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .background {
                                Rectangle().fill(.background)
                                if isHeader { Rectangle().fill(.primary.opacity(0.08)) }
                            }
                            .accessibilityLabel(runs.isEmpty ? Text("空欄") : Text(verbatim: runs.map(\.text).joined()))
                            .accessibilityAddTraits(isHeader ? .isHeader : [])
                    }
                }
            }
        }
        .padding(1)
        .background(.quaternary)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("表")
    }

    private func unsupportedContent(_ kind: MarkdownPreview.Unsupported) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(unsupportedLabel(kind))
                .font(textSize.calloutFont.weight(.medium))
            if !block.runs.isEmpty {
                Text(verbatim: plainText)
                    .font(textSize.calloutFont.monospaced())
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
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
        if case .heading(let level) = block.kind { return textSize.headingFont(level: level) }
        return textSize.bodyFont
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

    private func unsupportedLabel(_ kind: MarkdownPreview.Unsupported) -> LocalizedStringKey {
        switch kind {
        case .table: "この表は表示できません。"
        case .html: "HTMLの表示には対応していません。"
        case .other: "このMarkdown記法には対応していません。"
        }
    }
}
