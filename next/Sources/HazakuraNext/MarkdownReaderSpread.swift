import CoreGraphics

/// Geometry and zero-based page groups for horizontal, left-to-right reading.
enum MarkdownReaderSpread {
    static let gap: CGFloat = 12
    /// Includes the page's own padding and scroller gutter.
    static let minimumColumnWidth: CGFloat = 260

    static func columns(in width: CGFloat, prefersSpread: Bool) -> Int {
        prefersSpread && columnWidth(in: width, columns: 2) >= minimumColumnWidth ? 2 : 1
    }

    /// Returns the outer width of each page column, before its own insets.
    static func columnWidth(in width: CGFloat, columns: Int) -> CGFloat {
        guard width.isFinite, width > 0 else { return 0 }
        switch columns {
        case 1: return width
        case 2: return max(0, width - gap) / 2
        default: return 0
        }
    }

    /// Groups pages from index 0, so an odd page count leaves the last page on its own.
    static func pageRange(containing pageIndex: Int, pageCount: Int, columns: Int) -> Range<Int>? {
        guard columns == 1 || columns == 2, pageIndex >= 0, pageIndex < pageCount else { return nil }
        let start = pageIndex - pageIndex % columns
        // Bound the length before adding so even an odd Int.max page count cannot overflow.
        let length = min(columns, pageCount - start)
        return start..<(start + length)
    }
}
