import AppKit
import HazakuraNextCore
import SwiftUI
import UniformTypeIdentifiers

struct DraftRecoveryView: View {
    let session: WorkspaceSession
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
    private let deletionRetryNotice = "本文の変換を確定またはキャンセルしてから、もう一度復旧記録の削除を確認してください。"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("原稿の復元")
                    .font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("退避された原稿を別の未保存タブに開きます。元のファイルや復旧記録は変更しません。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                if let notice {
                    Text(verbatim: notice)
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
                        Text("復旧記録を確認しています…")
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
                        Text("表示できる復旧記録はありません")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.text)
                        Text("編集を続けると、ここに復旧用の退避が表示されます。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    VStack(spacing: 8) {
                        List(selection: $selectedID) {
                            ForEach(candidates, id: \.id) { draft in
                                Text(verbatim: DraftRecoveryPresentation.label(for: draft))
                                    .lineLimit(1)
                                    .tag(draft.id)
                            }
                        }
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                        .background(theme.paper)

                        ScrollView {
                            if let draft = selectedDraft {
                                Text(verbatim: DraftRecoveryPresentation.excerpt(for: draft))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(theme.mutedText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                            } else {
                                Text("記録を選択すると本文の抜粋を確認できます。")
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
                notice = "復旧記録を削除できませんでした。記録が変更されたか、保存領域にアクセスできません。"
            }
        }
        .alert("この復旧記録を削除しますか？", isPresented: showsRemoval, presenting: pendingRemoval) { draft in
            Button("削除", role: .destructive) {
                guard session.recoveryDeletionInputIsCommitted else {
                    notice = deletionRetryNotice
                    return
                }
                request = draft
            }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("削除すると、この記録からは復元できなくなります。原本は変更されません。")
        }
    }

    @Environment(\.hazakuraTheme) private var theme
    private var footer: some View {
        HStack(spacing: 8) {
            Button("記録を削除…") { pendingRemoval = selectedDraft }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.mutedText)
                .disabled(selectedDraft == nil || busy)
            Button("全文を保存…") {
                guard !busy, let draft = selectedDraft else { return }
                copyRequest = CopyRequest(draft: draft)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(theme.mutedText)
            .disabled(selectedDraft == nil || busy)
            Spacer()
            Button("閉じる") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isOperating)
            Button("別のタブに開く") {
                guard !busy, let selectedDraft else { return }
                switch session.restore(selectedDraft) {
                case .restored:
                    dismiss()
                case .unavailable:
                    notice = "復元できませんでした。タブの数と変換状態を確認してください。"
                case .exceedsEditorLimit(let rejection):
                    notice = WorkspaceSession.editorAdmissionNotice(rejection, language: .japanese) +
                        "「全文を保存…」から別のファイルに保存できます。"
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
            if !Task.isCancelled { notice = "保存画面を開けませんでした。復元画面を開き直してください。" }
            return
        }
        let isCurrent = {
            session.showsRecovery && session.window === owner && sheet.sheetParent === owner && sheet.isVisible &&
                copyRequest === request && !request.invalidated && !Task.isCancelled
        }
        let panel = NSSavePanel()
        panel.title = "復旧記録の全文を保存"
        panel.message = "記録の全文をUTF-8のテキストファイルに保存します。既存のファイルや復旧記録は変更しません。"
        panel.prompt = "全文を保存"
        panel.nameFieldStringValue = "復旧原稿.txt"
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
            if answer != .cancel, isCurrent() { notice = "保存画面を開けませんでした。もう一度お試しください。" }
            return
        }
        // Balance the picker grant, including late OK replies to a retired sheet.
        defer { destination.stopAccessingSecurityScopedResource() }
        guard isCurrent() else { return }
        do {
            try await session.writeRecoveryCopy(request.draft, to: destination, whilePresented: isCurrent)
            if isCurrent() { notice = "復旧記録の全文を保存しました。元の記録は残っています。" }
        } catch is CancellationError {
            return
        } catch WorkspaceSession.RecoveryCopyError.candidateChanged {
            if isCurrent() { notice = "記録が変わったため、保存していません。復元画面を開き直してください。" }
        } catch SelectedTextCopyWriter.WriteError.alreadyExists {
            if isCurrent() { notice = "同じ名前の項目が既にあります。別の名前を選んでください。" }
        } catch {
            if isCurrent() {
                notice = "全文を保存できませんでした。書き込めるフォルダと新しい .txt ファイル名を選んでください。復旧記録は変更していません。"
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
            notice = "復旧記録を読み込めませんでした。既存の記録には書き込んでいません。"
            candidates = []
        }
    }
}

/// Derives display text only; recovery always receives the original draft.
enum DraftRecoveryPresentation {
    static func excerpt(for draft: RecoveryDraft) -> String {
        draft.source.isEmpty ? "（空の原稿）" : boundedText(draft.source, scalarLimit: 1_200)
    }

    static func label(for draft: RecoveryDraft) -> String {
        let line = boundedText(draft.source, scalarLimit: 120, firstLineOnly: true)
            .trimmingCharacters(in: .whitespaces)
        let title = line.isEmpty ? "原稿" : line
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
