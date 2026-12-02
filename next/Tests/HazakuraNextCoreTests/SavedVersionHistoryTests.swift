import CryptoKit
import Darwin
import Foundation
import Testing
@testable import HazakuraNextCore

struct SavedVersionHistoryTests {
    @Test func capturesExactUTF8InCaptureOrderAcrossTheCodec() throws {
        let doc = try key(1)
        let other = try key(2)
        let later = Date(timeIntervalSinceReferenceDate: 200)
        let earlier = Date(timeIntervalSinceReferenceDate: 100)
        var archive = SavedVersionHistory()
        let first = try archive.record("é\r\n草稿", for: doc, at: later)
        let otherEntry = try archive.record("別原稿", for: other, at: later)
        let duplicate = try archive.record("é\r\n草稿", for: doc, at: earlier)
        #expect(duplicate == first)
        let second = try archive.record("e\u{301}\r\n草稿", for: doc, at: earlier)
        let third = try archive.record("\u{FEFF}本文", for: doc, at: earlier)
        let empty = try archive.record("", for: doc, at: earlier)
        #expect(first.id != second.id)
        let reopened = try SavedVersionHistory.decode(archive.encoded())
        #expect(reopened.versions(for: doc) == [empty, third, second, first])
        #expect(reopened.versions(for: other) == [otherEntry])
        #expect(reopened.encoded() == archive.encoded())
    }

    @Test func perDocumentCapacityNeverEvictsAndRemovalIsScoped() throws {
        let doc = try key(1), other = try key(2)
        let date = Date(timeIntervalSinceReferenceDate: 1)
        var archive = SavedVersionHistory()
        let limit = SavedVersionHistory.maximumEntriesPerDocument
        for index in 0..<limit { try archive.record("\(index)", for: doc, at: date) }
        let old = archive.encoded()
        let first = try #require(archive.versions(for: doc).last)
        #expect(throws: SavedVersionHistory.Failure.capacityExceeded) { try archive.record("overflow", for: doc, at: date) }
        let removedFromOther = archive.remove(first.id, for: other)
        #expect(!removedFromOther)
        #expect(archive.encoded() == old)
        let removed = archive.remove(first.id, for: doc)
        let removedAgain = archive.remove(first.id, for: doc)
        #expect(removed)
        #expect(!removedAgain)
        try archive.record("replacement", for: doc, at: date)
        #expect(archive.versions(for: doc).count == limit)
        #expect(archive.versions(for: doc).contains(first) == false)
    }

    @Test func validatesPerSourceGlobalByteAndGlobalCountLimits() throws {
        let doc = try key(1)
        let when = Date(timeIntervalSinceReferenceDate: 1)
        let maximum = SavedVersionHistory.maximumSourceBytes
        let maxText = String(repeating: "a", count: maximum)
        var archive = SavedVersionHistory()
        #expect(throws: SavedVersionHistory.Failure.capacityExceeded) { try archive.record(maxText + "a", for: doc, at: when) }
        #expect(archive.versions(for: doc).isEmpty)
        for index in 0..<(SavedVersionHistory.maximumTotalSourceBytes / maximum) {
            try archive.record(maxText, for: key(UInt8(index)), at: when)
        }
        let archived = archive.encoded()
        #expect(throws: SavedVersionHistory.Failure.capacityExceeded) { try archive.record("a", for: key(99), at: when) }
        #expect(archive.encoded() == archived)
        #expect(try SavedVersionHistory.decode(archived).encoded() == archived)

        var entries = SavedVersionHistory()
        for index in 0..<SavedVersionHistory.maximumEntries {
            try entries.record("", for: key(UInt8(index)), at: when)
        }
        #expect(throws: SavedVersionHistory.Failure.capacityExceeded) { try entries.record("", for: key(99), at: when) }
        #expect(throws: SavedVersionHistory.Failure.invalidDate) {
            try entries.record("", for: doc, at: Date(timeIntervalSinceReferenceDate: .infinity))
        }
    }

    @Test func verifiesTheEnvelopeAndRejectsNoncanonicalOrMalformedContent() throws {
        var archive = SavedVersionHistory()
        let key = try key(7), date = Date(timeIntervalSinceReferenceDate: 1)
        try archive.record("a", for: key, at: date)
        let record = archive.encoded()
        var changed = record
        changed[changed.startIndex + 12] ^= 1
        #expect(throws: SavedVersionHistory.Failure.corruptArchive) { try SavedVersionHistory.decode(changed) }
        #expect(throws: SavedVersionHistory.Failure.corruptArchive) { try SavedVersionHistory.decode(record.dropLast()) }
        var unsupported = record
        unsupported[unsupported.startIndex + 7] = 0x39
        #expect(throws: SavedVersionHistory.Failure.unsupportedArchive) { try SavedVersionHistory.decode(unsupported) }

        // Correctly checksummed malformed inputs still fail bounded structure/UTF-8 validation.
        var extra = Data(record.dropLast(32)); extra.append(0)
        var invalidText = Data(record.dropLast(32)); invalidText[invalidText.index(before: invalidText.endIndex)] = 0xFF
        var tooMany = Data(record.dropLast(32)); tooMany[tooMany.startIndex + 8] = 0xFF
        var tooLong = Data(record.dropLast(32)); tooLong[tooLong.endIndex - 2] = 0xFF
        var invalidLocationFlag = Data(record.dropLast(32)); invalidLocationFlag[12 + 32] = 2
        for payload in [extra, invalidText, tooMany, tooLong, invalidLocationFlag] {
            let forged = payload + Data(SHA256.hash(data: payload))
            #expect(throws: SavedVersionHistory.Failure.corruptArchive) { try SavedVersionHistory.decode(forged) }
        }
    }

    @Test func keyRequiresAnExactLocalPathAndTheSameFileObject() throws {
        var metadata = stat()
        metadata.st_ino = 7
        let v1 = SelectedTextFile.Version(metadata)
        metadata.st_mtimespec.tv_sec = 6
        let edited = SelectedTextFile.Version(metadata)
        metadata.st_birthtimespec.tv_sec = 8
        let replaced = SelectedTextFile.Version(metadata)
        let nfc = try #require(URL(string: "file:///synthetic/caf%C3%A9.md"))
        let nfd = try #require(URL(string: "file:///synthetic/cafe%CC%81.md"))
        func make(_ url: URL, _ version: SelectedTextFile.Version) throws -> SavedVersionHistory.DocumentKey {
            try .init(exactFileURL: url, version: version)
        }
        let key = try make(nfc, v1)
        #expect(try make(nfc, edited) == key)
        #expect(try make(nfc, replaced) != key)
        #expect(try make(nfd, v1) != key)
        for path in ["file:///synthetic/../chapter.md", "file:///synthetic/%2E/test.md",
                     "file:///synthetic%2Finner/chapter.md", "file:///synthetic/chapter.md#",
                     "file://otherhost/synthetic/chapter.md", "https://example.invalid/chapter.md"] {
            let url = try #require(URL(string: path))
            #expect(throws: SavedVersionHistory.Failure.invalidDocument) { try make(url, v1) }
        }
        var archive = SavedVersionHistory()
        try archive.record("saved text", for: key, at: Date(timeIntervalSinceReferenceDate: 1))
        #expect(archive.encoded().range(of: Data("/synthetic/".utf8)) == nil)
    }

    @Test func earlierFilesOnlyReturnsOtherObjectsAtTheExactLocationWithoutWriting() async throws {
        let current = try locationKey(inode: 17)
        let previous = try locationKey(inode: 7)
        let oldest = try locationKey(inode: 5)
        let unrelated = [try locationKey("file:///synthetic/cafe%CC%81.md", inode: 7),
                         try locationKey("file:///other/caf%C3%A9.md", inode: 7),
                         try locationKey("file:///synthetic/Caf%C3%A9.md", inode: 7), try key(99)]
        let path = try #require(FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            guard let path, let resolved = realpath(path, nil) else { return nil as String? }
            defer { free(resolved) }
            return String(cString: resolved)
        })
        var template = "\(path)/hazakura-earlier-files-XXXXXX".utf8CString
        let folderPath = try #require(template.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.flatMap { mkdtemp($0) }.map { String(cString: $0) }
        })
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        var created = stat()
        try #require(lstat(folderPath, &created) == 0)
        defer {
            var current = stat()
            if lstat(folderPath, &current) == 0, current.st_mode & S_IFMT == S_IFDIR,
               current.st_dev == created.st_dev, current.st_ino == created.st_ino, current.st_gen == created.st_gen {
                do { try FileManager.default.removeItem(at: folder) }
                catch { Issue.record("Could not remove the earlier-files fixture: \(error)") }
            } else {
                Issue.record("The earlier-files fixture changed; cleanup was refused.")
            }
        }
        let directory = folder.appending(path: "history", directoryHint: .isDirectory)
        let store = SavedVersionHistoryStore(directory: directory)
        #expect(try await store.earlierFiles(at: current).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folderPath).isEmpty)

        let time = Date(timeIntervalSinceReferenceDate: 1)
        let oldEntry = try await store.record("first", for: oldest, at: time.addingTimeInterval(10))
        let currentEntry = try await store.record("current", for: current, at: time)
        let previousEntry = try await store.record("previous", for: previous, at: time)
        for key in unrelated { _ = try await store.record("unrelated", for: key, at: time) }

        let manifest = directory.appending(path: "versions.manifest")
        let committed = try Data(contentsOf: manifest)
        let reopened = SavedVersionHistoryStore(directory: directory)
        #expect(try await reopened.versions(for: current) == [currentEntry])
        let samePathBytes = try locationKey("file:///synthetic/%63af%c3%a9.md", inode: 17)
        #expect(try await reopened.earlierFiles(at: samePathBytes) == [previousEntry, oldEntry])
        #expect(try await reopened.earlierFiles(at: key(99)).isEmpty)
        #expect(try await reopened.versions(for: previous) == [previousEntry])
        #expect(try await reopened.remove(previousEntry.id, for: current) == false)
        #expect(try Data(contentsOf: manifest) == committed)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) == ["versions.manifest", "versions.lock"])
    }

    @Test func legacyRecordsStillMatchTheirIdentityButOnlyAVerifiedCarryForwardCanAssociateThem() throws {
        let previous = try locationKey(inode: 7)
        let current = try locationKey(inode: 17)
        let future = try locationKey(inode: 27)
        let id = UUID()
        let when = Date(timeIntervalSinceReferenceDate: 1)
        let source = "legacy\r\n原稿"
        let entry = SavedVersionHistory.Entry(id: id, source: source, recordedAt: when)
        // Precomputed independently with the v1 identity/path digest for /synthetic/café.md and inode 7.
        let legacyDigest: [UInt8] = [0x0d, 0x65, 0xee, 0x2e, 0x26, 0xe8, 0x99, 0x0a, 0x62, 0xc2, 0x7a, 0x12,
                                     0x89, 0xa7, 0x42, 0xa7, 0x68, 0xa6, 0x96, 0x15, 0x99, 0xef, 0x8c, 0x2f,
                                     0xa9, 0xa5, 0x30, 0xeb, 0xb0, 0xe6, 0xbd, 0x3a]
        var v1 = Data("HAZVERS1".utf8)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { v1.append(contentsOf: $0) }
        }
        append(UInt32(1))
        v1.append(contentsOf: legacyDigest)
        withUnsafeBytes(of: id.uuid) { v1.append(contentsOf: $0) }
        append(when.timeIntervalSinceReferenceDate.bitPattern)
        append(UInt32(source.utf8.count))
        v1.append(contentsOf: source.utf8)
        let checksummed = v1 + Data(SHA256.hash(data: v1))
        var tampered = checksummed
        tampered[12] ^= 1
        #expect(throws: SavedVersionHistory.Failure.corruptArchive) { try SavedVersionHistory.decode(tampered) }
        v1.append(0)
        let invalidFraming = v1 + Data(SHA256.hash(data: v1))
        #expect(throws: SavedVersionHistory.Failure.corruptArchive) { try SavedVersionHistory.decode(invalidFraming) }

        var archive = try SavedVersionHistory.decode(checksummed)
        #expect(archive.versions(for: previous) == [entry])
        #expect(archive.versions(for: current).isEmpty)
        #expect(archive.earlierFiles(at: current).isEmpty)
        let repeatEntry = try archive.record(source, for: previous, at: when)
        #expect(repeatEntry == entry)
        let newer = try archive.record("newly captured", for: previous, at: when)
        archive = try SavedVersionHistory.decode(archive.encoded())
        #expect(archive.versions(for: previous) == [newer, entry])
        #expect(archive.earlierFiles(at: current) == [newer])

        let carried = try archive.carryForward(from: previous, to: current)
        #expect(carried)
        archive = try SavedVersionHistory.decode(archive.encoded())
        #expect(archive.versions(for: previous).isEmpty)
        #expect(archive.versions(for: current) == [newer, entry])
        #expect(archive.earlierFiles(at: current).isEmpty)
        #expect(archive.earlierFiles(at: future) == [newer, entry])
    }

    @Test func carryForwardCannotAssociateOtherPathsOrKeysWithoutVerifiedLocations() throws {
        let previous = try locationKey(inode: 7)
        let anotherPath = try locationKey("file:///synthetic/cafe%CC%81.md", inode: 17)
        let withoutLocation = try key(1)
        var archive = SavedVersionHistory()
        let when = Date(timeIntervalSinceReferenceDate: 1)
        try archive.record("known location", for: previous, at: when)
        try archive.record("no location", for: withoutLocation, at: when)
        let committed = archive.encoded()
        let movedToDifferentPath = try archive.carryForward(from: previous, to: anotherPath)
        let movedFromUnknownPath = try archive.carryForward(from: withoutLocation, to: anotherPath)
        let movedToUnknownPath = try archive.carryForward(from: previous, to: key(2))
        #expect(movedToDifferentPath == false)
        #expect(movedFromUnknownPath == false)
        #expect(movedToUnknownPath == false)
        #expect(archive.encoded() == committed)
    }

    private func locationKey(_ path: String = "file:///synthetic/caf%C3%A9.md", inode: ino_t) throws -> SavedVersionHistory.DocumentKey {
        var metadata = stat()
        metadata.st_ino = inode
        return try .init(exactFileURL: #require(URL(string: path)), version: SelectedTextFile.Version(metadata))
    }

    private func key(_ byte: UInt8) throws -> SavedVersionHistory.DocumentKey {
        try .init(bytes: Data(repeating: byte, count: 32))
    }
}
