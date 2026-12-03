import Foundation

/// Produces a source edit, not a parser verdict about the surrounding Markdown.
package enum MarkdownSelectionDecoration: Sendable {
    case bold, italic, inlineCode

    package struct Edit: Sendable {
        package let replacement: String
        package let selectionInReplacement: NSRange
    }

    package func make(replacing selection: Substring, precededBy preceding: Character?, followedBy following: Character?) -> Edit? {
        let limit = EditorSourceAdmission.maximumParagraphBytes
        guard !selection.isEmpty, selection.utf8.prefix(limit + 1).count <= limit,
              !selection.contains(where: \.isNewline) else { return nil }

        switch self {
        case .bold, .italic:
            // Keep the original bold command's edge and escape checks for asterisk wrappers.
            guard let first = selection.first, let last = selection.last,
                  !first.isWhitespace, !last.isWhitespace,
                  first != "*", last != "*", preceding != "*", following != "*", preceding != "\\" else { return nil }
            let marker = self == .bold ? "**" : "*"
            return Self.wrap(selection, prefix: marker, suffix: marker)
        case .inlineCode:
            return Self.quoteCode(selection, preceding: preceding, following: following)
        }
    }

    private static func quoteCode(_ selection: Substring, preceding: Character?, following: Character?) -> Edit? {
        let tick: UInt8 = 0x60
        let space: UInt8 = 0x20
        // Markdown delimiters are ASCII bytes even when a tick belongs to a larger grapheme.
        let before = preceding?.unicodeScalars.last?.value
        guard before != UInt32(tick), before != 0x5C,
              following?.unicodeScalars.first?.value != UInt32(tick) else { return nil }

        let maximumFenceLength = 32
        let bytes = selection.utf8
        var longest = 0
        var run = 0
        var containsNonSpace = false
        for byte in bytes {
            if byte != space { containsNonSpace = true }
            if byte == tick {
                run += 1
                guard run < maximumFenceLength else { return nil }
                longest = max(longest, run)
            } else {
                run = 0
            }
        }

        let fence = String(repeating: "`", count: longest + 1)
        // CommonMark removes one ASCII space from each edge if both are spaces and
        // the contents are not all ASCII spaces. Use that pair to separate edge
        // ticks or compensate for stripping spaces already in the selection.
        if bytes.first == tick || bytes.last == tick || (bytes.first == space && bytes.last == space && containsNonSpace) {
            return wrap(selection, prefix: fence + " ", suffix: " " + fence)
        }
        return wrap(selection, prefix: fence, suffix: fence)
    }

    private static func wrap(_ selection: Substring, prefix: String, suffix: String) -> Edit {
        Edit(replacement: prefix + selection + suffix,
             selectionInReplacement: NSRange(location: prefix.utf16.count, length: selection.utf16.count))
    }
}
