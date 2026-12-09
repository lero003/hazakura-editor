import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct SelectedTextFileTests {
    @Test func editingReadObservesOnlyTheDirectParentWithoutChangingOrdinaryRead() async throws {
        try await withFixture { folder in
            let parent = folder.appending(path: "資料 # %2F", directoryHint: .isDirectory)
            let file = parent.appending(path: "原稿 # %2F.md")
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            let bytes = Data("# 原稿\r\n".utf8)
            try bytes.write(to: file)

            let ordinary = try await SelectedTextFile.read(from: file)
            let editable = try await SelectedTextFile.readForEditing(from: file)
            let parentCatalog = try await SelectedFolderCatalog.read(from: parent)
            #expect(!ordinary.hasObservedParent)
            #expect(parentCatalog.identifiesParent(of: editable))
            #expect(editable.name == ordinary.name && editable.version == ordinary.version)
            #expect(editable.source == ordinary.source && editable.originalBytes == bytes)
            #expect(editable.format.encoding == ordinary.format.encoding && editable.format.lineEndings == .crlf)
        }
    }

    @Test(arguments: [false, true])
    func directTextReadKeepsThePolicyUntilPathRevalidation(forEditing: Bool) async throws {
        try await withFixture { folder in
            let file = folder.appending(path: "原稿 # %.md")
            let bytes = Data("本文\r\n".utf8)
            try bytes.write(to: file)
            let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
            let scope = IOPOL_SCOPE_THREAD
            let previous = getiopolicy_np(type, scope)
            var observed = false
            let check = {
                observed = true
                #expect(getiopolicy_np(type, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
            }
            let snapshot = if forEditing {
                try SelectedTextFile.readForEditing(from: file, beforePathRevalidation: check)
            } else {
                try SelectedTextFile.read(from: file, beforePathRevalidation: check)
            }
            #expect(observed && snapshot.originalBytes == bytes)
            #expect(getiopolicy_np(type, scope) == previous)
        }
    }

    @Test func editingReadToleratesMetadataChangesToTheSameParent() async throws {
        try await withFixture { folder in
            let file = folder.appending(path: "draft.md")
            try Data("# Draft".utf8).write(to: file)
            let baseline = try await SelectedTextFile.readForEditing(from: file)
            let before = try #require(baseline.selectedParentVersion)
            let edited = try SelectedTextFile.readForEditing(from: file, beforePathRevalidation: {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_147_000_000)],
                                                      ofItemAtPath: folder.path)
            })
            let parent = try #require(edited.selectedParentVersion)
            #expect(parent.identifiesSameObject(as: before))
            #expect(edited.version == baseline.version && edited.originalBytes == baseline.originalBytes)
        }
    }

    enum MissingParentObservation: CaseIterable { case first, last, both }

    @Test(arguments: MissingParentObservation.allCases)
    func editingReadRetainsTextButNotParentProofIfEitherObservationFails(_ missing: MissingParentObservation) async throws {
        try await withFixture { folder in
            let file = folder.appending(path: "draft.md")
            let bytes = Data("# Draft".utf8)
            try bytes.write(to: file)
            let baseline = try await SelectedTextFile.readForEditing(from: file)
            let parent = try #require(baseline.selectedParentVersion)
            var revalidating = false
            let edited = try SelectedTextFile.readForEditing(from: file, observingParent: { _ in
                if missing == .both || (revalidating ? missing == .last : missing == .first) { return nil }
                return parent
            }, beforePathRevalidation: {
                revalidating = true
            })
            #expect(!edited.hasObservedParent)
            #expect(edited.originalBytes == bytes && edited.version == baseline.version)
        }
    }

    @Test func editingReadStillVerifiesTheSelectedFileWithoutParentProof() async throws {
        try await withFixture { folder in
            let file = folder.appending(path: "draft.md")
            try Data("# Draft".utf8).write(to: file)
            #expect(throws: SelectedTextFile.ReadError.changedWhileReading) {
                try SelectedTextFile.readForEditing(from: file, observingParent: { _ in nil }, beforePathRevalidation: {
                    try Data("# A different draft".utf8).write(to: file)
                })
            }
        }
    }

    @Test func editingReadRejectsAReplacedParentEvenWhenTheSelectedFileVersionStillMatches() async throws {
        try await withFixture { folder in
            let fs = FileManager.default
            let selected = folder.appending(path: "selected", directoryHint: .isDirectory)
            let replacement = folder.appending(path: "replacement", directoryHint: .isDirectory)
            let moved = folder.appending(path: "moved", directoryHint: .isDirectory)
            for directory in [selected, replacement] {
                try fs.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let file = selected.appending(path: "draft.md")
            let bytes = Data("# Draft".utf8)
            try bytes.write(to: file)
            // Create the second hard link before capturing the baseline: the race
            // changes the parent, not the selected file's link count or version.
            try fs.linkItem(at: file, to: replacement.appending(path: "draft.md"))
            let ordinary = try await SelectedTextFile.read(from: file)
            #expect(throws: SelectedTextFile.ReadError.changedWhileReading) {
                try SelectedTextFile.readForEditing(from: file, beforePathRevalidation: {
                    try fs.moveItem(at: selected, to: moved)
                    try fs.moveItem(at: replacement, to: selected)
                })
            }
            let current = try await SelectedTextFile.read(from: file)
            #expect(current.version == ordinary.version && current.originalBytes == bytes)
        }
    }

    @Test func latestReadOfAListedFileRequiresTheSameSelectedParent() async throws {
        try await withFixture { folder in
            let fs = FileManager.default
            let selected = folder.appending(path: "selected", directoryHint: .isDirectory)
            let other = folder.appending(path: "other", directoryHint: .isDirectory)
            for directory in [selected, other] {
                try fs.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let file = selected.appending(path: "原稿.md")
            try Data("最初の版\r\n".utf8).write(to: file)
            let catalog = try await SelectedFolderCatalog.read(from: selected)
            let id = try #require(catalog.entries.first?.id)
            let baseline = try await catalog.readEntry(id, from: selected)
            try #require(baseline.selectedParentVersion != nil)

            let bytes = Data("外部で編集した版\r\n".utf8)
            try bytes.write(to: file)
            let latest = try await SelectedTextFile.readLatest(from: file, matching: baseline)
            #expect(latest.originalBytes == bytes && latest.selectedParentVersion == baseline.selectedParentVersion)

            let alias = other.appending(path: file.lastPathComponent)
            try fs.linkItem(at: file, to: alias)
            await #expect(throws: SelectedTextFile.ReadError.changedWhileReading) {
                try await SelectedTextFile.readLatest(from: alias, matching: baseline)
            }
        }
    }

    @Test(arguments: ["specimen.unknown", "specimen.txt", "specimen"])
    func rejectsAnASCIIPDFHeaderRegardlessOfName(_ name: String) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: name)
            let bytes = Data("%PDF-1.7\r\n1 0 obj\n<< /Type /Catalog >>\nendobj\n%%EOF\n".utf8)
            try bytes.write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.unsupportedFileFormat) {
                try await SelectedTextFile.read(from: url)
            }
            for encoding in [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP] {
                await #expect(throws: SelectedTextFile.ReadError.unsupportedFileFormat) {
                    try await SelectedTextFile.read(from: url, legacyEncoding: encoding)
                }
            }
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func reservesOnlyAnExactRawPDFHeaderForNonText() async throws {
        try await withFixture { folder in
            let copy = folder.appending(path: "copy")
            let header = "%PDF-1.7\n説明"
            await #expect(throws: SelectedTextCopyWriter.WriteError.unsupportedFileFormat) {
                try await SelectedTextCopyWriter.write(source: header, encoding: .utf8, to: copy)
            }
            #expect(!FileManager.default.fileExists(atPath: copy.path))

            // A marker in a program or a plain-text discussion is not the raw file header.
            let discussion = "// %PDF-1.7\n説明"
            try await SelectedTextCopyWriter.write(source: discussion, encoding: .utf8, to: copy)
            #expect(try await SelectedTextFile.read(from: copy).source == discussion)
            let markedCopy = folder.appending(path: "marked")
            try await SelectedTextCopyWriter.write(source: header, encoding: .utf8BOM, to: markedCopy)
            #expect(try await SelectedTextFile.read(from: markedCopy).source == header)
        }
    }

    @Test(arguments: ["", "# が\n\n末尾", "# か\u{3099}\r\n🌸\r\n", "a\rb", "a\r\nb\nc\r", "\u{FEFF}本文\n"])
    func readsExactUTF8WithoutWritingToSource(_ body: String) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "原稿.md")
            let original = Data([0xEF, 0xBB, 0xBF]) + Data(body.utf8)
            try original.write(to: url)
            let selected = try await SelectedTextFile.read(from: url)
            #expect(selected.name == "原稿.md")
            #expect(selected.format.encoding == .utf8BOM)
            #expect(selected.source.utf8.elementsEqual(body.utf8))
            #expect(selected.originalBytes == original)
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test(arguments: [("", SelectedTextFile.LineEndings.none), ("a\nb", .lf), ("a\r\nb", .crlf), ("a\rb", .cr), ("a\r\nb\nc", .mixed)])
    func reportsLineEndingsWithoutNormalizing(_ fixture: (String, SelectedTextFile.LineEndings)) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "原稿.txt")
            try Data(fixture.0.utf8).write(to: url)
            let selected = try await SelectedTextFile.read(from: url)
            #expect(selected.format.lineEndings == fixture.1)
            #expect(selected.format.encoding == .utf8)
            #expect(selected.source.utf8.elementsEqual(fixture.0.utf8))
        }
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func readsAndCopiesExplicitJapaneseEncodingWithoutChangingBytes(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "原稿.txt")
            let copy = folder.appending(path: "控え.txt")
            let japanese: [UInt8] = encoding == .shiftJIS
                ? [0x93, 0xFA, 0x96, 0x7B, 0x8C, 0xEA, 0xB6]
                : [0xC6, 0xFC, 0xCB, 0xDC, 0xB8, 0xEC, 0x8E, 0xB6]
            let original = Data(japanese + [13, 10, 65, 10, 66, 13])
            try original.write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.invalidUTF8) {
                try await SelectedTextFile.read(from: url)
            }
            let other: SelectedTextFile.LegacyJapaneseEncoding = encoding == .shiftJIS ? .eucJP : .shiftJIS
            await #expect(throws: SelectedTextFile.ReadError.invalidLegacyEncoding) {
                try await SelectedTextFile.read(from: url, legacyEncoding: other)
            }
            let file = try await SelectedTextFile.read(from: url, legacyEncoding: encoding)
            #expect(file.format.encoding == .legacyJapanese(encoding))
            #expect(file.format.lineEndings == .mixed)
            #expect(file.source.utf8.elementsEqual("日本語ｶ\r\nA\nB\r".utf8))
            #expect(file.originalBytes == original)
            #expect(!file.hasObservedParent)
            let editable = try await SelectedTextFile.readForEditing(from: url, legacyEncoding: encoding)
            #expect(editable.hasObservedParent)
            #expect(editable.format.encoding == file.format.encoding && editable.format.lineEndings == file.format.lineEndings)
            #expect(editable.source.utf8.elementsEqual(file.source.utf8) && editable.originalBytes == original)

            try await SelectedTextCopyWriter.write(source: file.source + "!", encoding: file.format.encoding, to: copy)
            #expect(try Data(contentsOf: copy) == original + Data([0x21]))
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func rejectsInvalidExplicitJapaneseBytesAndRecognizableBOMs(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "原稿.txt")
            let broken: [[UInt8]] = encoding == .shiftJIS ? [[0x82], [0xFA, 0x40], [0xF0, 0x40]] : [[0xA4], [0x8E, 0x20]]
            for raw in broken + [[0xEF, 0xBB, 0xBF, 0x61], [0xFE, 0xFF, 0, 0x61]] {
                let bytes = Data(raw)
                try bytes.write(to: url)
                await #expect(throws: SelectedTextFile.ReadError.invalidLegacyEncoding) {
                    try await SelectedTextFile.read(from: url, legacyEncoding: encoding)
                }
                #expect(try Data(contentsOf: url) == bytes)
            }
            try Data([65, 0, 66]).write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.nonTextControls) {
                try await SelectedTextFile.read(from: url, legacyEncoding: encoding)
            }
        }
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func rejectsJapaneseCopyWhenSourceCannotRoundTrip(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        try await withFixture { folder in
            let copy = folder.appending(path: "控え.txt")
            let candidates = encoding == .shiftJIS ? ["原稿🌸", "原稿−"] : ["原稿🌸"]
            for candidate in candidates {
                await #expect(throws: SelectedTextCopyWriter.WriteError.invalidText) {
                    try await SelectedTextCopyWriter.write(source: candidate, encoding: .legacyJapanese(encoding), to: copy)
                }
                #expect(!FileManager.default.fileExists(atPath: copy.path))
            }
        }
    }

    @Test func readsEUCJPBytesThatOnlyLookLikeAUTF8BOM() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "原稿.txt")
            let copy = folder.appending(path: "控え.txt")
            let bytes = Data([0xEF, 0xBB, 0xBF, 0xA1])
            try bytes.write(to: url)
            let file = try await SelectedTextFile.read(from: url, legacyEncoding: .eucJP)
            #expect(file.originalBytes == bytes)
            #expect(file.format.encoding == .legacyJapanese(.eucJP))
            try await SelectedTextCopyWriter.write(source: file.source, encoding: file.format.encoding, to: copy)
            #expect(try Data(contentsOf: copy) == bytes)
        }
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func countsEncodedBytesBeforePublishingAJapaneseCopy(_ encoding: SelectedTextFile.LegacyJapaneseEncoding) async throws {
        try await withFixture { folder in
            let copy = folder.appending(path: "控え.txt")
            let maximum = String(repeating: "日", count: SelectedTextFile.byteLimit / 2)
            await #expect(throws: SelectedTextCopyWriter.WriteError.tooLarge) {
                try await SelectedTextCopyWriter.write(source: maximum + "!", encoding: .legacyJapanese(encoding), to: copy)
            }
            #expect(!FileManager.default.fileExists(atPath: copy.path))
            try await SelectedTextCopyWriter.write(source: maximum, encoding: .legacyJapanese(encoding), to: copy)
            let file = try await SelectedTextFile.read(from: copy, legacyEncoding: encoding)
            #expect(file.originalBytes.count == SelectedTextFile.byteLimit)
            #expect(file.source.utf8.elementsEqual(maximum.utf8))
        }
    }

    private enum UTF16ByteOrder: CaseIterable {
        case little, big

        func markedBytes(_ codeUnits: some Sequence<UInt16>) -> Data {
            var bytes = self == .little ? Data([0xFF, 0xFE]) : Data([0xFE, 0xFF])
            for unit in codeUnits {
                let low = UInt8(truncatingIfNeeded: unit)
                let high = UInt8(unit >> 8)
                bytes.append(contentsOf: self == .little ? [low, high] : [high, low])
            }
            return bytes
        }
    }

    @Test(arguments: UTF16ByteOrder.allCases, [
        ("", SelectedTextFile.LineEndings.none),
        ("\u{250A}\u{0D01}\u{0100}\u{047F}", .none), // individual bytes are not ASCII controls
        ("\u{FEFF}がと\tか\u{3099}\n🌸\u{FEFF}\u{FFFD}", .lf),
        ("a\r\nb\r\n", .crlf),
        ("a\rb", .cr),
        ("a\r\nb\nc\r", .mixed),
    ])
    private func readsExactBOMMarkedUTF16WithoutWritingToSource(
        _ order: UTF16ByteOrder, _ fixture: (String, SelectedTextFile.LineEndings)
    ) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "原稿.txt")
            let original = order.markedBytes(fixture.0.utf16)
            try original.write(to: url)
            let selected = try await SelectedTextFile.read(from: url)
            let expectedEncoding: SelectedTextFile.Encoding = order == .little ? .utf16LE : .utf16BE
            #expect(selected.format.encoding == expectedEncoding)
            #expect(selected.source.utf8.elementsEqual(fixture.0.utf8))
            #expect(selected.format.lineEndings == fixture.1)
            #expect(selected.originalBytes == original)
            #expect(try Data(contentsOf: url) == original)
        }
    }

    @Test(arguments: UTF16ByteOrder.allCases)
    private func rejectsOddUTF16LengthAndUnpairedSurrogates(_ order: UTF16ByteOrder) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "malformed.txt")
            let malformed = [
                order.markedBytes([0x0061]) + Data([0x61]),
                order.markedBytes([0x0061, 0xD800]),
                order.markedBytes([0xDC00]),
                order.markedBytes([0xDC00, 0xD800]),
                order.markedBytes([0xD800, 0x0061]),
            ]
            for bytes in malformed {
                try bytes.write(to: url)
                await #expect(throws: SelectedTextFile.ReadError.invalidUTF16) {
                    try await SelectedTextFile.read(from: url)
                }
            }
        }
    }

    @Test(arguments: UTF16ByteOrder.allCases, [0x0000, 0x0001, 0x000C, 0x007F] as [UInt16])
    private func rejectsDecodedASCIIControls(_ order: UTF16ByteOrder, _ control: UInt16) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "controls.txt")
            try order.markedBytes([0x0061, control]).write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.nonTextControls) {
                try await SelectedTextFile.read(from: url)
            }
        }
    }

    @Test(arguments: [
        Data([0xFF, 0xFE, 0x00, 0x00]), // Reject the UTF-16 LE BOM + leading NUL overlap as UTF-32.
        Data([0x00, 0x00, 0xFE, 0xFF]),
        Data([0xFF, 0xFE, 0x00, 0x00, 0x61, 0x00, 0x00, 0x00]),
        Data([0x00, 0x00, 0xFE, 0xFF, 0x00, 0x00, 0x00, 0x61]),
    ])
    func rejectsBothUTF32ByteOrderMarks(_ bytes: Data) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "unsupported.txt")
            try bytes.write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.unsupportedEncoding) {
                try await SelectedTextFile.read(from: url)
            }
        }
    }

    @Test(arguments: [Data([0x61, 0x00, 0x62, 0x00]), Data([0x00, 0x61, 0x00, 0x62])])
    func doesNotGuessUTF16WithoutBOM(_ bytes: Data) async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "unmarked.txt")
            try bytes.write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.nonTextControls) {
                try await SelectedTextFile.read(from: url)
            }
        }
    }

    @Test func rejectsMalformedUTF8AndBinaryControlCharacters() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "not-text.txt")
            for bytes: [UInt8] in [[0xC0, 0xAF], [0xEF, 0xBB, 0xBF, 0xFF]] {
                try Data(bytes).write(to: url)
                await #expect(throws: SelectedTextFile.ReadError.invalidUTF8) {
                    try await SelectedTextFile.read(from: url)
                }
            }
            for bytes: [UInt8] in [[0x41, 0x00, 0x42], [0x41, 0x01], [0x41, 0x7F]] {
                try Data(bytes).write(to: url)
                await #expect(throws: SelectedTextFile.ReadError.nonTextControls) {
                    try await SelectedTextFile.read(from: url)
                }
            }
        }
    }

    @Test func acceptsTenMiBButRejectsOneByteMore() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "sized.txt")
            let body = Data(repeating: 0x61, count: 10 * 1024 * 1024)
            try body.write(to: url)
            let selected = try await SelectedTextFile.read(from: url)
            #expect(selected.originalBytes == body)
            try (body + Data([0x61])).write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try await SelectedTextFile.read(from: url)
            }
        }
    }

    @Test func boundsUTF16InputByOriginalBytesIncludingBOM() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "sized-utf16.txt")
            let bomCount = 2
            let bodyByteCount = SelectedTextFile.byteLimit - bomCount
            // Each 30 30 pair is U+3030, which takes three UTF-8 bytes after decoding.
            let original = Data([0xFE, 0xFF]) + Data(repeating: 0x30, count: bodyByteCount)
            try original.write(to: url)
            let selected = try await SelectedTextFile.read(from: url)
            #expect(selected.format.encoding == .utf16BE)
            #expect(selected.originalBytes == original)
            #expect(selected.source.utf8.count == (bodyByteCount / 2) * 3)

            try (original + Data([0x30, 0x30])).write(to: url)
            await #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try await SelectedTextFile.read(from: url)
            }
        }
    }

    @Test func refusesDatalessMetadataBeforeReadingAnyBodyBytes() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "draft.txt")
            try Data("temporary fixture".utf8).write(to: url)
            let fd = url.withUnsafeFileSystemRepresentation { path in
                path.map { Darwin.open($0, O_RDONLY | O_CLOEXEC) } ?? -1
            }
            try #require(fd >= 0)
            defer { _ = Darwin.close(fd) }
            var metadata = stat()
            try #require(fstat(fd, &metadata) == 0)
            // Simulate the flag without accessing an actual File Provider or altering the file.
            metadata.st_flags |= UInt32(SF_DATALESS)
            #expect(throws: SelectedTextFile.ReadError.notDownloaded) {
                try SelectedTextFile.readPinned(fd, name: "draft.txt", before: metadata) { _ in }
            }
            #expect(lseek(fd, 0, SEEK_CUR) == 0)
        }
    }

    @Test func rejectsSymbolicLinksInLeafAndParentPaths() async throws {
        try await withFixture { folder in
            let real = folder.appending(path: "real", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
            let content = real.appending(path: "test.txt")
            try Data("original".utf8).write(to: content)
            let leafLink = folder.appending(path: "link.txt")
            let parentLink = folder.appending(path: "link-dir", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: leafLink, withDestinationURL: content)
            try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: real)
            for url in [leafLink, parentLink.appending(path: "test.txt")] {
                await #expect(throws: SelectedTextFile.ReadError.accessDenied) {
                    try await SelectedTextFile.read(from: url)
                }
                await #expect(throws: SelectedTextFile.ReadError.accessDenied) {
                    try await SelectedTextFile.readForEditing(from: url)
                }
            }
            #expect(try Data(contentsOf: content) == Data("original".utf8))
        }
    }

    @Test func rejectsDirectoryFIFOAndNonFileURL() async throws {
        try await withFixture { folder in
            let fifo = folder.appending(path: "pipe.txt")
            let result = fifo.withUnsafeFileSystemRepresentation { Darwin.mkfifo($0!, 0o600) }
            try #require(result == 0)
            for url in [folder, fifo] {
                await #expect(throws: SelectedTextFile.ReadError.notRegularFile) {
                    try await SelectedTextFile.read(from: url)
                }
            }
            let remote = try #require(URL(string: "https://example.invalid/not-a-file.txt"))
            await #expect(throws: SelectedTextFile.ReadError.invalidLocation) {
                try await SelectedTextFile.read(from: remote)
            }
        }
    }

    enum FileURLDecoration: CaseIterable {
        case query, fragment, user, encodedUser, port, emptyPort, oversizedPort, relative
    }

    @Test(arguments: FileURLDecoration.allCases)
    func rejectsFileURLsWhoseNonPathComponentsWouldBeDiscarded(_ decoration: FileURLDecoration) async throws {
        try await withFixture { folder in
            let selected = folder.appending(path: "原稿 #?%:@.md")
            let bytes = Data("# 合成原稿\n".utf8)
            try bytes.write(to: selected)
            let ordinary = try await SelectedTextFile.read(from: selected)
            #expect(ordinary.name == selected.lastPathComponent)
            #expect(ordinary.originalBytes == bytes)

            var components = try #require(URLComponents(url: selected, resolvingAgainstBaseURL: false))
            let decorated: URL
            if decoration == .relative {
                // This refers to the same existing file but isn't a self-contained selection.
                let name = String(components.percentEncodedPath.split(separator: "/").last ?? "")
                let base = folder.appending(path: "", directoryHint: .isDirectory)
                decorated = try #require(URL(string: "./\(name)", relativeTo: base))
                try #require(decorated.baseURL != nil)
            } else {
                switch decoration {
                case .query: components.query = "selection=copy"
                case .fragment: components.fragment = "heading"
                case .user:
                    components.host = "localhost"
                    components.user = "sample"
                case .port:
                    components.host = "localhost"
                    components.port = 99
                case .encodedUser, .emptyPort, .oversizedPort, .relative: break
                }
                let authority: String? = switch decoration {
                case .encodedUser: "%FF@localhost"
                case .emptyPort: "localhost:"
                case .oversizedPort: "localhost:999999999999999999999999"
                default: nil
                }
                if let authority {
                    decorated = try #require(URL(string: "file://\(authority)\(components.percentEncodedPath)"))
                } else {
                    decorated = try #require(components.url)
                }
            }
            await #expect(throws: SelectedTextFile.ReadError.invalidLocation) {
                try await SelectedTextFile.read(from: decorated)
            }
            #expect(throws: SelectedTextFile.ReadError.invalidLocation) {
                try SelectedTextFile.readForEditing(from: decorated, observingParent: { _ in
                    Issue.record("An invalid selection must be rejected before probing its parent.")
                    return nil
                }, beforePathRevalidation: {})
            }
            #expect(try Data(contentsOf: selected) == bytes)
        }
    }

    @Test func snapshotsRemainBoundToTheCapturedFileVersion() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "versioned.md")
            let original = Data("# 元の稿".utf8)
            let edited = Data("# 次の稿".utf8)
            try original.write(to: url)
            let initialMTime = Date(timeIntervalSince1970: 2_147_000_000)
            try FileManager.default.setAttributes([.modificationDate: initialMTime], ofItemAtPath: url.path)
            let first = try await SelectedTextFile.read(from: url)
            let unchanged = try await SelectedTextFile.read(from: url)
            #expect(first.version == unchanged.version)

            // Overwrite the same inode with a same-length body and a known different mtime.
            try edited.write(to: url, options: [])
            try FileManager.default.setAttributes([.modificationDate: initialMTime.addingTimeInterval(60)],
                                                  ofItemAtPath: url.path)
            let second = try await SelectedTextFile.read(from: url)
            #expect(first.identity == second.identity)
            #expect(first.version != second.version)
            #expect(first.originalBytes == original)
            #expect(second.originalBytes == edited)

            let replacement = folder.appending(path: "replacement.md")
            try edited.write(to: replacement)
            let replaced = try await SelectedTextFile.read(from: replacement)
            #expect(replaced.identity != second.identity)
            #expect(replaced.version != second.version)
            #expect(replaced.originalBytes == second.originalBytes)
        }
    }

    @Test func metadataOnlyChangeInvalidatesVersionWithoutChangingIdentityOrBytes() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "metadata.md")
            try Data("# Unchanged".utf8).write(to: url)
            let before = try await SelectedTextFile.read(from: url)

            let mtime = Date(timeIntervalSince1970: 2_147_000_000)
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
            let after = try await SelectedTextFile.read(from: url)
            #expect(before.identity == after.identity)
            #expect(before.originalBytes == after.originalBytes)
            #expect(before.version != after.version)
        }
    }

    @Test func versionComparesNanosecondsAndInodeGenerationButNotAccessTime() {
        let original = stat()
        let version = SelectedTextFile.Version(original)
        var changed = original
        changed.st_birthtimespec.tv_nsec = 1
        #expect(version != SelectedTextFile.Version(changed))
        changed = original
        changed.st_mtimespec.tv_nsec = 1
        #expect(version != SelectedTextFile.Version(changed))
        changed = original
        changed.st_ctimespec.tv_nsec = 1
        #expect(version != SelectedTextFile.Version(changed))
        changed = original
        changed.st_gen = 1
        #expect(version != SelectedTextFile.Version(changed))
        changed = original
        changed.st_atimespec.tv_nsec = 1
        #expect(version == SelectedTextFile.Version(changed))
    }

    enum PathChange: CaseIterable {
        case missing, sameFileViaSymlink, replacementWithSameBytes
    }

    @Test(arguments: PathChange.allCases)
    func revalidatesSelectedPathAfterReadingPinnedFile(_ change: PathChange) async throws {
        try await withFixture { folder in
            let parent = folder.appending(path: "selected", directoryHint: .isDirectory)
            let moved = folder.appending(path: "moved", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            let url = parent.appending(path: "draft.md")
            let body = Data("# Still the same body".utf8)
            try body.write(to: url)
            let baseline = try await SelectedTextFile.read(from: url)

            #expect(throws: SelectedTextFile.ReadError.changedWhileReading) {
                try SelectedTextFile.read(from: url, beforePathRevalidation: {
                    try FileManager.default.moveItem(at: parent, to: moved)
                    switch change {
                    case .missing:
                        break
                    case .sameFileViaSymlink:
                        // Following this link would still find the same inode and version.
                        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: moved)
                    case .replacementWithSameBytes:
                        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                        try body.write(to: url)
                    }
                })
            }
            let sameFile = try await SelectedTextFile.read(from: moved.appending(path: "draft.md"))
            #expect(sameFile.version == baseline.version)
            #expect(sameFile.originalBytes == body)
        }
    }

    @Test func rejectsCancellationBeforeReturningSnapshot() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "cancelled.md")
            try Data("# Never returned".utf8).write(to: url)
            await #expect(throws: CancellationError.self) {
                try await withThrowingTaskGroup(of: SelectedTextFile.self) { group in
                    group.addTask {
                        try SelectedTextFile.read(from: url, beforePathRevalidation: {
                            withUnsafeCurrentTask { $0?.cancel() }
                        })
                    }
                    _ = try await group.next()
                }
            }
        }
    }

    @Test func readOnlyTabRejectsEditorCallbacksAndDoesNotReplaceScratch() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "view.md")
            try Data("# 原文".utf8).write(to: url)
            let file = try await SelectedTextFile.read(from: url)
            var workspace = ScratchTabs(source: "# スクラッチ")
            let scratch = try #require(workspace.selectedID)
            workspace.setComposing(true, in: scratch)
            let blocked = workspace.openReadOnly(file)
            #expect(blocked == nil)
            workspace.setComposing(false, in: scratch)
            let opened = workspace.openReadOnly(file)
            let id = try #require(opened)
            #expect(id != scratch)
            #expect(workspace.selectedTab?.isReadOnly == true)
            let attemptedEdit = workspace.applyCommittedSource("変更しない", to: id)
            #expect(attemptedEdit == nil)
            #expect(workspace.recoveryDrafts.isEmpty)
            workspace.setComposing(true, in: id)
            #expect(workspace.isComposing == false)
            #expect(workspace.selectedTab?.document.source == "# 原文")
            let closed = workspace.requestCloseSelected()
            #expect(closed == .closed)
            #expect(workspace.selectedID == scratch)
            #expect(workspace.selectedTab?.document.source == "# スクラッチ")
        }
    }

    @Test func opensCommonDeveloperTextFilesAndStillRejectsBinaries() async throws {
        try await withFixture { folder in
            let samples: [(name: String, content: String)] = [
                ("app.js", "export const greeting = () => 'hello';\n"),
                ("index.ts", "export interface Note { readonly title: string; }\n"),
                ("Component.tsx", "export const View = () => <main>Text</main>;\n"),
                ("config.json", "{\n  \"name\": \"hazakura\"\n}\n"),
                ("ci.yaml", "name: CI\non: [push]\n"),
                (".env", "APP_ENV=development\n"),
                ("Makefile", "all:\n\techo ok\n"),
            ]
            for sample in samples {
                let url = folder.appending(path: sample.name)
                let bytes = Data(sample.content.utf8)
                try bytes.write(to: url)
                let readOnly = try await SelectedTextFile.read(from: url)
                #expect(readOnly.name == sample.name)
                #expect(readOnly.source == sample.content)
                #expect(readOnly.originalBytes == bytes)

                let editable = try await SelectedTextFile.readForEditing(from: url)
                #expect(editable.name == sample.name)
                #expect(editable.source == sample.content)
                #expect(editable.originalBytes == bytes)
            }

            let binaryURL = folder.appending(path: "payload.js")
            try Data([0x41, 0x00, 0x42, 0x43]).write(to: binaryURL)
            await #expect(throws: SelectedTextFile.ReadError.nonTextControls) {
                try await SelectedTextFile.read(from: binaryURL)
            }
        }
    }

    private func withFixture(_ test: (URL) async throws -> Void) async throws {
        // Foundation can preserve the /var alias even after resolving symlinks.
        let temporary = FileManager.default.temporaryDirectory
        let resolved = temporary.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let folder = root.appending(path: "hazakura-read-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await test(folder)
    }
}
