import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

/// Presentation for one normal workspace. The shared execution slot and the edit contract live elsewhere.
@MainActor
final class WorkspaceAssistController: NSObject {
    private struct Sheet {
        let window: NSWindow
        let reviewID: UUID
        let header: NSTextField
        let diff: NSView
        let cancel: NSButton
        let approve: NSButton
    }

    private final class Run {
        let handoff: AssistReviewHandoff
        var task: Task<Void, Never>?
        var sheet: Sheet?
        var isClosing = false
        var isCompleting = false
        var canOnlyClose = false

        init(_ handoff: AssistReviewHandoff) { self.handoff = handoff }
    }

    private weak var session: WorkspaceSession?
    private var run: Run?

    init(session: WorkspaceSession) { self.session = session }

    var canRequest: Bool { canRequest(backend: .systemDefault) }

    func canRequest(backend: AssistGenerationRequest.Backend) -> Bool {
        guard let session, let host = session.window, host.attachedSheet == nil,
              run == nil || canRetireDiscardedRun,
              session.assistSystemCoordinator?.supportsWorkspaceBackend(backend) == true, !session.isBusy, session.canEditSource, !session.hasUnconfirmedAssistEdit, !session.tabs.isComposing,
              let tab = session.tabs.selectedTab, !tab.isReadOnly else { return false }
        return TextKitEditor.hasReviewedSelection(in: host, documentID: tab.id)
    }

    private var canRetireDiscardedRun: Bool {
        // A close-only sheet can detach after the original callback has already been consumed.
        guard let run, run.canOnlyClose, let sheet = run.sheet, let host = session?.window else { return false }
        return host.attachedSheet == nil && sheet.window.sheetParent == nil
    }

    var canStop: Bool { run?.task != nil }
    var canPresentAppliedReview: Bool { run == nil || canRetireDiscardedRun }

    func request(backend: AssistGenerationRequest.Backend = .systemDefault) {
        request(backend: backend, instruction: "")
    }

    func requestConciseSystemRewrite() {
        request(backend: .systemDefault, instruction: "意味・事実・語り口を保ち、重複や回りくどい表現を減らして短く整えてください。")
    }

    private func request(backend: AssistGenerationRequest.Backend, instruction: String) {
        guard canRequest(backend: backend), let session, let host = session.window, host.isKeyWindow, host.isVisible,
              let coordinator = session.assistSystemCoordinator else { return }
        if let run {
            guard canRetireDiscardedRun else { return }
            finish(run, notice: nil)
        }
        guard !coordinator.isBusy else {
            session.assistSystemNotice = "前の処理が終了してから、もう一度お試しください。"
            return
        }
        do {
            let current = Run(try AssistReviewHandoff.beginWorkspace(in: session))
            run = current
            let language = session.savedMenuLanguage
            session.assistSystemNotice = language.title(
                "選択範囲の候補を生成しています…「編集」メニューから中止できます。",
                "Generating a suggestion for the selection… To stop, use the Edit menu.",
                "えらんだぶんのこうほをつくっています…「へんしゅう」からやめられます。")
            let deadline = ContinuousClock().now.advanced(by: .seconds(30))
            current.task = Task { [weak self, weak current, weak host] in
                guard let handoff = current?.handoff else { return }
                do {
                    let review = try await handoff.prepareWorkspaceReview(backend: backend, instruction: instruction, deadline: deadline)
                    try Task.checkCancellation()
                    guard let self, let current, run === current else { return }
                    guard let host, session.window === host, host.isVisible else {
                        finish(current, notice: "元の編集画面を確認できないため、候補を破棄しました。")
                        return
                    }
                    current.task = nil
                    try handoff.present(review)
                    show(review, in: host, for: current)
                } catch {
                    guard let self, let current, run === current else { return }
                    finish(current, notice: Self.generationNotice(for: error, backend: backend, language: language))
                }
            }
        } catch {
            session.assistSystemNotice = "本文の変換を終え、整えたい範囲を一つ選んでください。選択範囲の上限は16 KiBです。"
        }
    }

    func stop() {
        guard canStop, let run else { return }
        finish(run, notice: "候補の生成を中止しました。本文は変更していません。")
    }

    func abandon() {
        if let run { finish(run, notice: nil) }
    }

    private func show(_ review: AssistProposalFlow.Review, in host: NSWindow, for current: Run) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 500),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.title = "オンデバイス候補の差分"
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        let header = NSTextField(wrappingLabelWithString: "差分を確認してください。「選択範囲に反映」を選んだ場合にだけ本文を編集します。原稿ファイルには書き込みません。")
        let diff = NSHostingView(rootView: AssistReviewDiff(review: review,
            boundaryNote: "行番号と行末は選択範囲内です。改行を削除すると選択外の行とつながることがあります。"))
        diff.sizingOptions = []
        let cancel = NSButton(title: "キャンセル", target: self, action: #selector(dismiss(_:)))
        cancel.keyEquivalent = "\u{1B}"
        cancel.keyEquivalentModifierMask = []
        let approve = NSButton(title: "選択範囲に反映", target: self, action: #selector(dismiss(_:)))
        let buttons = NSStackView(views: [cancel, approve])
        buttons.orientation = .horizontal
        let layout = NSStackView(views: [header, diff, buttons])
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 12
        layout.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for view in [header, diff] {
            view.widthAnchor.constraint(equalTo: layout.widthAnchor, constant: -32).isActive = true
        }
        window.contentView = layout
        window.initialFirstResponder = cancel
        window.defaultButtonCell = nil
        current.sheet = Sheet(window: window, reviewID: review.id, header: header, diff: diff, cancel: cancel, approve: approve)
        host.beginSheet(window) { [weak self, weak current, weak host] response in
            guard let self, let current, let host else { return }
            sheetCompleted(current, in: host, response: response)
        }
        guard run === current, !current.isCompleting, let sheet = current.sheet else { return }
        guard current.handoff.bindSheet(window, reviewID: review.id) else {
            discardCandidate(in: sheet, for: current)
            if host.attachedSheet === window || window.sheetParent === host {
                session?.assistSystemNotice = "差分の確認を完了できなかったため、候補を破棄しました。"
            } else {
                finish(current, notice: "差分を表示できなかったため、候補を破棄しました。")
            }
            return
        }
        session?.assistSystemNotice = "差分を確認してください。"
    }

    @objc private func dismiss(_ sender: NSButton) {
        guard let run, let sheet = run.sheet, !run.isClosing, !run.isCompleting,
              let host = session?.window else { return }
        if run.canOnlyClose {
            guard sender === sheet.cancel else { return }
            run.isClosing = true
            sheet.cancel.isEnabled = false
            if host.attachedSheet === sheet.window || sheet.window.sheetParent === host {
                host.endSheet(sheet.window, returnCode: .cancel)
            }
            // AppKit may already have delivered its original completion callback.
            sheetCompleted(run, in: host, response: .cancel)
            return
        }
        guard host.attachedSheet === sheet.window else { return }
        let response: NSApplication.ModalResponse
        if sender === sheet.cancel {
            run.handoff.cancel()
            response = .cancel
        } else if sender === sheet.approve, run.handoff.approve(reviewID: sheet.reviewID, in: sheet.window) {
            response = .OK
        } else { return }
        run.isClosing = true
        sheet.cancel.isEnabled = false
        sheet.approve.isEnabled = false
        host.endSheet(sheet.window, returnCode: response)
    }

    private func sheetCompleted(_ current: Run, in host: NSWindow, response: NSApplication.ModalResponse) {
        guard run === current, !current.isCompleting, let sheet = current.sheet else { return }
        current.isCompleting = true
        // AppKit may still be restoring the responder inside the callback. Never force focus or retry the edit.
        DispatchQueue.main.async { [weak self, weak current, weak host] in
            guard let self, let current, run === current else { return }
            guard let host, session?.window === host else {
                finish(current, notice: nil)
                return
            }
            if host.attachedSheet === sheet.window || sheet.window.sheetParent === host {
                // Do not lose the only control that can close a sheet AppKit still reports attached.
                discardCandidate(in: sheet, for: current)
                session?.assistSystemNotice = "差分の確認を完了できなかったため、候補を破棄しました。"
                return
            }
            guard host.isVisible, host.attachedSheet == nil, sheet.window.sheetParent == nil else {
                finish(current, notice: "差分画面の終了を確認できないため、候補を破棄しました。")
                return
            }
            guard !current.canOnlyClose else {
                finish(current, notice: "候補は反映していません。")
                return
            }
            do {
                let receipt = try current.handoff.sheetDidEnd(reviewID: sheet.reviewID, sheet: sheet.window, response: response)
                finish(current, notice: receipt != nil
                    ? "候補を選択範囲に反映しました。"
                    : "候補は反映していません。")
            } catch AssistNativeReview.ApplyError.exceedsEditorLimit(let rejection) {
                finish(current, notice: WorkspaceSession.editorReplacementLimitNotice(
                    rejection, language: session?.savedMenuLanguage ?? .japanese
                ))
            } catch {
                let notice = session?.hasUnconfirmedAssistEdit == true
                    ? "反映後の本文を確認できませんでした。原稿の保護に関する案内を確認してください。"
                    : "元の編集画面や原稿の状態を確認できなかったため、候補は反映していません。"
                finish(current, notice: notice)
            }
        }
    }

    private func discardCandidate(in sheet: Sheet, for current: Run) {
        current.handoff.cancel()
        current.canOnlyClose = true
        current.isCompleting = false
        current.isClosing = false
        sheet.diff.removeFromSuperview()
        sheet.approve.isHidden = true
        sheet.approve.isEnabled = false
        sheet.header.stringValue = "候補は破棄され、本文には反映していません。閉じると編集画面に戻ります。"
        sheet.cancel.title = "閉じる"
        sheet.cancel.isEnabled = true
    }

    private func finish(_ current: Run, notice: String?) {
        guard run === current else { return }
        run = nil
        current.handoff.cancel()
        current.task?.cancel()
        session?.assistSystemNotice = notice
    }

    private static func generationNotice(for error: any Error, backend: AssistGenerationRequest.Backend,
                                         language: WorkspaceMenuLanguage) -> String {
        switch error {
        case AssistGenerationResponse.Failure.unavailable where backend == .coreAI(.gemma4E4BProviderV2):
            language.title("Core AIモデルは利用できません。モデルの準備と対応環境を確認してください。Systemには自動で切り替えません。",
                           "Core AI is unavailable. Check that the model is ready and your Mac is supported. System will not be used automatically.",
                           "Core AIをつかえません。もでるのじゅんびと、このMacでつかえるかをたしかめてください。Systemにはかってにきりかえません。")
        case AssistGenerationResponse.Failure.unavailable:
            "Systemモデルは利用できません。Apple Intelligenceの対応機種・設定・モデルの準備・言語を確認してください。"
        case AssistGenerationResponse.Failure.timedOut, AssistGenerationSlot.StartError.deadlineElapsed:
            "候補の生成を待つ時間を超えました。処理が終了したら、もう一度お試しください。"
        case AssistGenerationSlot.StartError.busy:
            "前の処理が終了してから、もう一度お試しください。"
        case AssistReviewHandoff.HandoffError.inactive, AssistReviewHandoff.HandoffError.editorUnavailable:
            "元の編集画面や原稿の状態が変わったため、候補を破棄しました。"
        default:
            "確認できる差分を作れませんでした。候補は反映していません。"
        }
    }
}
