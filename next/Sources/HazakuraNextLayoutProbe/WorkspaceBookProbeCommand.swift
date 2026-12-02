import Darwin
import Foundation
import HazakuraNextCore

/// One process measures one fixed selection without rendering the intervening chapters.
enum WorkspaceBookProbeCommand {
    enum Profile: String, Sendable {
        case nine = "9"
        case hundred = "100"

        var chapterCount: Int { self == .nine ? 9 : 100 }
    }

    enum Failure: String, Error { case fixture, catalog, selection, chapter, memory, cleanup }

    struct Report: Encodable {
        struct ChapterSample: Encodable {
            let entryID: String
            let blockCount: Int
            /// Includes the production read, decoding, projection and async hops.
            let renderMilliseconds: Double
        }

        let chapterCount: Int
        let chapterSourceUTF8Bytes: Int
        let catalogAndSelectionMilliseconds: Double
        let firstChapter: ChapterSample
        let lastChapter: ChapterSample
        /// Darwin ru_maxrss is in bytes; includes startup and fixture creation.
        let peakResidentBytes: Int

        func jsonLine() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    static func profile(for arguments: [String]) -> Profile? {
        guard arguments.count == 2, arguments[0] == "--measure-workspace-book" else { return nil }
        return Profile(rawValue: arguments[1])
    }

    static func measure(_ profile: Profile) async throws -> Report {
        let chapters = (1...profile.chapterCount).map { Chapter(ordinal: $0) }
        let fixture = try FixtureDirectory()
        defer { _ = close(fixture.descriptor) }
        var createdNames: [String] = []
        let outcome: Result<Report, any Error>
        do {
            try fixture.prepare(chapters, createdNames: &createdNames)
            outcome = .success(try await measure(chapters, fromRoot: fixture.root))
        } catch {
            outcome = .failure(error)
        }
        try fixture.cleanUp(createdNames)
        return try outcome.get()
    }

    private static func measure(_ chapters: [Chapter], fromRoot root: URL) async throws -> Report {
        let ids = chapters.map { Data($0.name.utf8) }
        let start = ContinuousClock.now
        let catalog: SelectedFolderCatalog
        do { catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true) }
        catch { throw Failure.catalog }
        guard let selection = WorkspaceBookSelection(catalogs: [catalog], orderedEntryIDs: ids) else {
            throw Failure.selection
        }
        let catalogAndSelectionMilliseconds = milliseconds(since: start)
        guard catalog.entries.count == chapters.count, selection.orderedEntryIDs == ids,
              let first = selection.orderedEntryIDs.first, let last = selection.orderedEntryIDs.last,
              let firstFixture = chapters.first, let lastFixture = chapters.last else { throw Failure.selection }

        let firstChapter = try await measureChapter(first, expected: firstFixture, in: selection, fromRoot: root)
        let lastChapter = try await measureChapter(last, expected: lastFixture, in: selection, fromRoot: root)
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else { throw Failure.memory }
        return Report(chapterCount: chapters.count, chapterSourceUTF8Bytes: Chapter.sourceUTF8Bytes,
                      catalogAndSelectionMilliseconds: catalogAndSelectionMilliseconds, firstChapter: firstChapter,
                      lastChapter: lastChapter, peakResidentBytes: usage.ru_maxrss)
    }

    private static func measureChapter(_ id: Data, expected: Chapter, in selection: WorkspaceBookSelection,
                                       fromRoot root: URL) async throws -> Report.ChapterSample {
        let start = ContinuousClock.now
        let projection: MarkdownPreview.Result
        do { projection = try await selection.renderChapter(id, fromRoot: root) }
        catch { throw Failure.chapter }
        let renderMilliseconds = milliseconds(since: start)
        guard id.elementsEqual(expected.name.utf8), case .rendered(let blocks) = projection,
              blocks.count == Chapter.paragraphCount + 2,
              let heading = blocks.first, heading.kind == .heading(level: 1),
              heading.runs.map(\.text).joined() == expected.heading,
              let ending = blocks.last, ending.kind == .paragraph,
              ending.runs.map(\.text).joined() == expected.ending else { throw Failure.chapter }
        // Keep only the scalar sample: don't carry the first projection into the last read.
        return Report.ChapterSample(entryID: expected.name, blockCount: blocks.count,
                                    renderMilliseconds: renderMilliseconds)
    }

    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    private struct Chapter {
        static let sourceUTF8Bytes = 16_374
        static let paragraphCount = 71
        private static let paragraph = "朝の川辺を歩くと、風が草の葉を揺らしていました。橋の向こうから通学の足音が聞こえます。"
            + "岸辺の鳥が水面を見つめ、日が差すと川の流れが少し明るくなりました。\n\n"
        let ordinal: Int

        private var number: String { String(("00" + String(ordinal)).suffix(3)) }
        var name: String { "chapter-\(number).md" }
        var heading: String { "合成章 \(number)" }
        var ending: String { "合成章 \(number) の末尾。" }
        var source: String { "# \(heading)\n\n" + String(repeating: Self.paragraph, count: Self.paragraphCount) + ending + "\n" }
    }

    private struct FixtureDirectory {
        let path: String
        let descriptor: Int32
        var root: URL { URL(filePath: path, directoryHint: .isDirectory) }

        init() throws {
            // The catalog rejects symlinked ancestors (macOS can spell the temp root /var/…).
            guard let canonical = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation({ path in
                path.flatMap { Darwin.realpath($0, nil) }
            }) else { throw Failure.fixture }
            defer { free(canonical) }
            let parent = String(cString: canonical)
            guard parent.hasPrefix("/"), parent != "/" else { throw Failure.fixture }
            var template = (parent + "/hazakura-next-workspace-book.XXXXXX").utf8CString
            guard let path = template.withUnsafeMutableBufferPointer({ buffer in
                buffer.baseAddress.flatMap { mkdtemp($0) }.flatMap { String(validatingCString: $0) }
            }) else { throw Failure.fixture }
            let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
            guard descriptor >= 0 else { throw Failure.fixture }
            self.path = path
            self.descriptor = descriptor
        }

        // Complete fixture generation before catalog timing. This is not a cold disk benchmark.
        func prepare(_ chapters: [Chapter], createdNames: inout [String]) throws {
            do {
                for chapter in chapters {
                    try autoreleasepool {
                        let content = Data(chapter.source.utf8)
                        guard content.count == Chapter.sourceUTF8Bytes else { throw Failure.fixture }
                        let name = chapter.name
                        let fd = openat(descriptor, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                        guard fd >= 0 else { throw Failure.fixture }
                        createdNames.append(name)
                        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                        try handle.write(contentsOf: content)
                        try handle.close()
                    }
                }
            } catch { throw Failure.fixture }
        }

        func cleanUp(_ createdNames: [String]) throws {
            // Check the full path against the pinned mkdtemp directory. Delete only
            // created leaf names through that descriptor, then remove the empty directory.
            guard pathStillNamesPrivateDirectory else { throw Failure.cleanup }
            for name in createdNames {
                guard unlinkat(descriptor, name, 0) == 0 || errno == ENOENT else { throw Failure.cleanup }
            }
            guard pathStillNamesPrivateDirectory, rmdir(path) == 0 else { throw Failure.cleanup }
        }

        private var pathStillNamesPrivateDirectory: Bool {
            var pinned = stat()
            var named = stat()
            return fstat(descriptor, &pinned) == 0 && pinned.st_uid == geteuid()
                && pinned.st_mode & 0o777 == 0o700
                && fstatat(AT_FDCWD, path, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0
                && named.st_dev == pinned.st_dev && named.st_ino == pinned.st_ino
        }
    }
}
