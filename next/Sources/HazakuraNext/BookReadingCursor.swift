import Foundation
import HazakuraNextCore

/// Keeps the reader's block anchor within one frozen book projection.
struct BookReadingCursor {
    private(set) var sectionIndex = 0
    private(set) var viewportID = UUID()
    private(set) var blockIndex: Int? = nil
    private(set) var jumpID = UUID()

    @discardableResult
    mutating func move(by delta: Int, in sections: [MarkdownBookPreview.Section]) -> Bool {
        let (nextIndex, overflow) = sectionIndex.addingReportingOverflow(delta)
        guard !overflow, sections.indices.contains(nextIndex) else { return false }
        sectionIndex = nextIndex
        viewportID = UUID()
        blockIndex = nil
        jumpID = UUID()
        return true
    }

    @discardableResult
    mutating func jump(to match: MarkdownReaderSearch.BookMatch, in sections: [MarkdownBookPreview.Section]) -> Bool {
        guard let index = sections.firstIndex(where: { $0.id == match.sectionID }),
              sections[index].blocks.indices.contains(match.blockIndex) else { return false }
        if sectionIndex != index {
            sectionIndex = index
            viewportID = UUID()
        }
        blockIndex = match.blockIndex
        // A repeated jump still needs to reposition the reader.
        jumpID = UUID()
        return true
    }

    @discardableResult
    mutating func setBlock(_ block: Int, in sections: [MarkdownBookPreview.Section], viewportID: UUID) -> Bool {
        guard self.viewportID == viewportID,
              sections.indices.contains(sectionIndex),
              sections[sectionIndex].blocks.indices.contains(block) else { return false }
        blockIndex = block
        jumpID = UUID()
        return true
    }
}
