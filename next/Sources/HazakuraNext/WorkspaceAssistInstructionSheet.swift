import AppKit
import HazakuraNextCore

/// Collects one instruction in memory. The controller owns the host and sheet lifecycle.
@MainActor
final class WorkspaceAssistInstructionSheet: NSObject, NSTextViewDelegate {
    let window: NSWindow
    let textView: NSTextView
    let generateButton: NSButton
    let cancelButton: NSButton
    private(set) var submittedInstruction: String?

    private let panelModels: [AssistGenerationRequest.Backend]
    private let modelPicker = NSPopUpButton()
    var selectedModel: AssistGenerationRequest.Backend? {
        let index = modelPicker.indexOfSelectedItem
        return panelModels.indices.contains(index) ? panelModels[index] : nil
    }

    private let language: WorkspaceMenuLanguage
    private let end: (NSApplication.ModalResponse) -> Void
    private let status = NSTextField(labelWithString: "")
    private let inputUndoManager = UndoManager()
    private var discarded = false
    private var isEnding = false

    init(language: WorkspaceMenuLanguage, panelModels: [AssistGenerationRequest.Backend] = [],
         targetName: String = "", excerpt: String = "", end: @escaping (NSApplication.ModalResponse) -> Void) {
        self.panelModels = panelModels
        self.language = language
        self.end = end
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: panelModels.isEmpty ? 280 : 385),
                          styleMask: [.titled], backing: .buffered, defer: true)
        let input = InstructionTextView(frame: NSRect(x: 0, y: 0, width: 480, height: 120))
        let cancel = InstructionCancelButton(title: language.title("キャンセル", "Cancel", "とりけす"),
                                             target: nil, action: nil)
        textView = input
        cancelButton = cancel
        generateButton = NSButton(title: language.title("候補を生成", "Generate", "こうほをつくる"),
                                  target: nil, action: nil)
        super.init()

        let title = panelModels.isEmpty ? language.title("選択範囲を指示で整える", "Refine Selection with an Instruction", "えらんだぶんをしじでととのえる") : "Local Assist"
        window.title = title
        window.isRestorable = false
        window.isReleasedWhenClosed = false

        input.isRichText = false
        input.importsGraphics = false
        input.allowsUndo = true
        input.isAutomaticQuoteSubstitutionEnabled = false
        input.isAutomaticDashSubstitutionEnabled = false
        input.isAutomaticTextReplacementEnabled = false
        input.isAutomaticTextCompletionEnabled = false
        input.isAutomaticSpellingCorrectionEnabled = false
        input.isAutomaticLinkDetectionEnabled = false
        input.isAutomaticDataDetectionEnabled = false
        input.font = .systemFont(ofSize: NSFont.systemFontSize)
        input.textContainerInset = NSSize(width: 6, height: 6)
        input.isVerticallyResizable = true
        input.isHorizontallyResizable = false
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.setAccessibilityLabel(language.title("指示", "Instruction", "しじ"))
        input.setAccessibilityIdentifier("assist-instruction-input")
        input.delegate = self
        input.onInputChange = { [weak self] in self?.updateValidation() }

        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = input
        scroll.heightAnchor.constraint(equalToConstant: 120).isActive = true

        cancel.instructionView = input
        cancel.keyEquivalent = "\u{1B}"
        cancel.keyEquivalentModifierMask = []
        cancel.setAccessibilityIdentifier("assist-instruction-cancel")
        cancel.target = self
        cancel.action = #selector(cancelInstruction(_:))
        generateButton.keyEquivalent = ""
        generateButton.setAccessibilityIdentifier("assist-instruction-generate")
        generateButton.target = self
        generateButton.action = #selector(generate(_:))

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        let explanation = NSTextField(wrappingLabelWithString: language.title(
            "選択範囲をどう整えるか入力してください。本文は候補を採用するまで変わりません。",
            "Describe how to refine the selection. The manuscript won’t change until you apply a suggestion.",
            "えらんだぶんをどうととのえるか、いれてください。こうほをえらんでかわりにいれるまで、ほんぶんはかわりません。"
        ))
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        let buttons = NSStackView(views: [NSView(), cancel, generateButton])
        buttons.orientation = .horizontal
        var panelControls: [NSView] = []
        var rows: [NSView] = [heading]
        if !panelModels.isEmpty {
            for model in panelModels {
                modelPicker.addItem(withTitle: model == .systemDefault ? "System · Apple Intelligence" : "Gemma 4 E4B")
            }
            modelPicker.selectItem(at: panelModels.count - 1)
            let modelLabel = language.title("モデル", "Model", "もでる")
            modelPicker.setAccessibilityLabel(modelLabel)
            let models = NSStackView(views: [NSTextField(labelWithString: modelLabel), modelPicker])
            let target = NSTextField(labelWithString: targetName)
            target.font = .preferredFont(forTextStyle: .headline)
            target.lineBreakMode = .byTruncatingMiddle
            let selection = NSTextField(wrappingLabelWithString: excerpt)
            selection.maximumNumberOfLines = 2
            selection.lineBreakMode = .byTruncatingTail
            selection.textColor = .secondaryLabelColor
            let presets = [
                language.title("読みやすく整える", "Improve readability", "よみやすくととのえる"),
                language.title("短くする", "Make it concise", "みじかくする"),
                language.title("誤字を直す", "Correct typos", "ごじをなおす")
            ]
            let choices = presets.map { NSButton(title: $0, target: self, action: #selector(choosePreset(_:))) }
            panelControls = [modelPicker] + choices
            rows += [models, target, selection, NSStackView(views: choices)]
            for item in [target, selection] {
                item.widthAnchor.constraint(lessThanOrEqualToConstant: 460).isActive = true
            }
            input.string = presets[0]
        }
        rows += [explanation, scroll, status, buttons]
        let layout = NSStackView(views: rows)
        layout.orientation = .vertical
        layout.alignment = .leading
        layout.spacing = 10
        layout.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        for view in [explanation, scroll, status, buttons] {
            view.widthAnchor.constraint(equalTo: layout.widthAnchor, constant: -32).isActive = true
        }
        window.contentView = layout
        window.initialFirstResponder = input
        window.defaultButtonCell = nil
        input.nextKeyView = cancel
        cancel.nextKeyView = generateButton
        generateButton.nextKeyView = panelControls.first ?? input
        for (control, next) in zip(panelControls, panelControls.dropFirst() + [input]) {
            control.nextKeyView = next
        }
        updateValidation()
    }

    /// Retire input if AppKit reports completion but the sheet is still attached.
    func discard() {
        discarded = true
        isEnding = false
        submittedInstruction = nil
        textView.inputContext?.discardMarkedText()
        if textView.hasMarkedText() { textView.unmarkText() }
        textView.isEditable = false
        textView.string = ""
        inputUndoManager.removeAllActions()
        updateValidation()
        cancelButton.isEnabled = true
    }

    func textDidChange(_ notification: Notification) { updateValidation() }

    func undoManager(for view: NSTextView) -> UndoManager? { inputUndoManager }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)):
            window.selectNextKeyView(textView)
        case #selector(NSResponder.insertBacktab(_:)):
            window.selectPreviousKeyView(textView)
        default:
            return false // In particular, Return stays a native newline.
        }
        return true
    }

    private func updateValidation() {
        let limit = AssistProposalFlow.instructionByteLimit
        generateButton.isEnabled = false
        if discarded {
            status.stringValue = language.title("指示は破棄しました。", "The instruction was discarded.", "しじはとりけしました。")
            return
        }
        status.stringValue = language.title("UTF-8で\(limit)バイトまで。Returnで改行できます。",
                                            "Up to \(limit) UTF-8 bytes. Return inserts a new line.",
                                            "UTF-8 で \(limit) ばいとまで。Return でかいぎょうできます。")
        guard !isEnding, !textView.hasMarkedText() else { return }
        let raw = textView.string
        if AssistProposalFlow.validatesInstruction(raw) {
            generateButton.isEnabled = Self.hasNonWhitespace(raw)
        } else if raw.utf8.prefix(limit + 1).count > limit {
            status.stringValue = language.title("指示をUTF-8で\(limit)バイト以内に短くしてください。",
                                                "Shorten the instruction to \(limit) UTF-8 bytes or fewer.",
                                                "しじを UTF-8 で \(limit) ばいとまでにみじかくしてください。")
        } else {
            status.stringValue = language.title("指示に使用できない文字が含まれています。",
                                                "The instruction contains an unsupported character.",
                                                "しじにつかえないもじがはいっています。")
        }
    }

    private static func hasNonWhitespace(_ instruction: String) -> Bool {
        !instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @objc private func choosePreset(_ sender: NSButton) {
        guard !discarded, !isEnding, !textView.hasMarkedText() else { return }
        let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
        textView.insertText(sender.title, replacementRange: fullRange)
        window.makeFirstResponder(textView)
        updateValidation()
    }

    @objc private func generate(_ sender: NSButton) {
        guard sender === generateButton, !discarded, !isEnding, !textView.hasMarkedText() else { return }
        let raw = textView.string
        guard AssistProposalFlow.validatesInstruction(raw), Self.hasNonWhitespace(raw) else { return }
        submittedInstruction = raw
        requestEnd(.OK)
    }

    @objc private func cancelInstruction(_ sender: NSButton) {
        guard sender === cancelButton, !isEnding, !textView.hasMarkedText() else { return }
        requestEnd(.cancel)
    }

    private func requestEnd(_ response: NSApplication.ModalResponse) {
        isEnding = true
        generateButton.isEnabled = false
        cancelButton.isEnabled = false
        end(response)
    }
}

@MainActor
private final class InstructionTextView: NSTextView {
    var onInputChange: (() -> Void)?

    override var string: String { didSet { onInputChange?() } }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onInputChange?()
    }

    override func unmarkText() {
        super.unmarkText()
        onInputChange?()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        onInputChange?()
    }
}

@MainActor
private final class InstructionCancelButton: NSButton {
    weak var instructionView: NSTextView?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // While composing, leave Escape to the native input context, not the sheet.
        guard instructionView?.hasMarkedText() != true else { return false }
        return super.performKeyEquivalent(with: event)
    }
}
