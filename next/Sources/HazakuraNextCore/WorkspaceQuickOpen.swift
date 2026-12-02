import Foundation

/// One explicitly requested snapshot of names in the selected workspace. It holds
/// neither file contents, absolute paths, nor filesystem access.
package struct WorkspaceQuickOpen: Sendable {
    package struct Hit: Identifiable, Sendable {
        package let id: UUID
        package let name: String
        /// Relative to the selected workspace, empty for files directly in the root.
        package let parentPath: String
    }

    package let isPartial: Bool

    private typealias FolderStep = SelectedFolderCatalog.WorkspaceFolderStep
    struct Candidate: Sendable {
        let hit: Hit
        let observedByteCount: Int
        fileprivate let leafID: Data
        fileprivate let trail: [SelectedFolderCatalog.WorkspaceFolderStep]
        fileprivate let nameKey: String
        fileprivate let pathKey: String
    }

    private struct Visit {
        let row: SelectedFolderCatalog.Subfolder
        let trail: [FolderStep]
        let parentPath: String
    }

    private static let folderLimit = 64 // Includes the selected root and failed attempts.
    private static let rowLimit = 4_096 // Includes both file and folder rows in the snapshot budget.
    private static let depthLimit = 8 // Root at depth zero, as in the sidebar.
    private static let resultLimit = 64
    private static let queryByteLimit = 8_192
    private let root: SelectedFolderCatalog
    private let candidates: [Candidate]

    // Source search also needs the observed byte counts for budgeting.
    var sourceCandidates: [Candidate] { candidates }

    /// All names from the bounded scan, in scan order, without the name-search display cap.
    package var bookHits: [Hit] { candidates.map(\.hit) }

    func checkRoot(at url: URL) throws {
        try root.checkWorkspaceRoot(from: url)
    }

    @concurrent
    package static func scan(root: SelectedFolderCatalog, at url: URL) async throws -> Self {
        let refreshed = try await root.refresh(from: url)
        var candidates: [Candidate] = []
        var queue: [Visit] = []
        var remainingRows = rowLimit
        var partial = false

        func collect(_ folder: SelectedFolderCatalog, trail: [FolderStep], parentPath: String) throws {
            let rowCount = folder.entries.count + folder.subfolders.count
            let fileCount = min(folder.entries.count, remainingRows)
            let childCount = min(folder.subfolders.count, remainingRows - fileCount)
            partial = partial || rowCount > remainingRows
            remainingRows -= fileCount + childCount

            let parentKey = key(parentPath)
            for entry in folder.entries.prefix(fileCount) {
                try Task.checkCancellation()
                let hit = Hit(id: UUID(), name: entry.name, parentPath: parentPath)
                let nameKey = key(entry.name)
                candidates.append(Candidate(hit: hit, observedByteCount: entry.observedByteCount,
                                            leafID: entry.id, trail: trail, nameKey: nameKey,
                                            pathKey: parentPath.isEmpty ? nameKey : parentKey + "/" + nameKey))
            }

            let visitCount = trail.count < depthLimit && remainingRows > 0
                ? min(childCount, folderLimit - 1 - queue.count) : 0
            partial = partial || visitCount < folder.subfolders.count
            for child in folder.subfolders.prefix(visitCount) {
                queue.append(Visit(row: child, trail: trail, parentPath: parentPath))
            }
        }

        try collect(refreshed, trail: [], parentPath: "")
        var next = 0
        while next < queue.count && remainingRows > 0 {
            try Task.checkCancellation()
            let visit = queue[next]
            next += 1
            let child: SelectedFolderCatalog
            do {
                child = try refreshed.readWorkspaceSubfolder(visit.row.id, in: visit.trail[...], from: url)
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                partial = true
                continue
            }
            let path = visit.parentPath.isEmpty ? visit.row.name : visit.parentPath + "/" + visit.row.name
            try collect(child, trail: visit.trail + [FolderStep(row: visit.row, catalog: child)], parentPath: path)
        }
        // A stale/unusable root invalidates the entire search, not just one branch.
        try refreshed.checkWorkspaceRoot(from: url)
        try Task.checkCancellation()
        return Self(isPartial: partial || next < queue.count, root: refreshed, candidates: candidates)
    }

    /// Querying a snapshot is a bounded, in-memory operation. A relative path is
    /// matched as display text only; it never becomes a path used for I/O.
    package func matches(_ query: String) -> (hits: [Hit], hasMore: Bool) {
        if query.isEmpty {
            return (candidates.prefix(Self.resultLimit).map(\.hit), candidates.count > Self.resultLimit)
        }
        guard query.utf8.prefix(Self.queryByteLimit + 1).count <= Self.queryByteLimit else { return ([], false) }
        let needle = Self.key(query)
        guard !needle.isEmpty else { return ([], false) }
        // A slash keeps the query in literal relative-path matching. Without
        // one, try the relative display path only after the existing name ranks.
        let abbreviation = needle.contains("/") ? nil : Array(needle)
        var ranks = Array(repeating: [Hit](), count: 6)
        var count = 0
        for candidate in candidates {
            let rank: Int
            if candidate.nameKey == needle { rank = 0 }
            else if candidate.nameKey.hasPrefix(needle) { rank = 1 }
            else if candidate.nameKey.range(of: needle, options: .literal) != nil { rank = 2 }
            else if candidate.pathKey.range(of: needle, options: .literal) != nil { rank = 3 }
            else if let abbreviation, Self.matchesAbbreviation(abbreviation, in: candidate.nameKey) { rank = 4 }
            else if let abbreviation, !candidate.hit.parentPath.isEmpty,
                    Self.matchesAbbreviation(abbreviation, in: candidate.pathKey) { rank = 5 }
            else { continue }
            count += 1
            if ranks[rank].count < Self.resultLimit { ranks[rank].append(candidate.hit) }
        }
        return (Array(ranks.joined().prefix(Self.resultLimit)), count > Self.resultLimit)
    }

    @concurrent
    package func read(_ id: UUID, from rootURL: URL) async throws -> (file: SelectedTextFile, url: URL, parent: URL) {
        try read(id, from: rootURL, beforePathRevalidation: {})
    }

    /// The caller must hold the original workspace root grant for this read.
    @concurrent
    package func renderBookChapter(_ id: UUID, fromRoot rootURL: URL) async throws -> WorkspaceBookChapter {
        let source = try read(id, from: rootURL, beforePathRevalidation: {}).file.source
        return try await WorkspaceBookChapter.project(source)
    }

    // Test seam at the same post-read, descriptor-pinned boundary as the catalog.
    func read(_ id: UUID, from rootURL: URL, byteLimit: Int = SelectedTextFile.byteLimit,
              beforePathRevalidation: () throws -> Void) throws -> (file: SelectedTextFile, url: URL, parent: URL) {
        try Task.checkCancellation()
        guard let row = candidates.first(where: { $0.hit.id == id }) else {
            throw SelectedFolderCatalog.ScanError.entryNotListed
        }
        return try root.readWorkspaceEntry(row.leafID, in: row.trail[...], from: rootURL, byteLimit: byteLimit,
                                           beforePathRevalidation: beforePathRevalidation)
    }

    private static func matchesAbbreviation(_ needle: [Character], in name: String) -> Bool {
        var next = 0
        for character in name where character == needle[next] {
            next += 1
            if next == needle.count { return true }
        }
        return false
    }

    private static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }
}
