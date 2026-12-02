import AppKit
import HazakuraNextCore
import HazakuraNextEditor

/// AppKit proxy for the workspace's mounted-editor ZStack, not a SwiftUI tab action.
@MainActor
final class TextKitTabTrial {
    private static let size = NSSize(width: 900, height: 560)

    private let window: NSWindow
    private let stack: NSView
    private var tabs: [Tab] = []
    private var activeIndex: Int?

    private struct Tab {
        let file: SelectedTextFile
        let scroll: NSScrollView
        let editor: NSTextView
        let layout: NSTextLayoutManager
        let selection: NSRange
        let position: NSPoint
    }

    init() {
        _ = NSApplication.shared
        let frame = NSRect(origin: .zero, size: Self.size)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: true)
        stack = NSView(frame: frame)
        window.contentView = stack
    }

    func open(_ file: SelectedTextFile) throws -> Double {
        guard !tabs.contains(where: { $0.file.identity == file.identity }) else { throw TabProbeCommand.Failure.retention }
        let start = ContinuousClock.now
        let scroll = TextKitEditor.makeScrollView(initialText: file.source, coordinator: nil)
        scroll.scrollerStyle = .overlay
        scroll.frame = stack.bounds
        if let activeIndex { tabs[activeIndex].scroll.isHidden = true }
        stack.addSubview(scroll)
        scroll.layoutSubtreeIfNeeded()
        guard let editor = scroll.documentView as? NSTextView, let layout = editor.textLayoutManager else {
            throw TabProbeCommand.Failure.createInitialViewport
        }
        let viewport = layout.textViewportLayoutController
        viewport.layoutViewport()
        let elapsed = TabProbeCommand.milliseconds(since: start)
        guard !window.isVisible, scroll.window === window,
              abs(scroll.contentView.bounds.width - Self.size.width) < 1,
              let range = viewport.viewportRange, !range.isEmpty,
              range.location.compare(layout.documentRange.location) == .orderedSame else {
            throw TabProbeCommand.Failure.createInitialViewport
        }

        // Seed position outside the timer: each editor gets a different selection and
        // a different nonzero viewport origin. Revealing it must not reapply either.
        let selection = NSRange(location: tabs.count, length: 1)
        editor.setSelectedRange(selection)
        let clip = scroll.contentView
        let initial = clip.bounds.origin
        var target = clip.bounds
        target.origin.y += CGFloat(80 + tabs.count * 24)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scroll.reflectScrolledClipView(clip)
        viewport.layoutViewport()
        let position = clip.bounds.origin
        guard position.y > initial.y, abs(position.y - target.origin.y) <= 1,
              editor.selectedRange() == selection, let range = viewport.viewportRange, !range.isEmpty else {
            throw TabProbeCommand.Failure.seedPosition
        }
        activeIndex = tabs.count
        tabs.append(Tab(file: file, scroll: scroll, editor: editor, layout: layout, selection: selection, position: position))
        return elapsed
    }

    func reveal(_ index: Int) throws -> Double {
        let tab = tabs[index]
        guard let activeIndex, index != activeIndex, tab.scroll.isHidden, tab.scroll.superview === stack else {
            throw TabProbeCommand.Failure.switchExisting
        }
        let start = ContinuousClock.now
        tabs[activeIndex].scroll.isHidden = true
        tab.scroll.isHidden = false
        tab.scroll.layoutSubtreeIfNeeded()
        let viewport = tab.layout.textViewportLayoutController
        viewport.layoutViewport()
        let elapsed = TabProbeCommand.milliseconds(since: start)
        let position = tab.scroll.contentView.bounds.origin
        guard !window.isVisible, !tab.scroll.isHidden, tab.scroll.window === window,
              tab.scroll.documentView === tab.editor, tab.editor.textLayoutManager === tab.layout,
              tab.editor.selectedRange() == tab.selection,
              abs(position.x - tab.position.x) <= 0.5, abs(position.y - tab.position.y) <= 0.5,
              let range = viewport.viewportRange, !range.isEmpty else { throw TabProbeCommand.Failure.switchExisting }
        self.activeIndex = index
        return elapsed
    }

    func retention(verifiedSwitches: Int) throws -> TabProbeCommand.Retention {
        guard !window.isVisible, stack.subviews.count == tabs.count,
              tabs.allSatisfy({ $0.scroll.superview === stack && $0.scroll.window === window &&
                  $0.scroll.documentView === $0.editor && $0.editor.textLayoutManager === $0.layout }) else {
            throw TabProbeCommand.Failure.retention
        }
        return .init(snapshots: tabs.count, mountedEditors: stack.subviews.count,
                     inactiveEditors: tabs.count(where: { $0.scroll.isHidden }), verifiedSwitches: verifiedSwitches)
    }
}
