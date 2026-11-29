import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct BookCompositionTests {
    @Test func roundTripPreservesOrderAcrossNewTabIDsWithoutStoringTextOrNames() async throws {
        let folder = try makeFolder()
        defer { removeFixture(folder) }
        let a = try await makeFile("secret-title-a.md", text: "secret-manuscript-a", in: folder)
        let b = try await makeFile("secret-title-b.md", text: "secret-manuscript-b", in: folder)
        var original = ScratchTabs(source: "")
        let firstResult = original.openReadOnly(a)
        let first = try #require(firstResult)
        let secondResult = original.openReadOnly(b)
        let second = try #require(secondResult)
        let composition = try #require(BookComposition.capture([second, first], in: original))
        let data = composition.encoded()
        #expect(data.count == 65)
        for forbidden in [folder.path, a.name, a.source, b.name, b.source, first.uuidString, second.uuidString] {
            #expect(data.range(of: Data(forbidden.utf8)) == nil)
        }
        let loaded = try BookComposition(decoding: data)
        #expect(loaded == composition)
        var reopened = ScratchTabs(source: "")
        let reopenedA = try await SelectedTextFile.read(from: folder.appending(path: a.name))
        let reopenedB = try await SelectedTextFile.read(from: folder.appending(path: b.name))
        let newFirstResult = reopened.openReadOnly(reopenedA)
        let newFirst = try #require(newFirstResult)
        let newSecondResult = reopened.openReadOnly(reopenedB)
        let newSecond = try #require(newSecondResult)
        #expect(newFirst != first && newSecond != second)
        #expect(loaded.resolve(in: reopened) == .ready([newSecond, newFirst]))
    }

    @Test func missingAndAmbiguousChaptersDoNotYieldAPartialBook() async throws {
        let folder = try makeFolder()
        defer { removeFixture(folder) }
        let a = try await makeFile("a.md", text: "同じ本文", in: folder)
        let b = try await makeFile("b.md", text: "同じ本文", in: folder)
        var original = ScratchTabs(source: "")
        let firstResult = original.openReadOnly(a)
        let first = try #require(firstResult)
        let secondResult = original.openReadOnly(b)
        let second = try #require(secondResult)
        let composition = try #require(BookComposition.capture([second, first], in: original))

        var reopened = ScratchTabs(source: b.source)
        let reopenedIDResult = reopened.openReadOnly(a)
        let reopenedID = try #require(reopenedIDResult)
        let copyResult = reopened.makeEditableCopyOfSelection()
        let copy = try #require(copyResult)
        let snapshotResult = reopened.openComparisonSnapshot(b)
        let snapshot = try #require(snapshotResult)
        #expect(composition.resolve(in: reopened) == .unavailable(missing: [0], ambiguous: []))
        #expect(BookComposition.capture([reopenedID, copy], in: reopened) == nil)
        #expect(BookComposition.capture([reopenedID, snapshot], in: reopened) == nil)
        let duplicateResult = reopened.openReadOnly(a)
        let duplicate = try #require(duplicateResult)
        #expect(BookComposition.capture([reopenedID, duplicate], in: reopened) == nil)
        #expect(BookComposition.capture([reopenedID, reopenedID], in: reopened) == nil)
        #expect(composition.resolve(in: reopened) == .unavailable(missing: [0], ambiguous: [1]))
        let anotherResult = reopened.openReadOnly(b)
        let another = try #require(anotherResult)
        // Even if only one alias is selected, saving must not produce an immediately ambiguous record.
        #expect(BookComposition.capture([another, reopenedID], in: reopened) == nil)
        #expect(composition.resolve(in: reopened) == .unavailable(missing: [], ambiguous: [1]))
    }

    @Test func aNewReadCanMatchAnInPlaceEditButNotAReplacementAtTheSameName() async throws {
        let folder = try makeFolder()
        defer { removeFixture(folder) }
        let a = try await makeFile("a.md", text: "古い本文", in: folder)
        let b = try await makeFile("b.md", text: "本文", in: folder)
        var original = ScratchTabs(source: "")
        let firstResult = original.openReadOnly(a)
        let first = try #require(firstResult)
        let secondResult = original.openReadOnly(b)
        let second = try #require(secondResult)
        let composition = try #require(BookComposition.capture([first, second], in: original))
        let url = folder.appending(path: "a.md")
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("新しい本文".utf8))
        try handle.close()
        let edited = try await SelectedTextFile.read(from: url)
        var reopened = ScratchTabs(source: "")
        let newFirstResult = reopened.openReadOnly(edited)
        let newFirst = try #require(newFirstResult)
        let newSecondResult = reopened.openReadOnly(b)
        let newSecond = try #require(newSecondResult)
        #expect(composition.resolve(in: reopened) == .ready([newFirst, newSecond]))

        try Data(edited.source.utf8).write(to: url, options: .atomic)
        let replaced = try await SelectedTextFile.read(from: url)
        var other = ScratchTabs(source: "")
        let replacementID = other.openReadOnly(replaced)
        let remainingID = other.openReadOnly(b)
        try #require(replacementID != nil && remainingID != nil)
        #expect(composition.resolve(in: other) == .unavailable(missing: [0], ambiguous: []))
    }

    @Test func rejectsUnknownVersionsInvalidSizesAndDuplicateRecords() throws {
        let a = Data(repeating: 0x11, count: 32)
        let b = Data(repeating: 0x22, count: 32)
        let valid = Data([1]) + a + b
        #expect(try BookComposition(decoding: valid).encoded() == valid)
        let maximum = (1...8).reduce(into: Data([1])) { $0.append(Data(repeating: UInt8($1), count: 32)) }
        #expect(try BookComposition(decoding: maximum).encoded() == maximum)
        for invalid in [Data(), Data([1]) + a, valid + Data([0]), maximum + Data(repeating: 9, count: 32)] {
            #expect(throws: BookComposition.DecodeError.invalidRecord) { try BookComposition(decoding: invalid) }
        }
        #expect(throws: BookComposition.DecodeError.invalidRecord) { try BookComposition(decoding: Data([1]) + a + a) }
        #expect(throws: BookComposition.DecodeError.unsupportedVersion) { try BookComposition(decoding: Data([2]) + a + b) }
        #expect(throws: BookComposition.DecodeError.unsupportedVersion) { try BookComposition(decoding: Data([2, 42])) }
    }

    @Test func versionOneFingerprintUsesFixedWidthMetadataAndNotTheFileVersion() {
        var info = stat()
        info.st_dev = 7
        info.st_ino = 19
        info.st_gen = 31
        info.st_birthtimespec = timespec(tv_sec: 43, tv_nsec: 53)
        let version = SelectedTextFile.Version(info)
        let expected: [UInt8] = [
            0xc1, 0xee, 0xa6, 0x2e, 0x09, 0x96, 0x6e, 0x4c, 0xc5, 0x7b, 0x76, 0x6c, 0x8d, 0x4c, 0x1a, 0xe8,
            0x74, 0x16, 0x92, 0xf8, 0x69, 0x37, 0x94, 0x69, 0xba, 0x34, 0x58, 0x6e, 0xdb, 0xb6, 0x47, 0xfc,
        ]
        #expect(version.bookChapterFingerprint == Data(expected))
        info.st_size = 73
        info.st_mtimespec = timespec(tv_sec: 83, tv_nsec: 93)
        #expect(SelectedTextFile.Version(info).bookChapterFingerprint == Data(expected))
        info.st_birthtimespec.tv_nsec += 1
        #expect(SelectedTextFile.Version(info).bookChapterFingerprint != Data(expected))
    }

    private func canonicalPath(_ url: URL) -> String? {
        let resolved = url.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        guard let resolved else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func makeFolder() throws -> URL {
        // Foundation can preserve the /var alias even after resolving symlinks.
        let path = try #require(canonicalPath(FileManager.default.temporaryDirectory))
        let parent = URL(fileURLWithPath: path, isDirectory: true)
        let folder = parent.appending(path: "hazakura-book-composition-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return folder
    }

    private func removeFixture(_ folder: URL) {
        guard let parent = canonicalPath(FileManager.default.temporaryDirectory),
              folder.deletingLastPathComponent().path == parent,
              folder.lastPathComponent.hasPrefix("hazakura-book-composition-"),
              canonicalPath(folder) == folder.path else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeFile(_ name: String, text: String, in folder: URL) async throws -> SelectedTextFile {
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        return try await SelectedTextFile.read(from: url)
    }
}
