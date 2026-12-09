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

    private static func isInsideFencedCodeBlock(in source: String, at index: String.Index) -> Bool {
        let bytes = source.utf8
        let limit = min(index, bytes.endIndex)
        var cursor = bytes.startIndex
        var openChar: UInt8 = 0
        var openCount = 0

        while cursor < limit {
            let lineStart = cursor
            var lineEnd = cursor
            while lineEnd < limit, bytes[lineEnd] != 0x0A, bytes[lineEnd] != 0x0D {
                lineEnd = bytes.index(after: lineEnd)
            }
            // The line containing `index` itself: if we are already inside an open fence, stop.
            if lineEnd == limit {
                return openChar != 0
            }
            updateFenceState(in: bytes[lineStart..<lineEnd], openChar: &openChar, openCount: &openCount)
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
        return openChar != 0
    }

    private static func updateFenceState(
        in line: Substring.UTF8View,
        openChar: inout UInt8,
        openCount: inout Int
    ) {
        var idx = line.startIndex
        var leadingSpaces = 0
        while idx < line.endIndex, line[idx] == 0x20, leadingSpaces < 4 {
            leadingSpaces += 1
            idx = line.index(after: idx)
        }
        guard leadingSpaces <= 3, idx < line.endIndex else { return }
        let ch = line[idx]
        guard ch == 0x60 || ch == 0x7E else { return } // '`' or '~'
        var count = 0
        while idx < line.endIndex, line[idx] == ch {
            count += 1
            idx = line.index(after: idx)
        }
        guard count >= 3 else { return }

        if openChar != 0 {
            guard ch == openChar, count >= openCount else { return }
            while idx < line.endIndex {
                let c = line[idx]
                if c != 0x20 && c != 0x09 { return }
                idx = line.index(after: idx)
            }
            openChar = 0
            openCount = 0
            return
        }

        if ch == 0x60 {
            var scan = idx
            while scan < line.endIndex {
                if line[scan] == 0x60 { return }
                scan = line.index(after: scan)
            }
        }
        openChar = ch
        openCount = count
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0D, 0x0085, 0x2028, 0x2029: true
        default: false
        }
    }
}
