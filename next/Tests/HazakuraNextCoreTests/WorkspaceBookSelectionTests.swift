import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct WorkspaceBookSelectionTests {
    @Test func rendersTheNinthChapterInTheChosenOrderFromTheCurrentFolder() async throws {
        try await withFixture { root in
            let folder = root.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let order = [2, 4, 6, 8, 1, 3, 5, 7, 9]
            let ids = order.map { id("\($0).md") }
            for index in order {
                try Data("# 章 \(index)\n\n本文 \(index)\n".utf8).write(to: folder.appending(path: "\(index).md"))
            }
            try Data("# 別の原稿".utf8).write(to: root.appending(path: "9.md"))
            let catalogs = try await catalogTrail(from: root, descending: ["章"])
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: ids))
            #expect(book.orderedEntryIDs == ids)

            let ninthID = try #require(book.orderedEntryIDs.last)
            let result = try await book.renderChapter(ninthID, fromRoot: root)
            guard case .rendered(let blocks) = result else {
                Issue.record("Expected the selected ninth chapter to render")
                return
            }
            #expect(blocks.map { $0.runs.map(\.text).joined() } == ["章 9", "本文 9"])
        }
    }

    @Test func rejectsInvalidCountsAndIDsAndDoesNotRenderUnselectedEntries() async throws {
        try await withFixture { root in
            let ids = (1...101).map { id("\($0).md") }
            for index in 1...101 {
                try Data().write(to: root.appending(path: "\(index).md"))
            }
            let catalogs = try await catalogTrail(from: root)
            for invalid in [[], [ids[0]], ids, [ids[0], ids[0]], [ids[0], id("2.MD")], [ids[0], id("../2.md")]] {
                #expect(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: invalid) == nil)
            }
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: Array(ids.prefix(2))))
            await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                try await book.renderChapter(ids[2], fromRoot: root)
            }
        }
    }

    @Test func rejectsCatalogsWithoutTheOriginalRootAndEveryListedParent() async throws {
        try await withFixture { root in
            let section = root.appending(path: "章/節", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: section, withIntermediateDirectories: true)
            let ids = try writeChapters(in: section)
            let catalogs = try await catalogTrail(from: root, descending: ["章", "節"])
            let independent = try await SelectedFolderCatalog.read(from: section, includingSubfolders: true)
            let namesOnlyRoot = try await SelectedFolderCatalog.read(from: section)
            for invalid in [[], [catalogs[2]], [catalogs[0], catalogs[2]],
                            [catalogs[0], catalogs[1], independent], [namesOnlyRoot]] {
                #expect(WorkspaceBookSelection(catalogs: invalid, orderedEntryIDs: ids) == nil)
            }
        }
    }

    @Test func selectionDoesNotReadBodiesAndEachChapterIsCheckedOnlyWhenRequested() async throws {
        try await withFixture { root in
            let ids = try writeChapters(in: root)
            let malformed = root.appending(path: "invalid.md")
            try Data([0xFF, 0x41]).write(to: malformed)
            let catalogs = try await catalogTrail(from: root)
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: [ids[0], id("invalid.md")]))
            let expected = try await MarkdownPreview.render("# 章 1\n")
            #expect(try await book.renderChapter(ids[0], fromRoot: root) == expected)
            await #expect(throws: SelectedTextFile.ReadError.invalidUTF8) {
                try await book.renderChapter(id("invalid.md"), fromRoot: root)
            }
        }
    }

    @Test func enforcesBothOnDiskAndDecodedProjectionLimits() async throws {
        try await withFixture { root in
            let limit = 128 * 1_024
            let onDisk = Data(repeating: 0x61, count: limit)
            try onDisk.write(to: root.appending(path: "at-limit.md"))
            try (onDisk + Data([0x61])).write(to: root.appending(path: "above-limit.md"))
            let largerAfterDecoding = String(repeating: "桜", count: (limit - 2) / 2)
            let utf16 = try #require(largerAfterDecoding.data(using: .utf16LittleEndian))
            let encoded = Data([0xFF, 0xFE]) + utf16
            try #require(encoded.count == limit)
            try encoded.write(to: root.appending(path: "decoded-limit.md"))
            let catalogs = try await catalogTrail(from: root)
            let ids = [id("at-limit.md"), id("above-limit.md"), id("decoded-limit.md")]
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: ids))

            let result = try await book.renderChapter(ids[0], fromRoot: root)
            guard case .rendered(let blocks) = result else {
                Issue.record("Expected Markdown at the inclusive on-disk limit to render")
                return
            }
            #expect(blocks.first?.runs.first?.text.utf8.count == limit)
            await #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try await book.renderChapter(ids[1], fromRoot: root)
            }
            #expect(try await book.renderChapter(ids[2], fromRoot: root) == .unavailable(.inputTooLarge))
        }
    }

    @Test func rejectsAnInPlaceRewriteBeforeRendering() async throws {
        try await withFixture { root in
            let ids = try writeChapters(in: root)
            let catalogs = try await catalogTrail(from: root)
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: ids))
            try Data("# 同じファイルの別の版".utf8).write(to: root.appending(path: "one.md"))
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await book.renderChapter(ids[0], fromRoot: root)
            }
        }
    }

    @Test func rejectsALeafSwappedForASymlinkDuringReading() async throws {
        try await withFixture { root in
            let ids = try writeChapters(in: root)
            let catalogs = try await catalogTrail(from: root)
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: ids))
            let edited = root.appending(path: "one.md")
            let target = root.appending(path: "two.md")
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await book.renderChapter(ids[0], fromRoot: root, beforePathRevalidation: {
                    let fm = FileManager.default
                    try fm.removeItem(at: edited)
                    try fm.createSymbolicLink(at: edited, withDestinationURL: target)
                })
            }
        }
    }

    @Test func rejectsALowerAncestorSwapAfterReadEvenWithTheOriginalImmediateParent() async throws {
        try await withFixture { fixture in
            let fm = FileManager.default
            let root = fixture.appending(path: "選択", directoryHint: .isDirectory)
            let replaced = root.appending(path: "部/章", directoryHint: .isDirectory)
            let current = replaced.appending(path: "節", directoryHint: .isDirectory)
            let moved = fixture.appending(path: "旧章", directoryHint: .isDirectory)
            try fm.createDirectory(at: current, withIntermediateDirectories: true)
            let ids = try writeChapters(in: current)
            let catalogs = try await catalogTrail(from: root, descending: ["部", "章", "節"])
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: ids))

            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await book.renderChapter(ids[0], fromRoot: root, beforePathRevalidation: {
                    let fm = FileManager.default
                    try fm.moveItem(at: replaced, to: moved)
                    try fm.createDirectory(at: replaced, withIntermediateDirectories: false)
                    try fm.moveItem(at: moved.appending(path: "節", directoryHint: .isDirectory), to: current)
                })
            }
        }
    }

    @Test(arguments: [false, true])
    func cancellationDoesNotDeliverAChapter(_ afterRead: Bool) async throws {
        try await withFixture { root in
            let ids = try writeChapters(in: root)
            let catalogs = try await catalogTrail(from: root)
            let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: ids))
            await withThrowingTaskGroup(of: MarkdownPreview.Result.self) { group in
                if afterRead == false { group.cancelAll() }
                group.addTask {
                    if afterRead {
                        return try await book.renderChapter(ids[0], fromRoot: root, beforePathRevalidation: {
                            withUnsafeCurrentTask { $0?.cancel() }
                        })
                    }
                    return try await book.renderChapter(ids[0], fromRoot: root)
                }
                await #expect(throws: CancellationError.self) { try await group.next() }
            }
        }
    }

    @Test func rendersSameNamedChaptersByTheirDistinctWorkspaceHits() async throws {
        try await withFixture { root in
            let fixtures = [("前編", "# 前編の本文\n"), ("後編/節", "# 後編の本文\n")]
            for (path, source) in fixtures {
                let folder = root.appending(path: path, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(source.utf8).write(to: folder.appending(path: "第一章.md"))
            }
            let snapshot = try await scanBookCandidates(in: root)
            #expect(snapshot.bookHits.map(\.name) == ["第一章.md", "第一章.md"])
            #expect(snapshot.bookHits.map(\.parentPath) == fixtures.map { $0.0 })
            #expect(Set(snapshot.bookHits.map(\.id)).count == 2)

            for (path, source) in fixtures {
                let hit = try #require(snapshot.bookHits.first { $0.parentPath == path })
                let expected = try await MarkdownPreview.render(source)
                #expect(try await snapshot.renderBookChapter(hit.id, fromRoot: root) == expected)
            }
        }
    }

    @Test func bookCandidatesKeepScanOrderBeyondTheNameSearchCapButNotBeyondScanDepth() async throws {
        try await withFixture { root in
            let names = (0...64).map { String(format: "%02d.md", $0) }
            for name in names.reversed() {
                try Data("# \(name)\n".utf8).write(to: root.appending(path: name))
            }
            var folder = root
            for depth in 1...9 {
                folder = folder.appending(path: "節", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                if depth >= 8 {
                    try Data().write(to: folder.appending(path: "depth-\(depth).md"))
                }
            }
            let snapshot = try await scanBookCandidates(in: root)
            let quickOpen = snapshot.matches("")
            #expect(quickOpen.hasMore)
            #expect(snapshot.isPartial)
            #expect(snapshot.bookHits.map(\.name) == names + ["depth-8.md"])
            #expect(snapshot.bookHits.prefix(64).map(\.id) == quickOpen.hits.map(\.id))

            let lastRootHit = try #require(snapshot.bookHits.first { $0.name == "64.md" })
            let expected = try await MarkdownPreview.render("# 64.md\n")
            #expect(try await snapshot.renderBookChapter(lastRootHit.id, fromRoot: root) == expected)
        }
    }

    @Test func rejectsUnknownAndEarlierSnapshotChapterIDs() async throws {
        try await withFixture { root in
            _ = try writeChapters(in: root)
            let previous = try await scanBookCandidates(in: root)
            let oldHit = try #require(previous.bookHits.first)
            let snapshot = try await scanBookCandidates(in: root)
            try #require(snapshot.bookHits.contains { $0.name == oldHit.name })

            for unlistedID in [UUID(), oldHit.id] {
                await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                    try await snapshot.renderBookChapter(unlistedID, fromRoot: root)
                }
            }
        }
    }

    @Test func listsUnreadableBodiesAndRejectsRewritesToTheListedChapter() async throws {
        try await withFixture { root in
            let folder = root.appending(path: "章/節", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: "original.md")
            try Data("# 原文\n".utf8).write(to: file)
            try Data([0xFF, 0x41]).write(to: folder.appending(path: "invalid.md"))
            let snapshot = try await scanBookCandidates(in: root)
            let valid = try #require(snapshot.bookHits.first { $0.name == "original.md" })
            let invalid = try #require(snapshot.bookHits.first { $0.name == "invalid.md" })
            let expected = try await MarkdownPreview.render("# 原文\n")
            #expect(try await snapshot.renderBookChapter(valid.id, fromRoot: root) == expected)
            await #expect(throws: SelectedTextFile.ReadError.invalidUTF8) {
                try await snapshot.renderBookChapter(invalid.id, fromRoot: root)
            }

            try Data("# 外部で更新した同じ原稿\n".utf8).write(to: file)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await snapshot.renderBookChapter(valid.id, fromRoot: root)
            }
        }
    }

    @Test func crossFolderChaptersShareTheDirectBookByteLimits() async throws {
        try await withFixture { root in
            let folder = root.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let limit = WorkspaceBookSelection.chapterByteLimit
            #expect(limit == 128 * 1_024)
            let onDisk = Data(repeating: 0x61, count: limit)
            try onDisk.write(to: folder.appending(path: "at-limit.md"))
            try (onDisk + Data([0x61])).write(to: folder.appending(path: "above-limit.md"))
            let largerAfterDecoding = String(repeating: "桜", count: (limit - 2) / 2)
            let utf16 = try #require(largerAfterDecoding.data(using: .utf16LittleEndian))
            try (Data([0xFF, 0xFE]) + utf16).write(to: folder.appending(path: "decoded-limit.md"))
            let snapshot = try await scanBookCandidates(in: root)
            let atLimit = try #require(snapshot.bookHits.first { $0.name == "at-limit.md" })
            let aboveLimit = try #require(snapshot.bookHits.first { $0.name == "above-limit.md" })
            let decodedLimit = try #require(snapshot.bookHits.first { $0.name == "decoded-limit.md" })

            let result = try await snapshot.renderBookChapter(atLimit.id, fromRoot: root)
            guard case .rendered(let blocks) = result else {
                Issue.record("Expected Markdown at the inclusive on-disk limit to render")
                return
            }
            #expect(blocks.first?.runs.first?.text.utf8.count == limit)
            await #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try await snapshot.renderBookChapter(aboveLimit.id, fromRoot: root)
            }
            #expect(try await snapshot.renderBookChapter(decodedLimit.id, fromRoot: root) == .unavailable(.inputTooLarge))
        }
    }

    @Test func cancelledWorkspaceChapterReadDoesNotReturnAProjection() async throws {
        try await withFixture { root in
            _ = try writeChapters(in: root)
            let snapshot = try await scanBookCandidates(in: root)
            let hit = try #require(snapshot.bookHits.first)
            await withThrowingTaskGroup(of: MarkdownPreview.Result.self) { group in
                group.cancelAll()
                group.addTask { try await snapshot.renderBookChapter(hit.id, fromRoot: root) }
                await #expect(throws: CancellationError.self) { try await group.next() }
            }
        }
    }

    private func scanBookCandidates(in root: URL) async throws -> WorkspaceQuickOpen {
        let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        return try await WorkspaceQuickOpen.scan(root: catalog, at: root)
    }

    private func id(_ name: String) -> Data { Data(name.utf8) }

    private func writeChapters(in folder: URL) throws -> [Data] {
        let names = ["one.md", "two.md"]
        for (index, name) in names.enumerated() {
            try Data("# 章 \(index + 1)\n".utf8).write(to: folder.appending(path: name))
        }
        return names.map(id)
    }

    private func catalogTrail(from root: URL, descending names: [String] = []) async throws -> [SelectedFolderCatalog] {
        var folder = root
        var catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
        var catalogs = [catalog]
        for name in names {
            let child = try #require(catalog.subfolders.first { $0.name == name })
            catalog = try await catalog.readSubfolder(child.id, from: folder)
            catalogs.append(catalog)
            folder = folder.appending(path: name, directoryHint: .isDirectory)
        }
        return catalogs
    }

    private func withFixture(_ body: (URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let resolved = fm.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "HazakuraWorkspaceBookSelectionTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try await body(folder)
    }
}
