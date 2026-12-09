import HazakuraNextCore
import SwiftUI

@MainActor
struct SavedVersionHistoryView: View {
    let session: WorkspaceSession
    let panel: WorkspaceSession.SavedHistoryPanel

    private enum Scope: Equatable {
        case exactFile, earlierFiles, automatic
    }

    private struct Version: Identifiable {
        let id: UUID
        let recordedAt: Date

        init(_ entry: SavedVersionHistory.Entry) {
            id = entry.id
            recordedAt = entry.recordedAt
        }
    }

    private struct Comparison {
        let id = UUID()
        let version: Version
        let scope: Scope
        let diff: LineDiff.Result
    }

    private enum Command {
        case load(Scope), record, compare(Version, Scope), remove(UUID)
    }

    private struct Operation {
        let id = UUID()
        let command: Command
    }

    @State private var scope = Scope.exactFile
    @State private var exactVersions: [Version]?
    @State private var earlierVersions: [Version]?
    @State private var comparison: Comparison?
    @State private var confirmsEarlierFiles = false
    @State private var restoreConfirmationEntryID: UUID?
    @State private var removalConfirmationVersion: Version?
    @State private var notice: String?
    @State private var operation: Operation? = Operation(command: .load(.exactFile))

    private var language: WorkspaceMenuLanguage { panel.language }
    private var isCurrent: Bool { session.savedHistoryPanel?.id == panel.id }
    private var isRecording: Bool {
        if case .record? = operation?.command { return true }
        return false
    }
    private var isRemoving: Bool {
        if case .remove? = operation?.command { return true }
        return false
    }
    private var isMutating: Bool { isRecording || isRemoving }

    private var progressLabel: String {
        if isRecording { return language.title("記録中…", "Recording…", "きろくちゅう…") }
        if isRemoving { return language.title("削除中…", "Deleting…", "さくじょちゅう…") }
        return language.title("処理中…", "Working…", "しょりちゅう…")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            Group {
                if let comparison {
                    comparisonContent(comparison)
                } else {
                    versionList
                        .alert(language.title("この記録を削除しますか？", "Delete This History Record?",
                                              "この きろくを さくじょしますか？"),
                               isPresented: showsRemovalConfirmation, presenting: removalConfirmationVersion) { version in
                            Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) { }
                                .keyboardShortcut(.defaultAction)
                            Button(language.title("記録を削除", "Delete Record", "きろくを さくじょ"), role: .destructive) {
                                guard canRequestRemoval(version.id) else { return }
                                start(.remove(version.id))
                            }
                        } message: { version in
                            Text(removalWarning(for: version))
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .padding(20)
        .frame(width: comparison == nil ? 640 : 880, height: comparison == nil ? 510 : 600)
        .alert(language.title("以前この場所にあったファイルの記録", "Records of Earlier Files at This Location",
                              "いぜん この ばしょに あった ふぁいるの きろく"), isPresented: $confirmsEarlierFiles) {
            Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) { }
            Button(language.title("未照合の記録を見る", "View Unverified Records", "しょうごうしていない きろくを みる")) {
                guard isCurrent, operation == nil, scope == .exactFile else { return }
                scope = .earlierFiles
                start(.load(.earlierFiles))
            }
        } message: {
            Text(earlierFilesWarning)
        }
        .interactiveDismissDisabled(isMutating)
        .task(id: operation?.id) { [operation] in
            if let operation { await run(operation) }
        }
        .onDisappear { session.dismissSavedHistory(panel.id) }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(language.title("保存版履歴", "Saved Version History", "ほぞんばんの りれき"))
                .font(.title2)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: panel.title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(panel.title)
        }
    }

    private var versionList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if scope == .exactFile {
                Text(language.title("このファイルの記録", "Records for This File", "この ふぁいるの きろく"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text(language.title(
                    "最後にアプリが確認した保存版だけを記録します。未保存の編集やプレビューは含みません。記録はこのMacに暗号化せず保管します。",
                    "Records only the last saved version confirmed by the app, not unsaved edits or previews. Records are stored on this Mac without encryption.",
                    "さいごに あぷりが たしかめた ほぞんばんだけを きろくします。みほぞんの へんしゅうや ぷれびゅーは ふくみません。きろくは この Mac に あんごうかせず ほかんします。"
                ))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Button(language.title("保存済みの版を記録", "Record Last Confirmed Saved Version",
                                      "ほぞんずみの はんを きろく")) { start(.record) }
                    .disabled(!isCurrent || operation != nil || exactVersions == nil)
            } else if scope == .automatic {
                Text("自動バックアップ").font(.headline)
            } else {
                earlierFilesBanner
            }

            if let versions = scope == .exactFile ? exactVersions : earlierVersions {
                if versions.isEmpty {
                    Text(language.title("記録はありません。", "No recorded versions.", "きろくは ありません。"))
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(versions) { version in
                                versionRow(version)
                            }
                        }
                    }
                }
            } else if operation == nil {
                Button(language.title("一覧を読み直す", "Retry Loading Records", "いちらんを よみなおす")) { start(.load(scope)) }
                    .disabled(!isCurrent)
            }
            Spacer(minLength: 0)
        }
    }

    private func versionRow(_ version: Version) -> some View {
        let currentScope = scope
        return HStack {
            Text(version.recordedAt, format: .dateTime.year().month().day().hour().minute().second())
                .monospacedDigit()
            Spacer()
            Button(language.title("比較", "Compare", "くらべる")) { start(.compare(version, currentScope)) }
                .accessibilityLabel(Text(language.title("この記録を比較", "Compare this record", "この きろくを くらべる")))
                .disabled(!isCurrent || operation != nil)
            if currentScope == .exactFile {
                Button(language.title("削除…", "Delete…", "さくじょ…")) {
                    guard canRequestRemoval(version.id) else { return }
                    removalConfirmationVersion = version
                }
                .accessibilityLabel(Text(language.title("この記録を削除", "Delete this record", "この きろくを さくじょ")))
                .disabled(!isCurrent || operation != nil)
            }
        }
        .font(.callout)
        .padding(.vertical, 5)
        .accessibilityElement(children: .contain)
    }

    private var earlierFilesWarning: String {
        language.title(
            "現在のファイルと同じ原稿かどうか確認できない記録です。読み取り専用で比較できます。現在のファイルには関連付けず、復元や書き換えは行いません。",
            "These records are not verified to belong to the current manuscript. You can compare them read-only. They are not linked to the current file and cannot be restored here.",
            "いまの ふぁいると おなじ げんこうか たしかめられない きろくです。よみとりせんようで くらべられます。いまの ふぁいるに ひもづけたり、もどしたり、かきかえたり しません。"
        )
    }

    private var earlierFilesBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(language.title("以前のファイルの記録（未照合）", "Earlier File Records (Unverified)",
                                 "いぜんの ふぁいるの きろく（しょうごうなし）"), systemImage: "exclamationmark.triangle")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(earlierFilesWarning)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func comparisonContent(_ comparison: Comparison) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if comparison.scope == .earlierFiles { earlierFilesBanner }
            Text(language.title("読み取り専用の比較", "Read-Only Comparison", "よみとりせんようの くらべあわせ"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(language.title("比較元：記録した版", "From: recorded version", "もと：きろくした はん"))
            Text(comparison.version.recordedAt, format: .dateTime.year().month().day().hour().minute().second())
                .monospacedDigit()
            Text(language.title("比較先：現在の確定本文（未保存の編集を含む）",
                                "To: current manuscript text, including unsaved edits",
                                "さき：いまの かくていした ほんぶん（みほぞんの へんしゅうを ふくむ）"))
            SideBySideDiffPane(
                result: comparison.diff,
                beforeLabel: language.title("記録した版", "Recorded", "きろくしたはん"),
                afterLabel: language.title("現在の確定本文", "Current", "いまのほんぶん"),
                language: language
            )
            .id(comparison.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(.rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1))
        }
        .font(.callout)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if operation != nil {
                ProgressView(progressLabel)
                    .controlSize(.small)
            } else if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let comparison {
                    Button(language.title("一覧に戻る", "Back to Records", "いちらんに もどる")) {
                        self.comparison = nil
                    }
                    if comparison.scope != .earlierFiles {
                        restoreButton(for: comparison.version.id)
                    }
                } else if scope != .exactFile {
                    Button(language.title("このファイルの記録に戻る", "Back to This File’s Records", "この ふぁいるの きろくに もどる")) {
                        guard operation == nil else { return }
                        earlierVersions = nil
                        notice = nil
                        scope = .exactFile
                    }
                    .disabled(operation != nil)
                } else {
                    Button("自動バックアップ") {
                        scope = .automatic
                        earlierVersions = nil
                        start(.load(.automatic))
                    }
                    .disabled(!isCurrent || operation != nil)
                    Button(language.title("以前この場所にあったファイルの記録を見る…", "View Records of Earlier Files at This Location…",
                                          "いぜん この ばしょに あった ふぁいるの きろくを みる…")) {
                        confirmsEarlierFiles = true
                    }
                    .disabled(!isCurrent || operation != nil)
                }
                Spacer()
                Button(language.title("閉じる", "Close", "とじる")) {
                    guard !isMutating else { return }
                    session.dismissSavedHistory(panel.id)
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isMutating)
            }
        }
    }

    private var showsRemovalConfirmation: Binding<Bool> {
        Binding(get: { removalConfirmationVersion != nil }, set: { if !$0 { removalConfirmationVersion = nil } })
    }

    private func hasRemovableVersion(_ entryID: UUID) -> Bool {
        scope == .exactFile && comparison == nil && exactVersions?.contains(where: { $0.id == entryID }) == true
    }

    private func canRequestRemoval(_ entryID: UUID) -> Bool {
        isCurrent && operation == nil && hasRemovableVersion(entryID)
    }

    private func removalWarning(for version: Version) -> String {
        let date = version.recordedAt.formatted(.dateTime.year().month().day().hour().minute().second())
        return language.title(
            "記録日時：\(date)\n\n履歴のこの記録だけを削除します。原本・編集中の本文・復旧用の下書きは変更しません。この操作は取り消せません。",
            "Recorded: \(date)\n\nOnly this history record will be deleted. The original file, text in the editor, and recovery drafts will not change. You can’t undo this.",
            "きろくした ひと じかん：\(date)\n\nりれきの この きろくだけを さくじょします。もとの ふぁいる、へんしゅうちゅうの ほんぶん、ふっきゅうようの したがきは かえません。この そうさは とりけせません。"
        )
    }

    private var showsRestoreConfirmation: Binding<Bool> {
        Binding(get: { restoreConfirmationEntryID != nil }, set: { if !$0 { restoreConfirmationEntryID = nil } })
    }

    private func canRestore(_ entryID: UUID) -> Bool {
        isCurrent && operation == nil && comparison?.scope != .earlierFiles && comparison?.version.id == entryID
            && session.canRestoreSavedHistory(entryID, for: panel.id)
    }

    private func restoreButton(for entryID: UUID) -> some View {
        Button(language.title("この版を本文に戻す…", "Restore This Version to the Editor…", "この はんを ほんぶんに もどす…")) {
            guard canRestore(entryID) else { return }
            restoreConfirmationEntryID = entryID
        }
        .disabled(!canRestore(entryID))
        .alert(language.title("本文をこの版に置き換えますか？", "Replace the Manuscript with This Version?",
                              "ほんぶんを この はんに おきかえますか？"),
               isPresented: showsRestoreConfirmation, presenting: restoreConfirmationEntryID) { confirmedID in
            Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) { }
                .keyboardShortcut(.defaultAction)
            Button(language.title("本文を置き換える", "Replace Manuscript Text", "ほんぶんを おきかえる"), role: .destructive) {
                guard isCurrent else { return }
                if !canRestore(confirmedID) || !session.prepareSavedHistoryRestore(confirmedID, for: panel.id) {
                    notice = language.title(
                        "本文は変更していません。一覧からこの版を比較し直してください。",
                        "The manuscript was not changed. Compare this version again from the list.",
                        "ほんぶんは かえていません。いちらんから この はんを くらべなおしてください。"
                    )
                }
            }
        } message: { _ in
            Text(language.title(
                "現在の本文全体（未保存の編集を含む）を、この版で置き換えます。これは未保存の編集で、原本には保存しません。⌘Zで置き換え前の本文に戻せます。",
                "This replaces all current text, including unsaved edits, with the recorded version as an unsaved edit. The original file won’t be saved. Press ⌘Z to undo the replacement.",
                "いまの ほんぶん ぜんたい（みほぞんの へんしゅうも ふくめて）を この はんで おきかえます。もとの ふぁいるには ほぞんしません。⌘Z で おきかえるまえの ほんぶんに もどせます。"
            ))
        }
    }

    private func start(_ command: Command) {
        guard isCurrent, operation == nil else { return }
        notice = nil
        operation = Operation(command: command)
    }

    private func run(_ requested: Operation) async {
        func canPublish() -> Bool {
            !Task.isCancelled && isCurrent && operation?.id == requested.id
        }
        guard canPublish() else { return }
        defer {
            if canPublish() { operation = nil }
        }
        let unavailable = language.title(
            "処理を完了できませんでした。シートを開き直してください。",
            "The operation could not be completed. Close and reopen Saved Version History.",
            "しょりを おえられませんでした。ほぞんばんの りれきを ひらきなおしてください。"
        )
        do {
            switch requested.command {
            case .load(let requestedScope):
                let entries = try await session.loadSavedHistory(panel.id, earlierFiles: requestedScope == .earlierFiles, automatic: requestedScope == .automatic)
                guard canPublish() else { return }
                guard let entries else { notice = unavailable; return }
                let versions = entries.map(Version.init)
                if requestedScope == .exactFile { exactVersions = versions } else { earlierVersions = versions }
            case .record:
                let entry = try await session.recordSavedHistory(panel.id)
                guard canPublish() else { return }
                guard let entry else { notice = unavailable; return }
                exactVersions = [Version(entry)] + (exactVersions ?? []).filter { $0.id != entry.id }
                notice = language.title("確認済みの保存版が履歴にあります。", "The confirmed saved version is in history.",
                                        "たしかめた ほぞんばんが りれきに あります。")
            case .compare(let version, let requestedScope):
                let diff = try await session.compareSavedHistory(version.id, earlierFiles: requestedScope == .earlierFiles, automatic: requestedScope == .automatic, for: panel.id)
                guard canPublish() else { return }
                guard let diff else { notice = unavailable; return }
                comparison = Comparison(version: version, scope: requestedScope, diff: diff)
            case .remove(let entryID):
                guard hasRemovableVersion(entryID) else { return }
                let removed = try await session.removeSavedHistory(entryID, for: panel.id)
                guard canPublish() else { return }
                guard let removed else { notice = unavailable; return }
                if removed {
                    exactVersions?.removeAll { $0.id == entryID }
                    notice = language.title("この記録を履歴から削除しました。", "This record was deleted from history.",
                                            "この きろくを りれきから さくじょしました。")
                } else {
                    notice = language.title(
                        "この記録は見つかりませんでした。履歴を開き直して一覧を確認してください。",
                        "This record was not found. Reopen Saved Version History to see the latest list.",
                        "この きろくは みつかりませんでした。ほぞんばんの りれきを ひらきなおして いちらんを たしかめてください。"
                    )
                }
            }
        } catch is CancellationError {
            if canPublish() { notice = language.title("処理を中止しました。", "The operation was canceled.", "しょりを とりけしました。") }
        } catch SavedVersionHistory.Failure.capacityExceeded {
            if canPublish() {
                notice = language.title("履歴の容量上限を超えるため、記録できませんでした。", "The version could not be recorded because a history limit was reached.",
                                        "りれきの おおきさの じょうげんを こえるため、きろくできませんでした。")
            }
        } catch {
            if canPublish() { notice = unavailable }
        }
    }
}
