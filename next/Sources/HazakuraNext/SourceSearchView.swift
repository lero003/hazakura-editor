import HazakuraNextCore
import SwiftUI

struct SourceSearchView: View {
    let session: WorkspaceSession
    let request: WorkspaceSession.SourceNavigationRequest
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
            Text("原文を検索").font(.headline)
            Text(verbatim: request.title).lineLimit(1).foregroundStyle(.secondary)
            TextField("検索する文字列", text: Binding(get: { input }, set: { updateQuery($0) }))
                .focused($isSearchFieldFocused)
                .onSubmit(performPrimaryAction)
            Text("選択中の原稿だけを検索します。CR・LFを含まない文字列（最大512バイト）を入力してください。")
                .font(.callout)
                .foregroundStyle(.secondary)
            if session.canReplaceSourceSearchMatch {
                Toggle("置換する", isOn: $showsReplacement)
                if showsReplacement {
                    TextField("置換後の文字列", text: Binding(get: { replacement }, set: { updateReplacement($0) }))
                    Text("1件ずつ、または一致する全件を置換できます。空欄なら対象の一致箇所を削除します（最大512バイト、改行なし）。")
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
                Text("検索を完了できませんでした。")
            } else if submitted != nil {
                ProgressView("検索中…")
            }
            HStack {
                Spacer()
                Button("閉じる", action: close)
                Button(firstMatch == nil ? "検索" : "最初の一致へ移動", action: performPrimaryAction)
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
            Text("一致する箇所はありません。")
        } else {
            let count = report.results.matches.count
            Text(report.results.hasMore ? "先頭の\(count)件を表示しています。" : "一致：\(count)件")
            if showsReplacement && session.canReplaceSourceSearchMatch {
                if let total = report.results.allMatches?.count, total > 1 {
                    Button(replacement.isEmpty ? "全\(total)件を削除" : "全\(total)件を置換") {
                        requestReplacement(reportID: report.id)
                    }
                    .disabled(!SourceSearch.canUseReplacement(replacement))
                } else if report.results.allMatches == nil {
                    Text("一括置換は最大\(SourceSearch.replacementLimit)件です。検索する文字列を絞り込んでください。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(report.results.matches.enumerated()), id: \.element.id) { index, match in
                        HStack {
                            Button("\(index + 1)件目：\(match.line)行目へ移動") {
                                navigateToMatch(reportID: report.id, matchID: match.id)
                            }
                            if showsReplacement && session.canReplaceSourceSearchMatch {
                                Button(replacement.isEmpty ? "この1件を削除" : "この1件を置換") {
                                    requestReplacement(reportID: report.id, matchID: match.id)
                                }
                                .accessibilityLabel(replacement.isEmpty ? "\(index + 1)件目を削除" : "\(index + 1)件目を置換")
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
                WorkspaceSession.editorReplacementLimitNotice($0, language: session.savedMenuLanguage)
            } ?? "置換できませんでした。入力と検索結果を確認してください。"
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
