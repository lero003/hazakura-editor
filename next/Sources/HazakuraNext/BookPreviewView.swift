import HazakuraNextCore
import SwiftUI

/// Reads an explicit subset of already-open tabs. Nothing in this sheet requests file access.
struct BookPreviewView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.BookPreviewRequest
    let initialTextSize: MarkdownReaderTextSize
    @State private var orderedTabIDs: [UUID] = []
    @State private var phase = Phase.choosing
    @State private var rejectedExportLanguage: WorkspaceMenuLanguage?
    @State private var compositionNotice: String?
    @State private var pendingReplacement: CompositionReplacement?

    private struct CompositionReplacement {
        let proposedOrder: [UUID]
        let expected: BookComposition
    }

    private enum Phase {
        case choosing, selectionChanged
        case loading([MarkdownBookPreview.Source])
        case ready([MarkdownBookPreview.Section])
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("開いている原稿を続けて読む")
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            if let language = rejectedExportLanguage {
                Text(verbatim: language.title(
                    "書き出しを始められません。画面を開き直してお試しください。",
                    "Could not start the export. Reopen this view and try again.",
                    "かきだしをはじめられません。がめんをひらきなおしておためしください。"
                ))
                .font(.callout)
            }
            HStack {
                if case .ready = phase {
                    let language = session.savedMenuLanguage
                    Button(language.title("選んだ原稿をEPUBに…", "Export Selected Drafts as EPUB…",
                                          "えらんだげんこうをEPUBに…")) {
                        let requestLanguage = session.savedMenuLanguage
                        rejectedExportLanguage = session.prepareBookEPUB(request.id) ? nil : requestLanguage
                    }
                    .disabled(session.tabs.isComposing)
                    .accessibilityHint(Text(verbatim: language.title(
                        "この画面を閉じます。元のウィンドウで書誌情報を入力してください。",
                        "Closes this view. Enter the book details in the original window.",
                        "このがめんをとじます。もとのうぃんどうでほんのじょうほうをいれてください。"
                    )))
                }
                Spacer()
                Button("閉じる") { session.dismissBookPreview(request.id) }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .choosing, .selectionChanged:
            VStack(alignment: .leading, spacing: 8) {
                Text("原稿を\(MarkdownBookPreview.chapterCount.lowerBound)〜\(MarkdownBookPreview.chapterCount.upperBound)件選び、読む順番を決めてください。確定済みの本文を使い、ファイルは再読込みしません。")
                    .font(.callout)
                chapterSelection
                if case .selectionChanged = phase {
                    Label("選んだ原稿を確認できませんでした。開いているタブと変換状態を確認してください。", systemImage: "info.circle")
                        .font(.callout)
                }
                if session.supportsBookComposition { compositionControls }
                Button("選んだ原稿を読む") {
                    guard canChangeChapterSelection else { return }
                    guard let sources = session.confirmBookPreview(request.id, orderedTabIDs: orderedTabIDs) else {
                        phase = .selectionChanged
                        return
                    }
                    phase = .loading(sources)
                }
                .disabled(!canChangeChapterSelection || !MarkdownBookPreview.chapterCount.contains(orderedTabIDs.count))
            }
        case .loading(let sources):
            ProgressView("読書用の表示を作成しています…")
                .task(priority: .userInitiated) { await render(sources) }
        case .ready(let sections):
            BookReadingPane(sections: sections, initialTextSize: initialTextSize,
                            readerIsCurrent: { session.bookPreviewRequest?.id == request.id },
                            reveal: { chapterID, heading in
                                session.requestBookReveal(request.id, chapterID: chapterID, offset: heading.utf16Offset)
                            })
        case .failed(let reason):
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(verbatim: reason)
                } icon: {
                    Image(systemName: "info.circle")
                }
                Text("選び直すには、この画面を閉じて「表示」メニューから開き直してください。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var compositionControls: some View {
        if let pendingReplacement {
            VStack(alignment: .leading, spacing: 4) {
                Text("保存済みの章順を、今の選択で置き換えますか？")
                HStack {
                    Button("置き換える") {
                        self.pendingReplacement = nil
                        saveComposition(pendingReplacement.proposedOrder, replacing: pendingReplacement.expected)
                    }
                    .disabled(session.tabs.isComposing)
                    Button("置き換えない") { self.pendingReplacement = nil }
                }
            }
            .font(.callout)
        } else {
            HStack {
                Button("保存した章順を読み込む", action: loadComposition)
                    .disabled(!canChangeChapterSelection)
                Button("章順を保存", action: requestCompositionSave)
                    .disabled(!canChangeChapterSelection || !MarkdownBookPreview.chapterCount.contains(orderedTabIDs.count))
            }
        }
        if let compositionNotice {
            Label { Text(verbatim: compositionNotice) } icon: { Image(systemName: "info.circle") }
                .font(.callout)
        }
    }

    private func loadComposition() {
        guard canChangeChapterSelection else { return }
        do {
            switch try session.loadBookCompositionOrder(request.id) {
            case .none:
                compositionNotice = "保存した章順はありません。"
            case .ready(let order):
                orderedTabIDs = order
                phase = .choosing
                compositionNotice = "章順を読み込みました。原稿と順番を確認してから「選んだ原稿を読む」を押してください。"
            case .unavailable(let missing, let ambiguous):
                let chapterList: ([Int]) -> String = { $0.map { String($0 + 1) }.joined(separator: "、") }
                var details: [String] = []
                if !missing.isEmpty { details.append("未照合：\(chapterList(missing))章目") }
                if !ambiguous.isEmpty { details.append("重複：\(chapterList(ambiguous))章目") }
                compositionNotice = "全章を確認できませんでした（\(details.joined(separator: "／"))）。元のファイルを開き、重複するタブを閉じてからやり直してください。"
            }
        } catch { compositionNotice = compositionFailure(error) }
    }

    private func requestCompositionSave() {
        guard canChangeChapterSelection else { return }
        do {
            if let expected = try session.inspectBookComposition(request.id) {
                compositionNotice = nil
                pendingReplacement = CompositionReplacement(proposedOrder: orderedTabIDs, expected: expected)
            } else {
                saveComposition(orderedTabIDs, replacing: nil)
            }
        } catch { compositionNotice = compositionFailure(error) }
    }

    private func saveComposition(_ order: [UUID], replacing expected: BookComposition?) {
        do {
            try session.saveBookComposition(request.id, orderedTabIDs: order, replacing: expected)
            compositionNotice = "章順を保存しました。原稿とファイルのアクセス権は保存していません。"
        } catch { compositionNotice = compositionFailure(error) }
    }

    private func compositionFailure(_ error: Error) -> String {
        switch error {
        case WorkspaceSession.BookCompositionActionError.invalidChapters:
            "章順を保存するには、別々のファイルを読み取り専用で開き、同じファイルを開いたタブは1つだけにしてください。"
        case BookCompositionStore.Failure.changed:
            "保存済みの章順が変わりました。操作をやり直してください。"
        case BookCompositionStore.Failure.corruptRecord, BookCompositionStore.Failure.unsupportedVersion:
            "保存済みの章順を読み取れません。記録は変更していません。"
        default:
            "章順を操作できませんでした。変換状態を確認し、読書画面を開き直してください。"
        }
    }

    private var canChangeChapterSelection: Bool {
        guard pendingReplacement == nil, session.bookPreviewRequest?.id == request.id, !session.tabs.isComposing else { return false }
        switch phase {
        case .choosing, .selectionChanged: return true
        default: return false
        }
    }

    private var chapterSelection: some View {
        let choicesByID = Dictionary(uniqueKeysWithValues: request.choices.map { ($0.id, $0) })
        let displayedChoices = orderedTabIDs.compactMap { choicesByID[$0] } + request.choices.filter {
            !orderedTabIDs.contains($0.id)
        }
        return List(displayedChoices) { choice in
            let index = orderedTabIDs.firstIndex(of: choice.id)
            HStack(spacing: 8) {
                Toggle(isOn: Binding(get: { orderedTabIDs.contains(choice.id) }, set: { included in
                    setIncluded(included, for: choice.id)
                })) {
                    Text("タブ \(choice.number)：\(Text(verbatim: choice.title))")
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .toggleStyle(.checkbox)
                .disabled(index == nil && orderedTabIDs.count == MarkdownBookPreview.chapterCount.upperBound)
                Spacer(minLength: 4)
                if let index {
                    Text("\(index + 1)番")
                        .monospacedDigit()
                        .accessibilityLabel("読書順：\(index + 1)番")
                    Button { moveChapter(choice.id, by: -1) } label: { Image(systemName: "chevron.up") }
                        .accessibilityLabel("タブ \(choice.number)を前へ")
                        .disabled(index == orderedTabIDs.startIndex)
                    Button { moveChapter(choice.id, by: 1) } label: { Image(systemName: "chevron.down") }
                        .accessibilityLabel("タブ \(choice.number)を後ろへ")
                        .disabled(index + 1 == orderedTabIDs.endIndex)
                }
            }
            .buttonStyle(.borderless)
        }
        .disabled(!canChangeChapterSelection)
    }

    private func setIncluded(_ included: Bool, for id: UUID) {
        guard canChangeChapterSelection else { return }
        if included {
            guard !orderedTabIDs.contains(id), orderedTabIDs.count < MarkdownBookPreview.chapterCount.upperBound else { return }
            orderedTabIDs.append(id)
        } else {
            orderedTabIDs.removeAll { $0 == id }
        }
    }

    private func moveChapter(_ id: UUID, by step: Int) {
        guard canChangeChapterSelection, let index = orderedTabIDs.firstIndex(of: id),
              orderedTabIDs.indices.contains(index + step) else { return }
        orderedTabIDs.swapAt(index, index + step)
    }

    private func render(_ sources: [MarkdownBookPreview.Source]) async {
        guard !Task.isCancelled, session.bookPreviewRequest?.id == request.id else { return }
        let result: Phase
        do {
            result = .ready(try await MarkdownBookPreview.render(sources))
        } catch is CancellationError {
            return
        } catch let failure as MarkdownBookPreview.Failure {
            switch failure {
            case .invalidSelection:
                result = .failed("2件以上の原稿を選び直してください。")
            case .tooLarge:
                result = .failed("選んだ原稿の合計が256 KiBを超えています。対象を減らしてください。")
            case .unavailable(let id, let reason):
                let tabLabel = request.choices.first { $0.id == id }.map { "タブ \($0.number)" } ?? "選んだ原稿"
                let detail = switch reason {
                case .inputTooLarge: "本文が1件あたりの上限（128 KiB）を超えています。"
                case .tooManyBlocks, .tooComplex: "本文の構造が表示の上限を超えています。"
                case .parseFailed: "Markdownを読み取れませんでした。"
                }
                result = .failed("\(tabLabel)を表示できません。\(detail) 元の原稿は変わりません。")
            }
        } catch {
            result = .failed("読書用の表示を作成できませんでした。元の原稿は変わりません。")
        }
        guard !Task.isCancelled, session.bookPreviewRequest?.id == request.id, case .loading = phase else { return }
        phase = result
    }
}

private struct BookReadingPane: View {
    let sections: [MarkdownBookPreview.Section]
    let readerIsCurrent: () -> Bool
    let reveal: (UUID, MarkdownPreview.HeadingLocation) -> Bool
    @State private var revealRejected = false
    @State private var cursor = BookReadingCursor()
    @State private var position = ScrollPosition(idType: Int.self)
    @State private var showsPages = false
    @State private var modeID = UUID()
    @State private var prefersSpread = false
    @State private var textSize: MarkdownReaderTextSize
    @State private var showsSearch = false
    @State private var searchQuery = ""
    @State private var searchRequest: MarkdownReaderSearch.Request?
    @State private var searchResult: MarkdownReaderSearch.BookResult?
    @State private var searchSelection = 0
    @FocusState private var searchFieldFocused: Bool

    init(sections: [MarkdownBookPreview.Section], initialTextSize: MarkdownReaderTextSize,
         readerIsCurrent: @escaping () -> Bool,
         reveal: @escaping (UUID, MarkdownPreview.HeadingLocation) -> Bool) {
        self.sections = sections
        self.readerIsCurrent = readerIsCurrent
        self.reveal = reveal
        _textSize = State(initialValue: initialTextSize)
    }

    var body: some View {
        let submitted = searchRequest
        let sectionIndex = cursor.sectionIndex
        let viewportID = cursor.viewportID
        let displayedMode = modeID
        let displayedSize = textSize
        let displayedJump = cursor.jumpID
        let section = sections[sectionIndex]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("前の原稿") { move(by: -1) }
                    .disabled(sectionIndex == 0)
                Text("\(sectionIndex + 1) / \(sections.count)")
                    .monospacedDigit()
                    .accessibilityLabel("\(sections.count)件中\(sectionIndex + 1)件目")
                Button("次の原稿") { move(by: 1) }
                    .disabled(sectionIndex + 1 == sections.count)
                Spacer()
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
                Button(showsPages ? "全文を表示" : "ページで読む", action: togglePages)
                    .help("表示中の原稿を全文またはページで表示します。")
            }
            MarkdownReaderTextSizePicker(selection: Binding(get: { textSize }, set: { size in changeTextSize(size) }))
            if showsSearch { searchControls }
            if revealRejected {
                Text("原稿の版や入力状態を確認できないため、原文へ移動していません。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text(verbatim: section.title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if showsPages {
                MarkdownReaderPagePane(
                    blocks: section.blocks, readingBlock: cursor.blockIndex ?? 0,
                    jumpID: cursor.jumpID, activeSearchBlock: highlightedBlock(in: section),
                    isCurrent: { isDisplayed(viewportID, mode: displayedMode) && textSize == displayedSize },
                    jump: { block in
                        guard isDisplayed(viewportID, mode: displayedMode) else { return }
                        cursor.setBlock(block, in: sections, viewportID: viewportID)
                    }, reveal: headingReveal(for: section, viewportID: viewportID, mode: displayedMode,
                                             pageJump: displayedJump, size: displayedSize),
                    textSize: displayedSize, prefersSpread: $prefersSpread
                )
                .id(viewportID)
            } else {
                sectionBody(section, viewportID: viewportID, mode: displayedMode)
                    .id(displayedMode)
                    .id(viewportID)
            }
        }
        .task(id: submitted?.id) {
            guard let submitted, submitted.isActive(searchRequest, readerIsCurrent: readerIsCurrent) else { return }
            guard let result = try? await MarkdownReaderSearch.searchBook(submitted.query, in: sections),
                  submitted.isActive(searchRequest, readerIsCurrent: readerIsCurrent) else { return }
            searchResult = result
            if case .matches(let matches) = result, let first = matches.first { jump(to: first) }
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("選んだ原稿の本文を検索", text: Binding(get: { searchQuery }, set: { query in
                    guard !searchQuery.utf8.elementsEqual(query.utf8) else { return }
                    searchQuery = query
                    clearSearchResult()
                }))
                .focused($searchFieldFocused)
                .onAppear { searchFieldFocused = true }
                Button("検索", action: submitSearch)
                    .disabled(searchRequest != nil && searchResult == nil)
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
                    Button("前の一致へ", systemImage: "chevron.up") { moveMatch(by: -1) }
                        .labelStyle(.iconOnly)
                        .disabled(searchSelection == 0)
                    Button("次の一致へ", systemImage: "chevron.down") { moveMatch(by: 1) }
                        .labelStyle(.iconOnly)
                        .disabled(searchSelection + 1 >= matches.count)
                    Text("一致した箇所：\(searchSelection + 1) / \(matches.count)")
                        .monospacedDigit()
                    Button("現在の一致へ移動") {
                        if let activeMatch { jump(to: activeMatch) }
                    }
                }
            case nil:
                if searchRequest != nil { ProgressView("検索中…") }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("選んだ原稿の本文検索")
    }

    private func isDisplayed(_ viewportID: UUID, mode: UUID) -> Bool {
        readerIsCurrent() && cursor.viewportID == viewportID && modeID == mode
    }

    private func highlightedBlock(in section: MarkdownBookPreview.Section) -> Int? {
        activeMatch.flatMap { $0.sectionID == section.id ? $0.blockIndex : nil }
    }

    private func headingReveal(for section: MarkdownBookPreview.Section, viewportID: UUID, mode: UUID,
                               pageJump: UUID? = nil, size: MarkdownReaderTextSize)
        -> (MarkdownPreview.HeadingLocation) -> Void {
        { heading in
            guard isDisplayed(viewportID, mode: mode), textSize == size,
                  pageJump == nil || cursor.jumpID == pageJump else { return }
            revealRejected = !reveal(section.id, heading)
        }
    }

    private func sectionBody(_ section: MarkdownBookPreview.Section, viewportID: UUID, mode: UUID) -> some View {
        let highlighted = highlightedBlock(in: section)
        let revealHeading = headingReveal(for: section, viewportID: viewportID, mode: mode, size: textSize)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if section.blocks.isEmpty {
                    Text("表示する本文がありません。")
                } else {
                    ForEach(section.blocks.indices, id: \.self) { index in
                        MarkdownReaderBlockRow(block: section.blocks[index], isSearchResult: index == highlighted,
                                               reveal: revealHeading, textSize: textSize)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition(Binding(get: { position }, set: { next in
            // A displaced scroll view must not overwrite the current position.
            if isDisplayed(viewportID, mode: mode) { position = next }
        }), anchor: .top)
        .accessibilityLabel("原稿の本文")
    }

    private var activeMatch: MarkdownReaderSearch.BookMatch? {
        guard case .matches(let matches) = searchResult, matches.indices.contains(searchSelection) else { return nil }
        return matches[searchSelection]
    }

    private func submitSearch() {
        guard showsSearch else { return }
        clearSearchResult()
        searchRequest = MarkdownReaderSearch.Request(query: searchQuery)
    }

    private func clearSearchResult() {
        searchRequest = nil
        searchResult = nil
        searchSelection = 0
    }

    private func moveMatch(by delta: Int) {
        guard case .matches(let matches) = searchResult else { return }
        let next = searchSelection + delta
        guard matches.indices.contains(next) else { return }
        searchSelection = next
        jump(to: matches[next])
    }

    private func jump(to match: MarkdownReaderSearch.BookMatch) {
        let previousID = cursor.viewportID
        guard readerIsCurrent(), cursor.jump(to: match, in: sections) else { return }
        if cursor.viewportID == previousID {
            position.scrollTo(id: match.blockIndex, anchor: .top)
        } else {
            position = ScrollPosition(id: match.blockIndex, anchor: .top)
        }
    }

    private func move(by delta: Int) {
        guard readerIsCurrent(), cursor.move(by: delta, in: sections) else { return }
        position = ScrollPosition(idType: Int.self)
    }

    private func changeTextSize(_ size: MarkdownReaderTextSize) {
        guard readerIsCurrent(), size != textSize else { return }
        if !showsPages {
            if position.isPositionedByUser, let block = position.viewID(type: Int.self) {
                cursor.setBlock(block, in: sections, viewportID: cursor.viewportID)
            }
            modeID = UUID()
            position = cursor.blockIndex.map { ScrollPosition(id: $0, anchor: .top) } ?? ScrollPosition(idType: Int.self)
        }
        textSize = size
    }

    private func togglePages() {
        guard readerIsCurrent() else { return }
        if !showsPages, position.isPositionedByUser, let block = position.viewID(type: Int.self) {
            cursor.setBlock(block, in: sections, viewportID: cursor.viewportID)
        }
        showsPages.toggle()
        modeID = UUID()
        position = cursor.blockIndex.map { ScrollPosition(id: $0, anchor: .top) } ?? ScrollPosition(idType: Int.self)
    }
}
