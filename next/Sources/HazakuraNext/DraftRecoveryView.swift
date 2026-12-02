import AppKit
import HazakuraNextCore
import SwiftUI
import UniformTypeIdentifiers

struct DraftRecoveryView: View {
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [RecoveryDraft] = []
    @State private var selectedID: UUID?
    @State private var pendingRemoval: RecoveryDraft?
    @State private var request: RecoveryDraft?
    @State private var copyRequest: CopyRequest?
    @State private var windowReference = WindowReference()
    @State private var isLoading = true
    @State private var notice: String?

    private var selectedDraft: RecoveryDraft? { candidates.first { $0.id == selectedID } }
    private var isOperating: Bool { request != nil || copyRequest != nil }
    private var busy: Bool { isLoading || isOperating }
    private var tabCapacityNotice: String? {
        guard !busy, selectedDraft != nil, session.tabs.tabs.count >= ScratchTabs.limit else { return nil }
        return DraftRecoveryPresentation.fullTabNotice(language: language)
    }
    private var deletionRetryNotice: String {
        language.title(
            "本文の変換を確定またはキャンセルしてから、もう一度復旧記録の削除を確認してください。",
            "Confirm or cancel text composition before confirming deletion of the recovery record again.",
            "ほんぶんのへんかんをかくていするか、とりけしてから、もういちどふっきゅうきろくのさくじょをかくにんしてください。"
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(language.title("原稿の復元", "Restore Drafts", "げんこうのふくげん"))
                    .font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(language.title(
                    "退避された原稿を別の未保存タブに開くか、全文を新しいテキストファイルに保存できます。元のファイルや復旧記録は変更しません。",
                    "Open a recovered draft in a new unsaved tab, or save the full text to a new text file. Neither action changes the original file or the recovery record.",
                    "たいひしたげんこうをべつのみほぞんたぶにひらくか、ぜんぶんをあたらしいてきすとふぁいるにほぞんできます。もとのふぁいるやふっきゅうきろくはかえません。"
                ))
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = notice ?? tabCapacityNotice {
                    Text(verbatim: message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            Rectangle().fill(theme.border).frame(height: 1)

            Group {
                if isLoading {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(language.title("復旧記録を確認しています…", "Checking recovery records…", "ふっきゅうきろくをかくにんしています…"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if candidates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "doc.text")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(theme.faintText)
                            .accessibilityHidden(true)
                        Text(language.title("表示できる復旧記録はありません", "No recovery records to show", "ひょうじできるふっきゅうきろくはありません"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.text)
                        Text(language.title(
                            "編集を続けると、ここに復旧用の退避が表示されます。",
                            "Drafts saved for recovery will appear here as you keep editing.",
                            "へんしゅうをつづけると、ここにふっきゅうようのたいひがひょうじされます。"
                        ))
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 8) {
                        List(selection: $selectedID) {
                            ForEach(candidates, id: \.id) { draft in
                                Text(verbatim: DraftRecoveryPresentation.label(for: draft, language: language))
                                    .lineLimit(1)
                                    .tag(draft.id)
                            }
                        }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                        .background(theme.paper)

                        ScrollView {
                            if let draft = selectedDraft {
                                Text(verbatim: DraftRecoveryPresentation.excerpt(for: draft, language: language))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(theme.mutedText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                            } else {
                                Text(language.title(
                                    "記録を選択すると本文の抜粋を確認できます。",
                                    "Select a record to preview an excerpt.",
                                    "きろくをえらぶと、ほんぶんのばっすいをかくにんできます。"
                                ))
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(theme.faintText)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .frame(height: 112)
                        .background(theme.navigation, in: .rect(cornerRadius: 6))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6).strokeBorder(theme.border, lineWidth: 1)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle().fill(theme.border).frame(height: 1)
            footer
        }
        .frame(width: 520, height: 440)
        .interactiveDismissDisabled(isOperating)
        .task { await reload() }
        .background(WindowReader(reference: windowReference))
        .onDisappear { copyRequest?.invalidate() }
        .task(id: copyRequest?.id) {
            if let request = copyRequest { await saveCopy(request) }
        }
        .task(id: request?.id) {
            guard let draft = request else { return }
            defer { request = nil }
            do {
                try await session.forgetRecoveryCandidate(draft)
                if selectedID == draft.id { selectedID = nil }
                await reload()
            } catch WorkspaceSession.RecoveryCandidateDeletionError.uncommittedInput {
                notice = deletionRetryNotice
            } catch {
                await reload()
                notice = language.title(
                    "復旧記録を削除できませんでした。記録が変更されたか、保存領域にアクセスできません。",
                    "Could not delete the recovery record. It may have changed, or recovery storage may be unavailable.",
                    "ふっきゅうきろくをさくじょできませんでした。きろくがかわったか、ほぞんばしょをひらけません。"
                )
            }
        }
        .alert(language.title("この復旧記録を削除しますか？", "Delete This Recovery Record?", "このふっきゅうきろくをさくじょしますか？"),
               isPresented: showsRemoval, presenting: pendingRemoval) { draft in
            Button(language.title("削除", "Delete", "さくじょ"), role: .destructive) {
                guard session.recoveryDeletionInputIsCommitted else {
                    notice = deletionRetryNotice
                    return
                }
                request = draft
            }
            Button(language.title("キャンセル", "Cancel", "とりけす"), role: .cancel) {}
        } message: { _ in
            Text(language.title(
                "削除すると、この記録からは復元できなくなります。原本は変更されません。",
                "You will no longer be able to recover the draft from this record. The original file will not change.",
                "さくじょすると、このきろくからはふくげんできなくなります。もとのふぁいるはかわりません。"
            ))
        }
    }

    @Environment(\.hazakuraTheme) private var theme
    private var footer: some View {
        HStack(spacing: 8) {
            Button(language.title("記録を削除…", "Delete Record…", "きろくをさくじょ…")) { pendingRemoval = selectedDraft }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.mutedText)
                .disabled(selectedDraft == nil || busy)
            Button(DraftRecoveryPresentation.saveFullTextAction(language: language)) {
                guard !busy, let draft = selectedDraft else { return }
                copyRequest = CopyRequest(draft: draft)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(theme.mutedText)
            .disabled(selectedDraft == nil || busy)
            Spacer()
            Button(language.title("閉じる", "Close", "とじる")) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isOperating)
            Button(language.title("別のタブに開く", "Open in New Tab", "べつのたぶにひらく")) {
                guard !busy, let selectedDraft else { return }
                switch session.restore(selectedDraft) {
                case .restored:
                    dismiss()
                case .unavailable:
                    notice = language.title(
                        "復元できませんでした。タブの数と変換状態を確認してください。",
                        "Could not restore the draft. Check whether there is room for another tab or text is still being composed.",
                        "ふくげんできませんでした。たぶのかずと、へんかんちゅうのもじがないかをかくにんしてください。"
                    )
                case .exceedsEditorLimit(let rejection):
                    notice = DraftRecoveryPresentation.editorLimitNotice(rejection, language: language)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedDraft == nil || busy || !session.canRestoreRecoveryDraft)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .background(theme.chrome)
    }

    private func saveCopy(_ request: CopyRequest) async {
        guard copyRequest === request else { return }
        defer { if copyRequest === request { copyRequest = nil } }
        notice = nil
        guard let owner = session.window, let sheet = windowReference.view?.window,
              sheet.sheetParent === owner, sheet.isVisible, sheet.isKeyWindow, sheet.attachedSheet == nil else {
            if !Task.isCancelled {
                notice = language.title(
                    "保存画面を開けませんでした。復元画面を開き直してください。",
                    "Could not open the save dialog. Close and reopen Restore Drafts.",
                    "ほぞんがめんをひらけませんでした。ふくげんがめんをひらきなおしてください。"
                )
            }
            return
        }
        let isCurrent = {
            session.showsRecovery && session.window === owner && sheet.sheetParent === owner && sheet.isVisible &&
                copyRequest === request && !request.invalidated && !Task.isCancelled
        }
        let panel = NSSavePanel()
        panel.title = language.title("復旧記録の全文を保存", "Save Full Recovery Text", "ふっきゅうきろくのぜんぶんをほぞん")
        panel.message = language.title(
            "記録の全文をUTF-8のテキストファイルに保存します。既存のファイルや復旧記録は変更しません。",
            "Save the full record as a UTF-8 text file. Existing files and recovery records will not change.",
            "きろくのぜんぶんをUTF-8のてきすとふぁいるにほぞんします。すでにあるふぁいるやふっきゅうきろくはかえません。"
        )
        panel.prompt = DraftRecoveryPresentation.saveFullTextTitle(language: language)
        panel.nameFieldStringValue = language.title("復旧原稿.txt", "Recovered Draft.txt", "ふっきゅうげんこう.txt")
        panel.allowedContentTypes = [.plainText]
        panel.isExtensionHidden = false
        panel.canCreateDirectories = false

        let answer = await withTaskCancellationHandler {
            guard isCurrent() else { return NSApplication.ModalResponse.cancel }
            request.panel = panel
            return await panel.beginSheetModal(for: sheet)
        } onCancel: {
            Task { @MainActor in request.invalidate() }
        }
        request.panel = nil
        guard answer == .OK, let destination = panel.url else {
            if answer != .cancel, isCurrent() {
                notice = language.title(
                    "保存画面を開けませんでした。もう一度お試しください。",
                    "Could not open the save dialog. Try again.",
                    "ほぞんがめんをひらけませんでした。もういちどおためしください。"
                )
            }
            return
        }
        // Balance the picker grant, including late OK replies to a retired sheet.
        defer { destination.stopAccessingSecurityScopedResource() }
        guard isCurrent() else { return }
        do {
            try await session.writeRecoveryCopy(request.draft, to: destination, whilePresented: isCurrent)
            if isCurrent() {
                notice = language.title(
                    "復旧記録の全文を保存しました。元の記録は残っています。",
                    "Saved the full text. The recovery record is still available.",
                    "ふっきゅうきろくのぜんぶんをほぞんしました。もとのきろくはのこっています。"
                )
            }
        } catch is CancellationError {
            return
        } catch WorkspaceSession.RecoveryCopyError.candidateChanged {
            if isCurrent() {
                notice = language.title(
                    "記録が変わったため、保存していません。復元画面を開き直してください。",
                    "The record changed, so no file was saved. Close and reopen Restore Drafts.",
                    "きろくがかわったため、ほぞんしていません。ふくげんがめんをひらきなおしてください。"
                )
            }
        } catch SelectedTextCopyWriter.WriteError.alreadyExists {
            if isCurrent() {
                notice = language.title(
                    "同じ名前の項目が既にあります。別の名前を選んでください。",
                    "An item with that name already exists. Choose a different name.",
                    "おなじなまえのこうもくがすでにあります。べつのなまえをえらんでください。"
                )
            }
        } catch {
            if isCurrent() {
                notice = language.title(
                    "全文を保存できませんでした。書き込めるフォルダと新しい .txt ファイル名を選んでください。復旧記録は変更していません。",
                    "Could not save the full text. Choose a writable folder and a new .txt filename. The recovery record was not changed.",
                    "ぜんぶんをほぞんできませんでした。かきこめるふぉるだとあたらしい .txt のふぁいるめいをえらんでください。ふっきゅうきろくはかえていません。"
                )
            }
        }
    }

    @MainActor
    private final class CopyRequest {
        let id = UUID()
        let draft: RecoveryDraft
        var panel: NSSavePanel?
        private(set) var invalidated = false

        init(draft: RecoveryDraft) { self.draft = draft }

        func invalidate() {
            invalidated = true
            let activePanel = panel
            panel = nil
            activePanel?.cancel(nil)
        }
    }

    @MainActor
    private final class WindowReference {
        weak var view: NSView?
    }

    private struct WindowReader: NSViewRepresentable {
        let reference: WindowReference

        func makeNSView(context: Context) -> NSView { NSView() }
        func updateNSView(_ nsView: NSView, context: Context) { reference.view = nsView }
    }

    private var showsRemoval: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let loaded = try await session.recoveryCandidates()
            guard !Task.isCancelled else { return }
            candidates = loaded
            if let selectedID, !loaded.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
            notice = nil
        } catch {
            guard !Task.isCancelled else { return }
            notice = language.title(
                "復旧記録を読み込めませんでした。既存の記録には書き込んでいません。",
                "Could not read recovery records. No existing records were changed.",
                "ふっきゅうきろくをよみこめませんでした。すでにあるきろくはかえていません。"
            )
            candidates = []
        }
    }
}

/// Derives display text only; recovery always receives the original draft.
enum DraftRecoveryPresentation {
    static func saveFullTextTitle(language: WorkspaceMenuLanguage) -> String {
        language.title("全文を保存", "Save Full Text", "ぜんぶんをほぞん")
    }

    static func saveFullTextAction(language: WorkspaceMenuLanguage) -> String {
        saveFullTextTitle(language: language) + "…"
    }

    static func fullTabNotice(language: WorkspaceMenuLanguage) -> String {
        let action = saveFullTextAction(language: language)
        return language.title(
            "タブが上限の\(ScratchTabs.limit)件に達しているため、別のタブには開けません。「\(action)」なら、原稿を閉じずに新しいファイルへ保存できます。",
            "All \(ScratchTabs.limit) tabs are in use. Choose “\(action)” to save to a new file without closing any tabs.",
            "たぶがじょうげんの\(ScratchTabs.limit)けんにたっしているので、べつのたぶにはひらけません。「\(action)」なら、げんこうをとじずにあたらしいふぁいるへほぞんできます。"
        )
    }

    @MainActor
    static func editorLimitNotice(_ rejection: EditorSourceAdmission.Rejection, language: WorkspaceMenuLanguage) -> String {
        let action = saveFullTextAction(language: language)
        return WorkspaceSession.editorAdmissionNotice(rejection, language: language) + language.title(
            "「\(action)」から新しいファイルに保存できます。",
            " Choose “\(action)” to save the draft to a new file.",
            "「\(action)」からあたらしいふぁいるにほぞんできます。"
        )
    }

    static func excerpt(for draft: RecoveryDraft, language: WorkspaceMenuLanguage = .japanese) -> String {
        draft.source.isEmpty
            ? language.title("（空の原稿）", "(Empty draft)", "（からのげんこう）")
            : boundedText(draft.source, scalarLimit: 1_200)
    }

    static func label(for draft: RecoveryDraft, language: WorkspaceMenuLanguage = .japanese) -> String {
        let line = boundedText(draft.source, scalarLimit: 120, firstLineOnly: true)
            .trimmingCharacters(in: .whitespaces)
        let title = line.isEmpty ? language.title("原稿", "Draft", "げんこう") : line
        return "\(title) · \(draft.id.uuidString.prefix(8))"
    }

    private static func boundedText(_ source: String, scalarLimit: Int, firstLineOnly: Bool = false) -> String {
        // One extended grapheme can contain most of a draft. Limit scalars before
        // asking for character boundaries, and inspect only the bounded string.
        let scalars = source.unicodeScalars
        let prefix = scalars.prefix(scalarLimit)
        var text = String(prefix)
        if firstLineOnly, let newline = text.firstIndex(where: \.isNewline) {
            return String(text[..<newline])
        }
        guard prefix.endIndex != scalars.endIndex else { return text }
        if firstLineOnly, Character(scalars[prefix.endIndex]).isNewline { return text }

        // The final character may be incomplete at this cut. Removing it also
        // reserves one scalar for the ellipsis without breaking earlier characters.
        text.removeLast()
        text.append("…")
        return text
    }
}
