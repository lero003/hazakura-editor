import AppKit
import HazakuraNextCore
import SwiftUI

@MainActor
// This storage is owned and edited by the main-actor AppKit view. Its delegate
// callback is synchronous, but the legacy protocol has no actor annotation.
final class MarkdownTextView: NSTextView, @preconcurrency NSTextStorageDelegate {
    weak var editorCoordinator: TextKitEditor.Coordinator?
    private lazy var editorUndoManager = EditorUndoManager(textView: self)
    private var documentID: UUID?
    private var isActive = true
    private var isReadOnly = false
    private var isDismantled = false
    private var reviewedEditValidation: (([NSValue], [String]?) -> Bool)?
    private var textInputDepth = 0
    private var unmarkingDepth = 0
    // Seeding, native unmark's intermediate steps and native history may need a fresh check.
    private var sourceIsAdmitted = false
    private var characterEditGeneration: UInt64 = 0
    private enum PastePreflight {
        case pending
        case refused(EditorSourceAdmission.Rejection?)
    }
    private var pastePreflight: PastePreflight?
    let headingMarkers = FocusHeadingMarkers()
    var presentationFont: NSFont?

    fileprivate var showsWhitespace = false {
        didSet { if oldValue != showsWhitespace { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsWhitespace, let manager = textLayoutManager,
              let viewport = manager.textViewportLayoutController.viewportRange else { return }
        let origin = textContainerOrigin
        let ink: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.secondaryLabelColor]
        manager.enumerateTextLayoutFragments(from: viewport.location) { fragment in
            let frame = fragment.layoutFragmentFrame.offsetBy(dx: origin.x, dy: origin.y)
            if frame.minY > dirtyRect.maxY { return false }
            guard frame.intersects(dirtyRect) else { return true }
            for line in fragment.textLineFragments {
                let bounds = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                guard bounds.intersects(dirtyRect) else { continue }
                let text = line.attributedString.string as NSString
                let range = line.characterRange
                let start = max(range.location, line.characterIndex(for: CGPoint(x: dirtyRect.minX - bounds.minX, y: 0)) - 1)
                let end = min(NSMaxRange(range), text.length, line.characterIndex(for: CGPoint(x: dirtyRect.maxX - bounds.minX, y: 0)) + 2)
                guard start < end else { continue }
                for index in start..<end {
                    let marker: String
                    switch text.character(at: index) {
                    case 32: marker = "·"
                    case 9: marker = "→"
                    case 10, 13: marker = "↵"
                    case 0x3000: marker = "□"
                    default: continue
                    }
                    let point = line.locationForCharacter(at: index)
                    (marker as NSString).draw(at: NSPoint(x: bounds.minX + point.x, y: bounds.midY - 6), withAttributes: ink)
                }
            }
            return true
        }
    }

    func updateHeadingMarkers() {
        let scroll = enclosingScrollView as? EditorScrollView
        let prefs = scroll?.preferences
        let enabled = isActive && !isDismantled && window != nil && (prefs?.syntaxHighlighting ?? true)
        headingMarkers.configure(
            in: self,
            enabled: enabled,
            accentColor: prefs?.accentInk,
            mutedColor: prefs?.mutedInk,
            codeColor: prefs?.codeInk
        )
    }
    var isProcessingEdit: Bool {
        textInputDepth > 0 || reviewedEditValidation != nil || pastePreflight != nil
    }

    /// Updates uniform paragraph layout metadata without adding attribute edits to Undo.
    func updateStorageParagraphStyle(_ style: NSParagraphStyle) {
        guard !hasMarkedText(),
              let content = textContentStorage, let storage = content.textStorage else { return }
        let undo = undoManager
        guard undo?.isUndoing != true, undo?.isRedoing != true else { return }
        undo?.disableUndoRegistration()
        defer { undo?.enableUndoRegistration() }
        content.performEditingTransaction {
            storage.beginEditing()
            storage.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
    }

    static func make(documentID: UUID?) -> MarkdownTextView {
        let textView = MarkdownTextView(usingTextLayoutManager: true)
        textView.documentID = documentID
        return textView
    }

    func markDismantled() {
        isDismantled = true
        updateHeadingMarkers()
    }

    fileprivate func matchesPositionCapture(for documentID: UUID, in window: NSWindow) -> Bool {
        self.documentID == documentID && self.window === window && !isDismantled && !isProcessingEdit && !hasMarkedText()
    }

    fileprivate func acceptsInitialPosition(ifSelectionIs initialSelection: [NSValue]) -> Bool {
        !isDismantled && characterEditGeneration == 0 && !isProcessingEdit && !hasMarkedText() &&
            selectedRanges == initialSelection
    }

    func reviewedEditUndoManager(in window: NSWindow, for documentID: UUID) -> UndoManager? {
        guard !isProcessingEdit, self.documentID == documentID,
              let undoManager, canReview(in: window, undo: undoManager), policyAllowsEdits,
              !isProcessingEdit, canReview(in: window, undo: undoManager) else { return nil }
        return undoManager
    }

    private func canReview(in window: NSWindow, undo: UndoManager) -> Bool {
        !isDismantled && isActive && !isReadOnly && isEditable && allowsUndo
            && textInputDepth == 0 && !hasMarkedText() && selectedRanges.count == 1
            && self.window === window && window.firstResponder === self && window.attachedSheet == nil
            // AppKit registers Undo inside shouldChangeText, after invoking a custom delegate.
            // This editor has no delegate; refuse rather than permit a delegate to invalidate the
            // target inside that native call, after our last safe check.
            && delegate == nil && undo.isUndoRegistrationEnabled && !undo.isUndoing && !undo.isRedoing
    }

    func performReviewedReplacement(
        _ affectedRange: NSRange, with replacement: String, in window: NSWindow, undo: UndoManager,
        source: String, expectedSelection: NSRange? = nil, resultingSelection: NSRange? = nil,
        stillCurrent: @escaping @MainActor () -> Bool
    ) -> Bool {
        let validate = {
            // The caller and policy can synchronously change the native selection. Check
            // it after both callbacks, including in AppKit's final edit preflight.
            stillCurrent() && self.policyAllowsEdits && self.canReview(in: window, undo: undo)
                && (expectedSelection == nil || self.selectedRanges.first?.rangeValue == expectedSelection)
                && SourceEquality.matches(self.string, source)
        }
        var awaitingNativeValidation = false
        var finishUndoGroup: (() -> Void)?
        reviewedEditValidation = { ranges, replacements in
            guard awaitingNativeValidation else { return false }
            awaitingNativeValidation = false
            guard ranges.count == 1, ranges[0].rangeValue == affectedRange,
                  let replacements, replacements.count == 1,
                  SourceEquality.matches(replacements[0], replacement), validate() else { return false }
            // Only open the group on the accepted native edit. Even an empty explicit group
            // can affect undo history, so all refusal checks must precede this operation.
            finishUndoGroup = self.beginReviewedUndoGroup(undo)
            return finishUndoGroup != nil
        }
        // Report committed bytes only after closing the undo group. Do not let a storage
        // observer start a new reviewed edit or run Undo/Redo while the transaction is open.
        defer {
            finishUndoGroup?()
            reviewedEditValidation = nil
            reportEditsWhenIdle()
        }
        guard validate() else { return false }
        awaitingNativeValidation = true
        guard performValidatedReplacement(in: affectedRange, with: NSAttributedString(string: replacement)) else {
            return false
        }
        // Install the final selection before the deferred coordinator callback publishes the source.
        if let resultingSelection { setSelectedRange(resultingSelection) }
        return true
    }

    private func beginReviewedUndoGroup(_ undo: UndoManager) -> (() -> Void)? {
        // This editor owns its manager and opens no other explicit groups. A single open
        // event group contains earlier typing; an unexpected nested group is not safe to split.
        let groupsByEvent = undo.groupsByEvent
        let hadEventGroup = undo.groupingLevel == 1 && groupsByEvent
        guard undo.groupingLevel == 0 || hadEventGroup else { return nil }
        breakUndoCoalescing()
        if hadEventGroup {
            undo.endUndoGrouping()
        } else {
            // Do not let beginUndoGrouping implicitly nest inside a new event group.
            undo.groupsByEvent = false
        }
        undo.beginUndoGrouping()
        return {
            self.breakUndoCoalescing()
            undo.endUndoGrouping()
            if hadEventGroup {
                // The pending run-loop close will now close this group for later typing.
                undo.beginUndoGrouping()
            } else {
                undo.groupsByEvent = groupsByEvent
            }
        }
    }

    private var policyAllowsEdits: Bool { editorCoordinator?.canEdit() ?? true }
    private var canMutate: Bool {
        !isDismantled && reviewedEditValidation == nil && pastePreflight == nil
            && isEditable && policyAllowsEdits
    }
    fileprivate var canApplyUndo: Bool {
        isActive && !isDismantled && reviewedEditValidation == nil && pastePreflight == nil
            && !isReadOnly && !hasMarkedText() && policyAllowsEdits
    }
    fileprivate var canRevealSource: Bool {
        guard isActive, isSelectable, !isProcessingEdit, !hasMarkedText(),
              let window, window.isKeyWindow, window.attachedSheet == nil else { return false }
        return policyAllowsEdits
    }
    // AppKit can reinsert the existing characters from inside unmarkText().
    private var canContinueTextInput: Bool {
        !isDismantled && isEditable && (textInputDepth > 0 || policyAllowsEdits)
    }

    override var undoManager: UndoManager? { isReadOnly ? nil : editorUndoManager }
    override var acceptsFirstResponder: Bool { isActive && super.acceptsFirstResponder }
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    override func updateDragTypeRegistration() {
        super.updateDragTypeRegistration()
        EditorFileDrop.registerTypes(in: self)
    }

    private var isFileDropTargetLive: Bool {
        isActive && !isDismantled && !isProcessingEdit && !hasMarkedText()
            && window != nil && window?.attachedSheet == nil
    }

    // A recognized file drag must never reach NSTextView's insertion path, even
    // when rejected. For ordinary text, keep NSTextView's existing semantics.
    private func fileDragOperation(_ sender: any NSDraggingInfo) -> NSDragOperation? {
        let payload = EditorFileDrop.classify(sender.draggingPasteboard)
        guard payload != .unrelated else { return nil }
        guard sender.draggingSource == nil else { return [] }
        let accepts = editorCoordinator?.fileDropHandler.accepts(
            payload, sourceMask: sender.draggingSourceOperationMask, targetIsLive: isFileDropTargetLive
        ) == true
        return accepts ? .copy : []
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDragOperation(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        fileDragOperation(sender) ?? super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if let operation = fileDragOperation(sender) { return operation == .copy }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        guard EditorFileDrop.classify(pasteboard) != .unrelated else { return super.performDragOperation(sender) }
        guard sender.draggingSource == nil, let coordinator = editorCoordinator, let window else { return false }
        return coordinator.fileDropHandler.perform(pasteboard, sourceMask: sender.draggingSourceOperationMask) {
            self.window === window && self.editorCoordinator === coordinator && self.isFileDropTargetLive
        }
    }

    private func isFileDrag(_ sender: (any NSDraggingInfo)?) -> Bool {
        guard let sender else { return false }
        return EditorFileDrop.classify(sender.draggingPasteboard) != .unrelated
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if !isFileDrag(sender) { super.draggingExited(sender) }
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if !isFileDrag(sender) { super.concludeDragOperation(sender) }
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        if !isFileDrag(sender) { super.draggingEnded(sender) }
    }

    func setActive(_ active: Bool, readOnly: Bool) {
        let activationChanged = isActive != active
        guard activationChanged || isReadOnly != readOnly else { return }
        isActive = active
        isReadOnly = readOnly
        // Leave isSelectable alone so the inactive tab keeps its selection.
        isEditable = active && !readOnly
        allowsUndo = !readOnly
        if active {
            if activationChanged { window?.makeFirstResponder(self) }
        } else if let window, window.firstResponder === self {
            window.makeFirstResponder(nil)
        }
        updateHeadingMarkers()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if isActive { window?.makeFirstResponder(self) }
        editorCoordinator?.observeRevealWindow(window)
        updateHeadingMarkers()
    }

    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        guard reviewedEditValidation != nil || canContinueTextInput else { return false }
        if let pastePreflight {
            guard case .pending = pastePreflight else { return false }
            let outcome: PastePreflight
            if !hasMarkedText(), affectedRanges.count == 1, let replacementStrings, replacementStrings.count == 1 {
                outcome = pasteOutcome(affectedRanges[0].rangeValue, replacementStrings[0])
            } else {
                outcome = .refused(nil)
            }
            if case .refused = outcome {
                self.pastePreflight = outcome
                return false
            }
        } else if reviewedEditValidation == nil, unmarkingDepth == 0,
                  !editorUndoManager.isUndoing, !editorUndoManager.isRedoing,
                  let replacementStrings {
            // Recheck AppKit's actual proposal. The input entry point checks
            // composition before AppKit can change the marked range.
            guard admitsEdit(ranges: affectedRanges.map(\.rangeValue), replacements: replacementStrings) else {
                return false
            }
        }
        if replacementStrings != nil {
            headingMarkers.invalidate(in: self)
            headingMarkers.schedule(in: self, debounce: true)
        }
        if let validate = reviewedEditValidation {
            guard validate(affectedRanges, replacementStrings) else { return false }
        } else {
            guard canContinueTextInput else { return false }
        }
        return super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
    }

    private func admitsEdit(ranges: [NSRange], replacements: [String]) -> Bool {
        guard let storage = textContentStorage?.textStorage else { return false }
        if !sourceIsAdmitted {
            sourceIsAdmitted = EditorSourceAdmission.rejection(for: storage.string) == nil
        }
        switch NativeEditAdmission.check(storage.mutableString, ranges: ranges,
                                         replacements: replacements, sourceIsAdmitted: sourceIsAdmitted) {
        case .allowed: return true
        case .invalidRanges: return false
        case .overLimit(let limit):
            let generation = characterEditGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.characterEditGeneration == generation, self.canMutate else { return }
                self.editorCoordinator?.onNativeEditLimitExceeded(limit)
            }
            return false
        }
    }

    func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        if editedMask.contains(.editedCharacters) {
            characterEditGeneration &+= 1
            if unmarkingDepth > 0 || editorUndoManager.isUndoing || editorUndoManager.isRedoing {
                sourceIsAdmitted = false
            }
            headingMarkers.sourceWillProcess(in: self)
        }
        // AppKit Undo/Redo restores attributed substrings captured in the old mode.
        // Keep those restored characters in the current font without a new undo operation.
        guard editedMask.contains(.editedCharacters), editedRange.length > 0,
              let presentationFont, !isReadOnly, !isProcessingEdit, !hasMarkedText(),
              editorUndoManager.isUndoing || editorUndoManager.isRedoing else { return }
        textStorage.addAttribute(.font, value: presentationFont, range: editedRange)
    }

    override func cut(_ sender: Any?) {
        // Refuse before AppKit can copy the selection to the pasteboard.
        guard canMutate else { return }
        super.cut(sender)
    }

    private var canStartPaste: Bool {
        // AppKit need not preserve multiple selections as one atomic paste.
        canMutate && !hasMarkedText() && selectedRanges.count == 1
    }

    override func paste(_ sender: Any?) {
        // Reject before the native menu action can end the current composition.
        guard canStartPaste else { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard canStartPaste else { return }
        super.pasteAsPlainText(sender)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, canStartPaste else { return false }
        pastePreflight = .pending
        let accepted = super.readSelection(from: pboard, type: type)
        let outcome = pastePreflight
        pastePreflight = nil
        // Deliver source and warnings outside the native paste transaction.
        reportEditsWhenIdle()
        if case .refused(let limit) = outcome {
            if let limit { editorCoordinator?.onNativeEditLimitExceeded(limit) }
            return false
        }
        return accepted
    }

    private func pasteOutcome(_ range: NSRange, _ replacement: String) -> PastePreflight {
        // Use AppKit's proposed edit (not a second read of the pasteboard). Scan
        // scalar slices without concatenating a new document.
        let source = string
        let utf16 = source.utf16
        let count = utf16.count
        let scalars = source.unicodeScalars
        guard (0...count).contains(range.location), (0...(count - range.location)).contains(range.length) else {
            return .refused(nil)
        }
        let start = utf16.index(utf16.startIndex, offsetBy: range.location)
        let end = utf16.index(start, offsetBy: range.length)
        guard let first = start.samePosition(in: scalars), let last = end.samePosition(in: scalars) else {
            return .refused(nil)
        }
        let parts = [scalars[..<first], replacement.unicodeScalars[...], scalars[last...]]
        if let limit = EditorSourceAdmission.rejection(inParts: parts) { return .refused(limit) }
        return .pending
    }

    private func admitsCompositionEdit(_ value: Any, replacementRange: NSRange) -> Bool {
        guard let text = (value as? NSAttributedString)?.string ?? (value as? String) else { return false }
        // For this NSTextView, NSNotFound means the active marked range or
        // the primary selection; an explicit range is in storage coordinates.
        // Keep the argument intact and also check the proposal from AppKit.
        let range = replacementRange.location == NSNotFound
            ? (hasMarkedText() ? markedRange() : selectedRange()) : replacementRange
        return admitsEdit(ranges: [range], replacements: [text])
    }

    private var smartEditingEnabled: Bool {
        (enclosingScrollView as? EditorScrollView)?.preferences?.smartEditing ?? true
    }

    @discardableResult
    private func applySmartEdit(_ edit: MarkdownWritingAssist.Edit) -> Bool {
        guard canMutate, reviewedEditValidation == nil, !hasMarkedText(),
              selectedRanges.count == 1 else { return false }
        let utf16Count = string.utf16.count
        guard edit.range.location >= 0,
              edit.range.upperBound <= utf16Count else { return false }
        guard admitsEdit(ranges: [edit.range], replacements: [edit.replacement]) else { return false }
        let finishUndoGroup = undoManager.flatMap { beginReviewedUndoGroup($0) }
        textInputDepth += 1
        defer { finishTextInput() }
        defer { finishUndoGroup?() }
        guard performValidatedReplacement(in: edit.range, with: NSAttributedString(string: edit.replacement)) else {
            return false
        }
        let resultingSelection = NSRange(
            location: edit.range.location + edit.selectionInReplacement.location,
            length: edit.selectionInReplacement.length
        )
        if resultingSelection.upperBound <= string.utf16.count {
            setSelectedRange(resultingSelection)
        }
        return true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard textInputDepth == 0, canMutate,
              admitsCompositionEdit(string, replacementRange: replacementRange) else { return }
        if !hasMarkedText() {
            headingMarkers.invalidate(in: self)
        }
        textInputDepth += 1
        defer { finishTextInput() }
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    }

    override func insertNewline(_ sender: Any?) {
        guard canMutate, !hasMarkedText(), smartEditingEnabled, selectedRanges.count == 1,
              case let selection = selectedRange(), selection.length == 0,
              let caret = TextKitEditor.characterRange(selection, in: string)?.lowerBound,
              let edit = MarkdownWritingAssist.planNewline(in: string, at: caret) else {
            super.insertNewline(sender)
            return
        }
        if !applySmartEdit(edit) {
            super.insertNewline(sender)
        }
    }

    override func insertTab(_ sender: Any?) {
        guard canMutate, !hasMarkedText(), smartEditingEnabled, selectedRanges.count == 1,
              case let selection = selectedRange(), selection.length == 0,
              let caret = TextKitEditor.characterRange(selection, in: string)?.lowerBound,
              let edit = MarkdownWritingAssist.planTab(in: string, at: caret, shift: false) else {
            super.insertTab(sender)
            return
        }
        if !applySmartEdit(edit) {
            super.insertTab(sender)
        }
    }

    override func insertBacktab(_ sender: Any?) {
        guard canMutate, !hasMarkedText(), smartEditingEnabled, selectedRanges.count == 1,
              case let selection = selectedRange(), selection.length == 0,
              let caret = TextKitEditor.characterRange(selection, in: string)?.lowerBound,
              let edit = MarkdownWritingAssist.planTab(in: string, at: caret, shift: true) else {
            super.insertBacktab(sender)
            return
        }
        if !applySmartEdit(edit) {
            super.insertBacktab(sender)
        }
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard reviewedEditValidation == nil, canContinueTextInput else { return }
        if hasMarkedText() {
            guard unmarkingDepth > 0 || admitsCompositionEdit(string, replacementRange: replacementRange) else { return }
        } else if smartEditingEnabled, textInputDepth == 0,
                  (replacementRange.location == NSNotFound || replacementRange == selectedRange()),
                  selectedRanges.count == 1, selectedRange().length > 0,
                  let typed = (string as? String) ?? (string as? NSAttributedString)?.string,
                  let edit = MarkdownWritingAssist.planSelectionWrap(in: self.string, range: selectedRange(), typed: typed) {
            if applySmartEdit(edit) { return }
        }
        textInputDepth += 1
        defer { finishTextInput() }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func unmarkText() {
        // AppKit can remove and reinsert the same admitted candidate here.
        // Its intermediate removal can temporarily join two paragraphs.
        textInputDepth += 1
        unmarkingDepth += 1
        defer { unmarkingDepth -= 1; finishTextInput() }
        super.unmarkText()
    }

    private func finishTextInput() {
        textInputDepth -= 1
        reportEditsWhenIdle()
    }

    private func reportEditsWhenIdle() {
        // AppKit may call one text input hook from another. Only the outer operation
        // sees the final buffer and marked state, even when unmark edits no characters.
        guard !isProcessingEdit else { return }
        editorCoordinator?.didFinishTextInput()
        guard let scroll = enclosingScrollView as? EditorScrollView else { return }
        scroll.applyEditorLayout()
        if scroll.preferences?.typewriter == true, scroll.isFocusLayout, isActive, window?.firstResponder === self,
           !hasMarkedText(), selectedRange().length == 0, let window {
            let rect = convert(window.convertFromScreen(firstRect(forCharacterRange: selectedRange(), actualRange: nil)), from: nil)
            // An insertion caret normally has zero width. Only its vertical extent matters.
            if rect.height > 0, rect.midY.isFinite {
                let clip = scroll.contentView
                var bounds = clip.bounds
                bounds.origin.y = rect.midY - bounds.height / 2
                let origin = clip.constrainBoundsRect(bounds).origin
                if abs(origin.y - clip.bounds.origin.y) >= 0.5 {
                    clip.scroll(to: origin)
                    scroll.reflectScrolledClipView(clip)
                }
            }
        }
    }
}

@MainActor
private final class EditorScrollView: NSScrollView {
    static let normalInset = NSSize(width: 24, height: 22)
    var editorFontSize: CGFloat = 14 {
        didSet {
            guard oldValue != editorFontSize else { return }
            applyEditorLayout()
        }
    }
    var preferences: EditorDisplayPreferences?
    private var lastTabInterval: CGFloat?
    var normalFont: NSFont { NSFont.monospacedSystemFont(ofSize: editorFontSize, weight: .regular) }
    var readingFont: NSFont { NSFont.systemFont(ofSize: preferences?.focusSize ?? (editorFontSize + 4), weight: .regular) }
    static let bodyParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.34
        style.paragraphSpacing = 0
        style.lineBreakMode = .byWordWrapping
        return style
    }()

    var isFocusLayout = false {
        didSet {
            if oldValue != isFocusLayout { applyEditorLayout() }
        }
    }

    fileprivate var takeInitialPosition: (@MainActor () -> EditorResumePosition?)?
    fileprivate var initialSelection: [NSValue] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if takeInitialPosition != nil && window != nil { needsLayout = true }
    }

    override func layout() {
        super.layout()
        guard window != nil, contentView.bounds.width > 0, contentView.bounds.height > 0,
              let take = takeInitialPosition, let editor = documentView as? MarkdownTextView else { return }
        takeInitialPosition = nil // Never replay in response to a subsequent SwiftUI update or resize.
        // Until there is a usable viewport, the session still owns the position.
        guard let position = take(), editor.acceptsInitialPosition(ifSelectionIs: initialSelection) else { return }
        position.apply(to: editor, in: self)
    }

    override func tile() {
        super.tile()
        applyEditorLayout()
    }

    func applyEditorLayout() {
        guard let textView = documentView as? MarkdownTextView,
              !textView.isProcessingEdit, !textView.hasMarkedText(),
              let container = textView.textContainer else { return }
        if let preferences {
            let ink = preferences.ink ?? .hazakuraEditorText
            if textView.textColor != ink {
                textView.textColor = ink
                textView.typingAttributes[.foregroundColor] = ink
                textView.selectedTextAttributes[.foregroundColor] = ink
            }
            textView.showsWhitespace = preferences.invisibles
            if textView.isContinuousSpellCheckingEnabled != preferences.spelling {
                textView.isContinuousSpellCheckingEnabled = preferences.spelling
            }
            if container.widthTracksTextView != preferences.wraps {
                container.widthTracksTextView = preferences.wraps
                textView.isHorizontallyResizable = !preferences.wraps
                hasHorizontalScroller = !preferences.wraps
                if preferences.wraps {
                    textView.setFrameSize(NSSize(width: contentSize.width, height: textView.frame.height))
                } else {
                    container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                }
            }
            let interval = (" " as NSString).size(withAttributes: [.font: isFocusLayout ? readingFont : normalFont]).width * CGFloat(preferences.tabWidth)
            if lastTabInterval != interval {
                lastTabInterval = interval
                let style = Self.bodyParagraphStyle.mutableCopy() as! NSMutableParagraphStyle
                style.tabStops = []
                style.defaultTabInterval = interval
                textView.defaultParagraphStyle = style
                textView.typingAttributes[.paragraphStyle] = style
                textView.updateStorageParagraphStyle(style)
            }
        }
        var inset = Self.normalInset
        if isFocusLayout {
            // The clip view excludes any non-overlay scroller; TextKit adds line padding inside the inset.
            let availableWidth = contentView.bounds.width - 2 * container.lineFragmentPadding
            let gutter = min(inset.width, max(0, (availableWidth - 160) / 2))
            // Aim for 720 pt, but cap the margin so its old value still fits a narrow window
            // if the user resizes before their current composition ends.
            inset = NSSize(width: max(gutter, min(136, (availableWidth - 720) / 2)), height: 36)
        }
        if textView.textContainerInset != inset { textView.textContainerInset = inset }
        // The plain-text editor's font changes native layout, not the Markdown buffer.
        let font = isFocusLayout ? readingFont : normalFont
        if textView.presentationFont != font {
            textView.headingMarkers.invalidate(in: textView)
            guard documentView === textView,
                  font == (isFocusLayout ? readingFont : normalFont) else { return }
            textView.presentationFont = font
            textView.font = font
            textView.typingAttributes[.font] = font
        }
        textView.updateHeadingMarkers()
    }
}

@MainActor
private final class EditorUndoManager: UndoManager {
    private weak var textView: MarkdownTextView?

    init(textView: MarkdownTextView) {
        self.textView = textView
        super.init()
    }

    // TextKit undo can edit storage directly; check even if the caller already holds this manager.
    private var canApply: Bool { textView?.canApplyUndo == true }
    override var canUndo: Bool { canApply && super.canUndo }
    override var canRedo: Bool { canApply && super.canRedo }

    override func undo() {
        guard canApply else { return }
        super.undo()
        textView?.updateHeadingMarkers()
    }

    override func redo() {
        guard canApply else { return }
        super.redo()
        textView?.updateHeadingMarkers()
    }
}

/// An explicit command's snapshot of one native selection or insertion point.
@MainActor
package struct ExplicitEditTarget {
    package let source: String
    package let range: NSRange
    package let editor: NSTextView
    fileprivate weak var window: NSWindow?

    fileprivate init(source: String, range: NSRange, editor: NSTextView, window: NSWindow) {
        self.source = source
        self.range = range
        self.editor = editor
        self.window = window
    }
}

package struct EditorDisplayPreferences: Equatable {
    package let wraps: Bool
    package let invisibles: Bool
    package let spelling: Bool
    package let tabWidth: Int
    package let focusSize: CGFloat
    package let typewriter: Bool
    package let syntaxHighlighting: Bool
    package let smartEditing: Bool
    package let ink: NSColor?
    package let accentInk: NSColor?
    package let mutedInk: NSColor?
    package let codeInk: NSColor?

    package init(
        wraps: Bool,
        invisibles: Bool,
        spelling: Bool,
        tabWidth: Int,
        focusSize: CGFloat,
        typewriter: Bool,
        syntaxHighlighting: Bool = true,
        smartEditing: Bool = true,
        ink: NSColor? = nil,
        accentInk: NSColor? = nil,
        mutedInk: NSColor? = nil,
        codeInk: NSColor? = nil
    ) {
        self.wraps = wraps
        self.invisibles = invisibles
        self.spelling = spelling
        self.tabWidth = tabWidth
        self.focusSize = focusSize
        self.typewriter = typewriter
        self.syntaxHighlighting = syntaxHighlighting
        self.smartEditing = smartEditing
        self.ink = ink
        self.accentInk = accentInk
        self.mutedInk = mutedInk
        self.codeInk = codeInk
    }
}

/// An in-memory Markdown source editor. AppKit owns the editing buffer and undo history.
@MainActor
public struct TextKitEditor: NSViewRepresentable {
    private let initialText: String
    private let documentID: UUID?
    private let isActive: Bool
    private let isReadOnly: Bool
    private let isFocusLayout: Bool
    private var preferences: EditorDisplayPreferences?
    private let textSize: CGFloat
    private let canEdit: @MainActor () -> Bool
    private let onCompositionChange: (Bool) -> Void
    private let focusesSourceReveal: Bool
    private let revealSourceSelection: @MainActor (String) -> NSRange?
    private let onEditorReady: (@MainActor (NSTextView) -> Void)?
    private let fileDropHandler: EditorFileDrop.Handler
    private var nativeEditLimitHandler: (EditorSourceAdmission.Rejection) -> Void = { _ in }
    private var takeInitialPosition: (@MainActor () -> EditorResumePosition?)?
    private let onChange: (String) -> Void

    /// `initialText` and `documentID` are bound when the native view is created;
    /// use a new SwiftUI identity for a different document.
    /// `isActive` enables editing and requests native focus on activation. Inactive editors
    /// retain selection and undo history; the caller controls visibility and hit testing.
    /// `isReadOnly` lets an active tab select and copy its source without editing.
    /// `isFocusLayout` adjusts the insets and the plain-text font, deferring changes during marked input.
    /// `textSize` is the presentation point size for the native editor; it does not change the source.
    /// `canEdit` is checked synchronously before native edits and Undo/Redo, without
    /// changing the selection or history. Only block edits when no composition is active.
    /// Keep the editor active, and block tab switches/new tabs, from `onCompositionChange(true)`
    /// until `onCompositionChange(false)`.
    ///
    /// `revealSourceSelection` may consume a pending request using the current native buffer.
    /// It is asked after view updates or native availability changes, only while the editor
    /// is active, selectable, unlocked, not composing, and in a key window without a sheet.
    /// Return a UTF-16 range at character boundaries to select and scroll, or nil.
    /// Navigation does not focus the view unless explicitly requested with `focusesSourceReveal`.
    /// It never edits or creates undo.
    ///
    /// `onEditorReady` is notified on the same native readiness check after a sheet.
    /// The caller must still validate its pending operation and native edit target.
    ///
    /// `canAcceptFileDrop` is a cheap, side-effect-free availability check called during drag updates
    /// and again at the drop. `onFileDrop` receives one native file URL only after a drop, returning
    /// true if it takes responsibility for opening the file. Neither hook edits the native buffer.
    /// With no handler, recognized file payloads are rejected rather than inserted as text.
    ///
    /// Edit and composition callbacks are synchronous on the main actor, only while attached to a window.
    /// `onChange` reports committed source (including Undo/Redo), never marked candidates.
    /// If composition changes the source, `onChange` precedes `onCompositionChange(false)`.
    /// Identical UTF-8 bytes do not produce another `onChange`.
    /// No callbacks are sent for seeding or dismantling.
    public init(
        initialText: String,
        documentID: UUID? = nil,
        isActive: Bool = true,
        isReadOnly: Bool = false,
        isFocusLayout: Bool = false,
        textSize: CGFloat = 14,
        canEdit: @escaping @MainActor () -> Bool = { true },
        onCompositionChange: @escaping (Bool) -> Void = { _ in },
        focusesSourceReveal: Bool = false,
        revealSourceSelection: @escaping @MainActor (String) -> NSRange? = { _ in nil },
        onEditorReady: (@MainActor (NSTextView) -> Void)? = nil,
        canAcceptFileDrop: @escaping @MainActor () -> Bool = { true },
        onFileDrop: (@MainActor (URL) -> Bool)? = nil,
        onChange: @escaping (String) -> Void
    ) {
        self.initialText = initialText
        self.documentID = documentID
        self.isActive = isActive
        self.isReadOnly = isReadOnly
        self.isFocusLayout = isFocusLayout
        self.textSize = textSize
        self.canEdit = canEdit
        self.onCompositionChange = onCompositionChange
        self.focusesSourceReveal = focusesSourceReveal
        self.revealSourceSelection = revealSourceSelection
        self.onEditorReady = onEditorReady
        self.fileDropHandler = .init(canAccept: canAcceptFileDrop, receive: onFileDrop)
        self.onChange = onChange
    }

    package func displayPreferences(_ options: EditorDisplayPreferences) -> Self {
        var view = self
        view.preferences = options
        return view
    }

    package func onNativeEditLimitExceeded(_ handler: @escaping (EditorSourceAdmission.Rejection) -> Void) -> Self {
        var editor = self
        editor.nativeEditLimitHandler = handler
        return editor
    }

    public func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(canEdit: canEdit, onCompositionChange: onCompositionChange,
                    focusesSourceReveal: focusesSourceReveal, revealSourceSelection: revealSourceSelection,
                     onChange: onChange)
        coordinator.onEditorReady = onEditorReady
        coordinator.fileDropHandler = fileDropHandler
        coordinator.onNativeEditLimitExceeded = nativeEditLimitHandler
        return coordinator
    }

    /// Transfer the saved position at the first usable layout of a new editor, never on updates.
    package func restoringInitialPosition(_ take: @escaping @MainActor () -> EditorResumePosition?) -> Self {
        var editor = self
        editor.takeInitialPosition = take
        return editor
    }

    public func makeNSView(context: Context) -> NSScrollView {
        Self.makeScrollView(initialText: initialText, documentID: documentID, isActive: isActive,
                            isReadOnly: isReadOnly, isFocusLayout: isFocusLayout, textSize: textSize,
                            preferences: preferences, takeInitialPosition: takeInitialPosition,
                            coordinator: context.coordinator)
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        // Replacing the buffer here would disturb selection, undo and marked text.
        context.coordinator.canEdit = canEdit
        context.coordinator.onCompositionChange = onCompositionChange
        context.coordinator.focusesSourceReveal = focusesSourceReveal
        context.coordinator.revealSourceSelection = revealSourceSelection
        context.coordinator.onEditorReady = onEditorReady
        context.coordinator.fileDropHandler = fileDropHandler
        context.coordinator.onNativeEditLimitExceeded = nativeEditLimitHandler
        context.coordinator.onChange = onChange
        Self.setActive(isActive, in: nsView, readOnly: isReadOnly)
        Self.setFocusLayout(isFocusLayout, in: nsView)
        Self.setTextSize(textSize, in: nsView)
        Self.setDisplayPreferences(preferences, in: nsView)
        context.coordinator.scheduleSourceReveal()
    }

    public static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        (nsView as? EditorScrollView)?.takeInitialPosition = nil
        (nsView.documentView as? MarkdownTextView)?.markDismantled()
        coordinator.stopObserving()
    }

    /// Look only in the session's native view tree: inactive tabs retain their own presentation.
    @MainActor
    package static func captureResumePosition(in window: NSWindow, documentID: UUID, source: String) -> EditorResumePosition? {
        capturePosition(in: window, documentID: documentID) { EditorResumePosition.capture(in: $0, source: source) }
    }

    /// Capture the start of one stable selection without measuring or changing the viewport.
    @MainActor
    package static func captureSelectionStart(in window: NSWindow, documentID: UUID, source: String) -> Int? {
        capturePosition(in: window, documentID: documentID) { editor in
            guard editor.selectedRanges.count == 1 else { return nil }
            let selection = editor.selectedRange()
            guard Range(selection, in: source) != nil, SourceEquality.matches(editor.string, source) else { return nil }
            return selection.location
        }
    }

    @MainActor
    private static func capturePosition<Position>(in window: NSWindow, documentID: UUID,
                                                  _ position: (NSTextView) -> Position?) -> Position? {
        func capture(_ view: NSView) -> Position? {
            if let editor = view as? MarkdownTextView {
                guard editor.matchesPositionCapture(for: documentID, in: window) else { return nil }
                return position(editor)
            }
            for child in view.subviews {
                if let position = capture(child) { return position }
            }
            return nil
        }
        return window.contentView.flatMap(capture)
    }

    /// Scrolls and selects a validated range in the matching active editor without claiming first responder.
    @MainActor
    package static func previewSourceSelection(in window: NSWindow, documentID: UUID, range: NSRange) {
        _ = capturePosition(in: window, documentID: documentID) { editor -> Bool? in
            guard Self.characterRange(range, in: editor.string) != nil else { return nil }
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
            return true
        }
    }

    /// Capture only the matching, focused native buffer. Callers gate production window visibility and key status.
    @MainActor
    package static func captureReviewedEdit(in window: NSWindow, documentID: UUID) -> String? {
        guard let view = window.firstResponder as? MarkdownTextView,
              view.reviewedEditUndoManager(in: window, for: documentID) != nil else { return nil }
        return view.string
    }

    /// Menu availability only: don't read the buffer or scan the selection's bytes here.
    @MainActor
    package static func hasReviewedSelection(in window: NSWindow, documentID: UUID) -> Bool {
        focusedReviewedSelection(in: window, documentID: documentID) != nil
    }

    /// Snapshot one non-empty selection in the matching, focused native buffer.
    /// Callers gate production window visibility and key status, and revalidate before applying.
    @MainActor
    package static func captureReviewedSelection(in window: NSWindow, documentID: UUID)
        -> (source: String, range: NSRange, editor: NSTextView)? {
        guard let (view, range) = focusedReviewedSelection(in: window, documentID: documentID) else { return nil }
        let source = view.string
        guard reviewedCharacterRange(range, in: source) != nil else { return nil }
        return (source, range, view)
    }

    @MainActor
    private static func focusedReviewedSelection(in window: NSWindow, documentID: UUID) -> (MarkdownTextView, NSRange)? {
        guard let view = window.firstResponder as? MarkdownTextView,
              view.reviewedEditUndoManager(in: window, for: documentID) != nil else { return nil }
        let ranges = view.selectedRanges
        guard ranges.count == 1, let range = ranges.first?.rangeValue,
              range.location != NSNotFound, range.length > 0 else { return nil }
        return (view, range)
    }

    /// Menu availability only: confirm a single caret without reading the source buffer.
    @MainActor
    package static func hasExplicitEditCaret(in window: NSWindow, documentID: UUID) -> Bool {
        guard let view = window.firstResponder as? MarkdownTextView,
              view.reviewedEditUndoManager(in: window, for: documentID) != nil,
              let range = view.selectedRanges.first?.rangeValue else { return false }
        return range.length == 0 && range.location != NSNotFound
    }

    /// Snapshot the committed source and one native selection or caret in the focused editor.
    /// Callers gate production window visibility and key status.
    package static func captureExplicitEdit(in window: NSWindow, documentID: UUID) -> ExplicitEditTarget? {
        guard let view = window.firstResponder as? MarkdownTextView,
              view.reviewedEditUndoManager(in: window, for: documentID) != nil,
              let range = view.selectedRanges.first?.rangeValue else { return nil }
        let source = view.string
        guard characterRange(range, in: source) != nil else { return nil }
        return ExplicitEditTarget(source: source, range: range, editor: view, window: window)
    }

    /// Replace the captured range by default, or a character-aligned range containing it.
    /// The same focused editor and captured selection must still be current in either case.
    /// `selectionInReplacement` is relative to the replacement's UTF-16 start; `nil` keeps the native caret.
    /// The caller supplies the live session check; the native edit reports committed source via `onChange`.
    package static func applyExplicitEdit(
        _ target: ExplicitEditTarget, in window: NSWindow, documentID: UUID, replacement: String,
        replacementRange: NSRange? = nil, selectionInReplacement: NSRange? = nil,
        onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in },
        stillCurrent: @escaping @MainActor () -> Bool
    ) -> Bool {
        guard target.window === window, let view = window.firstResponder as? MarkdownTextView,
              view === target.editor, stillCurrent(),
              let undo = view.reviewedEditUndoManager(in: window, for: documentID),
              view.selectedRanges.first?.rangeValue == target.range,
              SourceEquality.matches(view.string, target.source),
              let pinnedRange = characterRange(target.range, in: target.source) else { return false }
        let affectedRange = replacementRange ?? target.range
        let range: Range<String.Index>
        if affectedRange == target.range {
            range = pinnedRange
        } else {
            // Compare both endpoints so a caret at the end is contained too.
            guard let extended = characterRange(affectedRange, in: target.source),
                  extended.lowerBound <= pinnedRange.lowerBound,
                  pinnedRange.upperBound <= extended.upperBound else { return false }
            range = extended
        }
        guard !target.source[range].utf8.elementsEqual(replacement.utf8) else { return false }
        let resultingSelection: NSRange?
        if let relative = selectionInReplacement {
            let length = replacement.utf16.count
            guard relative.location != NSNotFound, (0...length).contains(relative.location),
                  (0...(length - relative.location)).contains(relative.length) else { return false }
            let (location, overflow) = affectedRange.location.addingReportingOverflow(relative.location)
            guard !overflow else { return false }
            resultingSelection = NSRange(location: location, length: relative.length)
        } else {
            resultingSelection = nil
        }
        let scalars = target.source.unicodeScalars
        let parts = [scalars[..<range.lowerBound], replacement.unicodeScalars[...], scalars[range.upperBound...]]
        if let rejection = EditorSourceAdmission.rejection(inParts: parts) {
            onLimitExceeded(rejection)
            return false
        }
        if let resultingSelection {
            // A boundary in the replacement alone can disappear at either join.
            var candidate = String(target.source[..<range.lowerBound])
            candidate.append(contentsOf: replacement)
            candidate.append(contentsOf: target.source[range.upperBound...])
            guard characterRange(resultingSelection, in: candidate) != nil else { return false }
        }
        return view.performReviewedReplacement(affectedRange, with: replacement, in: window, undo: undo,
                                               source: target.source, expectedSelection: target.range,
                                               resultingSelection: resultingSelection, stillCurrent: stillCurrent)
    }

    /// Replace the exact committed source as one native edit, independently of the selection's location.
    /// The caller gates window visibility and key status and supplies the live session check. The native
    /// edit reports committed source via `onChange`; this API does not save or set the model directly.
    package static func applyWholeDocumentEdit(
        in window: NSWindow, documentID: UUID, expectedSource: String, replacement: String,
        onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in },
        stillCurrent: @escaping @MainActor () -> Bool
    ) -> Bool {
        guard let view = window.firstResponder as? MarkdownTextView, stillCurrent(),
              let undo = view.reviewedEditUndoManager(in: window, for: documentID) else { return false }
        let source = view.string
        guard SourceEquality.matches(source, expectedSource),
              !SourceEquality.matches(source, replacement) else { return false }
        if let rejection = EditorSourceAdmission.rejection(for: replacement) {
            onLimitExceeded(rejection)
            return false
        }
        // 0..<UTF-16 length covers whole characters even for an empty document.
        return view.performReviewedReplacement(NSRange(location: 0, length: source.utf16.count),
                                               with: replacement, in: window, undo: undo,
                                               source: source, stillCurrent: stillCurrent)
    }

    /// Apply a previously reviewed target without touching the model or replacing the native buffer.
    @MainActor
    package static func applyReviewedEdit(
        in window: NSWindow, documentID: UUID, expectedSource: String, selection: NSRange,
        replacement: String, resultingSource: String
    ) -> Bool {
        applyReviewedEdit(in: window, documentID: documentID, expectedSource: expectedSource,
                          selection: selection, replacement: replacement, resultingSource: resultingSource,
                          stillCurrent: { true })
    }

    @MainActor
    package static func applyReviewedEdit(
        in window: NSWindow, documentID: UUID, expectedSource: String, selection: NSRange,
        replacement: String, resultingSource: String,
        onLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in },
        stillCurrent: @escaping @MainActor () -> Bool
    ) -> Bool {
        guard let view = window.firstResponder as? MarkdownTextView,
              let undo = view.reviewedEditUndoManager(in: window, for: documentID) else { return false }
        let source = view.string
        guard SourceEquality.matches(source, expectedSource),
              !SourceEquality.matches(source, resultingSource),
              let range = reviewedCharacterRange(selection, in: source) else { return false }
        let candidate = source[..<range.lowerBound] + replacement + source[range.upperBound...]
        guard SourceEquality.matches(String(candidate), resultingSource) else { return false }
        if let rejection = EditorSourceAdmission.rejection(for: resultingSource) {
            onLimitExceeded(rejection)
            return false
        }
        return view.performReviewedReplacement(selection, with: replacement, in: window, undo: undo,
                                               source: source, stillCurrent: stillCurrent)
    }

    private static func reviewedCharacterRange(_ selection: NSRange, in source: String) -> Range<String.Index>? {
        guard selection.length > 0 else { return nil }
        return characterRange(selection, in: source)
    }

    static func characterRange(_ selection: NSRange, in source: String) -> Range<String.Index>? {
        // Check the arithmetic before bridging a UTF-16 range, then require both ends
        // to be Character boundaries (not just valid UTF-16 code unit offsets).
        let utf16 = source.utf16
        let length = utf16.count
        guard selection.location != NSNotFound, (0...length).contains(selection.location),
              (0...(length - selection.location)).contains(selection.length) else { return nil }
        let start = utf16.index(utf16.startIndex, offsetBy: selection.location)
        let end = utf16.index(start, offsetBy: selection.length)
        guard let lower = String.Index(start, within: source),
              let upper = String.Index(end, within: source) else { return nil }
        return lower..<upper
    }

    static func setActive(_ isActive: Bool, in scrollView: NSScrollView, readOnly: Bool = false) {
        (scrollView.documentView as? MarkdownTextView)?.setActive(isActive, readOnly: readOnly)
    }

    static func setFocusLayout(_ isFocusLayout: Bool, in scrollView: NSScrollView) {
        (scrollView as? EditorScrollView)?.isFocusLayout = isFocusLayout
    }

    static func setDisplayPreferences(_ options: EditorDisplayPreferences?, in view: NSScrollView) {
        guard let scroll = view as? EditorScrollView, scroll.preferences != options else { return }
        scroll.preferences = options
        scroll.applyEditorLayout()
    }

    static func setTextSize(_ textSize: CGFloat, in scrollView: NSScrollView) {
        guard let editor = scrollView as? EditorScrollView else { return }
        editor.editorFontSize = min(36, max(10, textSize))
    }

    static func waitForFocusMarkerUpdate(in scrollView: NSScrollView) async {
        await (scrollView.documentView as? MarkdownTextView)?.headingMarkers.update?.value
    }

    package static func makeScrollView(
        initialText: String, documentID: UUID? = nil, isActive: Bool = true, isReadOnly: Bool = false,
        isFocusLayout: Bool = false, textSize: CGFloat = 14,
        preferences: EditorDisplayPreferences? = nil,
        takeInitialPosition: (@MainActor () -> EditorResumePosition?)? = nil, coordinator: Coordinator?
    ) -> NSScrollView {
        let scrollView = EditorScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.editorFontSize = min(36, max(10, textSize))
        scrollView.preferences = preferences

        let textView = MarkdownTextView.make(documentID: documentID)
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isRichText = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesRuler = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.mathExpressionCompletionType = .no
        textView.writingToolsBehavior = .none

        textView.drawsBackground = false
        textView.backgroundColor = .clear
        textView.textColor = .hazakuraEditorText
        textView.insertionPointColor = .hazakuraEditorCaret
        textView.selectedTextAttributes = [
            .backgroundColor: NSColor.hazakuraEditorSelection,
            .foregroundColor: NSColor.hazakuraEditorText,
        ]
        textView.defaultParagraphStyle = EditorScrollView.bodyParagraphStyle
        textView.presentationFont = scrollView.normalFont
        textView.font = scrollView.normalFont
        textView.typingAttributes = [
            .font: scrollView.normalFont,
            .foregroundColor: NSColor.hazakuraEditorText,
            .paragraphStyle: EditorScrollView.bodyParagraphStyle,
        ]
        textView.textContainerInset = EditorScrollView.normalInset
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        let unbounded = CGFloat.greatestFiniteMagnitude
        textView.maxSize = NSSize(width: unbounded, height: unbounded)
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        textView.string = initialText
        textView.setActive(isActive, readOnly: isReadOnly)
        EditorFileDrop.registerTypes(in: textView)
        scrollView.documentView = textView
        setFocusLayout(isFocusLayout, in: scrollView)

        // Inspect the TextKit 2 properties only; accessing the legacy manager forces compatibility mode.
        guard let manager = textView.textLayoutManager, let storage = textView.textContentStorage?.textStorage else {
            preconditionFailure("The Markdown editor requires TextKit 2.")
        }
        textView.headingMarkers.installValidator(in: manager)
        storage.delegate = textView
        scrollView.applyEditorLayout()
        coordinator?.observeEdits(in: textView, storage: storage)
        if let takeInitialPosition {
            scrollView.initialSelection = textView.selectedRanges
            scrollView.takeInitialPosition = takeInitialPosition
        }
        return scrollView
    }

    @MainActor
    public final class Coordinator: NSObject {
        fileprivate var canEdit: @MainActor () -> Bool
        fileprivate var onCompositionChange: (Bool) -> Void
        fileprivate var focusesSourceReveal: Bool
        fileprivate var revealSourceSelection: @MainActor (String) -> NSRange?
        fileprivate var onEditorReady: (@MainActor (NSTextView) -> Void)?
        fileprivate var fileDropHandler = EditorFileDrop.Handler(canAccept: { true }, receive: nil)
        fileprivate var onNativeEditLimitExceeded: (EditorSourceAdmission.Rejection) -> Void = { _ in }
        fileprivate var onChange: (String) -> Void
        private weak var textView: MarkdownTextView?
        private weak var revealWindow: NSWindow?
        private var revealScheduled = false
        private var lastCommittedSource = ""
        private var isComposing = false

        init(
            canEdit: @escaping @MainActor () -> Bool = { true },
            onCompositionChange: @escaping (Bool) -> Void = { _ in },
            focusesSourceReveal: Bool = false,
            revealSourceSelection: @escaping @MainActor (String) -> NSRange? = { _ in nil },
            onChange: @escaping (String) -> Void
        ) {
            self.canEdit = canEdit
            self.onCompositionChange = onCompositionChange
            self.focusesSourceReveal = focusesSourceReveal
            self.revealSourceSelection = revealSourceSelection
            self.onChange = onChange
        }

        fileprivate func observeEdits(in textView: MarkdownTextView, storage: NSTextStorage) {
            self.textView = textView
            textView.editorCoordinator = self
            lastCommittedSource = storage.string

            // TextKit 2 undo/redo can change the storage without sending NSTextView's edit notification.
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(didProcessEditing(_:)),
                name: NSTextStorage.didProcessEditingNotification,
                object: storage
            )
            observeRevealWindow(textView.window)
        }

        fileprivate func stopObserving() {
            textView?.editorCoordinator = nil
            textView = nil
            observeRevealWindow(nil)
            NotificationCenter.default.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: nil)
        }

        fileprivate func observeRevealWindow(_ window: NSWindow?) {
            guard revealWindow !== window else { return }
            let center = NotificationCenter.default
            // Scope observation to the host window and remove it on reparenting or teardown.
            for name in [NSWindow.didEndSheetNotification, NSWindow.didBecomeKeyNotification] {
                center.removeObserver(self, name: name, object: revealWindow)
                if let window {
                    center.addObserver(self, selector: #selector(windowAvailabilityChanged(_:)), name: name, object: window)
                }
            }
            revealWindow = window
            if window != nil { scheduleSourceReveal() }
        }

        @objc private func windowAvailabilityChanged(_ notification: Notification) {
            guard let window = notification.object as? NSWindow, window === textView?.window else { return }
            scheduleSourceReveal()
        }

        func scheduleSourceReveal() {
            guard textView?.window != nil, !revealScheduled else { return }
            revealScheduled = true
            // Let SwiftUI finish updating and AppKit finish the native transition before
            // invoking a callback that may consume observable state. Read nothing stale.
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.revealScheduled = false
                self.revealSourceSelectionIfAvailable()
            }
        }

        private func revealSourceSelectionIfAvailable() {
            guard let textView, textView.canRevealSource, let window = textView.window else { return }
            if let onEditorReady {
                onEditorReady(textView)
                return
            }
            let shouldFocus = focusesSourceReveal
            if shouldFocus, (window.firstResponder as? NSTextInputClient)?.hasMarkedText() == true { return }
            let source = textView.string
            guard let range = revealSourceSelection(source), range.location >= 0, range.length >= 0 else { return }
            let utf16 = source.utf16
            let length = utf16.count
            guard range.location <= length, range.length <= length - range.location else { return }
            let start = utf16.index(utf16.startIndex, offsetBy: range.location)
            let end = utf16.index(start, offsetBy: range.length)
            guard String.Index(start, within: source) != nil, String.Index(end, within: source) != nil,
                  self.textView === textView, textView.canRevealSource,
                  SourceEquality.matches(textView.string, source) else { return }
            // Tab activation can occur while the reader sheet still holds focus.
            // A confirmed source reveal is an explicit request to return to this editor.
            if shouldFocus, window.firstResponder !== textView {
                guard window.makeFirstResponder(textView), window.firstResponder === textView,
                      self.textView === textView, textView.window === window, textView.canRevealSource,
                      SourceEquality.matches(textView.string, source) else { return }
            }
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
        }

        fileprivate func didFinishTextInput() {
            guard let textView, textView.window != nil else { return }
            let hasMarkedText = textView.hasMarkedText()
            if hasMarkedText == false { publishSource(textView.string) }
            guard isComposing != hasMarkedText, self.textView?.window != nil else { return }
            isComposing = hasMarkedText
            onCompositionChange(hasMarkedText)
            if !hasMarkedText { scheduleSourceReveal() }
        }

        @objc private func didProcessEditing(_ notification: Notification) {
            guard let textView, textView.window != nil, !textView.isProcessingEdit,
                  isComposing == false, textView.hasMarkedText() == false,
                  let storage = notification.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            publishSource(storage.string)
        }

        private func publishSource(_ source: String) {
            guard !SourceEquality.matches(source, lastCommittedSource) else { return }
            lastCommittedSource = source
            onChange(source)
        }
    }
}
