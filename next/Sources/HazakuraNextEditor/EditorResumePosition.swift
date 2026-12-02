import AppKit
import HazakuraNextCore

/// A single native selection and, where available, a source-relative viewport anchor.
/// These values describe presentation only; no document text is encoded.
package struct EditorResumePosition: Codable, Sendable {
    struct Viewport: Codable, Sendable {
        let offset: Int
        let fraction: Double
    }

    private let location: Int
    private let length: Int
    private let topInsetFraction: Double?
    private let viewport: Viewport?

    package var selection: NSRange { NSRange(location: location, length: length) }

    @MainActor
    static func capture(in editor: NSTextView, source: String) -> Self? {
        guard editor.selectedRanges.count == 1, SourceEquality.matches(editor.string, source) else { return nil }
        let selection = editor.selectedRange()
        guard isCharacterRange(selection, in: source), let scroll = editor.enclosingScrollView else { return nil }
        let top = scroll.documentVisibleRect.minY
        let inset = max(1, editor.textContainerOrigin.y - editor.bounds.minY)
        let distanceFromTop = top - editor.bounds.minY
        let topInsetFraction = distanceFromTop <= inset ? Double(max(0, distanceFromTop / inset)) : nil
        return Self(location: selection.location, length: selection.length, topInsetFraction: topInsetFraction,
                    viewport: topInsetFraction == nil ? captureViewport(in: editor, top: top) : nil)
    }

    @MainActor
    private static func captureViewport(in editor: NSTextView, top: CGFloat) -> Viewport? {
        guard let layout = editor.textLayoutManager, let manager = layout.textContentManager else { return nil }
        let y = top - editor.textContainerOrigin.y
        let x = editor.textContainer?.lineFragmentPadding ?? 0
        guard let fragment = layout.textLayoutFragment(for: CGPoint(x: x, y: y)) else { return nil }
        let frame = fragment.layoutFragmentFrame
        guard frame.height.isFinite, frame.height > 0, y >= frame.minY, y < frame.maxY else { return nil }
        let offset = manager.offset(from: layout.documentRange.location, to: fragment.rangeInElement.location)
        guard offset >= 0 else { return nil }
        return Viewport(offset: offset, fraction: (y - frame.minY) / frame.height)
    }

    @MainActor
    func apply(to editor: NSTextView, in scroll: NSScrollView) {
        let source = editor.string
        guard Self.isCharacterRange(selection, in: source) else { return }
        editor.setSelectedRange(selection)
        if let topInsetFraction, topInsetFraction.isFinite, (0...1).contains(topInsetFraction) {
            let inset = max(1, editor.textContainerOrigin.y - editor.bounds.minY)
            Self.scroll(to: editor.bounds.minY + inset * topInsetFraction, in: editor, scroll: scroll)
            return
        }
        guard let viewport, viewport.fraction.isFinite, (0..<1).contains(viewport.fraction),
              viewport.offset >= 0, viewport.offset < source.utf16.count,
              let layout = editor.textLayoutManager, let manager = layout.textContentManager,
              let start = manager.location(layout.documentRange.location, offsetBy: viewport.offset),
              let end = manager.location(start, offsetBy: 1),
              let range = NSTextRange(location: start, end: end) else {
            editor.scrollRangeToVisible(selection)
            return
        }
        // Lay out just the stored anchor, not the entire document. A fragment-relative
        // offset survives changes to the window width or editor text size.
        layout.ensureLayout(for: range)
        guard let fragment = layout.textLayoutFragment(for: start) else {
            editor.scrollRangeToVisible(selection)
            return
        }
        let frame = fragment.layoutFragmentFrame
        guard frame.minY.isFinite, frame.height.isFinite, frame.height > 0 else {
            editor.scrollRangeToVisible(selection)
            return
        }
        let top = frame.minY + frame.height * viewport.fraction + editor.textContainerOrigin.y
        Self.scroll(to: top, in: editor, scroll: scroll)
    }

    @MainActor
    private static func scroll(to top: CGFloat, in editor: NSTextView, scroll: NSScrollView) {
        let clip = scroll.contentView
        let point = editor.convert(NSPoint(x: editor.bounds.minX, y: top), to: clip)
        var proposed = clip.bounds
        proposed.origin.y = point.y
        clip.scroll(to: clip.constrainBoundsRect(proposed).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private static func isCharacterRange(_ range: NSRange, in source: String) -> Bool {
        let utf16 = source.utf16
        guard range.location >= 0, range.length >= 0,
              let start = utf16.index(utf16.startIndex, offsetBy: range.location, limitedBy: utf16.endIndex),
              let end = utf16.index(start, offsetBy: range.length, limitedBy: utf16.endIndex) else { return false }
        return String.Index(start, within: source) != nil && String.Index(end, within: source) != nil
    }
}
