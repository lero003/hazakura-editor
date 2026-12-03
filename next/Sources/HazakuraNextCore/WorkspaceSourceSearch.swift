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
        /// Bounded, plain-text context aligned with the displayed matches of this saved version.
        fileprivate let excerpts: [String?]
        package var firstExcerpt: String? { excerpts.first ?? nil }
        package func excerpt(forMatchID id: Int) -> String? {
            guard let index = matches.firstIndex(where: { $0.id == id }), excerpts.indices.contains(index) else { return nil }
            return excerpts[index]
        }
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
    // A manuscript can be as large as a directly opened file. The independent
    // workspace budget still limits the total I/O, including each growth probe.
    private static let byteLimit = 32 * 1_024 * 1_024
    private static let resultLimit = 64

    /// The caller owns the selected root access. The query is never used as a path.
    /// Results carry only match positions and bounded excerpts for displayed matches;
    /// neither the results nor the name catalog retain the opened source snapshot or grants.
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
            guard size >= 0, size <= SelectedTextFile.byteLimit, size < remainingBytes else {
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
            guard let matches = SourceSearch.search(query, in: file.source, collectingDisplayRanges: hits.count < resultLimit) else {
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
            var source = file.source
            let excerpts = source.withUTF8 { bytes in
                matches.displayUTF8Ranges.map { excerpt(in: bytes, around: $0) }
            }
            hits.append(Hit(id: row.id, name: row.name, parentPath: row.parentPath, matches: matches.matches,
                            hasMoreMatches: matches.hasMore, excerpts: excerpts,
                            fingerprint: file.workspacePositionFingerprint))
        }

        // A changed/invalid root invalidates the report, including an empty one.
        try catalog.checkRoot(at: rootURL)
        try Task.checkCancellation()
        return Report(hits: hits, isPartial: catalog.isPartial || skipped > 0 || omittedHit, skippedFileCount: skipped)
    }

    private static func excerpt(in bytes: UnsafeBufferPointer<UInt8>, around match: Range<Int>) -> String? {
        // Decode only the bounded context, moving either cut inward to a UTF-8 scalar boundary.
        var lower = max(0, match.lowerBound - 32)
        var upper = min(bytes.count, match.upperBound + 96)
        while lower < match.lowerBound && bytes[lower] & 0xC0 == 0x80 { lower += 1 }
        while upper < bytes.count && bytes[upper] & 0xC0 == 0x80 { upper -= 1 }
        let before = String(decoding: bytes[lower..<match.lowerBound], as: UTF8.self)
        let after = String(decoding: bytes[match.upperBound..<upper], as: UTF8.self)
        let breakBefore = before.lastIndex(where: \.isNewline)
        let breakAfter = after.firstIndex(where: \.isNewline)
        let prefix = breakBefore.map { before[before.index(after: $0)...] } ?? before[...]
        let suffix = breakAfter.map { after[..<$0] } ?? after[...]
        let matched = String(decoding: bytes[match], as: UTF8.self)
        let text = "\(prefix)\(matched)\(suffix)"
        var display = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x061C, 0x200E...0x200F, 0x202A...0x202E, 0x2066...0x2069:
                continue // Directional controls must not reorder the surrounding label.
            default:
                if CharacterSet.newlines.contains(scalar) || scalar.properties.generalCategory == .control {
                    display.append(" ")
                } else {
                    display.append(scalar)
                }
            }
        }
        let visible = String(display).trimmingCharacters(in: .whitespaces)
        guard !visible.isEmpty else { return nil }
        let leading = lower > 0 && breakBefore == nil ? "…" : ""
        let trailing = upper < bytes.count && breakAfter == nil ? "…" : ""
        return leading + visible + trailing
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
