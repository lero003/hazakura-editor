import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

/// Reads explicitly selected disk chapters without changing the workspace's visible folder.
struct WorkspaceBookReaderView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.WorkspaceBookRequest
    let initialTextSize: MarkdownReaderTextSize

    typealias Choice = WorkspaceSession.WorkspaceBookChoice

    @Environment(\.hazakuraTheme) private var theme
    @State private var orderedChoices: [Choice] = []
    @State private var workspaceWide = false
    @State private var scanAttemptID: UUID?
    @State private var scanFailed = false
    @State private var query = ""
    @State private var selectionRejected = false
    @State private var chapter: Chapter?

    private nonisolated static let chapterCount = WorkspaceBookSelection.chapterCount

    private struct Chapter: Identifiable {
        let id = UUID()
        let index: Int
        var content: Content = .loading

        enum Content {
            case loading
            case loaded(WorkspaceBookChapter)
            case fileTooLarge
            case readFailed
        }

        var isLoading: Bool {
            if case .loading = content { return true }
            return false
        }
    }

    private var language: WorkspaceMenuLanguage { request.language }
    private var isCurrent: Bool { session.workspaceBookRequest?.id == request.id }
    private var isScanning: Bool { scanAttemptID != nil }
    private var canChoose: Bool {
        isCurrent && chapter == nil && !isScanning && (!workspaceWide || session.workspaceBookWideChoices != nil)
    }
    private var canSwitchScope: Bool {
        isCurrent && chapter == nil && orderedChoices.isEmpty && !isScanning
    }

    var body: some View {
        let scanID = scanAttemptID
        VStack(alignment: .leading, spacing: 12) {
            header
            Group {
                if isCurrent {
                    if let chapter {
                        reader(chapter)
                    } else {
                        chapterSelection
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .onExitCommand(perform: close)
        .padding(20)
        .frame(width: 620, height: 520)
        .task(id: scanID, priority: .userInitiated) {
            if let scanID { await scanWorkspace(attemptID: scanID) }
        }
    }

    private var header: some View {
        let scopeName = workspaceWide
            ? language.title("ワークスペース全体", "Entire Workspace", "わーくすぺーすぜんたい")
            : request.folderName
        return VStack(alignment: .leading, spacing: 4) {
            Text(workspaceWide
                 ? language.title("原稿を続けて読む", "Read Manuscripts in Order", "げんこうをつづけてよむ")
                 : language.title("フォルダの原稿を続けて読む", "Read Manuscripts from This Folder", "ふぉるだのげんこうをつづけてよむ"))
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Label {
                    Text(verbatim: scopeName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder")
                }
                .help(scopeName)
                Spacer(minLength: 0)
                Text(language.title("保存版のみ・読み取り専用", "Saved versions only · Read-only", "ほぞんしたばんだけ・よみとりせんよう"))
                    .fixedSize()
            }
            .font(.callout)
            .foregroundStyle(theme.mutedText)
        }
    }

    private var chapterSelection: some View {
        let range = Self.chapterCount
        let lower = range.lowerBound
        let upper = range.upperBound
        return VStack(alignment: .leading, spacing: 8) {
            Text(language.title(
                "原稿を\(lower)〜\(upper)件選んでください。選んだ原稿は一覧の先頭に並び、上下ボタンで読む順番を変えられます。未保存の編集は含みません。",
                "Choose \(lower)–\(upper) manuscripts. Selected manuscripts appear at the top in reading order; use the up and down buttons to reorder. Unsaved edits aren’t included.",
                "げんこうを\(lower)〜\(upper)けんえらんでください。えらんだげんこうはいちらんのせんとうにならび、うえとしたのぼたんでよむじゅんばんをかえられます。ほぞんしていないへんしゅうはふくみません。"
            ))
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            scopeControl
            if workspaceWide {
                workspaceCandidates
            } else {
                bulkSelectionControl(hasRemainingEntries: orderedChoices.count < request.entries.count)
                candidateList(remainingChoices(in: request.entries.map(folderChoice), filter: ""), filter: "")
            }
            if selectionRejected {
                selectionNotice(language.title(
                    "選んだ原稿を確認できませんでした。画面を閉じ、原稿一覧を確認してから開き直してください。",
                    "Could not verify the selection. Close this view, check the manuscript listing, and open it again.",
                    "えらんだげんこうをかくにんできませんでした。がめんをとじ、げんこういちらんをかくにんしてからひらきなおしてください。"
                ))
            }
        }
    }

    @ViewBuilder
    private var scopeControl: some View {
        if canSwitchScope {
            if workspaceWide {
                Button(language.title("このフォルダの直下に戻る", "Back to This Folder", "このふぉるだのちょっかにもどる"),
                       action: returnToFolder)
            } else {
                Button(language.title("ワークスペース全体から選ぶ", "Choose from Entire Workspace", "わーくすぺーすぜんたいからえらぶ"),
                       action: chooseFromWorkspace)
            }
        }
    }

    @ViewBuilder
    private var workspaceCandidates: some View {
        if isScanning {
            ProgressView(language.title("ワークスペース内の原稿を探しています…", "Finding Manuscripts in the Workspace…", "わーくすぺーすないのげんこうをさがしています…"))
                .controlSize(.small)
        } else if let candidates = session.workspaceBookWideChoices {
            if session.workspaceBookWideIsPartial {
                selectionNotice(language.title("ワークスペース内の原稿のうち、一部だけを表示しています。",
                                                "Only some manuscripts in the workspace are listed.",
                                                "わーくすぺーすないのげんこうのうち、いちぶだけをひょうじしています。"))
            }
            if !candidates.isEmpty {
                TextField(language.title("原稿名や親フォルダで絞り込む", "Filter by name or parent folder", "げんこうめいやおやふぉるだでしぼりこむ"),
                          text: $query)
            }
            let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let remaining = remainingChoices(in: candidates, filter: filter)
            if !filter.isEmpty, !remaining.isEmpty {
                let count = remaining.count
                if orderedChoices.count + count <= Self.chapterCount.upperBound {
                    Button(language.title("一致する未選択の\(count)件を追加", "Add \(count) Matching Manuscripts",
                                          "いっちした、まだえらんでいない\(count)けんをくわえる"),
                           action: selectFilteredWorkspaceEntries)
                        .disabled(!canChoose)
                } else {
                    selectionNotice(language.title(
                        "一括追加では上限を超えます。さらに絞り込むか、個別に選んでください。",
                        "Adding all matches would exceed the chapter limit. Refine the filter or select individually.",
                        "まとめてくわえるとじょうげんをこえます。さらにしぼるか、ひとつずつえらんでください。"
                    ))
                }
            }
            candidateList(remaining, filter: filter)
        } else if scanFailed {
            selectionNotice(language.title("ワークスペース内の原稿を一覧にできませんでした。",
                                            "Could not list manuscripts in the workspace.",
                                            "わーくすぺーすないのげんこうをいちらんにできませんでした。"))
            Button(language.title("もう一度探す", "Try Again", "もういちどさがす"), action: chooseFromWorkspace)
        }
    }

    private func selectionNotice(_ message: String) -> some View {
        Label(message, systemImage: "info.circle")
            .font(.callout)
            .foregroundStyle(theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func remainingChoices(in candidates: [Choice], filter: String) -> [Choice] {
        Self.remainingChoices(in: candidates, excluding: Set(orderedChoices.map(\.id)), filter: filter,
                              topLevelLabel: language.title("直下", "Top level", "ちょっか"))
    }

    nonisolated static func remainingChoices(in candidates: [Choice], excluding selectedIDs: Set<Choice.ID>,
                                             filter: String, topLevelLabel: String) -> [Choice] {
        candidates.filter { choice in
            !selectedIDs.contains(choice.id) && (filter.isEmpty || choice.name.localizedStandardContains(filter) ||
                (choice.parentPath.isEmpty ? topLevelLabel : choice.parentPath + "/").localizedStandardContains(filter))
        }
    }

    @ViewBuilder
    private func candidateList(_ remaining: [Choice], filter: String) -> some View {
        // A filter never hides selected chapters or changes their reading order.
        let visible = orderedChoices + remaining
        if visible.isEmpty {
            Text(filter.isEmpty
                 ? language.title("選べる原稿がありません。", "There are no manuscripts to choose from.", "えらべるげんこうがありません。")
                 : language.title("絞り込みに一致する原稿がありません。", "No manuscripts match the filter.", "しぼりこみにいっちするげんこうがありません。"))
                .font(.callout)
                .foregroundStyle(theme.mutedText)
        } else {
            List(visible) { choice in
                selectionRow(choice)
            }
            .listStyle(.inset)
            .disabled(!canChoose)
        }
    }

    @ViewBuilder
    private func bulkSelectionControl(hasRemainingEntries: Bool) -> some View {
        let count = request.entries.count
        let limit = Self.chapterCount.upperBound
        if count > limit {
            Text(language.title(
                "候補が\(count)件あるため、一括選択はできません。\(limit)件まで個別に選んでください。",
                "Bulk selection is unavailable for \(count) manuscripts. Select up to \(limit) individually.",
                "こうほが\(count)けんあるため、まとめてえらべません。\(limit)けんまでひとつずつえらんでください。"
            ))
            .font(.callout)
            .foregroundStyle(theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Button(orderedChoices.isEmpty
                   ? language.title("すべて選ぶ", "Select All", "すべてえらぶ")
                   : language.title("残りをまとめて選ぶ", "Select Remaining", "のこりをまとめてえらぶ"),
                   action: selectRemainingEntries)
                .disabled(!canChoose || !hasRemainingEntries)
        }
    }

    private func parentLabel(for choice: Choice) -> String {
        choice.parentPath.isEmpty ? language.title("直下", "Top level", "ちょっか") : choice.parentPath + "/"
    }

    private func choiceLabel(_ choice: Choice) -> String {
        workspaceWide ? "\(choice.name) — \(parentLabel(for: choice))" : choice.name
    }

    private func selectionRow(_ choice: Choice) -> some View {
        let index = orderIndex(of: choice.id)
        let label = choiceLabel(choice)
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { orderIndex(of: choice.id) != nil },
                set: { include in setIncluded(include, choice: choice) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: choice.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if workspaceWide {
                        Text(verbatim: parentLabel(for: choice))
                            .font(.caption)
                            .foregroundStyle(theme.mutedText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            .toggleStyle(.checkbox)
            .disabled(index == nil && orderedChoices.count == Self.chapterCount.upperBound)
            .accessibilityLabel(label)
            .help(label)
            Spacer(minLength: 4)
            if let index {
                Text(verbatim: "\(index + 1)")
                    .monospacedDigit()
                    .foregroundStyle(theme.mutedText)
                    .accessibilityLabel(orderLabel(index))
                let earlier = language.title("\(label)を前へ", "Move \(label) earlier", "\(label)をまえへ")
                let later = language.title("\(label)を後ろへ", "Move \(label) later", "\(label)をうしろへ")
                smallButton(earlier, icon: "chevron.up") { reorder(choice.id, by: -1) }
                    .disabled(index == 0)
                smallButton(later, icon: "chevron.down") { reorder(choice.id, by: 1) }
                    .disabled(index == orderedChoices.count - 1)
            }
        }
    }

    private var footer: some View {
        HStack {
            if chapter == nil {
                let count = orderedChoices.count
                let maxCount = Self.chapterCount.upperBound
                Text(language.title("選択：\(count) / \(maxCount) 件", "Selected: \(count) of \(maxCount)", "えらんだかず：\(count) / \(maxCount) けん"))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(theme.mutedText)
            }
            Spacer()
            if let chapter, isCurrent {
                let viewportID = chapter.id
                Button(language.title("章の選択に戻る", "Back to Chapter Selection", "しょうのせんたくにもどる")) {
                    returnToSelection(from: viewportID)
                }
                .disabled(chapter.isLoading)
            }
            Button(language.title("閉じる", "Close", "とじる"), action: close)
            if chapter == nil {
                Button(language.title("選んだ原稿を読む", "Read Selected Manuscripts", "えらんだげんこうをよむ"), action: confirmSelection)
                    .disabled(!canChoose || !Self.chapterCount.contains(orderedChoices.count))
            }
        }
    }

    private func close() {
        session.cancelWorkspaceBook(request.id)
    }

    private func reader(_ displayed: Chapter) -> some View {
        let choice = orderedChoices[displayed.index]
        let viewportID = displayed.id
        return VStack(alignment: .leading, spacing: 10) {
            navigation(for: displayed)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: choice.name)
                    .font(.headline)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if workspaceWide {
                    Text(verbatim: parentLabel(for: choice))
                        .font(.caption)
                        .foregroundStyle(theme.mutedText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .help(choiceLabel(choice))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            chapterPane(displayed.content, chapterID: viewportID)
                .id(viewportID)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(theme.paper, in: .rect(cornerRadius: 6))
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.border).allowsHitTesting(false) }
        }
        .task(id: viewportID, priority: .userInitiated) { await loadChapter(viewportID: viewportID, chapterID: choice.id) }
    }

    private func navigation(for displayed: Chapter) -> some View {
        let index = displayed.index
        let count = orderedChoices.count
        let chapterID = displayed.id
        let pickerLabel = language.title("章を選ぶ", "Choose Chapter", "しょうをえらぶ")
        return HStack(spacing: 8) {
            smallButton(language.title("前の章", "Previous Chapter", "まえのしょう"), icon: "chevron.left") {
                showChapter(index - 1, from: chapterID)
            }
            .disabled(index == 0)
            Text(verbatim: "\(index + 1) / \(count)")
                .monospacedDigit()
                .foregroundStyle(theme.mutedText)
                .accessibilityLabel(language.title("\(count)章中\(index + 1)章目", "Chapter \(index + 1) of \(count)",
                                                   "\(count)しょうちゅう\(index + 1)しょうめ"))
            smallButton(language.title("次の章", "Next Chapter", "つぎのしょう"), icon: "chevron.right") {
                showChapter(index + 1, from: chapterID)
            }
            .disabled(index + 1 == count)
            Spacer(minLength: 12)
            Picker(selection: Binding(get: { chapter?.index ?? index }, set: { showChapter($0, from: chapterID) })) {
                ForEach(Array(orderedChoices.enumerated()), id: \.element.id) { offset, choice in
                    Text(verbatim: "\(offset + 1). \(menuTitle(choice))")
                        .accessibilityLabel(Text(verbatim: "\(orderLabel(offset)) \(choiceLabel(choice))"))
                        .tag(offset)
                }
            } label: {
                Text(pickerLabel)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .accessibilityLabel(pickerLabel)
            .help(pickerLabel)
            .frame(maxWidth: 240)
        }
        .controlSize(.small)
        .disabled(displayed.isLoading || !isCurrent)
    }

    @ViewBuilder
    private func chapterPane(_ content: Chapter.Content, chapterID: UUID) -> some View {
        switch content {
        case .loading:
            ProgressView(language.title("章を読み込んでいます…", "Loading Chapter…", "しょうをよみこんでいます…"))
                .controlSize(.small)
                .padding(16)
        case .loaded(.rendered(let blocks)) where blocks.isEmpty:
            Text(language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
                .foregroundStyle(theme.mutedText)
                .padding(16)
        case .loaded(.rendered(let blocks)):
            WorkspaceChapterPages(blocks: blocks, textSize: initialTextSize, language: language,
                                  isCurrent: { isCurrent && chapter?.id == chapterID })
        case .loaded(.plainSource(let source)):
            VStack(alignment: .leading, spacing: 0) {
                Text(language.title(
                    "整形表示の上限を超えたため、装飾なしの原文を表示しています。",
                    "This chapter exceeds a formatting limit. Showing the original text without formatting.",
                    "せいけいひょうじのじょうげんをこえたため、かざりなしのげんぶんをひょうじしています。"
                ))
                .font(.callout)
                .foregroundStyle(theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                TextKitEditor(initialText: source, isReadOnly: true, canEdit: { false }, onChange: { _ in })
                    .accessibilityLabel(language.title("原文（読み取り専用）", "Source (Read Only)", "げんぶん（よみとりせんよう）"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .loaded(.unavailable(.parseFailed)):
            chapterUnavailableNotice(language.title("この章のMarkdownを表示できませんでした。", "Could not display the Markdown for this chapter.", "このしょうのMarkdownをひょうじできませんでした。"))
        case .loaded(.unavailable):
            chapterUnavailableNotice(language.title("この章は読書画面で表示できる原文の上限を超えています。", "This chapter exceeds the reader’s plain text limits.", "このしょうはどくしょがめんでひょうじできるげんぶんのじょうげんをこえています。"))
        case .fileTooLarge:
            chapterUnavailableNotice(language.title("この章は読み込めるファイルサイズの上限（10 MiB）を超えています。", "This chapter exceeds the 10 MiB file size limit.", "このしょうはよみこめるふぁいるのおおきさ（10 MiB）をこえています。"))
        case .readFailed:
            chapterUnavailableNotice(language.title("この章の保存版を読み込めませんでした。", "Could not read the saved version of this chapter.", "このしょうのほぞんしたばんをよみこめませんでした。"))
        }
    }

    private func chapterUnavailableNotice(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(message, systemImage: "info.circle")
            Text(language.title("別の章を選べます。", "You can choose another chapter.", "べつのしょうをえらべます。"))
                .foregroundStyle(theme.mutedText)
        }
        .font(.callout)
        .padding(16)
    }

    private func smallButton(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(minWidth: 22, minHeight: 22)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
        .help(label)
    }

    private func menuTitle(_ choice: Choice) -> String {
        let name = menuName(choice.name)
        return workspaceWide ? "\(name) — \(menuName(parentLabel(for: choice)))" : name
    }

    private func menuName(_ name: String) -> String {
        guard name.count > 30 else { return name }
        return "\(name.prefix(17))…\(name.suffix(12))"
    }

    private func orderLabel(_ index: Int) -> String {
        language.title("第\(index + 1)章", "Chapter \(index + 1)", "だい\(index + 1)しょう")
    }

    private nonisolated static func unselectedEntries(in candidates: [SelectedFolderCatalog.Entry],
                                                       excluding selection: [SelectedFolderCatalog.Entry]) -> [SelectedFolderCatalog.Entry] {
        let selectedIDs = Set(selection.map(\.id))
        return candidates.filter { !selectedIDs.contains($0.id) }
    }

    /// Keeps the order already chosen from these candidates; never partially selects an over-limit list.
    nonisolated static func selectionIncludingAll(_ selection: [SelectedFolderCatalog.Entry],
                                                  candidates: [SelectedFolderCatalog.Entry]) -> [SelectedFolderCatalog.Entry]? {
        guard candidates.count <= chapterCount.upperBound else { return nil }
        return selection + unselectedEntries(in: candidates, excluding: selection)
    }

    private func folderChoice(_ entry: SelectedFolderCatalog.Entry) -> Choice {
        Choice(id: .folder(entry.id), name: entry.name, parentPath: "")
    }

    private func chooseFromWorkspace() {
        guard canSwitchScope else { return }
        workspaceWide = true
        scanFailed = false
        selectionRejected = false
        if session.workspaceBookWideChoices == nil { scanAttemptID = UUID() }
    }

    private func returnToFolder() {
        guard canSwitchScope, workspaceWide else { return }
        workspaceWide = false
        query = ""
        scanFailed = false
        selectionRejected = false
    }

    private func scanWorkspace(attemptID: UUID) async {
        guard !Task.isCancelled, isCurrent, workspaceWide, scanAttemptID == attemptID else { return }
        do {
            try await session.scanWorkspaceBookCandidates(request.id)
        } catch {
            guard !Task.isCancelled, isCurrent, scanAttemptID == attemptID else { return }
            scanFailed = true
        }
        guard !Task.isCancelled, isCurrent, scanAttemptID == attemptID else { return }
        scanAttemptID = nil
    }

    private func selectRemainingEntries() {
        guard canChoose, !workspaceWide else { return }
        let candidates = request.entries
        let entriesByID = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        let selected = orderedChoices.compactMap { choice -> SelectedFolderCatalog.Entry? in
            guard case .folder(let id) = choice.id else { return nil }
            return entriesByID[id]
        }
        guard selected.count == orderedChoices.count,
              let selection = Self.selectionIncludingAll(selected, candidates: candidates),
              selection.count > selected.count else { return }
        orderedChoices = selection.map(folderChoice)
        selectionRejected = false
    }

    private func selectFilteredWorkspaceEntries() {
        guard canChoose, workspaceWide, !session.workspaceBookHasMarkedText,
              let candidates = session.workspaceBookWideChoices else { return }
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty else { return }
        let remaining = remainingChoices(in: candidates, filter: filter)
        guard !remaining.isEmpty,
              let selection = Self.selectionIncludingRemaining(orderedChoices, remaining: remaining) else { return }
        orderedChoices = selection
        selectionRejected = false
    }

    /// The caller passes the displayed, unselected candidates in catalog order.
    nonisolated static func selectionIncludingRemaining(_ selection: [Choice], remaining: [Choice]) -> [Choice]? {
        guard selection.count + remaining.count <= chapterCount.upperBound else { return nil }
        return selection + remaining
    }

    private func orderIndex(of id: Choice.ID) -> Int? {
        orderedChoices.firstIndex { $0.id == id }
    }

    private func setIncluded(_ include: Bool, choice: Choice) {
        guard canChoose else { return }
        switch (workspaceWide, choice.id) {
        case (true, .workspace), (false, .folder): break
        default: return
        }
        let index = orderIndex(of: choice.id)
        if include {
            guard index == nil, orderedChoices.count < Self.chapterCount.upperBound else { return }
            orderedChoices.append(choice)
        } else if let index {
            orderedChoices.remove(at: index)
        }
        selectionRejected = false
    }

    private func reorder(_ id: Choice.ID, by step: Int) {
        guard canChoose, let index = orderIndex(of: id), orderedChoices.indices.contains(index + step) else { return }
        orderedChoices.swapAt(index, index + step)
        selectionRejected = false
    }

    private func confirmSelection() {
        guard canChoose, !session.workspaceBookHasMarkedText,
              Self.chapterCount.contains(orderedChoices.count) else { return }
        guard session.confirmWorkspaceBook(request.id, chapterIDs: orderedChoices.map(\.id)) else {
            selectionRejected = true
            return
        }
        chapter = Chapter(index: 0)
    }

    private func returnToSelection(from viewportID: UUID) {
        guard isCurrent, let current = chapter, current.id == viewportID, !current.isLoading,
              session.returnToWorkspaceBookSelection(request.id) else { return }
        chapter = nil
    }

    private func showChapter(_ index: Int, from viewportID: UUID) {
        guard isCurrent, let current = chapter, current.id == viewportID, !current.isLoading,
              index != current.index, orderedChoices.indices.contains(index) else { return }
        // Replace the old result with .loading before the next task starts.
        chapter = Chapter(index: index)
    }

    private func loadChapter(viewportID: UUID, chapterID: Choice.ID) async {
        guard !Task.isCancelled, isCurrent, chapter?.id == viewportID, chapter?.isLoading == true else { return }
        let content: Chapter.Content
        do {
            content = .loaded(try await session.loadWorkspaceBookChapter(request.id, chapterID: chapterID))
        } catch SelectedTextFile.ReadError.tooLarge {
            content = .fileTooLarge
        } catch {
            content = .readFailed
        }
        // Cancellation is cooperative. A late success or failure cannot populate a closed or replaced viewport.
        guard !Task.isCancelled, isCurrent, var current = chapter, current.id == viewportID, current.isLoading else { return }
        current.content = content
        chapter = current
    }
}

private struct WorkspaceChapterPages: View {
    let blocks: [MarkdownPreview.Block]
    let textSize: MarkdownReaderTextSize
    let language: WorkspaceMenuLanguage
    let isCurrent: () -> Bool
    @State private var block = 0
    @State private var jumpID = UUID()
    @State private var prefersSpread = false

    var body: some View {
        MarkdownReaderPagePane(blocks: blocks, readingBlock: block, jumpID: jumpID, activeSearchBlock: nil,
                               isCurrent: isCurrent, jump: { next in
                                   guard isCurrent(), blocks.indices.contains(next) else { return }
                                   block = next
                                   jumpID = UUID()
                               }, reveal: nil, textSize: textSize, language: language, prefersSpread: $prefersSpread)
    }
}
