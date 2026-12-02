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
            #expect(WorkspaceBookSelection.chapterCount == 2...9)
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
            let ids = (1...10).map { id("\($0).md") }
            for index in 1...10 {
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
