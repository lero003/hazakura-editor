import Foundation

/// Plans lightweight, opt-in Markdown editing assistance without modifying source semantics or interfering with IME.
package enum MarkdownWritingAssist {
    package struct Edit: Sendable, Equatable {
        package let range: NSRange
        package let replacement: String
        package let selectionInReplacement: NSRange

        package init(range: NSRange, replacement: String, selectionInReplacement: NSRange) {
            self.range = range
            self.replacement = replacement
            self.selectionInReplacement = selectionInReplacement
        }
    }

    private static let wrapPairs: [Character: (open: String, close: String)] = [
        "`": ("`", "`"),
        "*": ("*", "*"),
        "_": ("_", "_"),
        "~": ("~", "~"),
        "\"": ("\"", "\""),
        "(": ("(", ")"),
        "[": ("[", "]"),
        "「": ("「", "」"),
        "『": ("『", "』"),
        "（": ("（", "）"),
    ]

    /// Continues or terminates Markdown lists and simple blockquotes at line end.
    package static func planNewline(in source: String, at caret: String.Index) -> Edit? {
        guard caret <= source.endIndex,
              caret == source.endIndex || source.indices.contains(caret) else { return nil }
        let bytes = source.utf8
        guard caret == bytes.endIndex || bytes[caret] == 0x0A || bytes[caret] == 0x0D else { return nil }
        guard !isInsideFencedCodeBlock(in: source, at: caret) else { return nil }

        if let insertion = MarkdownListContinuation.insertion(in: source, at: caret) {
            let location = source.utf16.distance(from: source.startIndex, to: caret)
            return Edit(
                range: NSRange(location: location, length: 0),
                replacement: insertion,
                selectionInReplacement: NSRange(location: insertion.utf16.count, length: 0)
            )
        }

        guard let linePrefixRange = boundedLinePrefix(in: source, endingAt: caret) else { return nil }
        let prefix = source[linePrefixRange]
        if isEmptyListPrefix(prefix) {
            return Edit(
                range: NSRange(linePrefixRange, in: source),
                replacement: "",
                selectionInReplacement: NSRange(location: 0, length: 0)
            )
        }

        if let quote = parseQuotePrefix(prefix) {
            if quote.hasBody {
                let newline = resolvedLineEnding(in: source, lineStart: linePrefixRange.lowerBound, caret: caret)
                let insertion = newline + quote.indent + "> "
                let location = source.utf16.distance(from: source.startIndex, to: caret)
                return Edit(
                    range: NSRange(location: location, length: 0),
                    replacement: insertion,
                    selectionInReplacement: NSRange(location: insertion.utf16.count, length: 0)
                )
            } else {
                return Edit(
                    range: NSRange(linePrefixRange, in: source),
                    replacement: "",
                    selectionInReplacement: NSRange(location: 0, length: 0)
                )
            }
        }

        return nil
    }

    /// Indents or outdents a valid Markdown list line by two spaces.
    package static func planTab(in source: String, at caret: String.Index, shift: Bool) -> Edit? {
        guard !isInsideFencedCodeBlock(in: source, at: caret) else { return nil }
        let direction: MarkdownListIndentation = shift ? .decrease : .increase
        guard let edit = direction.plan(in: source, at: caret) else { return nil }
        return Edit(range: edit.range, replacement: edit.replacement, selectionInReplacement: edit.selectionInReplacement)
    }

    /// Wraps a non-empty single-line selection when typing a matching delimiter.
    package static func planSelectionWrap(in source: String, range: NSRange, typed: String) -> Edit? {
        guard range.location != NSNotFound, range.length > 0,
              typed.count == 1, let key = typed.first,
              let pair = wrapPairs[key],
              let swiftRange = strictCharacterRange(range, in: source) else { return nil }
        guard !isInsideFencedCodeBlock(in: source, at: swiftRange.lowerBound) else { return nil }
        let selected = source[swiftRange]
        guard !selected.unicodeScalars.contains(where: { isLineBreak($0) }) else { return nil }
        let replacement = pair.open + selected + pair.close
        return Edit(
            range: range,
            replacement: replacement,
            selectionInReplacement: NSRange(location: pair.open.utf16.count, length: selected.utf16.count)
        )
    }

    private static func strictCharacterRange(_ range: NSRange, in source: String) -> Range<String.Index>? {
        let utf16 = source.utf16
        let count = utf16.count
        guard range.location >= 0, range.location <= count, range.length <= count - range.location else { return nil }
        let start = utf16.index(utf16.startIndex, offsetBy: range.location)
        let end = utf16.index(start, offsetBy: range.length)
        guard let lower = String.Index(start, within: source),
              let upper = String.Index(end, within: source) else { return nil }
        return lower..<upper
    }

    private static func boundedLinePrefix(in source: String, endingAt caret: String.Index) -> Range<String.Index>? {
        let scalars = source.unicodeScalars
        guard let caretScalar = caret.samePosition(in: scalars) else { return nil }
        var start = caretScalar
        var remaining = EditorSourceAdmission.maximumParagraphBytes
        while start != scalars.startIndex {
            let previous = scalars.index(before: start)
            let scalar = scalars[previous]
            if isLineBreak(scalar) { break }
            remaining -= scalar.utf8.count
            guard remaining >= 0 else { return nil }
            start = previous
        }
        guard let lower = String.Index(start, within: source) else { return nil }
        return lower..<caret
    }

    private static func isEmptyListPrefix(_ prefix: Substring) -> Bool {
        var bytes = prefix.utf8[...]
        var indent = 0
        while bytes.first == 0x20 {
            guard indent < 3 else { return false }
            indent += 1
            bytes = bytes.dropFirst()
        }
        if let first = bytes.first, first == 0x2D || first == 0x2B || first == 0x2A {
            bytes = bytes.dropFirst()
        } else {
            var digits = 0
            while let byte = bytes.first, (0x30...0x39).contains(byte) {
                guard digits < 9 else { return false }
                digits += 1
                bytes = bytes.dropFirst()
            }
            guard digits > 0, let delim = bytes.first, delim == 0x2E || delim == 0x29 else { return false }
            bytes = bytes.dropFirst()
        }
        guard bytes.first == 0x20 else { return false }
        bytes = bytes.dropFirst()
        if bytes.starts(with: "[ ]".utf8) || bytes.starts(with: "[x]".utf8) || bytes.starts(with: "[X]".utf8) {
            bytes = bytes.dropFirst(3)
            if bytes.first == 0x20 { bytes = bytes.dropFirst() }
            else if !bytes.isEmpty { return false }
        }
        return bytes.allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    private static func parseQuotePrefix(_ prefix: Substring) -> (indent: String, hasBody: Bool)? {
        var bytes = prefix.utf8[...]
        var indentCount = 0
        while bytes.first == 0x20 {
            guard indentCount < 3 else { return nil }
            indentCount += 1
            bytes = bytes.dropFirst()
        }
        guard bytes.first == 0x3E else { return nil } // '>'
        bytes = bytes.dropFirst()
        if bytes.first == 0x20 { bytes = bytes.dropFirst() }
        // Do not intercept nested blockquotes (`> > ...`) with custom handling.
        if bytes.first == 0x3E { return nil }
        let indent = String(repeating: " ", count: indentCount)
        let hasBody = bytes.contains { $0 != 0x20 && $0 != 0x09 }
        return (indent, hasBody)
    }

    private static func resolvedLineEnding(in source: String, lineStart: String.Index, caret: String.Index) -> String {
        let bytes = source.utf8
        if caret != bytes.endIndex {
            switch bytes[caret] {
            case 0x0A: return "\n"
            case 0x0D:
                let next = bytes.index(after: caret)
                return next != bytes.endIndex && bytes[next] == 0x0A ? "\r\n" : "\r"
            default: break
            }
        }
        if lineStart != bytes.startIndex {
            let prev = bytes.index(before: lineStart)
            if bytes[prev] == 0x0D { return "\r" }
            if bytes[prev] == 0x0A {
                if prev != bytes.startIndex, bytes[bytes.index(before: prev)] == 0x0D { return "\r\n" }
                return "\n"
            }
        }
        return "\n"
    }

    private enum BlockContainer {
        case quote
        case list(minIndent: Int)
    }

    private struct OpenFence {
        let char: UInt8
        let count: Int
    }

    private struct LineScanner {
        let line: Substring.UTF8View
        var index: Substring.UTF8View.Index
        var physicalColumn: Int = 0
        var pendingSpaces: Int = 0

        init(_ line: Substring.UTF8View) {
            self.line = line
            self.index = line.startIndex
        }

        var isAtEnd: Bool {
            pendingSpaces == 0 && index == line.endIndex
        }

        var isBlankRemainder: Bool {
            var scan = index
            while scan < line.endIndex {
                let b = line[scan]
                if b != 0x20 && b != 0x09 { return false }
                scan = line.index(after: scan)
            }
            return true
        }

        mutating func consumeIndent(upTo maxColumns: Int) -> Int {
            var consumed = 0
            while consumed < maxColumns {
                if pendingSpaces > 0 {
                    let take = min(pendingSpaces, maxColumns - consumed)
                    pendingSpaces -= take
                    physicalColumn += take
                    consumed += take
                    continue
                }
                guard index < line.endIndex else { break }
                let b = line[index]
                if b == 0x20 {
                    index = line.index(after: index)
                    physicalColumn += 1
                    consumed += 1
                } else if b == 0x09 {
                    let tabWidth = 4 - (physicalColumn % 4)
                    index = line.index(after: index)
                    let take = min(tabWidth, maxColumns - consumed)
                    physicalColumn += take
                    consumed += take
                    pendingSpaces = tabWidth - take
                } else {
                    break
                }
            }
            return consumed
        }

        mutating func consumeQuoteMarkerIfPresent() -> Bool {
            let saved = self
            let spaces = consumeIndent(upTo: 4)
            guard spaces <= 3, pendingSpaces == 0, index < line.endIndex, line[index] == 0x3E else {
                self = saved
                return false
            }
            index = line.index(after: index)
            physicalColumn += 1
            // CommonMark: optional single space (or 1 column of a tab) after '>'.
            _ = consumeIndent(upTo: 1)
            return true
        }

        /// Consumes a CommonMark list item marker and returns the relative minimum
        /// content indent required for continuation lines of that item.
        mutating func consumeListMarkerIfPresent() -> Int? {
            let saved = self
            let leadingSpaces = consumeIndent(upTo: 4)
            guard leadingSpaces <= 3, pendingSpaces == 0, index < line.endIndex else {
                self = saved
                return nil
            }
            let first = line[index]
            if (first == 0x2D || first == 0x2A), isThematicBreak(startingAt: index, marker: first) {
                self = saved
                return nil
            }
            var markerWidth = 0
            if first == 0x2D || first == 0x2A || first == 0x2B { // '-', '*', '+'
                index = line.index(after: index)
                physicalColumn += 1
                markerWidth = 1
            } else if (0x30...0x39).contains(first) {
                var digits = 0
                while index < line.endIndex, (0x30...0x39).contains(line[index]), digits < 9 {
                    index = line.index(after: index)
                    physicalColumn += 1
                    digits += 1
                }
                guard digits > 0, index < line.endIndex else {
                    self = saved
                    return nil
                }
                let delim = line[index]
                guard delim == 0x2E || delim == 0x29 else { // '.' or ')'
                    self = saved
                    return nil
                }
                index = line.index(after: index)
                physicalColumn += 1
                markerWidth = digits + 1
            } else {
                self = saved
                return nil
            }

            // A list marker must be followed by whitespace/tab or end of line.
            if index == line.endIndex {
                return leadingSpaces + markerWidth + 1
            }
            let afterMarker = line[index]
            guard afterMarker == 0x20 || afterMarker == 0x09 else {
                self = saved
                return nil
            }

            let afterMarkerState = self
            if isBlankRemainder {
                // Empty list item: CommonMark sets content indent to marker + 1 space.
                _ = consumeIndent(upTo: 1)
                return leadingSpaces + markerWidth + 1
            }
            let spacesAfterMarker = consumeIndent(upTo: 5)
            if spacesAfterMarker >= 5 {
                // Indented code starts inside the list item: only 1 column belongs to the marker.
                self = afterMarkerState
                _ = consumeIndent(upTo: 1)
                return leadingSpaces + markerWidth + 1
            }
            return leadingSpaces + markerWidth + spacesAfterMarker
        }

        mutating func parseFenceDelimiter() -> (char: UInt8, count: Int, isClosingCandidate: Bool)? {
            let saved = self
            let leadingSpaces = consumeIndent(upTo: 4)
            guard leadingSpaces <= 3, pendingSpaces == 0, index < line.endIndex else {
                self = saved
                return nil
            }
            let ch = line[index]
            guard ch == 0x60 || ch == 0x7E else { // '`' or '~'
                self = saved
                return nil
            }
            var count = 0
            while index < line.endIndex, line[index] == ch {
                count += 1
                index = line.index(after: index)
            }
            guard count >= 3 else {
                self = saved
                return nil
            }
            var hasNonSpace = false
            var hasBacktick = false
            var scan = index
            while scan < line.endIndex {
                let c = line[scan]
                if c == 0x60 { hasBacktick = true }
                if c != 0x20 && c != 0x09 { hasNonSpace = true }
                scan = line.index(after: scan)
            }
            if ch == 0x60 && hasBacktick {
                self = saved
                return nil
            }
            return (ch, count, !hasNonSpace)
        }

        private func isThematicBreak(startingAt start: Substring.UTF8View.Index, marker: UInt8) -> Bool {
            var count = 0
            var scan = start
            while scan < line.endIndex {
                let c = line[scan]
                if c == marker {
                    count += 1
                } else if c != 0x20 && c != 0x09 {
                    return false
                }
                scan = line.index(after: scan)
            }
            return count >= 3
        }
    }

    private static func isInsideFencedCodeBlock(in source: String, at index: String.Index) -> Bool {
        let bytes = source.utf8
        let limit = min(index, bytes.endIndex)
        var cursor = bytes.startIndex
        var containers: [BlockContainer] = []
        var openFence: OpenFence?

        while cursor <= limit {
            let lineStart = cursor
            var lineEnd = cursor
            while lineEnd < bytes.endIndex, bytes[lineEnd] != 0x0A, bytes[lineEnd] != 0x0D {
                lineEnd = bytes.index(after: lineEnd)
            }
            let isTargetLine = limit <= lineEnd
            let line = bytes[lineStart..<lineEnd]
            let inFence = advanceBlockState(for: line, containers: &containers, openFence: &openFence, isTargetLine: isTargetLine)
            if isTargetLine {
                return inFence
            }
            if bytes[lineEnd] == 0x0D {
                let next = bytes.index(after: lineEnd)
                if next < bytes.endIndex, bytes[next] == 0x0A {
                    cursor = bytes.index(after: next)
                } else {
                    cursor = next
                }
            } else {
                cursor = bytes.index(after: lineEnd)
            }
        }
        return openFence != nil
    }

    private static func advanceBlockState(
        for line: Substring.UTF8View,
        containers: inout [BlockContainer],
        openFence: inout OpenFence?,
        isTargetLine: Bool
    ) -> Bool {
        var scanner = LineScanner(line)
        var matchedCount = 0

        containerLoop: for container in containers {
            switch container {
            case .quote:
                guard scanner.consumeQuoteMarkerIfPresent() else { break containerLoop }
                matchedCount += 1
            case .list(let minIndent):
                if scanner.isBlankRemainder {
                    matchedCount += 1
                } else {
                    let saved = scanner
                    guard scanner.consumeIndent(upTo: minIndent) == minIndent else {
                        scanner = saved
                        break containerLoop
                    }
                    matchedCount += 1
                }
            }
        }

        if matchedCount < containers.count {
            containers.removeLast(containers.count - matchedCount)
            openFence = nil
        }

        if let fence = openFence {
            if isTargetLine {
                return true
            }
            if let delimiter = scanner.parseFenceDelimiter(),
               delimiter.char == fence.char,
               delimiter.count >= fence.count,
               delimiter.isClosingCandidate {
                openFence = nil
            }
            return true
        }

        // Open any new nested containers (blockquotes / list items) and/or a fenced code block.
        while containers.count < 32 {
            if scanner.consumeQuoteMarkerIfPresent() {
                containers.append(.quote)
                continue
            }
            if let listIndent = scanner.consumeListMarkerIfPresent() {
                containers.append(.list(minIndent: listIndent))
                continue
            }
            if let delimiter = scanner.parseFenceDelimiter() {
                openFence = OpenFence(char: delimiter.char, count: delimiter.count)
                return true
            }
            break
        }
        return false
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0D, 0x0085, 0x2028, 0x2029: true
        default: false
        }
    }
}
