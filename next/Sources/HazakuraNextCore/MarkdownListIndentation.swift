import Foundation

/// Plans a lexical edit to one source line. It does not determine Markdown nesting or fenced context.
package enum MarkdownListIndentation: CaseIterable, Sendable {
    case increase, decrease

    package struct Edit: Sendable {
        package let range: NSRange
        package let replacement: String
        package let selectionInReplacement: NSRange
    }

    private typealias LineBytes = String.UTF8View.SubSequence
    private static let step = 2
    private static let maximumIndentation = 8

    /// `caret` must be a grapheme boundary in `source`, including the end of a line.
    /// The UTF-16 edit range excludes the line ending; all bytes after indentation are preserved.
    package func plan(in source: String, at caret: String.Index) -> Edit? {
        let scalars = source.unicodeScalars
        guard let line = Self.lineRange(in: scalars, at: caret) else { return nil }

        let bytes = source.utf8[line]
        var item = bytes
        var indentation = 0
        while item.first == 0x20 {
            indentation += 1
            guard indentation <= Self.maximumIndentation else { return nil }
            item = item.dropFirst()
        }
        guard indentation.isMultiple(of: Self.step) else { return nil }

        let delta = self == .increase ? Self.step : -Self.step
        let newIndentation = indentation + delta
        guard (0...Self.maximumIndentation).contains(newIndentation),
              let marker = Self.marker(in: item), marker.rest.first == 0x20 else { return nil }
        let body = marker.rest.dropFirst()
        guard !body.isEmpty, !scalars[body.startIndex].properties.isWhitespace else { return nil }

        // Decline a compact second marker or a possible spaced thematic break on this line.
        if let nested = Self.marker(in: body),
           nested.rest.isEmpty || scalars[nested.rest.startIndex].properties.isWhitespace { return nil }
        if let bullet = marker.bullet, bullet == 0x2D || bullet == 0x2A,
           body.allSatisfy({ $0 == bullet || $0 == 0x20 || $0 == 0x09 }) { return nil }

        let localCaret = source.utf16.distance(from: line.lowerBound, to: caret)
        return Edit(
            range: NSRange(line, in: source),
            replacement: String(repeating: " ", count: newIndentation) + String(decoding: item, as: UTF8.self),
            selectionInReplacement: NSRange(location: max(0, localCaret + delta), length: 0)
        )
    }

    /// Both directions share the same byte budget, even when a grapheme contains many scalars.
    private static func lineRange(in scalars: String.UnicodeScalarView, at caret: String.Index) -> Range<String.Index>? {
        var start = caret
        var end = caret
        var remaining = EditorSourceAdmission.maximumParagraphBytes
        while start != scalars.startIndex {
            let previous = scalars.index(before: start)
            let scalar = scalars[previous]
            if isLineBreak(scalar) { break }
            remaining -= scalar.utf8.count
            guard remaining >= 0 else { return nil }
            start = previous
        }
        while end != scalars.endIndex {
            let scalar = scalars[end]
            if isLineBreak(scalar) { break }
            remaining -= scalar.utf8.count
            guard remaining >= 0 else { return nil }
            end = scalars.index(after: end)
        }
        return start..<end
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        // Use the same Foundation line boundaries as EditorSourceAdmission.
        switch scalar.value {
        case 0x0A, 0x0D, 0x0085, 0x2028, 0x2029: true
        default: false
        }
    }

    private static func marker(in bytes: LineBytes) -> (bullet: UInt8?, rest: LineBytes)? {
        if let bullet = bytes.first, bullet == 0x2D || bullet == 0x2B || bullet == 0x2A {
            return (bullet, bytes.dropFirst())
        }

        var rest = bytes
        var digits = 0
        while let byte = rest.first, (0x30...0x39).contains(byte) {
            digits += 1
            guard digits <= 9 else { return nil }
            rest = rest.dropFirst()
        }
        guard digits > 0, let delimiter = rest.first, delimiter == 0x2E || delimiter == 0x29 else { return nil }
        return (nil, rest.dropFirst())
    }
}
