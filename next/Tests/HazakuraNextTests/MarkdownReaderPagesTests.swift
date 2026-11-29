import CoreGraphics
@testable import HazakuraNext
import Testing

struct MarkdownReaderPagesTests {
    @Test func packsBlocksAndGapsWithoutAddingTrailingSpace() throws {
        let layout = try MarkdownReaderPages(heights: [30, 65, 30, 30, 30][...], pageHeight: 100, spacing: 5)

        #expect(layout.pages.map(\.range) == [0..<2, 2..<5])
        #expect(layout.pages.allSatisfy { !$0.requiresScrolling })
        #expect(layout.pageIndex(containing: 1) == 0)
        #expect(layout.pageIndex(containing: 2) == 1)
        #expect(layout.pageIndex(containing: -1) == nil)
        #expect(layout.pageIndex(containing: 5) == nil)
    }

    @Test func keepsGlobalIDsAcrossLayoutChanges() throws {
        let heights: [CGFloat] = [10, 10, 40, 45, 50, 30]
        let wide = try MarkdownReaderPages(heights: heights[2...], pageHeight: 100, spacing: 5)
        let compact = try MarkdownReaderPages(heights: heights[2...], pageHeight: 70, spacing: 5)
        let anchor = 4

        #expect(wide.pages.map(\.range) == [2..<4, 4..<6])
        #expect(compact.pages.map(\.range) == [2..<3, 3..<4, 4..<5, 5..<6])
        #expect(wide.pageIndex(containing: anchor) == 1)
        #expect(compact.pageIndex(containing: anchor) == 2)
        #expect(compact.pageIndex(containing: 1) == nil)
    }

    @Test func keepsAnOversizedBlockOnItsOwnScrollablePage() throws {
        let layout = try MarkdownReaderPages(heights: [120, 100, 130, 10, 20, 150][...], pageHeight: 100, spacing: 5)

        #expect(layout.pages.map(\.range) == [0..<1, 1..<2, 2..<3, 3..<5, 5..<6])
        #expect(layout.pages.map(\.requiresScrolling) == [true, false, true, false, true])
        #expect(layout.pageIndex(containing: 5) == 4)
    }

    @Test func emptyInputHasNoPages() throws {
        let layout = try MarkdownReaderPages(heights: [], pageHeight: 100, spacing: 0)
        #expect(layout.pages.isEmpty)
        #expect(layout.pageIndex(containing: 0) == nil)
    }

    @Test(arguments: [CGFloat.zero, -.infinity, .nan, .infinity])
    func rejectsInvalidPageHeight(_ height: CGFloat) {
        #expect(throws: MarkdownReaderPages.LayoutError.invalidGeometry) {
            try MarkdownReaderPages(heights: [10][...], pageHeight: height, spacing: 5)
        }
    }

    @Test(arguments: [CGFloat(-1), .nan, .infinity])
    func rejectsInvalidSpacing(_ spacing: CGFloat) {
        #expect(throws: MarkdownReaderPages.LayoutError.invalidGeometry) {
            try MarkdownReaderPages(heights: [10][...], pageHeight: 100, spacing: spacing)
        }
    }

    @Test(arguments: [CGFloat.zero, -1, .nan, .infinity])
    func rejectsAnInvalidMeasurementWithoutReturningPartialPages(_ height: CGFloat) {
        // First place an oversized block, so invalid input also rejects an already partially built layout.
        let heights: [CGFloat] = [10, 20, 110, height]
        #expect(throws: MarkdownReaderPages.LayoutError.invalidBlockHeight(index: 3)) {
            try MarkdownReaderPages(heights: heights[2...], pageHeight: 100, spacing: 0)
        }
    }
}
