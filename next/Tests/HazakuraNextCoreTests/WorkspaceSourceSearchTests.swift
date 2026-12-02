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
            #expect(hit.firstExcerpt == "😀a.*")
            #expect(hit.matches.map(\.line) == [2, 3, 4])
            #expect(hit.matches.map(\.id) == [7, 11, 15])
            let capped = try #require(report.hits.last)
            #expect(capped.firstExcerpt == "a.*")
            #expect(capped.matches.map(\.id) == (0..<64).map { $0 * 5 })
            #expect(capped.matches.last?.line == 64)
            let cappedExcerpts = capped.matches.map { capped.excerpt(forMatchID: $0.id) }
            #expect(cappedExcerpts == Array(repeating: Optional("a.*"), count: 64))
            #expect(capped.excerpt(forMatchID: 64 * 5) == nil) // 65th match's UTF-16 offset, not listed.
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

    @Test(arguments: ["\r\n", "\u{2028}"])
    func firstExcerptStaysOnTheFirstMatchingLine(_ separator: String) async throws {
        try await withFixture { root in
            let source = "手前\(separator)本文 needle 直後\(separator)次 needle"
            try Data(source.utf8).write(to: root.appending(path: "excerpt.md"))

            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search("needle", using: snapshot, at: root)
            let hit = try #require(report.hits.first)
            #expect(hit.matchCount == 2)
            #expect(hit.firstExcerpt == "本文 needle 直後")
        }
    }

    @Test func excerptsUseEachMatchingLineOfTheSearchedVersion() async throws {
        try await withFixture { root in
            let lines = ["冒頭😀 needle 朝", "中盤🏮 needle 夜", "末尾 needle 🦊"]
            let file = root.appending(path: "excerpt.md")
            try Data("手前\r\n\(lines[0])\r\n\(lines[1])\n\(lines[2])".utf8).write(to: file)

            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search("needle", using: snapshot, at: root)
            let hit = try #require(report.hits.first)

            // Looking up an excerpt must use the saved version returned by the search.
            try Data("更新された needle".utf8).write(to: file)
            #expect(hit.matches.map(\.line) == [2, 3, 4])
            #expect(hit.matches.map { hit.excerpt(forMatchID: $0.id) } == lines.map(Optional.some))
            #expect(hit.firstExcerpt == lines[0])
            #expect(hit.excerpt(forMatchID: 0) == nil)
        }
    }

    @Test func sameLineMatchesKeepSeparateBoundedContext() async throws {
        try await withFixture { root in
            let query = String(repeating: "検索", count: 20) + "🦊"
            let firstSuffix = " 朝"
            let secondPrefix = "夜 "
            let padding = String(repeating: "x", count: 256)
            let source = "序😀 \(query)\(firstSuffix)\(padding)\(secondPrefix)\(query) 終🏮"
            try Data(source.utf8).write(to: root.appending(path: "excerpt.md"))

            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search(query, using: snapshot, at: root)
            let hit = try #require(report.hits.first)
            #expect(hit.matches.map(\.line) == [1, 1])
            let expectedFirst = "序😀 \(query)\(firstSuffix)\(padding.prefix(96 - firstSuffix.utf8.count))…"
            let expectedSecond = "…\(padding.suffix(32 - secondPrefix.utf8.count))\(secondPrefix)\(query) 終🏮"
            #expect(hit.matches.map { hit.excerpt(forMatchID: $0.id) } == [expectedFirst, expectedSecond])
            #expect(hit.firstExcerpt == expectedFirst)
        }
    }

    @Test(arguments: [false, true])
    func firstExcerptKeepsTheEntireLongMatchWithBoundedUTF8Context(_ withTrailingContext: Bool) async throws {
        try await withFixture { root in
            let query = String(repeating: "検索", count: 20) + "🦊"
            let leftContext = String(repeating: "あ", count: 31)
            let rightContext = withTrailingContext ? String(repeating: "い", count: 32) : ""
            // A cut at 96 bytes before the match lands inside the emoji, not on a scalar boundary.
            let prefix = "先頭\r\n" + String(repeating: "界", count: 1_024) + "😀" + leftContext
            let suffix = withTrailingContext ? rightContext + "後ろ" : ""
            let source = prefix + query + suffix
            try Data(source.utf8).write(to: root.appending(path: "excerpt.md"))

            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search(query, using: snapshot, at: root)
            let hit = try #require(report.hits.first)
            let excerpt = try #require(hit.firstExcerpt)
            let match = try #require(excerpt.range(of: query))
            let before = excerpt[..<match.lowerBound]
            let after = excerpt[match.upperBound...]
            let shownLeft = before.hasPrefix("…") ? before.dropFirst() : before
            #expect(shownLeft.hasSuffix("あ"))
            #expect(prefix.hasSuffix(shownLeft))
            #expect(shownLeft.utf8.count <= 96)
            let expectedAfter = withTrailingContext ? [rightContext, "\(rightContext)…"] : [""]
            #expect(expectedAfter.contains(String(after)))
            #expect(hit.firstLine == 2)
            #expect(hit.firstRange == NSRange(location: prefix.utf16.count, length: query.utf16.count))
        }
    }

    @Test func findsAndReopensTenMiBManuscriptWhileSkippingOneByteOver() async throws {
        try await withFixture { root in
            // Use the documented long-manuscript fixture shape (short Japanese paragraphs, LF, no BOM).
            let limit = 10 * 1_024 * 1_024
            let query = "長文の終点A"
            let opening = "# 第1原稿 — 川辺の長編\n\n"
            let ending = "\n\n## 終章\n\n"
            let paragraph = String(repeating: "川辺の石段を降りると、春の風に桜の枝が静かに揺れていた。", count: 5) + "\n\n"
            let (count, padding) = (limit - opening.utf8.count - ending.utf8.count - query.utf8.count)
                .quotientAndRemainder(dividingBy: paragraph.utf8.count)
            let beforeMatch = opening + String(repeating: paragraph, count: count) + String(repeating: "x", count: padding) + ending
            let manuscriptBytes = Data((beforeMatch + query).utf8)
            let oversizedBytes = manuscriptBytes + Data([0x21])
            try #require(manuscriptBytes.count == limit)
            try #require(oversizedBytes.count == limit + 1)

            let manuscript = root.appending(path: "04-manuscript-10m.md")
            let oversized = root.appending(path: "06-manuscript-over-10m.md")
            let short = root.appending(path: "07-short.md")
            let files = [
                (url: manuscript, bytes: manuscriptBytes),
                (url: oversized, bytes: oversizedBytes),
                (url: short, bytes: Data("短い章にも\(query)の記録がある。\n".utf8)),
            ]
            for file in files {
                try file.bytes.write(to: file.url)
            }

            let snapshot = try await scan(root)
            let report = try await WorkspaceSourceSearch.search(query, using: snapshot, at: root)
            let hit = try #require(report.hits.first(where: { $0.name == manuscript.lastPathComponent }),
                                   "The 10 MiB manuscript must produce a hit.")
            #expect(report.hits.map(\.name).sorted() == [manuscript.lastPathComponent, short.lastPathComponent])
            #expect(report.skippedFileCount == 1)
            #expect(report.isPartial)
            let expectedLine = 1 + opening.filter(\.isNewline).count + 2 * count + ending.filter(\.isNewline).count
            #expect(hit.firstLine == expectedLine)
            #expect(hit.firstExcerpt == query)
            #expect(hit.matchCount == 1)
            #expect(hit.firstRange == NSRange(location: beforeMatch.utf16.count, length: query.utf16.count))

            let reopened = try await WorkspaceSourceSearch.reopen(hit, using: snapshot, at: root)
            #expect(reopened.url.path == manuscript.path)
            #expect(reopened.file.format.encoding == .utf8)
            #expect(reopened.file.originalBytes == manuscriptBytes)
            for file in files {
                let onDisk = try Data(contentsOf: file.url)
                #expect(onDisk == file.bytes, "Search and reopen must not modify \(file.url.lastPathComponent).")
            }
            let onDiskNames = try FileManager.default.contentsOfDirectory(atPath: root.path)
            #expect(onDiskNames.sorted() == files.map { $0.url.lastPathComponent }.sorted())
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
            #expect(report.hits.map(\.firstExcerpt) == ["needle"])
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
            let payloadBytes = 2 * 1024 * 1024 - 1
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
