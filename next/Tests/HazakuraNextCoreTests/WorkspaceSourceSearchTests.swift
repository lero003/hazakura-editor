import Darwin
import Foundation
import HazakuraNextCore
import Testing

struct WorkspaceSourceSearchTests {
    @Test func findsLiteralSourceInStableOrderWithOpaqueVersionPinnedHits() async throws {
        try await withFixture { root in
            let fm = FileManager.default
            let left = root.appending(path: "章1", directoryHint: .isDirectory)
            let right = root.appending(path: "章2/節", directoryHint: .isDirectory)
            for folder in [left, right] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let source = "A.*\r\n😀a.*\ra.*\na.*"
            let leftFile = left.appending(path: "原稿.md")
            try Data(source.utf8).write(to: leftFile)
            let rightFile = right.appending(path: "原稿.md")
            let utf16 = try #require(String(repeating: "a.*\r\n", count: 65).data(using: .utf16LittleEndian))
            try (Data([0xFF, 0xFE]) + utf16).write(to: rightFile)
            try Data("A.* ac abc".utf8).write(to: root.appending(path: "a.*.txt"))
            try Data("a.*".utf8).write(to: root.appending(path: ".hidden"))
            try fm.createSymbolicLink(at: root.appending(path: "link.txt"), withDestinationURL: leftFile)
            try fm.createSymbolicLink(at: root.appending(path: "link-dir"), withDestinationURL: right)

            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search("a.*", using: snapshot, at: root)
            #expect(report.isPartial == false)
            #expect(report.skippedFileCount == 0)
            #expect(report.hits.map(\.name) == ["原稿.md", "原稿.md"])
            #expect(report.hits.map(\.parentPath) == ["章1", "章2/節"])
            #expect(report.hits.map(\.firstLine) == [2, 1])
            #expect(report.hits.map(\.matchCount) == [3, 64])
            #expect(report.hits.map(\.hasMoreMatches) == [false, true])
            #expect(Set(report.hits.map(\.id)).count == 2)
            let hit = try #require(report.hits.first)
            #expect(hit.matches.map(\.line) == [2, 3, 4])
            #expect(hit.matches.map(\.id) == [7, 11, 15])
            let capped = try #require(report.hits.last)
            #expect(capped.matches.map(\.id) == (0..<64).map { $0 * 5 })
            #expect(capped.matches.last?.line == 64)
            let opened = try await WorkspaceSourceSearch.reopen(hit, using: snapshot, at: root)
            #expect(opened.file.source == source)
            #expect(opened.file.originalBytes == Data(source.utf8))
            #expect(opened.parent.path == left.path)
            #expect(opened.url.path == leftFile.path)
            #expect(hit.firstRange == NSRange(location: 7, length: 3))
            let firstRange = try #require(Range(hit.firstRange, in: opened.file.source))
            #expect(opened.file.source[firstRange] == "a.*")

            let otherSnapshot = try await scan(root)
            await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                try await WorkspaceSourceSearch.reopen(hit, using: otherSnapshot, at: root)
            }
            // Same byte count, same inode, different literal location.
            try Data("a.*\r\n😀A.*\ra.*\na.*".utf8).write(to: leftFile)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await WorkspaceSourceSearch.reopen(hit, using: snapshot, at: root)
            }
        }
    }

    @Test func disclosesInvalidOversizedBinaryAndStaleFilesAsSkipped() async throws {
        try await withFixture { root in
            try Data([0xFF, 0x41]).write(to: root.appending(path: "invalid.md"))
            try Data([0x41, 0, 0x42]).write(to: root.appending(path: "binary.txt"))
            try Data("%PDF-1.7\nneedle".utf8).write(to: root.appending(path: "disguised.txt"))
            try Data(count: SelectedTextFile.byteLimit + 1).write(to: root.appending(path: "oversized"))
            try Data("needle\n".utf8).write(to: root.appending(path: "README"))
            let stale = root.appending(path: "stale.txt")
            try Data("not a match".utf8).write(to: stale)

            let snapshot = try await scan(root)
            try Data("needle in a different version".utf8).write(to: stale)
            let report = try await WorkspaceSourceSearch.search("needle", using: snapshot, at: root)
            #expect(report.hits.map(\.name) == ["README"])
            #expect(report.skippedFileCount == 5)
            #expect(report.isPartial)
        }
    }

    @Test func disclosesInheritedTraversalAndSkipsChangedChildWhileKeepingAnotherBranch() async throws {
        try await withFixture { root in
            let fm = FileManager.default
            var deep = root
            for level in 1...9 { deep = deep.appending(path: "depth-\(level)", directoryHint: .isDirectory) }
            let changing = root.appending(path: "chapter", directoryHint: .isDirectory)
            for folder in [deep, changing] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            for folder in [deep, changing, root] {
                try Data("needle".utf8).write(to: folder.appending(path: "existing.md"))
            }
            let snapshot = try await scan(root)
            try Data("needle".utf8).write(to: changing.appending(path: "inserted.md"))
            let report = try await WorkspaceSourceSearch.search("needle", using: snapshot, at: root)
            #expect(snapshot.isPartial)
            #expect(report.hits.map(\.parentPath) == [""])
            #expect(report.skippedFileCount == 1)
            #expect(report.isPartial)
        }
    }

    @Test func distinguishesExactlyTheResultLimitFromAnOmittedHit() async throws {
        try await withFixture { root in
            for index in 0..<65 {
                let text = index == 64 ? "any" : "any only64"
                try Data(text.utf8).write(to: root.appending(path: numberedFile(index)))
            }
            let snapshot = try await scan(root)
            let exact = try await WorkspaceSourceSearch.search("only64", using: snapshot, at: root)
            let limited = try await WorkspaceSourceSearch.search("any", using: snapshot, at: root)
            #expect(exact.hits.count == 64)
            #expect(exact.isPartial == false)
            #expect(limited.hits.map(\.id) == exact.hits.map(\.id))
            #expect(limited.isPartial)
            #expect(limited.skippedFileCount == 0)
        }
    }

    @Test func stopsReadingAt256Candidates() async throws {
        try await withFixture { root in
            for index in 0...256 {
                let text = [255, 256].contains(index) ? "needle" : ""
                try Data(text.utf8).write(to: root.appending(path: numberedFile(index)))
            }
            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search("needle", using: snapshot, at: root)
            #expect(report.hits.map(\.name) == [numberedFile(255)])
            #expect(report.skippedFileCount == 1)
            #expect(report.isPartial)
        }
    }

    @Test func chargesPotentialBytesEvenWhenADecoderRejectsTheFile() async throws {
        try await withFixture { root in
            // Budget fills after 16 reads including each one's one-byte growth probe.
            let payloadBytes = SelectedTextFile.byteLimit - 1
            let binary = Data(count: payloadBytes)
            for index in 0..<15 {
                try binary.write(to: root.appending(path: numberedFile(index)))
            }
            let match = String(repeating: "x ", count: 65)
            try Data((match + String(repeating: "a", count: payloadBytes - match.utf8.count)).utf8)
                .write(to: root.appending(path: numberedFile(15)))
            try Data("x".utf8).write(to: root.appending(path: numberedFile(16)))

            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search("x", using: snapshot, at: root)
            #expect(report.hits.map(\.name) == [numberedFile(15)])
            #expect(report.skippedFileCount == 16)
            #expect(report.isPartial)
        }
    }

    @Test func rejectsRootInsertionInsteadOfReportingAllFilesSkipped() async throws {
        try await withFixture { root in
            let snapshot = try await scan(root)
            try Data("needle".utf8).write(to: root.appending(path: "new.txt"))
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await WorkspaceSourceSearch.search("needle", using: snapshot, at: root)
            }
        }
    }

    @Test func rejectsInvalidQueriesAndNeverReturnsAnAlreadyCancelledReport() async throws {
        try await withFixture { root in
            let snapshot = try await scan(root)
            await #expect(throws: WorkspaceSourceSearch.SearchError.invalidQuery) {
                try await WorkspaceSourceSearch.search("a\nb", using: snapshot, at: root)
            }
            await withDiscardingTaskGroup { group in
                group.cancelAll()
                group.addTask {
                    await #expect(throws: CancellationError.self) {
                        try await WorkspaceSourceSearch.search("needle", using: snapshot, at: root)
                    }
                }
            }
        }
    }

    private func scan(_ root: URL) async throws -> WorkspaceQuickOpen {
        let original = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        return try await WorkspaceQuickOpen.scan(root: original, at: root)
    }

    private func numberedFile(_ number: Int) -> String {
        String(format: "%03d.txt", number)
    }

    private func withFixture(_ body: (URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let resolved = fm.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "HazakuraWorkspaceSourceSearchTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try await body(folder)
    }
}
