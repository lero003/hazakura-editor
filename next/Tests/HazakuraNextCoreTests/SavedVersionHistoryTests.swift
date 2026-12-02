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
        for payload in [extra, invalidText, tooMany, tooLong] {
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

    private func key(_ byte: UInt8) throws -> SavedVersionHistory.DocumentKey {
        try .init(bytes: Data(repeating: byte, count: 32))
    }
}
