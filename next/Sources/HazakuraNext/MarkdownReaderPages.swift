import CoreGraphics

/// Partitions a run of reader blocks measured at the final reading width.
/// Page numbers are transient; the slice's original block indices are stable across reflow.
struct MarkdownReaderPages {
    enum LayoutError: Error, Equatable {
        case invalidGeometry
        case invalidBlockHeight(index: Int)
    }

    struct Page: Equatable {
        let range: Range<Int>
        /// Render this single block in a scrollable page rather than splitting or clipping it.
        let requiresScrolling: Bool
    }

    let pages: [Page]

    /// Heights include each rendered block's own insets, but exclude inter-block spacing.
    init(heights: ArraySlice<CGFloat>, pageHeight: CGFloat, spacing: CGFloat) throws {
        guard pageHeight.isFinite, pageHeight > 0, spacing.isFinite, spacing >= 0 else {
            throw LayoutError.invalidGeometry
        }
        var result: [Page] = []
        var start = heights.startIndex
        var remaining = pageHeight
        for index in heights.indices {
            let height = heights[index]
            guard height.isFinite, height > 0 else { throw LayoutError.invalidBlockHeight(index: index) }

            if start < index, spacing > remaining || height > remaining - spacing {
                result.append(Page(range: start..<index, requiresScrolling: false))
                start = index
                remaining = pageHeight
            }
            if height > pageHeight {
                result.append(Page(range: index..<(index + 1), requiresScrolling: true))
                start = index + 1
                remaining = pageHeight
                continue
            }
            if start < index { remaining -= spacing }
            remaining -= height
        }
        if start < heights.endIndex {
            result.append(Page(range: start..<heights.endIndex, requiresScrolling: false))
        }
        pages = result
    }

    /// Use a block anchor (e.g. a search result or current position), not a saved page number.
    func pageIndex(containing blockIndex: Int) -> Int? {
        var lower = pages.startIndex
        var upper = pages.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            let range = pages[middle].range
            if blockIndex < range.lowerBound {
                upper = middle
            } else if blockIndex >= range.upperBound {
                lower = middle + 1
            } else {
                return middle
            }
        }
        return nil
    }
}
