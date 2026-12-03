/// Plans an insertion from the current source line, not a verdict about the surrounding Markdown.
package enum MarkdownListContinuation {
    private typealias LineBytes = String.UTF8View.SubSequence

    private enum Marker {
        case bullet(UInt8)
        case number(Int, delimiter: UInt8)
    }

    /// `caret` must be a grapheme boundary in `source`. Never replace bytes or consume a newline.
    package static func insertion(in source: String, at caret: String.Index) -> String? {
        let bytes = source.utf8
        var newline: String?
        if caret != bytes.endIndex {
            switch bytes[caret] {
            case 0x0A: newline = "\n"
            case 0x0D:
                let next = bytes.index(after: caret)
                newline = next != bytes.endIndex && bytes[next] == 0x0A ? "\r\n" : "\r"
            default: return nil
            }
        }

        // Bound work in bytes, not graphemes: a single grapheme can itself be very long.
        var start = caret
        var remaining = EditorSourceAdmission.maximumParagraphBytes
        while start != bytes.startIndex {
            let previous = bytes.index(before: start)
            let byte = bytes[previous]
            if byte == 0x0A || byte == 0x0D {
                if newline == nil {
                    if byte == 0x0D {
                        newline = "\r"
                    } else {
                        newline = previous != bytes.startIndex && bytes[bytes.index(before: previous)] == 0x0D
                            ? "\r\n" : "\n"
                    }
                }
                break
            }
            guard remaining > 0 else { return nil }
            remaining -= 1
            start = previous
        }

        var body = bytes[start..<caret]
        var indentation = 0
        while body.first == 0x20 {
            guard indentation < 3 else { return nil }
            indentation += 1
            body = body.dropFirst()
        }
        guard let marker = readMarker(from: &body), body.first == 0x20 else { return nil }
        body = body.dropFirst()

        // Decline compact nested items, including a lone marker with no nested content.
        var nested = body
        if readMarker(from: &nested) != nil, nested.first == nil || isPadding(nested.first) { return nil }

        let nextMarker: String
        switch marker {
        case .bullet(let bullet):
            // A spaced run of dashes or asterisks can be a thematic break, not an item.
            if (bullet == 0x2D || bullet == 0x2A),
               body.allSatisfy({ $0 == bullet || isPadding($0) }) { return nil }
            nextMarker = "\(Unicode.Scalar(bullet)) "
        case .number(let number, let delimiter):
            guard number < 999_999_999 else { return nil }
            nextMarker = "\(number + 1)\(Unicode.Scalar(delimiter)) "
        }

        // A task can belong to either kind of list. Keep the list marker and
        // start a fresh, unchecked task without changing the existing item.
        var nextCheckbox = ""
        let checkbox = body.prefix(3)
        if checkbox.first == 0x5B, checkbox.last == 0x5D,
           let state = checkbox.dropFirst().first, state == 0x20 || state == 0x78 || state == 0x58 {
            let remainder = body.dropFirst(3)
            if remainder.isEmpty || remainder.first == 0x09 { return nil }
            if remainder.first == 0x20 {
                body = remainder.dropFirst()
                nextCheckbox = "[ ] "
            }
        }

        guard let first = body.first, !isPadding(first),
              source.unicodeScalars[body.startIndex..<caret].contains(where: { !$0.properties.isWhitespace })
        else { return nil }
        return (newline ?? "\n") + String(repeating: " ", count: indentation) + nextMarker + nextCheckbox
    }

    /// Consumes a marker only; spacing and nonempty content are checked separately.
    private static func readMarker(from bytes: inout LineBytes) -> Marker? {
        switch bytes.first {
        case let byte? where byte == 0x2D || byte == 0x2B || byte == 0x2A: // - + *
            bytes = bytes.dropFirst()
            return .bullet(byte)
        default:
            var number = 0
            var digits = 0
            while let byte = bytes.first, (0x30...0x39).contains(byte) {
                guard digits < 9 else { return nil }
                number = number * 10 + Int(byte - 0x30)
                digits += 1
                bytes = bytes.dropFirst()
            }
            guard digits > 0, let delimiter = bytes.first, delimiter == 0x2E || delimiter == 0x29 else { return nil }
            bytes = bytes.dropFirst()
            return .number(number, delimiter: delimiter)
        }
    }

    private static func isPadding(_ byte: UInt8?) -> Bool {
        byte == 0x20 || byte == 0x09
    }
}
