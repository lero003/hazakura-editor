import Foundation
import HazakuraNextCore
import SwiftUI

/// Reads selected disk chapters from the folder represented by the session's request.
struct WorkspaceBookReaderView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.WorkspaceBookRequest
    let initialTextSize: MarkdownReaderTextSize

    @Environment(\.hazakuraTheme) private var theme
    @State private var orderedEntries: [SelectedFolderCatalog.Entry] = []
    @State private var selectionRejected = false
    @State private var chapter: Chapter?

    private nonisolated static let chapterCount = WorkspaceBookSelection.chapterCount

    private struct Chapter: Identifiable {
        let id = UUID()
        let index: Int
        var content: Content = .loading

        enum Content {
            case loading
            case ready([MarkdownPreview.Block])
            case failed(Failure)
        }

        var isLoading: Bool {
            if case .loading = content { return true }
            return false
        }
    }

    private enum Failure {
        case read
        case limit(MarkdownPreview.Limit)
    }

    private var language: WorkspaceMenuLanguage { request.language }
    private var isCurrent: Bool { session.workspaceBookRequest?.id == request.id }
    private var canChoose: Bool { isCurrent && chapter == nil }

    var body: some View {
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
        .padding(20)
        .frame(width: 620, height: 520)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(language.title("フォルダの原稿を続けて読む", "Read Manuscripts from This Folder", "ふぉるだのげんこうをつづけてよむ"))
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Label {
                    Text(verbatim: request.folderName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder")
                }
                .help(request.folderName)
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
        let remainingEntries = Self.unselectedEntries(in: request.entries, excluding: orderedEntries)
        return VStack(alignment: .leading, spacing: 8) {
            Text(language.title(
                "このフォルダの原稿を\(range.lowerBound)〜\(range.upperBound)件選んでください。選んだ原稿は一覧の先頭に並び、上下ボタンで読む順番を変えられます。未保存の編集は含みません。",
                "Choose \(range.lowerBound)–\(range.upperBound) manuscripts from this folder. Selected manuscripts appear at the top in reading order; use the up and down buttons to reorder. Unsaved edits aren’t included.",
                "このふぉるだのげんこうを\(range.lowerBound)〜\(range.upperBound)けんえらんでください。えらんだげんこうはいちらんのせんとうにならび、うえとしたのぼたんでよむじゅんばんをかえられます。ほぞんしていないへんしゅうはふくみません。"
            ))
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            bulkSelectionControl(hasRemainingEntries: !remainingEntries.isEmpty)
            List(orderedEntries + remainingEntries) { entry in
                selectionRow(entry)
            }
            .listStyle(.inset)
            .disabled(!canChoose)
            if selectionRejected {
                Label(language.title(
                    "選んだ原稿を確認できませんでした。画面を閉じ、フォルダの一覧を確認してから開き直してください。",
                    "Could not verify the selection. Close this view, check the folder listing, and open it again.",
                    "えらんだげんこうをかくにんできませんでした。がめんをとじ、ふぉるだのいちらんをかくにんしてからひらきなおしてください。"
                ), systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(theme.mutedText)
            }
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
            Button(orderedEntries.isEmpty
                   ? language.title("すべて選ぶ", "Select All", "すべてえらぶ")
                   : language.title("残りをまとめて選ぶ", "Select Remaining", "のこりをまとめてえらぶ"),
                   action: selectRemainingEntries)
                .disabled(!canChoose || !hasRemainingEntries)
        }
    }

    private func selectionRow(_ entry: SelectedFolderCatalog.Entry) -> some View {
        let index = orderIndex(of: entry.id)
        return HStack(spacing: 8) {
            Toggle(isOn: Binding(
                get: { orderIndex(of: entry.id) != nil },
                set: { include in setIncluded(include, entry: entry) }
            )) {
                Text(verbatim: entry.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .toggleStyle(.checkbox)
            .disabled(index == nil && orderedEntries.count == Self.chapterCount.upperBound)
            .help(entry.name)
            Spacer(minLength: 4)
            if let index {
                Text(verbatim: "\(index + 1)")
                    .monospacedDigit()
                    .foregroundStyle(theme.mutedText)
                    .accessibilityLabel(orderLabel(index))
                let earlier = language.title("\(entry.name)を前へ", "Move \(entry.name) earlier", "\(entry.name)をまえへ")
                let later = language.title("\(entry.name)を後ろへ", "Move \(entry.name) later", "\(entry.name)をうしろへ")
                smallButton(earlier, icon: "chevron.up") { reorder(entry.id, by: -1) }
                    .disabled(index == 0)
                smallButton(later, icon: "chevron.down") { reorder(entry.id, by: 1) }
                    .disabled(index == orderedEntries.count - 1)
            }
        }
    }

    private var footer: some View {
        HStack {
            if chapter == nil {
                let count = orderedEntries.count
                let maxCount = Self.chapterCount.upperBound
                Text(language.title("選択：\(count) / \(maxCount) 件", "Selected: \(count) of \(maxCount)", "えらんだかず：\(count) / \(maxCount) けん"))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(theme.mutedText)
            }
            Spacer()
            Button(language.title("閉じる", "Close", "とじる")) { session.dismissWorkspaceBook(request.id) }
                .keyboardShortcut(.cancelAction)
            if chapter == nil {
                Button(language.title("選んだ原稿を読む", "Read Selected Manuscripts", "えらんだげんこうをよむ"), action: confirmSelection)
                    .disabled(!canChoose || !Self.chapterCount.contains(orderedEntries.count))
            }
        }
    }

    private func reader(_ displayed: Chapter) -> some View {
        let entry = orderedEntries[displayed.index]
        let chapterID = displayed.id
        let entryID = entry.id
        return VStack(alignment: .leading, spacing: 10) {
            navigation(for: displayed)
            Text(verbatim: entry.name)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(entry.name)
                .accessibilityAddTraits(.isHeader)
            chapterPane(displayed.content)
                .id(chapterID)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(theme.paper, in: .rect(cornerRadius: 6))
                .clipShape(.rect(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(theme.border).allowsHitTesting(false) }
        }
        .task(id: chapterID, priority: .userInitiated) { await loadChapter(id: chapterID, entryID: entryID) }
    }

    private func navigation(for displayed: Chapter) -> some View {
        let index = displayed.index
        let count = orderedEntries.count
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
                ForEach(Array(orderedEntries.enumerated()), id: \.element.id) { offset, entry in
                    Text(verbatim: "\(offset + 1). \(menuName(entry.name))")
                        .accessibilityLabel(Text(verbatim: "\(orderLabel(offset)) \(entry.name)"))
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
    private func chapterPane(_ content: Chapter.Content) -> some View {
        switch content {
        case .loading:
            ProgressView(language.title("章を読み込んでいます…", "Loading Chapter…", "しょうをよみこんでいます…"))
                .controlSize(.small)
                .padding(16)
        case .ready(let blocks) where blocks.isEmpty:
            Text(language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
                .foregroundStyle(theme.mutedText)
                .padding(16)
        case .ready(let blocks):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    // Blocks are immutable for this chapter viewport.
                    ForEach(blocks.indices, id: \.self) { index in
                        MarkdownPreviewBlockView(block: blocks[index], textSize: initialTextSize, language: language)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel(language.title("章の本文", "Chapter Text", "しょうのほんぶん"))
        case .failed(let failure):
            VStack(alignment: .leading, spacing: 6) {
                Label(failureDescription(failure), systemImage: "info.circle")
                Text(language.title("別の章を選べます。", "You can choose another chapter.", "べつのしょうをえらべます。"))
                    .foregroundStyle(theme.mutedText)
            }
            .font(.callout)
            .padding(16)
        }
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

    private func menuName(_ name: String) -> String {
        guard name.count > 30 else { return name }
        return "\(name.prefix(17))…\(name.suffix(12))"
    }

    private func orderLabel(_ index: Int) -> String {
        language.title("第\(index + 1)章", "Chapter \(index + 1)", "だい\(index + 1)しょう")
    }

    private func failureDescription(_ failure: Failure) -> String {
        switch failure {
        case .read:
            language.title("この章の保存版を読み込めませんでした。", "Could not read the saved version of this chapter.", "このしょうのほぞんしたばんをよみこめませんでした。")
        case .limit(.inputTooLarge):
            language.title("この章は読書表示のサイズ上限を超えています。", "This chapter exceeds the reader’s size limit.", "このしょうはどくしょひょうじのおおきさのじょうげんをこえています。")
        case .limit(.tooManyBlocks), .limit(.tooComplex):
            language.title("この章の構造が表示の上限を超えています。", "This chapter’s structure exceeds the display limit.", "このしょうのこうぞうがひょうじのじょうげんをこえています。")
        case .limit(.parseFailed):
            language.title("この章のMarkdownを表示できませんでした。", "Could not display the Markdown for this chapter.", "このしょうのMarkdownをひょうじできませんでした。")
        }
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

    private func selectRemainingEntries() {
        guard canChoose,
              let selection = Self.selectionIncludingAll(orderedEntries, candidates: request.entries),
              selection.count > orderedEntries.count else { return }
        orderedEntries = selection
        selectionRejected = false
    }

    private func orderIndex(of id: Data) -> Int? {
        orderedEntries.firstIndex { $0.id == id }
    }

    private func setIncluded(_ include: Bool, entry: SelectedFolderCatalog.Entry) {
        guard canChoose else { return }
        let index = orderIndex(of: entry.id)
        if include {
            guard index == nil, orderedEntries.count < Self.chapterCount.upperBound else { return }
            orderedEntries.append(entry)
        } else if let index {
            orderedEntries.remove(at: index)
        }
        selectionRejected = false
    }

    private func reorder(_ id: Data, by step: Int) {
        guard canChoose, let index = orderIndex(of: id), orderedEntries.indices.contains(index + step) else { return }
        orderedEntries.swapAt(index, index + step)
        selectionRejected = false
    }

    private func confirmSelection() {
        guard canChoose, Self.chapterCount.contains(orderedEntries.count) else { return }
        guard session.confirmWorkspaceBook(request.id, orderedEntryIDs: orderedEntries.map(\.id)) else {
            selectionRejected = true
            return
        }
        chapter = Chapter(index: 0)
    }

    private func showChapter(_ index: Int, from chapterID: UUID) {
        guard isCurrent, let current = chapter, current.id == chapterID, !current.isLoading,
              index != current.index, orderedEntries.indices.contains(index) else { return }
        // Replace the old result with .loading before the next task starts.
        chapter = Chapter(index: index)
    }

    private func loadChapter(id: UUID, entryID: Data) async {
        guard !Task.isCancelled, isCurrent, chapter?.id == id, chapter?.isLoading == true else { return }
        let content: Chapter.Content
        do {
            switch try await session.loadWorkspaceBookChapter(request.id, entryID: entryID) {
            case .rendered(let blocks): content = .ready(blocks)
            case .unavailable(let limit): content = .failed(.limit(limit))
            }
        } catch SelectedTextFile.ReadError.tooLarge {
            content = .failed(.limit(.inputTooLarge))
        } catch {
            content = .failed(.read)
        }
        // Cancellation is cooperative. A late success or failure cannot populate a closed or replaced viewport.
        guard !Task.isCancelled, isCurrent, var current = chapter, current.id == id, current.isLoading else { return }
        current.content = content
        chapter = current
    }
}
