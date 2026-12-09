import AppKit
import HazakuraNextCore

/// Applies lightweight, font-invariant Markdown syntax highlighting via TextKit 2
/// `renderingAttributes` so source bytes, Undo history, and IME composition stay untouched.
@MainActor
final class FocusHeadingMarkers {
    private static let ownedMarker = NSAttributedString.Key("HazakuraNext.FocusHeadingMarker")

    enum HighlightRole: Sendable {
        case muted
        case accent
        case code

        func color(accent: NSColor, muted: NSColor, code: NSColor) -> NSColor {
            switch self {
            case .muted: return muted
            case .accent: return accent
            case .code: return code
            }
        }
    }

    struct HighlightSpec: Sendable, Equatable {
        let offsets: NSRange
        let role: HighlightRole
    }

    private struct StyledRange {
        let offsets: NSRange
        let role: HighlightRole
        let range: NSTextRange
    }

    nonisolated private static let maximumHighlightUTF16Length = 512 * 1_024

    private var enabled = false
    private var needsProjection = true
    private var needsCleanup = false
    private var markers: [StyledRange] = []
    private var accentColor: NSColor = .controlAccentColor
    private var mutedColor: NSColor = .secondaryLabelColor
    private var codeColor: NSColor = .systemBrown
    private(set) var update: Task<Void, Never>?

    var hasStyledMarkers: Bool { !markers.isEmpty }

    func installValidator(in manager: NSTextLayoutManager) {
        guard manager.renderingAttributesValidator == nil else { return }
        manager.renderingAttributesValidator = { [weak self] manager, fragment in
            self?.validateRendering(in: fragment, manager: manager)
        }
    }

    func configure(
        in view: MarkdownTextView,
        enabled: Bool,
        accentColor: NSColor? = nil,
        mutedColor: NSColor? = nil,
        codeColor: NSColor? = nil
    ) {
        let nextAccent = accentColor ?? .controlAccentColor
        let nextMuted = mutedColor ?? .secondaryLabelColor
        let nextCode = codeColor ?? .systemBrown
        let colorsChanged = self.accentColor != nextAccent
            || self.mutedColor != nextMuted
            || self.codeColor != nextCode
        self.accentColor = nextAccent
        self.mutedColor = nextMuted
        self.codeColor = nextCode

        if self.enabled != enabled || colorsChanged {
            self.enabled = enabled
            invalidate(in: view)
        }
        schedule(in: view, debounce: false)
    }

    func invalidate(in view: MarkdownTextView) {
        discardProjection()
        clearOwnedColor(in: view)
    }

    func sourceWillProcess(in view: MarkdownTextView) {
        // Storage has changed but TextKit has not processed the new coordinates yet.
        discardProjection()
        schedule(in: view, debounce: true)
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
        var owned: [NSTextRange] = []
        manager.enumerateRenderingAttributes(from: manager.documentRange.location, reverse: false) { _, attributes, range in
            if attributes[Self.ownedMarker] as? Bool == true {
                owned.append(range)
            }
            return true
        }
        // Use the manager's current ranges, not the coordinates of the retired source.
        for range in owned {
            manager.removeRenderingAttribute(.foregroundColor, for: range)
            manager.removeRenderingAttribute(Self.ownedMarker, for: range)
        }
        if !owned.isEmpty { Self.requestRedraw(in: view) }
    }

    func schedule(in view: MarkdownTextView, debounce: Bool = true) {
        guard enabled, needsProjection, update == nil, !view.hasMarkedText() else { return }
        update = Task { [weak self, weak view] in
            defer { if !Task.isCancelled { self?.update = nil } }
            // Enter after storage processing. Then coalesce input before starting a parse.
            guard !Task.isCancelled else { return }
            if let view, !view.isProcessingEdit {
                self?.clearOwnedColor(in: view)
            }
            if debounce {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            guard view?.window != nil, view?.hasMarkedText() == false, let source = view?.string else { return }
            let result = try? await MarkdownPreview.render(source, includesQuoteMarkers: true)
            guard !Task.isCancelled else { return }
            let blocks: [MarkdownPreview.Block]
            if case let .rendered(renderedBlocks) = result {
                blocks = renderedBlocks
            } else {
                blocks = []
            }
            let specs: [HighlightSpec]
            do {
                specs = try await Self.computeHighlightSpecs(source: source, blocks: blocks)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            guard enabled, let view, view.window != nil, !view.isProcessingEdit, !view.hasMarkedText(),
                  SourceEquality.matches(view.string, source) else { return }
            needsProjection = false
            guard let manager = view.textLayoutManager else { return }
            guard !Task.isCancelled, enabled, view.window != nil, !view.hasMarkedText(),
                  SourceEquality.matches(view.string, source) else { return }

            let origin = manager.documentRange.location
            markers = specs.compactMap { spec in
                guard spec.offsets.length > 0,
                      let start = manager.location(origin, offsetBy: spec.offsets.location),
                      let end = manager.location(start, offsetBy: spec.offsets.length),
                      let range = NSTextRange(location: start, end: end) else { return nil }
                return StyledRange(offsets: spec.offsets, role: spec.role, range: range)
            }
            // A snapshot can arrive after TextKit 2 has already drawn and cached its
            // fragment subviews (_NSTextViewportElementView). Mark the subtree dirty
            // so visible fragments redraw immediately without waiting for caret focus.
            for marker in markers {
                applyColor(marker.role, to: marker.range, manager: manager)
            }
            if !markers.isEmpty { Self.requestRedraw(in: view) }
        }
    }

    /// Marks the text view, its TextKit 2 fragment subviews, and their backing content
    /// sublayers dirty so rendering attribute changes paint immediately without waiting
    /// for caret focus or fragment re-layout.
    static func requestRedraw(in view: NSView) {
        view.needsDisplay = true
        if let layer = view.layer {
            markLayerTreeNeedsDisplay(layer)
        }
        for subview in view.subviews {
            requestRedraw(in: subview)
        }
    }

    private static func markLayerTreeNeedsDisplay(_ layer: CALayer) {
        layer.setNeedsDisplay()
        for sublayer in layer.sublayers ?? [] {
            markLayerTreeNeedsDisplay(sublayer)
        }
    }

    private func validateRendering(in fragment: NSTextLayoutFragment, manager: NSTextLayoutManager) {
        guard !markers.isEmpty else { return }
        let fragmentRange = fragment.rangeInElement
        let origin = manager.documentRange.location
        let lower = manager.offset(from: origin, to: fragmentRange.location)
        let upper = manager.offset(from: origin, to: fragmentRange.endLocation)
        guard lower >= 0, upper > lower else { return }
        // Highlight specs are sorted and non-overlapping in UTF-16 source order.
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
                applyColor(marker.role, to: intersection, manager: manager)
            }
        }
    }

    private func applyColor(_ role: HighlightRole, to range: NSTextRange, manager: NSTextLayoutManager) {
        // Tag every rendering override so cleanup removes only attributes owned by this highlighter.
        manager.addRenderingAttribute(Self.ownedMarker, value: true, for: range)
        manager.addRenderingAttribute(
            .foregroundColor,
            value: role.color(accent: accentColor, muted: mutedColor, code: codeColor),
            for: range
        )
    }

    // MARK: - Pure UTF-16 Highlight Extraction

    @concurrent
    nonisolated static func computeHighlightSpecs(
        source: String,
        blocks: [MarkdownPreview.Block]
    ) async throws -> [HighlightSpec] {
        try Task.checkCancellation()
        return try collectHighlightSpecs(source: source, blocks: blocks)
    }

    nonisolated static func collectHighlightSpecs(
        source: String,
        blocks: [MarkdownPreview.Block]
    ) throws -> [HighlightSpec] {
        var collected: [HighlightSpec] = []
        var excludedForInlineScan: [NSRange] = []

        for block in blocks {
            if let quote = block.quoteMarkerRange, quote.length > 0 {
                collected.append(HighlightSpec(offsets: quote, role: .muted))
            }
            if let heading = block.headingLocation {
                for marker in heading.markerRanges where marker.length > 0 {
                    collected.append(HighlightSpec(offsets: marker, role: .muted))
                }
                if let body = heading.plainBodyRange, body.length > 0 {
                    collected.append(HighlightSpec(offsets: body, role: .accent))
                }
            }
        }

        let ns = source as NSString
        let totalLength = min(ns.length, maximumHighlightUTF16Length)
        var offset = 0
        var openFenceChar: unichar = 0
        var openFenceLength = 0
        var lineCount = 0

        while offset < totalLength {
            lineCount += 1
            if lineCount.isMultiple(of: 256) { try Task.checkCancellation() }
            var lineStart = 0
            var lineEnd = 0
            var contentEnd = 0
            ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let clampedContentEnd = min(contentEnd, totalLength)
            let lineRange = NSRange(location: lineStart, length: max(0, clampedContentEnd - lineStart))
            offset = max(lineEnd, offset + 1)
            guard lineRange.length > 0 else { continue }

            let lineText = ns.substring(with: lineRange)
            if openFenceChar != 0 {
                excludedForInlineScan.append(lineRange)
                collected.append(HighlightSpec(offsets: lineRange, role: .code))
                if let close = fenceDelimiter(in: lineText),
                   close.char == openFenceChar,
                   close.count >= openFenceLength,
                   close.isClosingCandidate {
                    openFenceChar = 0
                    openFenceLength = 0
                }
                continue
            }

            if let open = fenceDelimiter(in: lineText) {
                openFenceChar = open.char
                openFenceLength = open.count
                excludedForInlineScan.append(lineRange)
                collected.append(HighlightSpec(offsets: lineRange, role: .code))
                continue
            }

            if let listMarker = listMarkerUTF16Range(in: lineText, lineLocation: lineRange.location) {
                collected.append(HighlightSpec(offsets: listMarker, role: .accent))
            }
        }

        // Scan single-line inline code and Markdown links outside fenced code blocks in linear time.
        let inlineRanges = try scanInlineSyntax(in: ns, totalLength: totalLength, excludedLineRanges: excludedForInlineScan)
        collected.append(contentsOf: inlineRanges)

        return normalizeNonOverlapping(collected)
    }

    private struct FenceDelimiter {
        let char: unichar
        let count: Int
        let isClosingCandidate: Bool
    }

    nonisolated private static func fenceDelimiter(in line: String) -> FenceDelimiter? {
        let ns = line as NSString
        var index = 0
        var leadingSpaces = 0
        while index < ns.length, ns.character(at: index) == 32, leadingSpaces < 4 {
            leadingSpaces += 1
            index += 1
        }
        guard leadingSpaces <= 3, index < ns.length else { return nil }
        let ch = ns.character(at: index)
        guard ch == 96 || ch == 126 else { return nil } // '`' or '~'
        var count = 0
        while index + count < ns.length, ns.character(at: index + count) == ch {
            count += 1
        }
        guard count >= 3 else { return nil }
        let restStart = index + count
        var restHasNonSpace = false
        var restHasBacktick = false
        for i in restStart..<ns.length {
            let c = ns.character(at: i)
            if c == 96 { restHasBacktick = true }
            if c != 32 && c != 9 { restHasNonSpace = true }
        }
        if ch == 96 && restHasBacktick { return nil }
        return FenceDelimiter(char: ch, count: count, isClosingCandidate: !restHasNonSpace)
    }

    nonisolated private static func listMarkerUTF16Range(in line: String, lineLocation: Int) -> NSRange? {
        let ns = line as NSString
        var index = 0
        while index < ns.length {
            let ch = ns.character(at: index)
            if ch == 32 || ch == 9 || ch == 62 { // ' ', '\t', '>'
                index += 1
            } else {
                break
            }
        }
        guard index < ns.length else { return nil }
        let markerStart = index
        let first = ns.character(at: index)
        var markerEnd: Int?
        if (first == 45 || first == 42 || first == 43), index + 1 < ns.length { // '-', '*', '+'
            let next = ns.character(at: index + 1)
            if next == 32 || next == 9 {
                markerEnd = index + 1
                // Include optional task checkbox `- [ ]` / `- [x]`
                let afterSpace = index + 2
                if afterSpace + 2 < ns.length,
                   ns.character(at: afterSpace) == 91, // '['
                   ns.character(at: afterSpace + 2) == 93 { // ']'
                    let stateChar = ns.character(at: afterSpace + 1)
                    if stateChar == 32 || stateChar == 120 || stateChar == 88 {
                        if afterSpace + 3 == ns.length || ns.character(at: afterSpace + 3) == 32 || ns.character(at: afterSpace + 3) == 9 {
                            markerEnd = afterSpace + 3
                        }
                    }
                }
            }
        } else if first >= 48 && first <= 57 { // '0'...'9'
            var digits = 0
            while index + digits < ns.length {
                let d = ns.character(at: index + digits)
                guard d >= 48 && d <= 57, digits < 9 else { break }
                digits += 1
            }
            let delimIndex = index + digits
            if digits > 0, delimIndex + 1 < ns.length {
                let delim = ns.character(at: delimIndex)
                let after = ns.character(at: delimIndex + 1)
                if (delim == 46 || delim == 41), (after == 32 || after == 9) { // '.' or ')'
                    markerEnd = delimIndex + 1
                }
            }
        }
        guard let markerEnd, markerEnd > markerStart else { return nil }
        return NSRange(location: lineLocation + markerStart, length: markerEnd - markerStart)
    }

    nonisolated private static func scanInlineSyntax(
        in ns: NSString,
        totalLength: Int,
        excludedLineRanges: [NSRange]
    ) throws -> [HighlightSpec] {
        var result: [HighlightSpec] = []
        var excludedIndex = 0
        var offset = 0
        var lineCount = 0

        while offset < totalLength {
            lineCount += 1
            if lineCount.isMultiple(of: 256) { try Task.checkCancellation() }
            var lineStart = 0
            var lineEnd = 0
            var contentEnd = 0
            ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            let clampedContentEnd = min(contentEnd, totalLength)
            let lineRange = NSRange(location: lineStart, length: max(0, clampedContentEnd - lineStart))
            offset = max(lineEnd, offset + 1)
            while excludedIndex < excludedLineRanges.count,
                  excludedLineRanges[excludedIndex].upperBound <= lineRange.location {
                excludedIndex += 1
            }
            if excludedIndex < excludedLineRanges.count,
               NSIntersectionRange(excludedLineRanges[excludedIndex], lineRange).length > 0 {
                continue
            }
            guard lineRange.length >= 2 else { continue }

            var cursor = lineRange.location
            let limit = lineRange.upperBound
            var backtickRunsByLength: [Int: [Int]]?
            var backtickCursorByLength: [Int: Int] = [:]
            var noClosingBracket = false
            var noClosingParen = false
            var parenSearchBudget = lineRange.length * 2

            while cursor < limit {
                let ch = ns.character(at: cursor)
                if ch == 92, cursor + 1 < limit { // backslash escape
                    cursor += 2
                    continue
                }
                if ch == 96 { // inline code `...`
                    var tickCount = 0
                    while cursor + tickCount < limit, ns.character(at: cursor + tickCount) == 96 {
                        tickCount += 1
                    }
                    if backtickRunsByLength == nil {
                        backtickRunsByLength = indexBacktickRuns(in: ns, range: NSRange(location: cursor, length: limit - cursor))
                    }
                    if let positions = backtickRunsByLength?[tickCount] {
                        var idx = backtickCursorByLength[tickCount] ?? 0
                        while idx < positions.count, positions[idx] <= cursor {
                            idx += 1
                        }
                        backtickCursorByLength[tickCount] = idx
                        if idx < positions.count {
                            let closeStart = positions[idx]
                            let closingRange = NSRange(location: cursor, length: (closeStart + tickCount) - cursor)
                            result.append(HighlightSpec(offsets: closingRange, role: .code))
                            backtickCursorByLength[tickCount] = idx + 1
                            cursor = closingRange.upperBound
                            continue
                        }
                    }
                    cursor += tickCount
                    continue
                }

                // Inline Markdown link / image: [label](url) / ![alt](url) -> mute delimiters and `(url)`
                if ch == 91, !noClosingBracket, !noClosingParen { // '['
                    var closeBracket = cursor + 1
                    var foundClose = false
                    var redirectedTo: Int?
                    while closeBracket < limit {
                        let inner = ns.character(at: closeBracket)
                        if inner == 92 { closeBracket += 2; continue }
                        if inner == 96 || inner == 91 { // '`' or nested '['
                            redirectedTo = closeBracket
                            break
                        }
                        if inner == 10 || inner == 13 { break }
                        if inner == 93 { foundClose = true; break } // ']'
                        closeBracket += 1
                    }
                    if let redirectedTo {
                        cursor = redirectedTo
                        continue
                    }
                    if !foundClose {
                        // Neither '`', '[', nor ']' appeared before end of line.
                        noClosingBracket = true
                        cursor = limit
                        break
                    }
                    guard closeBracket + 1 < limit, ns.character(at: closeBracket + 1) == 40 else { // '('
                        // No '`' or '[' appeared inside cursor+1..<closeBracket either.
                        cursor = closeBracket + 1
                        continue
                    }
                    var closeParen = closeBracket + 2
                    var depth = 1
                    var sawAnyCloseParen = false
                    while closeParen < limit, depth > 0, parenSearchBudget > 0 {
                        parenSearchBudget -= 1
                        let c = ns.character(at: closeParen)
                        if c == 92 { closeParen += 2; continue }
                        if c == 40 { depth += 1 }
                        else if c == 41 {
                            sawAnyCloseParen = true
                            depth -= 1
                            if depth == 0 { break }
                        }
                        closeParen += 1
                    }
                    if depth == 0, closeParen < limit {
                        let hasImageBang = cursor > lineRange.location
                            && ns.character(at: cursor - 1) == 33 // '!'
                            && !isEscaped(at: cursor - 1, in: ns, lineStart: lineRange.location)
                        let openRange = hasImageBang
                            ? NSRange(location: cursor - 1, length: 2)
                            : NSRange(location: cursor, length: 1)
                        result.append(HighlightSpec(offsets: openRange, role: .muted))
                        let urlRangeLength = closeParen - closeBracket + 1
                        result.append(HighlightSpec(offsets: NSRange(location: closeBracket, length: urlRangeLength), role: .muted))
                        cursor = closeParen + 1
                        continue
                    }
                    if !sawAnyCloseParen || parenSearchBudget == 0 {
                        noClosingParen = true
                    }
                    cursor = closeBracket + 2
                    continue
                }
                cursor += 1
            }
        }
        return result
    }

    nonisolated private static func isEscaped(at index: Int, in ns: NSString, lineStart: Int) -> Bool {
        var backslashes = 0
        var cursor = index - 1
        while cursor >= lineStart, ns.character(at: cursor) == 92 {
            backslashes += 1
            cursor -= 1
        }
        return backslashes % 2 == 1
    }

    nonisolated private static func indexBacktickRuns(in ns: NSString, range: NSRange) -> [Int: [Int]] {
        var runs: [Int: [Int]] = [:]
        var cursor = range.location
        let limit = range.upperBound
        while cursor < limit {
            let ch = ns.character(at: cursor)
            if ch == 96 {
                var count = 0
                while cursor + count < limit, ns.character(at: cursor + count) == 96 {
                    count += 1
                }
                runs[count, default: []].append(cursor)
                cursor += count
            } else {
                cursor += 1
            }
        }
        return runs
    }

    nonisolated private static func normalizeNonOverlapping(
        _ items: [HighlightSpec]
    ) -> [HighlightSpec] {
        let sorted = items
            .filter { $0.offsets.length > 0 }
            .sorted {
                if $0.offsets.location != $1.offsets.location {
                    return $0.offsets.location < $1.offsets.location
                }
                return $0.offsets.length > $1.offsets.length
            }
        var nonOverlapping: [HighlightSpec] = []
        nonOverlapping.reserveCapacity(sorted.count)
        var maxUpperBound = 0
        for item in sorted {
            if item.offsets.location >= maxUpperBound {
                nonOverlapping.append(item)
                maxUpperBound = item.offsets.upperBound
            }
        }
        return nonOverlapping
    }
}
