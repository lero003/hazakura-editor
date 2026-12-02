import Foundation

/// A one-shot search of on-disk source in an explicitly requested workspace snapshot.
package enum WorkspaceSourceSearch {
    package struct Hit: Identifiable, Sendable {
        package let id: UUID
        package let name: String
        /// Relative to the selected workspace, empty for files directly in the root.
        package let parentPath: String
        /// Nonempty, bounded by SourceSearch. Ranges are UTF-16 and valid only for the verified source version.
        package let matches: [SourceSearch.Match]
        package let hasMoreMatches: Bool
        package var matchCount: Int { matches.count }
        package var firstLine: Int { matches[0].line }
        package var firstRange: NSRange { matches[0].range }
        fileprivate let fingerprint: Data
    }

    package struct Report: Sendable {
        package let hits: [Hit]
        /// The scan, content search or displayed files did not cover all possible results.
        package let isPartial: Bool
        /// Known candidates not searched successfully. Does not count undiscovered
        /// files or searched files omitted from the displayed results.
        package let skippedFileCount: Int
    }

    package enum SearchError: Error, Equatable {
        case invalidQuery
    }

    private static let fileLimit = 256
    // Folder-wide scanning does not inherit the direct-open and save limit.
    private static let perFileByteLimit = 2 * 1_024 * 1_024
    private static let byteLimit = 32 * 1_024 * 1_024
    private static let resultLimit = 64

    /// The caller owns the selected root access. The query is never used as a path,
    /// and neither results nor the name catalog keep opened source or access grants.
    @concurrent
    package static func search(_ query: String, using catalog: WorkspaceQuickOpen, at rootURL: URL) async throws -> Report {
        try Task.checkCancellation()
        guard SourceSearch.canSearch(query) else { throw SearchError.invalidQuery }
        try catalog.checkRoot(at: rootURL)

        let candidates = catalog.sourceCandidates
        let window = candidates.prefix(fileLimit)
        var remainingBytes = byteLimit
        var skipped = candidates.count - window.count
        var hits: [Hit] = []
        var omittedHit = false
        for candidate in window {
            try Task.checkCancellation()
            let size = candidate.observedByteCount
            // Account for the bounded reader's possible one-byte probe for growth.
            // Its descriptor must match the observed version (including size) before I/O.
            guard size >= 0, size <= perFileByteLimit, size < remainingBytes else {
                skipped += 1
                continue
            }
            remainingBytes -= size + 1

            let file: SelectedTextFile
            do {
                file = try catalog.read(candidate.hit.id, from: rootURL, byteLimit: size, beforePathRevalidation: {}).file
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                skipped += 1
                continue
            }
            guard let matches = SourceSearch.search(query, in: file.source) else {
                try Task.checkCancellation()
                // A decoded representation can exceed SourceSearch's UTF-8 bound.
                skipped += 1
                continue
            }
            guard !matches.matches.isEmpty else { continue }
            guard hits.count < resultLimit else {
                omittedHit = true
                continue
            }
            let row = candidate.hit
            hits.append(Hit(id: row.id, name: row.name, parentPath: row.parentPath, matches: matches.matches,
                            hasMoreMatches: matches.hasMore,
                            fingerprint: file.workspacePositionFingerprint))
        }

        // A changed/invalid root invalidates the report, including an empty one.
        try catalog.checkRoot(at: rootURL)
        try Task.checkCancellation()
        return Report(hits: hits, isPartial: catalog.isPartial || skipped > 0 || omittedHit, skippedFileCount: skipped)
    }

    /// Reopen the same listed version, then independently check the searched bytes
    /// before the caller can apply the saved range to the returned source.
    @concurrent
    package static func reopen(_ hit: Hit, using snapshot: WorkspaceQuickOpen, at url: URL) async throws
        -> (file: SelectedTextFile, url: URL, parent: URL) {
        let reopened = try await snapshot.read(hit.id, from: url)
        try Task.checkCancellation()
        guard reopened.file.workspacePositionFingerprint == hit.fingerprint else {
            throw SelectedFolderCatalog.ScanError.selectionChanged
        }
        try Task.checkCancellation()
        return reopened
    }
}
