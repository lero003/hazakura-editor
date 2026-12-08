import AppKit
import HazakuraNextCore

/// Presents verified headings and simple quote markers without modifying the Markdown characters.
@MainActor
final class FocusHeadingMarkers {
    private static let ownedMarker = NSAttributedString.Key("HazakuraNext.FocusHeadingMarker")
    private var enabled = false
    private var needsProjection = true
    private var needsCleanup = false
    private var markers: [(offsets: NSRange, range: NSTextRange)] = []
    // The plain-text storage otherwise uses the uniform editor font. Match our
    // distinct font in the current storage rather than retaining pre-edit offsets.
    private var appliedBodyFont: NSFont?
    var hasBodyFont: Bool { appliedBodyFont != nil }
    private(set) var update: Task<Void, Never>?

    func installValidator(in manager: NSTextLayoutManager) {
        guard manager.renderingAttributesValidator == nil else { return }
        manager.renderingAttributesValidator = { [weak self] manager, fragment in
            self?.validateRendering(in: fragment, manager: manager)
        }
    }

    func configure(in view: MarkdownTextView, enabled: Bool) {
        if self.enabled != enabled {
            self.enabled = enabled
            invalidate(in: view)
        } else if !enabled {
            clearBodyFont(in: view)
        }
        schedule(in: view)
    }

    func invalidate(in view: MarkdownTextView) {
        discardProjection()
        clearOwnedColor(in: view)
        clearBodyFont(in: view)
    }

    func sourceWillProcess(in view: MarkdownTextView) {
        // Storage has changed but TextKit has not processed the new coordinates yet.
        discardProjection()
        schedule(in: view)
    }

    private func discardProjection() {
        update?.cancel()
        update = nil
        needsProjection = true
        if !markers.isEmpty { needsCleanup = true }
        markers = []
    }

    private func clearOwnedColor(in view: NSTextView) {
        guard needsCleanup else { return }
        needsCleanup = false
        guard let manager = view.textLayoutManager else { return }
        var owned: [(range: NSTextRange, hasMarkerColor: Bool)] = []
        manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attributes, range in
            if attributes[Self.ownedMarker] as? Bool == true {
                owned.append((range, attributes[.foregroundColor] as? NSColor == .secondaryLabelColor))
            }
            return true
        }
        // Use the manager's current ranges, not the coordinates of the retired source.
        for item in owned {
            if item.hasMarkerColor { manager.removeRenderingAttribute(.foregroundColor, for: item.range) }
            manager.removeRenderingAttribute(Self.ownedMarker, for: item.range)
        }
        if !owned.isEmpty { view.needsDisplay = true }
    }

    func clearBodyFont(in view: MarkdownTextView) {
        guard let appliedBodyFont, !view.isChangingHeadingFont, !view.hasMarkedText(), let baseFont = view.presentationFont,
              let storage = view.textContentStorage?.textStorage else { return }
        var ranges: [NSRange] = []
        storage.enumerateAttribute(.font, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value as? NSFont == appliedBodyFont { ranges.append(range) }
        }
        if !ranges.isEmpty {
            guard view.updateHeadingFontAttributes({ storage in
                for range in ranges { storage.addAttribute(.font, value: baseFont, range: range) }
            }) else { return }
        }
        if view.typingAttributes[.font] as? NSFont == appliedBodyFont {
            view.typingAttributes[.font] = baseFont
        }
        self.appliedBodyFont = nil
    }

    private func applyBodyFont(_ blocks: [MarkdownPreview.Block], in view: MarkdownTextView) {
        guard appliedBodyFont == nil, let baseFont = view.presentationFont else { return }
        let ranges = blocks.compactMap { $0.headingLocation?.plainBodyRange }
        guard !ranges.isEmpty else { return }
        let font = NSFont.systemFont(ofSize: baseFont.pointSize + 4, weight: .semibold)
        // Attribute notifications can synchronously retire the current display.
        appliedBodyFont = font
        if !view.updateHeadingFontAttributes({ storage in
            for range in ranges { storage.addAttribute(.font, value: font, range: range) }
        }) { appliedBodyFont = nil }
    }

    func schedule(in view: MarkdownTextView) {
        guard enabled, needsProjection, update == nil, !view.hasMarkedText() else { return }
        update = Task { [weak self, weak view] in
            defer { if !Task.isCancelled { self?.update = nil } }
            // Enter after storage processing. Then coalesce input before starting a parse.
            guard !Task.isCancelled else { return }
            if let view, !view.isProcessingEdit {
                self?.clearOwnedColor(in: view)
                self?.clearBodyFont(in: view)
            }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard !Task.isCancelled else { return }
            guard view?.window != nil, view?.hasMarkedText() == false, let source = view?.string else { return }
            let result = try? await MarkdownPreview.render(source, includesQuoteMarkers: true)
            guard !Task.isCancelled, let self else { return }
            guard enabled, let view, view.window != nil, !view.isProcessingEdit, !view.hasMarkedText(),
                  SourceEquality.matches(view.string, source) else { return }
            needsProjection = false
            guard case let .rendered(blocks) = result, let manager = view.textLayoutManager else { return }
            applyBodyFont(blocks, in: view)
            guard !Task.isCancelled, enabled, view.window != nil, !view.hasMarkedText(),
                  SourceEquality.matches(view.string, source) else {
                clearBodyFont(in: view)
                return
            }
            let origin = manager.documentRange.location
            let syntaxRanges = blocks.flatMap { block in
                if let quote = block.quoteMarkerRange { return [quote] }
                return block.headingLocation?.markerRanges ?? []
            }.sorted { $0.location < $1.location }
            markers = syntaxRanges.compactMap { marker in
                guard let start = manager.location(origin, offsetBy: marker.location),
                      let end = manager.location(start, offsetBy: marker.length),
                      let range = NSTextRange(location: start, end: end) else { return nil }
                return (marker, range)
            }
            // A snapshot can arrive after its fragments have already been drawn.
            for marker in markers { applyColor(to: marker.range, manager: manager) }
            if !markers.isEmpty { view.needsDisplay = true }
        }
    }

    private func validateRendering(in fragment: NSTextLayoutFragment, manager: NSTextLayoutManager) {
        guard !markers.isEmpty else { return }
        let fragmentRange = fragment.rangeInElement
        let origin = manager.documentRange.location
        let lower = manager.offset(from: origin, to: fragmentRange.location)
        let upper = manager.offset(from: origin, to: fragmentRange.endLocation)
        guard lower >= 0, upper > lower else { return }
        // Verified heading lines are in source order; look up only the overlapping markers.
        var first = 0
        var last = markers.count
        while first < last {
            let middle = (first + last) / 2
            if markers[middle].offsets.upperBound <= lower { first = middle + 1 } else { last = middle }
        }
        for index in first..<markers.count {
            let marker = markers[index]
            if marker.offsets.location >= upper { break }
            if let intersection = fragmentRange.intersection(marker.range), !intersection.isEmpty {
                applyColor(to: intersection, manager: manager)
            }
        }
    }

    private func applyColor(to range: NSTextRange, manager: NSTextLayoutManager) {
        // Outside IME this is the editor's only foreground-color rendering override.
        // Tag it so cleanup can follow TextKit's own ranges after unanticipated edits.
        manager.addRenderingAttribute(Self.ownedMarker, value: true, for: range)
        manager.addRenderingAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, for: range)
    }
}
