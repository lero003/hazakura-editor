import CoreGraphics
@testable import HazakuraNext
import Testing

struct MarkdownReaderSpreadTests {
    @Test func spreadFitsAtExactly532Points() {
        #expect(MarkdownReaderSpread.gap == 12)
        #expect(MarkdownReaderSpread.minimumColumnWidth == 260)
        #expect(MarkdownReaderSpread.columns(in: CGFloat(532).nextDown, prefersSpread: true) == 1)
        #expect(MarkdownReaderSpread.columns(in: 532, prefersSpread: true) == 2)
        #expect(MarkdownReaderSpread.columns(in: 532.5, prefersSpread: true) == 2)
    }

    @Test func singlePageUsesTheWholeWidthEvenWhenASpreadFits() {
        let columns = MarkdownReaderSpread.columns(in: 800.5, prefersSpread: false)
        #expect(columns == 1)
        #expect(MarkdownReaderSpread.columnWidth(in: 800.5, columns: columns) == 800.5)
    }

    @Test func spreadSharesTheWidthAfterReservingOneGap() {
        #expect(MarkdownReaderSpread.columnWidth(in: 532, columns: 2) == 260)
        #expect(MarkdownReaderSpread.columnWidth(in: 532.5, columns: 2) == 260.25)
    }

    @Test(arguments: [CGFloat.zero, -1, .nan, .infinity, -.infinity])
    func invalidDimensionsDoNotProduceASpreadOrAnInvalidColumnWidth(_ width: CGFloat) {
        #expect(MarkdownReaderSpread.columns(in: width, prefersSpread: true) == 1)
        #expect(MarkdownReaderSpread.columnWidth(in: width, columns: 1) == 0)
        #expect(MarkdownReaderSpread.columnWidth(in: width, columns: 2) == 0)
    }

    @Test func aGapWiderThanTheViewportDoesNotProduceNegativeWidths() {
        #expect(MarkdownReaderSpread.columnWidth(in: 8, columns: 2) == 0)
    }

    @Test(arguments: [0, 1, 2, 3, 4])
    func pageIndicesMapToZeroBasedAscendingRanges(_ index: Int) {
        let spreads = [0..<2, 0..<2, 2..<4, 2..<4, 4..<5]
        #expect(MarkdownReaderSpread.pageRange(containing: index, pageCount: 5, columns: 1) == index..<(index + 1))
        #expect(MarkdownReaderSpread.pageRange(containing: index, pageCount: 5, columns: 2) == spreads[index])
    }

    @Test(arguments: [Int.min, -1, 5, Int.max], [1, 2])
    func outOfBoundsPageIndicesHaveNoRange(_ index: Int, _ columns: Int) {
        #expect(MarkdownReaderSpread.pageRange(containing: index, pageCount: 5, columns: columns) == nil)
    }

    @Test(arguments: [Int.min, -1, 0], [1, 2])
    func emptyOrInvalidPageCountsHaveNoRange(_ count: Int, _ columns: Int) {
        #expect(MarkdownReaderSpread.pageRange(containing: 0, pageCount: count, columns: columns) == nil)
    }

    @Test(arguments: [Int.min, 0, 3, Int.max])
    func unsupportedColumnCountsHaveNeitherWidthNorRange(_ columns: Int) {
        #expect(MarkdownReaderSpread.columnWidth(in: 800, columns: columns) == 0)
        #expect(MarkdownReaderSpread.pageRange(containing: 0, pageCount: 5, columns: columns) == nil)
    }

    @Test func lastPageDoesNotOverflowWithTheLargestPageCount() {
        let lastPage = (Int.max - 1)..<Int.max
        #expect(MarkdownReaderSpread.pageRange(containing: Int.max - 1, pageCount: Int.max, columns: 1) == lastPage)
        #expect(MarkdownReaderSpread.pageRange(containing: Int.max - 1, pageCount: Int.max, columns: 2) == lastPage)
        let lastFullSpread = (Int.max - 3)..<(Int.max - 1)
        #expect(MarkdownReaderSpread.pageRange(containing: Int.max - 2, pageCount: Int.max - 1, columns: 2) == lastFullSpread)
    }

    @Test func adjacentRangesNavigateFromEitherLeafAndStopAtBookEnds() throws {
        let first = try #require(MarkdownReaderSpread.pageRange(containing: 1, pageCount: 5, columns: 2))
        let middle = try #require(MarkdownReaderSpread.pageRange(containing: first.upperBound, pageCount: 5, columns: 2))
        let last = try #require(MarkdownReaderSpread.pageRange(containing: middle.upperBound, pageCount: 5, columns: 2))

        #expect(first == 0..<2)
        #expect(middle == 2..<4)
        #expect(last == 4..<5)
        #expect(MarkdownReaderSpread.pageRange(containing: last.lowerBound - 1, pageCount: 5, columns: 2) == middle)
        #expect(MarkdownReaderSpread.pageRange(containing: middle.lowerBound - 1, pageCount: 5, columns: 2) == first)
        #expect(MarkdownReaderSpread.pageRange(containing: first.lowerBound - 1, pageCount: 5, columns: 2) == nil)
        #expect(MarkdownReaderSpread.pageRange(containing: last.upperBound, pageCount: 5, columns: 2) == nil)
    }
}
