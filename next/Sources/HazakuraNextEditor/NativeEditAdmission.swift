import Foundation
import HazakuraNextCore

/// Checks AppKit's proposed edit before it can enter the text storage or Undo.
enum NativeEditAdmission {
    enum Decision {
        case allowed
        case invalidRanges
        case overLimit(EditorSourceAdmission.Rejection)
    }

    private static let lineBreaks = CharacterSet(charactersIn: "\r\n\u{0085}\u{2028}\u{2029}")

    static func check(_ source: NSString, ranges: [NSRange], replacements: [String],
                      sourceIsAdmitted: Bool) -> Decision {
        guard !ranges.isEmpty, ranges.count == replacements.count else { return .invalidRanges }
        let edits = zip(ranges, replacements).sorted { $0.0.location < $1.0.location }
        var lowerBound = 0
        var lastLocation: Int?
        for (range, _) in edits {
            guard range.location >= lowerBound, range.location <= source.length,
                  range.length >= 0, range.length <= source.length - range.location,
                  range.location != lastLocation,
                  isScalarBoundary(range.location, in: source),
                  isScalarBoundary(NSMaxRange(range), in: source) else { return .invalidRanges }
            lowerBound = NSMaxRange(range)
            lastLocation = range.location
        }
        if sourceIsAdmitted, edits.count == 1, let (range, replacement) = edits.first,
           let result = checkLocalEdit(source, range: range, replacement: replacement) {
            return result
        }
        // Structural edits can change the line count or join paragraphs. Scan the
        // proposed source as slices, not as a newly allocated document.
        let buffer = source as String
        let utf16 = buffer.utf16
        let scalars = buffer.unicodeScalars
        var parts: [String.UnicodeScalarView.SubSequence] = []
        var end = scalars.startIndex
        var utf16Offset = 0
        for (range, replacement) in edits {
            let first = utf16.index(end, offsetBy: range.location - utf16Offset)
            let last = utf16.index(first, offsetBy: range.length)
            guard let start = first.samePosition(in: scalars), let nextEnd = last.samePosition(in: scalars) else {
                return .invalidRanges
            }
            parts.append(scalars[end..<start])
            parts.append(replacement.unicodeScalars[...])
            end = nextEnd
            utf16Offset = NSMaxRange(range)
        }
        parts.append(scalars[end...])
        return result(for: EditorSourceAdmission.rejection(in: parts.joined()))
    }

    private static func checkLocalEdit(_ source: NSString, range: NSRange, replacement: String) -> Decision? {
        guard replacement.rangeOfCharacter(from: lineBreaks) == nil,
              source.rangeOfCharacter(from: lineBreaks, range: range).location == NSNotFound else { return nil }
        // Inserting at this seam can turn one CRLF into two line breaks even
        // though the insertion does not itself contain a separator.
        if range.length == 0, range.location > 0, range.location < source.length,
           source.character(at: range.location - 1) == 0x0D, source.character(at: range.location) == 0x0A {
            return nil
        }
        var start = 0
        var end = 0
        // Foundation paragraph boundaries (CR, LF, CRLF, PS) match the budget;
        // its line boundaries would split NEL and LS into separate segments.
        source.getParagraphStart(&start, end: nil, contentsEnd: &end,
                                 for: NSRange(location: range.location, length: 0))
        guard start <= range.location, end >= NSMaxRange(range) else { return nil }
        let prefixRange = NSRange(location: start, length: range.location - start)
        let suffixRange = NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range))
        let limit = EditorSourceAdmission.maximumParagraphBytes
        guard prefixRange.length + suffixRange.length <= limit else { return .overLimit(.paragraphTooLong) }
        let prefix = source.substring(with: prefixRange)
        let suffix = source.substring(with: suffixRange)
        let remaining = limit - prefix.utf8.count - suffix.utf8.count
        return remaining >= 0 && replacement.utf8.count <= remaining ? .allowed : .overLimit(.paragraphTooLong)
    }

    private static func isScalarBoundary(_ index: Int, in source: NSString) -> Bool {
        guard index > 0, index < source.length else { return true }
        return !(0xD800...0xDBFF).contains(source.character(at: index - 1))
            || !(0xDC00...0xDFFF).contains(source.character(at: index))
    }

    private static func result(for rejection: EditorSourceAdmission.Rejection?) -> Decision {
        rejection.map(Decision.overLimit) ?? .allowed
    }
}
