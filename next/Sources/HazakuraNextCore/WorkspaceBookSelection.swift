import Foundation

/// An ordered selection of entries in the current workspace folder. It holds no
/// source text, absolute paths, or filesystem access.
package struct WorkspaceBookSelection: Sendable {
    package static let chapterCount = 2...100
    private static let chapterByteLimit = 128 * 1_024

    package let orderedEntryIDs: [Data]
    private let root: SelectedFolderCatalog
    private let trail: [SelectedFolderCatalog.WorkspaceFolderStep]

    package init?(catalogs: [SelectedFolderCatalog], orderedEntryIDs: [Data]) {
        guard Self.chapterCount.contains(orderedEntryIDs.count), let current = catalogs.last else { return nil }
        let chosenIDs = Set(orderedEntryIDs)
        guard chosenIDs.count == orderedEntryIDs.count,
              chosenIDs.isSubset(of: Set(current.entries.map(\.id))),
              let (root, trail) = SelectedFolderCatalog.workspaceTrail(from: catalogs) else { return nil }
        self.orderedEntryIDs = orderedEntryIDs
        self.root = root
        self.trail = trail
    }

    /// The caller must hold the original workspace root grant for this read.
    @concurrent
    package func renderChapter(_ id: Data, fromRoot url: URL) async throws -> MarkdownPreview.Result {
        try await renderChapter(id, fromRoot: url, beforePathRevalidation: {})
    }

    // Per-read test seam at the catalog's pinned, post-read revalidation boundary.
    @concurrent
    func renderChapter(_ id: Data, fromRoot url: URL, beforePathRevalidation: @Sendable () throws -> Void)
        async throws -> MarkdownPreview.Result {
        try Task.checkCancellation()
        guard orderedEntryIDs.contains(id) else { throw SelectedFolderCatalog.ScanError.entryNotListed }
        let source = try root.readWorkspaceEntry(id, in: trail[...], from: url, byteLimit: Self.chapterByteLimit,
                                                 beforePathRevalidation: beforePathRevalidation).file.source
        let projection = try await MarkdownPreview.render(source)
        try Task.checkCancellation()
        return projection
    }
}
