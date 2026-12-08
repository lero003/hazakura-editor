import HazakuraNextCore
import SwiftUI

struct WorkspaceSourceSearchView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.QuickOpenRequest
    @State private var query = ""
    @State private var phase: Phase = .idle
    @State private var selectedID: UUID?
    @FocusState private var isQueryFocused: Bool

    private struct Submission {
        let id = UUID()
        let query: String
    }

    private enum Phase {
        case idle
        case searching(Submission)
        case completed(WorkspaceSession.WorkspaceSourceReport)
        case failed
        case hitUnavailable
    }

    private var language: WorkspaceMenuLanguage { request.language }
    private var submission: Submission? {
        if case let .searching(value) = phase { value } else { nil }
    }
    private var report: WorkspaceSession.WorkspaceSourceReport? {
        if case let .completed(value) = phase { value } else { nil }
    }
    private var selection: WorkspaceSourceSearch.Hit? {
        guard let hits = report?.result.hits else { return nil }
        return hits.first(where: { $0.id == selectedID }) ?? hits.first
    }

    private var queryBinding: Binding<String> {
        // A bound actor-isolated method as the setter crashes Swift 6.3.3 in IRGen.
        Binding(get: { query }, set: { text in
            guard !text.utf8.elementsEqual(query.utf8) else { return }
            session.resetWorkspaceSourceSearch(request.id)
            query = text
            phase = .idle
            selectedID = nil
        })
    }

    var body: some View {
        let submitted = submission
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(language.workspaceSourceSearchHeading).font(.headline).accessibilityAddTraits(.isHeader)
                Text(language.title("検索範囲：\(request.folderName)", "Search scope: \(request.folderName)",
                                    "さがすばしょ：\(request.folderName)"))
                    .lineLimit(1).truncationMode(.middle)
                Text(language.title("このフォルダ内の対応する原稿を、ディスクに保存された内容だけで検索します。未保存の変更は含みません。",
                                    "Searches only saved versions of supported files in this folder, not unsaved edits.",
                                    "このふぉるだにある、よめるげんこうのほぞんずみのぶんだけをさがします。まだほぞんしていないぶんはふくみません。"))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                TextField(language.title("検索する文字列", "Text to find", "さがすもじ"),
                          text: queryBinding)
                    .textFieldStyle(.roundedBorder)
                    .focused($isQueryFocused)
                    .onSubmit(onReturn)
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat], action: moveSelection)
                Button(report == nil ? language.title("検索", "Search", "さがす")
                                     : language.title("再検索", "Search Again", "もういちどさがす"), action: startSearch)
                    .disabled(!SourceSearch.canSearch(query) || submitted != nil)
            }
            searchContent
            HStack {
                Spacer()
                Button(language.title("閉じる", "Close", "とじる"), action: close)
                Button(language.title("最初の一致箇所へ移動", "Go to First Match", "さいしょにみつかったばしょへいどう"),
                       action: openSelection)
                    .disabled(selection == nil)
            }
        }
        .defaultFocus($isQueryFocused, true)
        // Use the responder command rather than an Escape key equivalent that could preempt the IME.
        .onExitCommand(perform: close)
        .padding(20)
        .frame(width: 490)
        .task(id: submitted?.id) {
            guard let submitted, !Task.isCancelled, submission?.id == submitted.id else { return }
            let result = await session.searchWorkspaceSource(request.id, query: submitted.query)
            guard !Task.isCancelled, submission?.id == submitted.id, session.quickOpenRequest?.id == request.id else { return }
            phase = result.map(Phase.completed) ?? .failed
        }
    }

    @ViewBuilder private var searchContent: some View {
        switch phase {
        case .idle:
            if !query.isEmpty && !SourceSearch.canSearch(query) {
                message(language.title("改行を含まない文字列（最大\(SourceSearch.inputByteLimit)バイト）を入力してください。",
                                       "Enter up to \(SourceSearch.inputByteLimit) bytes of text without line breaks.",
                                       "かいぎょうをふくまないもじを、\(SourceSearch.inputByteLimit)ばいとまでいれてください。"))
            } else {
                message(language.title("文字列を入力し、Returnキーまたは「検索」で検索を始めます。",
                                       "Enter text, then press Return or choose Search.",
                                       "もじをいれて、Returnきーか「さがす」でけんさくをはじめます。"))
            }
        case .searching:
            ProgressView(language.title("本文を検索中…", "Searching saved files…", "ほぞんずみのほんぶんをさがしています…"))
                .frame(maxWidth: .infinity).frame(height: 210)
        case let .completed(report):
            let result = report.result
            if result.isPartial {
                note(language.title("検索結果は一部です。範囲を狭めるには、目的のフォルダを選び直してください。",
                                    "Results may be incomplete. To narrow the scope, select a smaller workspace folder.",
                                    "けんさくけっかはいちぶです。さがすはんいをせまくするには、ふぉるだをえらびなおしてください。"))
            }
            if result.skippedFileCount > 0 {
                let count = result.skippedFileCount
                note(language.title("検索できなかったファイル：\(count)件",
                                    count == 1 ? "1 file was skipped." : "\(count) files were skipped.",
                                    "けんさくできなかったふぁいる：\(count)けん"))
            }
            if result.hits.isEmpty {
                message(language.title("検索したファイルに一致する箇所はありません。", "No matches in the files searched.",
                                       "さがしたふぁいるに、いっちするところはありません。"))
            } else {
                let firstMatch = language.title("上下キーでファイルを選び、Returnで最初の一致箇所へ移動します。",
                                                "Use the arrow keys to choose a file, then press Return to go to its first match.",
                                                "うえ・したきーでふぁいるをえらび、Returnでさいしょにみつかったばしょへいどうします。")
                let otherMatches = result.hits.contains(where: { $0.matchCount > 1 })
                    ? language.title("別の一致箇所へは、件数のメニューから移動できます。",
                                     " To go to another match, open the match count menu.",
                                     "ほかのみつかったばしょへは、けんすうのめにゅーからいどうできます。")
                    : ""
                note(firstMatch + otherMatches)
                results(report)
            }
        case .failed:
            message(language.title("検索を完了できませんでした。もう一度検索するか、ワークスペースを選び直してください。",
                                   "Could not complete the search. Try again or select the workspace folder again.",
                                   "けんさくをおえられませんでした。もういちどさがすか、ふぉるだをえらびなおしてください。"))
        case .hitUnavailable:
            message(language.title("この検索結果は開けませんでした。もう一度検索してください。",
                                   "Could not open this result. Search again to refresh it.",
                                   "このけんさくけっかはひらけませんでした。もういちどさがしてください。"))
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func message(_ text: String) -> some View {
        note(text).multilineTextAlignment(.center).frame(maxWidth: .infinity).frame(height: 210)
    }

    private func results(_ report: WorkspaceSession.WorkspaceSourceReport) -> some View {
        let selectedHitID = selection?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(report.result.hits, id: \.id) { hit in
                        WorkspaceSourceSearchRow(hit: hit, language: language, isSelected: hit.id == selectedHitID) { matchID in
                            openHit(hit, reportID: report.id, matchID: matchID)
                        }
                        .id(hit.id)
                    }
                }
                .padding(3)
            }
            .onChange(of: selectedHitID) { if let selectedHitID { proxy.scrollTo(selectedHitID) } }
        }
        .frame(height: 210)
    }

    private func startSearch() {
        guard !session.quickOpenHasMarkedText, SourceSearch.canSearch(query), submission == nil else { return }
        session.resetWorkspaceSourceSearch(request.id)
        selectedID = nil
        phase = .searching(Submission(query: query))
        isQueryFocused = true
    }

    private func onReturn() {
        if selection == nil { startSearch() } else { openSelection() }
    }

    private func moveSelection(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isEmpty, !session.quickOpenHasMarkedText,
              let hits = report?.result.hits, let selection,
              let index = hits.firstIndex(where: { $0.id == selection.id }) else { return .ignored }
        let next = min(hits.count - 1, max(0, index + (press.key == .upArrow ? -1 : 1)))
        selectedID = hits[next].id
        return .handled
    }

    private func openSelection() {
        guard let report, let selection else { return }
        openHit(selection, reportID: report.id)
    }

    private func openHit(_ hit: WorkspaceSourceSearch.Hit, reportID: UUID, matchID: Int? = nil) {
        guard !session.quickOpenHasMarkedText, report?.id == reportID else { return }
        if !session.chooseWorkspaceSourceHit(request.id, reportID: reportID, hitID: hit.id, matchID: matchID) {
            session.resetWorkspaceSourceSearch(request.id)
            phase = .hitUnavailable
            selectedID = nil
        }
    }

    private func close() {
        session.cancelQuickOpen(request.id)
    }
}

private struct WorkspaceSourceSearchRow: View {
    let hit: WorkspaceSourceSearch.Hit
    let language: WorkspaceMenuLanguage
    let isSelected: Bool
    let open: (Int?) -> Void

    var body: some View {
        let parent = hit.parentPath.isEmpty ? language.title("直下", "Top level", "ちょっか") : hit.parentPath + "/"
        let line = language.title("\(hit.firstLine)行目", "Line \(hit.firstLine)", "\(hit.firstLine)ぎょうめ")
        let count = hit.matchCount
        let matches = hit.hasMoreMatches
            ? language.title("一致：\(count)件超", "More than \(count) matches", "いっち：\(count)けんよりおおい")
            : language.title("一致：\(count)件", count == 1 ? "1 match" : "\(count) matches", "いっち：\(count)けん")
        let excerpt = hit.firstExcerpt
        let resultLabel = "\(hit.name), \(parent), \(line), \(matches)" + (excerpt.map { ", \($0)" } ?? "")
        HStack(spacing: 12) {
            Button { open(nil) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hit.name).lineLimit(1).truncationMode(.middle)
                        Text(parent).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if let excerpt {
                            Text(verbatim: excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    if count == 1 {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(line).monospacedDigit()
                            Text(matches).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: resultLabel))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .onKeyPress(.return) { open(nil); return .handled }

            if count > 1 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(line).monospacedDigit().accessibilityHidden(true)
                    matchMenu(countLabel: matches)
                }
            }
        }
        .padding(.horizontal, 8)
        .background {
            if isSelected { RoundedRectangle(cornerRadius: 5).fill(.tint.opacity(0.15)) }
        }
    }

    private func matchMenu(countLabel: String) -> some View {
        // A menu item opens the match directly; no selection survives switching files or rerunning the search.
        Menu {
            ForEach(Array(hit.matches.enumerated()), id: \.element.id) { offset, match in
                let ordinal = offset + 1
                let location = language.title("\(match.line)行目（\(ordinal)件目）",
                                              "Line \(match.line), match \(ordinal)",
                                              "\(match.line)ぎょうめ（\(ordinal)けんめ）")
                let excerpt = hit.excerpt(forMatchID: match.id).map {
                    $0.count > 48 ? String($0.prefix(47)) + "…" : $0
                }
                Button { open(match.id) } label: {
                    Text(verbatim: location + (excerpt.map { " — \($0)" } ?? ""))
                }
            }
        } label: {
            Text(countLabel).font(.callout).foregroundStyle(.secondary).monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel(Text(language.title("「\(hit.name)」の一致箇所を選ぶ",
                                                "Choose a match in \(hit.name)",
                                                "「\(hit.name)」のみつかったばしょをえらぶ")))
        .accessibilityValue(Text(countLabel))
    }
}
