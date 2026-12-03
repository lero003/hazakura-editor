/// The saved text of one explicitly selected chapter, never a partial projection.
package enum WorkspaceBookChapter: Sendable, Equatable {
    case rendered([MarkdownPreview.Block])
    case plainSource(String)
    case unavailable(MarkdownPreview.Limit)

    @concurrent
    static func project(_ source: String) async throws -> Self {
        let projection = try await MarkdownPreview.renderForReader(source, includesReadingAnchors: false)
        try Task.checkCancellation()
        switch projection {
        case .rendered(let blocks):
            return .rendered(blocks)
        case .unavailable(.parseFailed):
            return .unavailable(.parseFailed)
        case .unavailable(let limit):
            let plainSourceByteLimit = 16 * 1024 * 1024
            let admitted = source.utf8.prefix(plainSourceByteLimit + 1).count <= plainSourceByteLimit
                && EditorSourceAdmission.rejection(for: source) == nil
            try Task.checkCancellation()
            return admitted ? .plainSource(source) : .unavailable(limit)
        }
    }
}
