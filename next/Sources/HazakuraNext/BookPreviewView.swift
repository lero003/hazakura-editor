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
            Text(verbatim: request.language.title(
                "開いている原稿を続けて読む", "Read Open Manuscripts Together", "ひらいているげんこうをつづけてよむ"
            ))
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
                Button(request.language.title("閉じる", "Close", "とじる")) { session.dismissBookPreview(request.id) }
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
            chapterSelectionContent
        case .loading(let sources):
            ProgressView(request.language.title("読書用の表示を作成しています…", "Preparing the book…",
                                                "どくしょのひょうじをつくっています…"))
                .task(priority: .userInitiated) { await render(sources) }
        case .ready(let sections):
            BookReadingPane(sections: sections, language: request.language, initialTextSize: initialTextSize,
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
                Text(verbatim: request.language.title(
                    "選び直すには、この画面を閉じて「表示」メニューから開き直してください。",
                    "To change your selection, close this view and reopen it from the View menu.",
                    "えらびなおすには、このがめんをとじて「ひょうじ」めにゅーからひらきなおしてください。"
                ))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var chapterSelectionContent: some View {
        let language = request.language
        let count = MarkdownBookPreview.chapterCount
        let instructions = language.title(
            "原稿を\(count.lowerBound)〜\(count.upperBound)件選び、読む順番を決めてください。確定済みの本文を使い、ファイルは再読込みしません。",
            "Choose \(count.lowerBound)–\(count.upperBound) manuscripts and set their reading order. Only committed text is used; files aren’t read again.",
            "げんこうを\(count.lowerBound)〜\(count.upperBound)けんえらび、よむじゅんばんをきめてください。かくていしたほんぶんをつかい、ふぁいるはよみこみなおしません。"
        )
        let selectionChanged = language.title(
            "選んだ原稿を確認できませんでした。開いているタブと変換状態を確認してください。",
            "Could not verify the selected manuscripts. Check the open tabs and whether text input is still in progress.",
            "えらんだげんこうをかくにんできませんでした。ひらいているたぶとへんかんのじょうたいをかくにんしてください。"
        )
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: instructions)
                .font(.callout)
            chapterSelection
            if case .selectionChanged = phase {
                Label(selectionChanged, systemImage: "info.circle")
                    .font(.callout)
            }
            if session.supportsBookComposition { compositionControls }
            Button(language.title("選んだ原稿を読む", "Read Selected Manuscripts", "えらんだげんこうをよむ"),
                   action: confirmSelection)
                .disabled(!canChangeChapterSelection || !count.contains(orderedTabIDs.count))
        }
    }

    private func confirmSelection() {
        guard canChangeChapterSelection else { return }
        guard let sources = session.confirmBookPreview(request.id, orderedTabIDs: orderedTabIDs) else {
            phase = .selectionChanged
            return
        }
        phase = .loading(sources)
    }

    @ViewBuilder
    private var compositionControls: some View {
        let language = request.language
        if let pendingReplacement {
            replacementControls(pendingReplacement)
        } else {
            HStack {
                Button(language.title("保存した章順を読み込む", "Load Saved Chapter Order", "ほぞんしたしょうのじゅんばんをよみこむ"),
                       action: loadComposition)
                    .disabled(!canChangeChapterSelection)
                Button(language.title("章順を保存", "Save Chapter Order", "しょうのじゅんばんをほぞん"),
                       action: requestCompositionSave)
                    .disabled(!canChangeChapterSelection || !MarkdownBookPreview.chapterCount.contains(orderedTabIDs.count))
            }
        }
        if let compositionNotice {
            Label { Text(verbatim: compositionNotice) } icon: { Image(systemName: "info.circle") }
                .font(.callout)
        }
    }

    private func replacementControls(_ replacement: CompositionReplacement) -> some View {
        let language = request.language
        let question = language.title(
            "保存済みの章順を、今の選択で置き換えますか？",
            "Replace the saved chapter order with the current selection?",
            "ほぞんしたしょうのじゅんばんを、いまのせんたくでおきかえますか？"
        )
        return VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: question)
            HStack {
                Button(language.title("置き換える", "Replace", "おきかえる")) {
                    pendingReplacement = nil
                    saveComposition(replacement.proposedOrder, replacing: replacement.expected)
                }
                .disabled(session.tabs.isComposing)
                Button(language.title("置き換えない", "Keep Saved Order", "おきかえない")) { pendingReplacement = nil }
            }
        }
        .font(.callout)
    }

    private func loadComposition() {
        guard canChangeChapterSelection else { return }
        let language = request.language
        do {
            switch try session.loadBookCompositionOrder(request.id) {
            case .none:
                compositionNotice = language.title("保存した章順はありません。", "There is no saved chapter order.",
                                                   "ほぞんしたしょうのじゅんばんはありません。")
            case .ready(let order):
                orderedTabIDs = order
                phase = .choosing
                compositionNotice = language.title(
                    "章順を読み込みました。原稿と順番を確認してから「選んだ原稿を読む」を押してください。",
                    "Chapter order loaded. Check the manuscripts and their order, then choose “Read Selected Manuscripts.”",
                    "しょうのじゅんばんをよみこみました。げんこうとじゅんばんをかくにんしてから「えらんだげんこうをよむ」をおしてください。"
                )
            case .unavailable(let missing, let ambiguous):
                compositionNotice = unavailableCompositionNotice(missing: missing, ambiguous: ambiguous)
            }
        } catch { compositionNotice = compositionFailure(error) }
    }

    private func unavailableCompositionNotice(missing: [Int], ambiguous: [Int]) -> String {
        let language = request.language
        let separator = language.title("、", ", ", "、")
        var details: [String] = []
        if !missing.isEmpty {
            let numbers = missing.map { String($0 + 1) }.joined(separator: separator)
            details.append(language.title("未照合：\(numbers)章目", "Chapter numbers with no match: \(numbers)", "みつからない：\(numbers)しょうめ"))
        }
        if !ambiguous.isEmpty {
            let numbers = ambiguous.map { String($0 + 1) }.joined(separator: separator)
            details.append(language.title("重複：\(numbers)章目", "Chapter numbers with multiple matches: \(numbers)", "かさなっている：\(numbers)しょうめ"))
        }
        let summary = details.joined(separator: language.title("／", "; ", "／"))
        return language.title(
            "全章を確認できませんでした（\(summary)）。元のファイルを開き、重複するタブを閉じてからやり直してください。",
            "Could not match every chapter (\(summary)). Open the original files, close duplicate tabs, and try again.",
            "すべてのしょうをかくにんできませんでした（\(summary)）。もとのふぁいるをひらき、おなじふぁいるのたぶをひとつにしてからやりなおしてください。"
        )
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
            compositionNotice = request.language.title(
                "章順を保存しました。原稿とファイルのアクセス権は保存していません。",
                "Chapter order saved. No manuscripts or file access permissions were saved.",
                "しょうのじゅんばんをほぞんしました。げんこうとふぁいるをひらくけんげんはほぞんしていません。"
            )
        } catch { compositionNotice = compositionFailure(error) }
    }

    private func compositionFailure(_ error: Error) -> String {
        let language = request.language
        switch error {
        case WorkspaceSession.BookCompositionActionError.invalidChapters:
            return language.title(
                "章順を保存するには、別々のファイルを読み取り専用で開き、同じファイルを開いたタブは1つだけにしてください。",
                "To save the chapter order, open distinct files in read-only mode and keep only one tab per file.",
                "しょうのじゅんばんをほぞんするには、べつべつのふぁいるをよみとりせんようでひらき、ひとつのふぁいるにつきたぶをひとつだけにしてください。"
            )
        case BookCompositionStore.Failure.changed:
            return language.title("保存済みの章順が変わりました。操作をやり直してください。",
                                  "The saved chapter order changed. Try again.",
                                  "ほぞんしたしょうのじゅんばんがかわりました。やりなおしてください。")
        case BookCompositionStore.Failure.corruptRecord, BookCompositionStore.Failure.unsupportedVersion:
            return language.title("保存済みの章順を読み取れません。記録は変更していません。",
                                  "Could not read the saved chapter order. The record was not changed.",
                                  "ほぞんしたしょうのじゅんばんをよみとれません。きろくはかえていません。")
        default:
            return language.title("章順を操作できませんでした。変換状態を確認し、読書画面を開き直してください。",
                                  "Could not work with the chapter order. Finish any text input and reopen this view.",
                                  "しょうのじゅんばんをそうさできませんでした。へんかんのじょうたいをかくにんし、このがめんをひらきなおしてください。")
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
            ChapterSelectionRow(
                choice: choice,
                language: request.language,
                index: orderedTabIDs.firstIndex(of: choice.id),
                selectedCount: orderedTabIDs.count,
                isIncluded: Binding(get: { orderedTabIDs.contains(choice.id) }, set: { included in
                    setIncluded(included, for: choice.id)
                }),
                move: { step in moveChapter(choice.id, by: step) }
            )
        }
        .disabled(!canChangeChapterSelection)
    }

    private struct ChapterSelectionRow: View {
        let choice: WorkspaceSession.BookPreviewRequest.Choice
        let language: WorkspaceMenuLanguage
        let index: Int?
        let selectedCount: Int
        @Binding var isIncluded: Bool
        let move: (Int) -> Void

        var body: some View {
            HStack(spacing: 8) {
                Toggle(isOn: $isIncluded) {
                    choiceLabel
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .toggleStyle(.checkbox)
                .disabled(index == nil && selectedCount == MarkdownBookPreview.chapterCount.upperBound)
                Spacer(minLength: 4)
                if let index { orderControls(at: index) }
            }
            .buttonStyle(.borderless)
        }

        private var choiceLabel: Text {
            let number = choice.number
            let prefix = language.title("タブ \(number)：", "Tab \(number): ", "たぶ \(number)：")
            return Text(verbatim: "\(prefix)\(choice.title)")
        }

        @ViewBuilder
        private func orderControls(at index: Int) -> some View {
            let position = index + 1
            let tab = choice.number
            let orderLabel = language.title("読書順：\(position)番", "Reading order: \(position)", "よむじゅんばん：\(position)ばん")
            let moveEarlier = language.title("タブ \(tab)を前へ", "Move tab \(tab) earlier", "たぶ \(tab)をまえへ")
            let moveLater = language.title("タブ \(tab)を後ろへ", "Move tab \(tab) later", "たぶ \(tab)をうしろへ")
            Text(verbatim: language.title("\(position)番", "#\(position)", "\(position)ばん"))
                .monospacedDigit()
                .accessibilityLabel(Text(verbatim: orderLabel))
            Button { move(-1) } label: { Image(systemName: "chevron.up") }
                .accessibilityLabel(Text(verbatim: moveEarlier))
                .disabled(index == 0)
            Button { move(1) } label: { Image(systemName: "chevron.down") }
                .accessibilityLabel(Text(verbatim: moveLater))
                .disabled(position == selectedCount)
        }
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
            let tabNumber: Int?
            if case .unavailable(let id, _) = failure {
                tabNumber = request.choices.first { $0.id == id }?.number
            } else {
                tabNumber = nil
            }
            result = .failed(request.language.bookRenderFailure(failure, tabNumber: tabNumber))
        } catch {
            result = .failed(request.language.title(
                "読書用の表示を作成できませんでした。元の原稿は変わりません。",
                "Could not prepare the book. The original manuscripts were not changed.",
                "どくしょのひょうじをつくれませんでした。もとのげんこうはかわりません。"
            ))
        }
        guard !Task.isCancelled, session.bookPreviewRequest?.id == request.id, case .loading = phase else { return }
        phase = result
    }
}

private struct BookReadingPane: View {
    let sections: [MarkdownBookPreview.Section]
    let language: WorkspaceMenuLanguage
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

    init(sections: [MarkdownBookPreview.Section], language: WorkspaceMenuLanguage, initialTextSize: MarkdownReaderTextSize,
         readerIsCurrent: @escaping () -> Bool,
         reveal: @escaping (UUID, MarkdownPreview.HeadingLocation) -> Bool) {
        self.sections = sections
        self.language = language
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
                Button(language.title("前の原稿", "Previous Manuscript", "まえのげんこう")) { move(by: -1) }
                    .disabled(sectionIndex == 0)
                Text("\(sectionIndex + 1) / \(sections.count)")
                    .monospacedDigit()
                    .accessibilityLabel(language.title("\(sections.count)件中\(sectionIndex + 1)件目",
                                                       "Manuscript \(sectionIndex + 1) of \(sections.count)",
                                                       "\(sections.count)けんちゅう\(sectionIndex + 1)けんめ"))
                Button(language.title("次の原稿", "Next Manuscript", "つぎのげんこう")) { move(by: 1) }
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
                    Label(showsSearch ? language.title("検索を閉じる", "Close Search", "けんさくをとじる")
                                      : language.title("本文を検索", "Search Text", "ほんぶんをけんさく"),
                          systemImage: "magnifyingglass")
                }
                Button(showsPages ? language.title("全文を表示", "Show Full Text", "ぜんぶんをひょうじ")
                                  : language.title("ページで読む", "Read by Page", "ぺーじでよむ"),
                       action: togglePages)
                    .help(language.title("表示中の原稿を全文またはページで表示します。",
                                         "Switch between full text and pages for the current manuscript.",
                                         "いまのげんこうを、ぜんぶんまたはぺーじでひょうじします。"))
            }
            MarkdownReaderTextSizePicker(language: language, selection: Binding(get: { textSize }, set: { size in changeTextSize(size) }))
            if showsSearch { searchControls }
            if revealRejected {
                Text(verbatim: language.title(
                    "原稿の版や入力状態を確認できないため、原文へ移動していません。",
                    "Could not verify the manuscript version or input state. The source position was not changed.",
                    "げんこうのばんやにゅうりょくのじょうたいをかくにんできないため、げんぶんへいどうしていません。"
                ))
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
                    textSize: displayedSize, language: language, prefersSpread: $prefersSpread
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
                TextField(language.title("選んだ原稿の本文を検索", "Search Selected Manuscripts", "えらんだげんこうのほんぶんをけんさく"),
                          text: Binding(get: { searchQuery }, set: { query in
                    guard !searchQuery.utf8.elementsEqual(query.utf8) else { return }
                    searchQuery = query
                    clearSearchResult()
                }))
                .focused($searchFieldFocused)
                .onAppear { searchFieldFocused = true }
                Button(language.title("検索", "Search", "けんさく"), action: submitSearch)
                    .disabled(searchRequest != nil && searchResult == nil)
            }
            switch searchResult {
            case .emptyQuery:
                Text(verbatim: language.title("検索する語句を入力してください。", "Enter a search term.", "けんさくすることばをいれてください。"))
            case .queryTooLong:
                let limit = MarkdownReaderSearch.queryByteLimit
                Text(verbatim: language.title("検索語句が長すぎます（UTF-8で\(limit)バイトまで）。",
                                              "The search term is too long (limit: \(limit) UTF-8 bytes).",
                                              "けんさくすることばがながすぎます（UTF-8で\(limit)ばいとまで）。"))
            case .matches(let matches) where matches.isEmpty:
                Text(verbatim: language.title("一致する箇所はありません。", "No matches.", "いっちするところはありません。"))
            case .matches(let matches):
                HStack(spacing: 8) {
                    Button(language.title("前の一致へ", "Previous Match", "まえのいっちへ"), systemImage: "chevron.up") { moveMatch(by: -1) }
                        .labelStyle(.iconOnly)
                        .disabled(searchSelection == 0)
                    Button(language.title("次の一致へ", "Next Match", "つぎのいっちへ"), systemImage: "chevron.down") { moveMatch(by: 1) }
                        .labelStyle(.iconOnly)
                        .disabled(searchSelection + 1 >= matches.count)
                    Text(verbatim: language.title("一致した箇所：\(searchSelection + 1) / \(matches.count)",
                                                  "Match \(searchSelection + 1) of \(matches.count)",
                                                  "いっちしたところ：\(searchSelection + 1) / \(matches.count)"))
                        .monospacedDigit()
                    Button(language.title("現在の一致へ移動", "Go to Current Match", "いまのいっちへいどう")) {
                        if let activeMatch { jump(to: activeMatch) }
                    }
                }
            case nil:
                if searchRequest != nil { ProgressView(language.title("検索中…", "Searching…", "けんさくちゅう…")) }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.title("選んだ原稿の本文検索", "Search in selected manuscripts", "えらんだげんこうのほんぶんけんさく"))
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
                    Text(verbatim: language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
                } else {
                    ForEach(section.blocks.indices, id: \.self) { index in
                        MarkdownReaderBlockRow(block: section.blocks[index], isSearchResult: index == highlighted,
                                               reveal: revealHeading, textSize: textSize, language: language)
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
        .accessibilityLabel(language.title("原稿の本文", "Manuscript Text", "げんこうのほんぶん"))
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
