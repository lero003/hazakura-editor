/// A presentation limit for decoded file contents before opening a native text tab.
/// Disk byte limits are independent; this never rewrites source.
package enum EditorSourceAdmission {
    package enum Rejection: Equatable, Sendable {
        case paragraphTooLong
        case tooManyLines
    }

    package static let maximumParagraphBytes = 1_024 * 1_024
    package static let maximumLineCount = 250_000

    /// Count Foundation's line boundaries, including a final empty line. Only
    /// paragraph breaks reset the UTF-8 budget: a soft break still leaves one
    /// large paragraph for TextKit to lay out. Do not split or copy the text.
    package static func rejection(for source: String) -> Rejection? {
        var scan = Scan()
        if let result = source.utf8.withContiguousStorageIfAvailable({ scan.rejection(inUTF8: $0) }) {
            return result
        }
        return scan.rejection(in: source.unicodeScalars)
    }

    /// Keep one scan state across slices, including CRLF across part boundaries.
    /// Iterating the concrete scalar slices avoids a joined iterator on every scalar.
    package static func rejection(inParts parts: [String.UnicodeScalarView.SubSequence]) -> Rejection? {
        var scan = Scan()
        for part in parts {
            let limit: Rejection?
            if let fast = Substring(part).utf8.withContiguousStorageIfAvailable({ scan.rejection(inUTF8: $0) }) {
                limit = fast
            } else {
                limit = scan.rejection(in: part)
            }
            if let limit { return limit }
        }
        return nil
    }

    private struct Scan {
        var lineCount = 1
        var paragraphBytes = 0
        var previousWasCR = false

        mutating func rejection(inUTF8 bytes: UnsafeBufferPointer<UInt8>) -> Rejection? {
            guard let base = bytes.baseAddress else { return nil }
            let count = bytes.count
            var i = 0
            while i < count {
                let b = base[i]
                if b == 0x0A {
                    if !previousWasCR {
                        lineCount += 1
                        if lineCount > maximumLineCount { return .tooManyLines }
                    }
                    previousWasCR = false
                    paragraphBytes = 0
                    i += 1
                } else if b == 0x0D {
                    lineCount += 1
                    if lineCount > maximumLineCount { return .tooManyLines }
                    previousWasCR = true
                    paragraphBytes = 0
                    i += 1
                } else if b == 0xC2, i + 1 < count, base[i + 1] == 0x85 {
                    lineCount += 1
                    if lineCount > maximumLineCount { return .tooManyLines }
                    previousWasCR = false
                    paragraphBytes += 2
                    if paragraphBytes > maximumParagraphBytes { return .paragraphTooLong }
                    i += 2
                } else if b == 0xE2, i + 2 < count, base[i + 1] == 0x80,
                          base[i + 2] == 0xA8 || base[i + 2] == 0xA9 {
                    lineCount += 1
                    if lineCount > maximumLineCount { return .tooManyLines }
                    previousWasCR = false
                    if base[i + 2] == 0xA9 {
                        paragraphBytes = 0
                    } else {
                        paragraphBytes += 3
                        if paragraphBytes > maximumParagraphBytes { return .paragraphTooLong }
                    }
                    i += 3
                } else {
                    previousWasCR = false
                    paragraphBytes += 1
                    if paragraphBytes > maximumParagraphBytes { return .paragraphTooLong }
                    i += 1
                }
            }
            return nil
        }

        mutating func rejection(in scalars: some Sequence<Unicode.Scalar>) -> Rejection? {
            for scalar in scalars {
                let value = scalar.value
                switch value {
                case 0x0A, 0x0D, 0x0085, 0x2028, 0x2029:
                    if !(value == 0x0A && previousWasCR) {
                        lineCount += 1
                        if lineCount > maximumLineCount { return .tooManyLines }
                    }
                default:
                    break
                }
                previousWasCR = value == 0x0D
                switch value {
                case 0x0A, 0x0D, 0x2029:
                    paragraphBytes = 0
                default:
                    paragraphBytes += scalar.utf8.count
                    if paragraphBytes > maximumParagraphBytes { return .paragraphTooLong }
                }
            }
            return nil
        }
    }
}
