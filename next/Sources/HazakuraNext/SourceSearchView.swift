import HazakuraNextCore
import SwiftUI

struct SourceSearchView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.SourceNavigationRequest
    private var language: WorkspaceMenuLanguage { request.language }
    @State private var editedInput: String?
    private var input: String { editedInput ?? request.initialQuery }
    @State private var submission: Submission?
    @State private var report: WorkspaceSession.SourceSearchReport?
    @State private var failed = false
    @State private var showsReplacement = false
    @State private var replacement = ""
    @State private var replacementFailure: String?
    @FocusState private var isSearchFieldFocused: Bool

    private struct Submission: Identifiable {
        let id = UUID()
        let query: String
    }

    private var firstMatch: SourceSearch.Match? { showsReplacement ? nil : report?.results.matches.first }

    private var canPerformPrimaryAction: Bool {
        SourceSearch.canSearch(input) && (submission == nil || report != nil || failed) &&
            (showsReplacement || report?.results.matches.isEmpty != true)
    }

    var body: some View {
        let submitted = submission
        VStack(alignment: .leading, spacing: 12) {
            Text(language.title("原文を検索", "Find in Source", "げんぶんをさがす")).font(.headline)
            Text(verbatim: request.title).lineLimit(1).foregroundStyle(.secondary)
            TextField(language.title("検索する文字列", "Text to find", "さがすもじ"),
                      text: Binding(get: { input }, set: { updateQuery($0) }))
                .focused($isSearchFieldFocused)
                .onSubmit(performPrimaryAction)
            Text(language.title("この原稿だけを検索します。最大\(SourceSearch.inputByteLimit)バイト、CR・LFなし。",
                                "Searches this document only. Up to \(SourceSearch.inputByteLimit) bytes, no CR or LF.",
                                "このげんこうだけをさがします。\(SourceSearch.inputByteLimit)ばいとまで、CR・LFなし。"))
                .font(.callout)
                .foregroundStyle(.secondary)
            if session.canReplaceSourceSearchMatch {
                Toggle(language.title("置換する", "Replace", "おきかえる"), isOn: $showsReplacement)
                if showsReplacement {
                    TextField(language.title("置換後の文字列", "Replace with", "おきかえたあとのもじ"),
                              text: Binding(get: { replacement }, set: { updateReplacement($0) }))
                    Text(language.title("1件ずつ、または全件を置換。空欄なら一致箇所を削除します（最大\(SourceSearch.inputByteLimit)バイト、改行なし）。",
                                        "Replace one or all matches. Leave blank to delete. Up to \(SourceSearch.inputByteLimit) bytes, no line breaks.",
                                        "1けんずつ、またはぜんぶをおきかえます。からならみつかったもじをけします（\(SourceSearch.inputByteLimit)ばいとまで、かいぎょうなし）。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if showsReplacement, let replacementFailure {
                Text(verbatim: replacementFailure).font(.callout)
            }
            if let report {
                searchResults(report)
            } else if failed {
                Text(language.title("検索を完了できませんでした。", "Couldn’t complete the search.", "けんさくをおえられませんでした。"))
            } else if submitted != nil {
                ProgressView(language.title("検索中…", "Searching…", "さがしています…"))
            }
            HStack {
                Spacer()
                Button(language.title("閉じる", "Close", "とじる"), action: close)
                Button(firstMatch == nil ? language.title("検索", "Find", "さがす")
                                        : language.title("最初の一致へ移動", "Go to First Match", "さいしょのいっちへいどう"),
                       action: performPrimaryAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canPerformPrimaryAction)
            }
        }
        .defaultFocus($isSearchFieldFocused, true)
        .onExitCommand(perform: close)
        .padding(20)
        .frame(width: 420)
        .task(id: submitted?.id) {
            guard let submitted, submission?.id == submitted.id else { return }
            let result = await session.searchSource(request.id, query: submitted.query)
            guard !Task.isCancelled, submission?.id == submitted.id else { return }
            report = result
            failed = result == nil
        }
    }

    @ViewBuilder private func searchResults(_ report: WorkspaceSession.SourceSearchReport) -> some View {
        if report.results.matches.isEmpty {
            Text(language.title("一致する箇所はありません。", "No matches.", "みつかりませんでした。"))
        } else {
            let count = report.results.matches.count
            Text(report.results.hasMore
                 ? language.title("先頭の\(count)件を表示", "Showing the first \(count) matches", "さいしょの\(count)けんをひょうじ")
                 : language.title("一致：\(count)件", count == 1 ? "1 match" : "\(count) matches", "いっち：\(count)けん"))
            if showsReplacement && session.canReplaceSourceSearchMatch {
                if let total = report.results.allMatches?.count, total > 1 {
                    Button(replacement.isEmpty
                           ? language.title("全\(total)件を削除", "Delete All \(total) Matches", "ぜん\(total)けんをけす")
                           : language.title("全\(total)件を置換", "Replace All \(total) Matches", "ぜん\(total)けんをおきかえる")) {
                        requestReplacement(reportID: report.id)
                    }
                    .disabled(!SourceSearch.canUseReplacement(replacement))
                } else if report.results.allMatches == nil {
                    let limit = SourceSearch.replacementLimit
                    Text(language.title("一括置換・削除は最大\(limit)件です。検索を絞り込んでください。",
                                        "Replace or delete up to \(limit) matches at once. Narrow your search.",
                                        "まとめておきかえたりけしたりできるのは\(limit)けんまでです。さがすもじをしぼってください。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(report.results.matches.enumerated()), id: \.element.id) { index, match in
                        let ordinal = index + 1
                        HStack {
                            Button(language.title("\(ordinal)件目：\(match.line)行目へ移動",
                                                  "Match \(ordinal): Go to Line \(match.line)",
                                                  "\(ordinal)けんめ：\(match.line)ぎょうめへ")) {
                                navigateToMatch(reportID: report.id, matchID: match.id)
                            }
                            if showsReplacement && session.canReplaceSourceSearchMatch {
                                Button(replacement.isEmpty
                                       ? language.title("この1件を削除", "Delete This Match", "この1けんをけす")
                                       : language.title("この1件を置換", "Replace This Match", "この1けんをおきかえる")) {
                                    requestReplacement(reportID: report.id, matchID: match.id)
                                }
                                .accessibilityLabel(Text(replacement.isEmpty
                                                         ? language.title("\(ordinal)件目を削除", "Delete Match \(ordinal)", "\(ordinal)けんめをけす")
                                                         : language.title("\(ordinal)件目を置換", "Replace Match \(ordinal)", "\(ordinal)けんめをおきかえる")))
                                .disabled(!SourceSearch.canUseReplacement(replacement))
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 180)
        }
    }

    private func navigateToMatch(reportID: UUID, matchID: Int) {
        guard !session.sourceSearchHasMarkedText else { return }
        if !session.selectSourceSearchMatch(request.id, reportID: reportID, matchID: matchID) {
            resetResults()
            failed = true
        }
    }

    private func requestReplacement(reportID: UUID, matchID: Int? = nil) {
        guard !session.sourceSearchHasMarkedText else { return }
        var rejection: EditorSourceAdmission.Rejection?
        let reportLimit: (EditorSourceAdmission.Rejection) -> Void = { rejection = $0 }
        let accepted = if let matchID {
            session.requestSourceReplacement(request.id, reportID: reportID, matchID: matchID,
                                             text: replacement, onLimitExceeded: reportLimit)
        } else {
            session.requestAllSourceReplacements(request.id, reportID: reportID, text: replacement,
                                                 onLimitExceeded: reportLimit)
        }
        if accepted {
            replacementFailure = nil
        } else {
            replacementFailure = rejection.map {
                WorkspaceSession.editorReplacementLimitNotice($0, language: request.language)
            } ?? language.title("変更できませんでした。入力と検索結果を確認してください。",
                                 "Couldn’t apply the edit. Check your input and search results.",
                                 "へんこうできませんでした。にゅうりょくとけんさくけっかをかくにんしてください。")
        }
    }

    private func updateReplacement(_ text: String) {
        guard !text.utf8.elementsEqual(replacement.utf8) else { return }
        replacement = text
        replacementFailure = nil
    }

    private func updateQuery(_ text: String) {
        guard !input.utf8.elementsEqual(text.utf8) else { return }
        resetResults()
        editedInput = text
    }

    private func resetResults() {
        session.resetSourceSearch(request.id)
        submission = nil
        report = nil
        failed = false
        replacementFailure = nil
    }

    private func performPrimaryAction() {
        guard canPerformPrimaryAction, !session.sourceSearchHasMarkedText else { return }
        if let report, let firstMatch {
            navigateToMatch(reportID: report.id, matchID: firstMatch.id)
        } else {
            resetResults()
            submission = Submission(query: input)
        }
    }

    private func close() {
        session.cancelSourceSearch(request.id)
    }
}
