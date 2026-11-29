import HazakuraNextCore

/// A resume request frozen with the single-document reader snapshot.
enum MarkdownReadingResume: Equatable {
    case start
    case sameRevision(Int)
    case changedRevision(MarkdownReadingAnchor?)

    enum Resolution: Equatable {
        case start
        case block(Int)
        case unavailable

        var blockIndex: Int? {
            if case .block(let index) = self { return index }
            return nil
        }
    }

    /// Always resolve against the entire projection, not a chapter or page.
    func resolve(in blocks: [MarkdownPreview.Block]) -> Resolution {
        switch self {
        case .start:
            return .start
        case .sameRevision(let index):
            return blocks.indices.contains(index) ? .block(index) : .start
        case .changedRevision(let anchor):
            guard let index = anchor?.resolve(in: blocks) else { return .unavailable }
            return .block(index)
        }
    }
}
