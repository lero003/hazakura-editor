/// A presentation limit for decoded file contents before opening a native text tab.
/// Disk byte limits are independent; this never rewrites source.
package enum EditorSourceAdmission {
    package enum Rejection: Equatable, Sendable {
        case paragraphTooLong
        case tooManyLines
    }

    package static let maximumParagraphBytes = 64 * 1024
    package static let maximumLineCount = 100_000

    /// Count Foundation's line boundaries, including a final empty line. Only
    /// paragraph breaks reset the UTF-8 budget: a soft break still leaves one
    /// large paragraph for TextKit to lay out. Do not split or copy the text.
    package static func rejection(for source: String) -> Rejection? {
        rejection(in: source.unicodeScalars)
    }

    /// Scan a proposed edit's parts as one buffer, including CRLF across part boundaries.
    package static func rejection(in scalars: some Sequence<Unicode.Scalar>) -> Rejection? {
        var lineCount = 1
        var paragraphBytes = 0
        var previousWasCR = false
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
