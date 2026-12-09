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
            try await expectRenderedChapter(book.renderChapter(ids[0], fromRoot: root), source: "# 章 1\n")
            await #expect(throws: SelectedTextFile.ReadError.invalidUTF8) {
                try await book.renderChapter(id("invalid.md"), fromRoot: root)
            }
        }
    }

    @Test(arguments: ChapterScope.allCases)
    func readsAWholeUTF8ChapterAtTheDiskLimitButRejectsOneExtraByte(_ scope: ChapterScope) async throws {
        let diskLimit = 10 * 1_024 * 1_024
        #expect(SelectedTextFile.byteLimit == diskLimit)
        let source = chapterSource(utf8ByteCount: diskLimit)
        let onDisk = Data(source.utf8)
        try #require(onDisk.count == diskLimit)
        try await withChapterFiles(scope, [("at-limit.md", onDisk), ("over-limit.md", onDisk + Data([0x61]))]) { read in
            expectWholePlainChapter(try await read("at-limit.md"), source: source)
            await #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try await read("over-limit.md")
            }
        }
    }

    @Test(arguments: ChapterScope.allCases)
    func usesDecodedUTF8SizeForTheInclusiveFormattingLimit(_ scope: ChapterScope) async throws {
        let formattingLimit = 256 * 1_024
        let atLimit = chapterSource(utf8ByteCount: formattingLimit)
        let overLimit = chapterSource(utf8ByteCount: formattingLimit + 1)
        try #require(atLimit.utf8.count == formattingLimit)
        try #require(overLimit.utf8.count == formattingLimit + 1)
        let bom = Data([0xFF, 0xFE])
        let encodedAtLimit = try bom + #require(atLimit.data(using: .utf16LittleEndian))
        let encodedOverLimit = try bom + #require(overLimit.data(using: .utf16LittleEndian))
        try #require(encodedAtLimit.count < formattingLimit && encodedOverLimit.count < formattingLimit)
        try await withChapterFiles(scope, [("rendered.md", encodedAtLimit), ("plain.md", encodedOverLimit)]) { read in
            guard case .rendered(let blocks) = try await read("rendered.md") else {
                Issue.record("Expected UTF-16LE Markdown to render at 256 KiB decoded as UTF-8")
                return
            }
            #expect(blocks.last?.kind == .heading(level: 1))
            #expect(blocks.last?.runs.map(\.text).joined() == Self.finalHeading)
            expectWholePlainChapter(try await read("plain.md"), source: overLimit)
        }
    }

    @Test(arguments: ChapterScope.allCases)
    func appliesParagraphAdmissionOnlyToThePlainChapter(_ scope: ChapterScope) async throws {
        let renderedParagraph = Data(repeating: 0x61, count: 64 * 1_024 + 1)
        let plainParagraph = Data(repeating: 0x61, count: 256 * 1_024 + 1)
        let overlongParagraph = Data(repeating: 0x61, count: EditorSourceAdmission.maximumParagraphBytes + 1)
        try await withChapterFiles(scope, [
            ("rendered.md", renderedParagraph),
            ("plain.md", plainParagraph),
            ("overlong.md", overlongParagraph),
        ]) { read in
            guard case .rendered(let blocks) = try await read("rendered.md") else {
                Issue.record("Expected a formatted chapter even when its paragraph cannot use the plain reader")
                return
            }
            #expect(blocks.first?.runs.first?.text.utf8.count == renderedParagraph.count)
            #expect(try await read("plain.md") == .plainSource(String(decoding: plainParagraph, as: UTF8.self)))
            #expect(try await read("overlong.md") == .unavailable(.inputTooLarge))
        }
    }

    @Test func rejectsDecodedSourceAboveThePlainChapterBudget() async throws {
        // The 10 MiB disk limit prevents this boundary from being reached via UTF-8 or UTF-16 files.
        let plainLimit = 16 * 1_024 * 1_024
        let atLimit = chapterSource(utf8ByteCount: plainLimit)
        try #require(atLimit.utf8.count == plainLimit)
        expectWholePlainChapter(try await WorkspaceBookChapter.project(atLimit), source: atLimit)
        let overLimit = try await WorkspaceBookChapter.project(atLimit + "a")
        guard case .unavailable(.inputTooLarge) = overLimit else {
            Issue.record("Expected the 16 MiB plain chapter limit to reject one extra decoded byte")
            return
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
            await withThrowingTaskGroup(of: WorkspaceBookChapter.self) { group in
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
                try await expectRenderedChapter(snapshot.renderBookChapter(hit.id, fromRoot: root), source: source)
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
            try await expectRenderedChapter(snapshot.renderBookChapter(lastRootHit.id, fromRoot: root), source: "# 64.md\n")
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
            try await expectRenderedChapter(snapshot.renderBookChapter(valid.id, fromRoot: root), source: "# 原文\n")
            await #expect(throws: SelectedTextFile.ReadError.invalidUTF8) {
                try await snapshot.renderBookChapter(invalid.id, fromRoot: root)
            }

            try Data("# 外部で更新した同じ原稿\n".utf8).write(to: file)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await snapshot.renderBookChapter(valid.id, fromRoot: root)
            }
        }
    }

    @Test func cancelledWorkspaceChapterReadDoesNotReturnAProjection() async throws {
        try await withFixture { root in
            _ = try writeChapters(in: root)
            let snapshot = try await scanBookCandidates(in: root)
            let hit = try #require(snapshot.bookHits.first)
            await withThrowingTaskGroup(of: WorkspaceBookChapter.self) { group in
                group.cancelAll()
                group.addTask { try await snapshot.renderBookChapter(hit.id, fromRoot: root) }
                await #expect(throws: CancellationError.self) { try await group.next() }
            }
        }
    }

    enum ChapterScope: CaseIterable, Sendable {
        case currentFolder, workspace
    }

    private static let finalHeading = "最終章 e\u{0301}"

    private func chapterSource(utf8ByteCount: Int) -> String {
        // These paragraphs are short enough for plain reading but large enough to fit 16 MiB within 100,000 lines.
        let paragraph = String(repeating: "庭の桜を見上げた。", count: 16) + "\r\n\r\n"
        let tail = "\r\n\r\n# \(Self.finalHeading)\r\n"
        let (paragraphCount, padding) = (utf8ByteCount - tail.utf8.count)
            .quotientAndRemainder(dividingBy: paragraph.utf8.count)
        return String(repeating: paragraph, count: paragraphCount) + String(repeating: "a", count: padding) + tail
    }

    private func expectWholePlainChapter(
        _ chapter: WorkspaceBookChapter, source: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        guard case .plainSource(let plain) = chapter else {
            Issue.record("Expected an unformatted chapter", sourceLocation: sourceLocation)
            return
        }
        #expect(plain.hasSuffix("# \(Self.finalHeading)\r\n"), sourceLocation: sourceLocation)
        // Compare UTF-8 to catch changed line endings or Unicode normalization without logging the whole fixture.
        let preservesEveryByte = plain.utf8.elementsEqual(source.utf8)
        #expect(preservesEveryByte, sourceLocation: sourceLocation)
    }

    private func expectRenderedChapter(
        _ chapter: WorkspaceBookChapter, source: String, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        guard case .rendered(let blocks) = chapter else {
            Issue.record("Expected a formatted chapter", sourceLocation: sourceLocation)
            return
        }
        #expect(try await MarkdownPreview.render(source) == .rendered(blocks), sourceLocation: sourceLocation)
    }

    private func withChapterFiles(
        _ scope: ChapterScope, _ files: [(name: String, data: Data)],
        _ body: ((String) async throws -> WorkspaceBookChapter) async throws -> Void
    ) async throws {
        try await withFixture { root in
            let folder = root.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            for (name, data) in files {
                try data.write(to: folder.appending(path: name))
            }
            switch scope {
            case .currentFolder:
                let catalogs = try await catalogTrail(from: root, descending: ["章"])
                let book = try #require(WorkspaceBookSelection(catalogs: catalogs, orderedEntryIDs: files.map { id($0.name) }))
                try await body { name in try await book.renderChapter(id(name), fromRoot: root) }
            case .workspace:
                let snapshot = try await scanBookCandidates(in: root)
                try await body { name in
                    let hit = try #require(snapshot.bookHits.first { $0.name == name && $0.parentPath == "章" })
                    return try await snapshot.renderBookChapter(hit.id, fromRoot: root)
                }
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
