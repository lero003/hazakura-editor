import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct FirstSaveWriterTests {
    private typealias Writer = SelectedTextCopyWriter

    @Test(arguments: ["", "# か\u{3099}\r\n🌸\n", "\u{FEFF}本文\r\n"])
    func returnsThePublishedFileAsTheBaseline(_ source: String) async throws {
        try await withFixture { folder in
            let url = folder.appendingPathComponent("原稿 #%.md")
            let attempt = try makeAttempt(source)
            let receipt = try await Writer.writeFirstSave(attempt, to: url)
            #expect(receipt.attemptID == attempt.id)
            #expect(receipt.destination.absoluteString.utf8.elementsEqual(url.absoluteString.utf8))
            guard case let .saved(saved) = receipt.outcome else {
                Issue.record("Expected a verified first save")
                return
            }

            let prefix = source.unicodeScalars.first?.value == 0xFEFF ? Data([0xEF, 0xBB, 0xBF]) : Data()
            let expected = prefix + Data(source.utf8)
            let reopened = try await SelectedTextFile.read(from: url)
            #expect(saved.name == url.lastPathComponent)
            #expect(saved.source.utf8.elementsEqual(source.utf8))
            #expect(saved.format.encoding == (prefix.isEmpty ? .utf8 : .utf8BOM))
            #expect(saved.originalBytes == expected)
            #expect(reopened.originalBytes == expected)
            #expect(saved.version == reopened.version)
            #expect(try entries(in: folder) == [url.lastPathComponent])
        }
    }

    @Test func refusesAnExistingDestinationAndLeavesItUnchanged() async throws {
        try await withFixture { folder in
            let url = folder.appendingPathComponent("existing.md")
            let original = Data("既存原稿\r\n".utf8)
            try original.write(to: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let attempt = try makeAttempt("上書きしない")

            await #expect(throws: Writer.WriteError.alreadyExists) {
                try await Writer.writeFirstSave(attempt, to: url)
            }
            let reopened = try await SelectedTextFile.read(from: url)
            #expect(reopened.originalBytes == original)
            #expect(reopened.version == baseline.version)
            #expect(try entries(in: folder) == [url.lastPathComponent])
        }
    }

    @Test func doesNotAdoptAReplacementEvenWhenItsBytesMatch() async throws {
        try await withFixture { folder in
            let url = folder.appendingPathComponent("new.md")
            let moved = folder.appendingPathComponent("moved.md")
            let attempt = try makeAttempt("はじめての保存\n")
            let expected = Data(attempt.source.utf8)
            let receipt = try Writer.writeFirstSave(attempt, to: url, afterPublication: {
                try FileManager.default.moveItem(at: url, to: moved)
                try expected.write(to: url)
            })

            #expect(receipt.attemptID == attempt.id)
            guard case .unverifiedAfterPublication = receipt.outcome else {
                Issue.record("Expected the unrelated inode to invalidate verification")
                return
            }
            let original = try await SelectedTextFile.read(from: moved)
            let replacement = try await SelectedTextFile.read(from: url)
            #expect(original.identity != replacement.identity)
            #expect(original.originalBytes == expected)
            #expect(replacement.originalBytes == expected)
            #expect(try entries(in: folder) == [url.lastPathComponent, moved.lastPathComponent])
        }
    }

    @Test func checksAllBytesEvenWithoutASizeOrModificationTimeChange() async throws {
        try await withFixture { folder in
            let url = folder.appendingPathComponent("new.md")
            let attempt = try makeAttempt("draft\n")
            let replacement = Data("other\n".utf8)
            let receipt = try Writer.writeFirstSave(attempt, to: url, afterPublication: {
                let fd = open(url.path(percentEncoded: false), O_WRONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
                try #require(fd >= 0)
                defer { _ = close(fd) }
                var before = stat()
                try #require(fstat(fd, &before) == 0)
                let written = replacement.withUnsafeBytes { pwrite(fd, $0.baseAddress, $0.count, 0) }
                try #require(written == replacement.count)
                // Present the same size and modification time on the same inode.
                let times = [before.st_atimespec, before.st_mtimespec]
                let restored = times.withUnsafeBufferPointer { futimens(fd, $0.baseAddress) }
                try #require(restored == 0)
            })

            guard case .unverifiedAfterPublication = receipt.outcome else {
                Issue.record("Expected the changed bytes to invalidate verification")
                return
            }
            #expect(try Data(contentsOf: url) == replacement)
            #expect(try entries(in: folder) == [url.lastPathComponent])
        }
    }

    @Test func doesNotReportSuccessAfterTheSelectedParentWasReplaced() async throws {
        try await withFixture { folder in
            let parent = folder.appendingPathComponent("parent", isDirectory: true)
            let moved = folder.appendingPathComponent("moved", isDirectory: true)
            let url = parent.appendingPathComponent("new.md")
            let movedFile = moved.appendingPathComponent(url.lastPathComponent)
            let attempt = try makeAttempt("はじめての保存\n")
            let expected = Data(attempt.source.utf8)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            let receipt = try Writer.writeFirstSave(attempt, to: url, afterPublication: {
                try FileManager.default.moveItem(at: parent, to: moved)
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                // Keep the same leaf inode at the selected URL despite replacing its parent.
                try FileManager.default.moveItem(at: movedFile, to: url)
            })

            guard case .unverifiedAfterPublication = receipt.outcome else {
                Issue.record("Expected the changed parent to invalidate verification")
                return
            }
            #expect(try Data(contentsOf: url) == expected)
            #expect(try entries(in: moved).isEmpty)
            #expect(try entries(in: parent) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func distinguishesCancellationBeforeAndAfterPublication(_ afterPublication: Bool) async throws {
        try await withFixture { folder in
            let url = folder.appendingPathComponent("cancelled.md")
            let attempt = try makeAttempt("原稿\n")
            let published = try await withThrowingTaskGroup(of: Bool.self) { group in
                if afterPublication == false { group.cancelAll() }
                group.addTask {
                    do {
                        let receipt = try Writer.writeFirstSave(attempt, to: url, afterPublication: {
                            withUnsafeCurrentTask { $0?.cancel() }
                        })
                        guard case .unverifiedAfterPublication = receipt.outcome else {
                            Issue.record("Expected cancellation after publication to make the result unverified")
                            return false
                        }
                        return true
                    } catch is CancellationError {
                        return false
                    }
                }
                guard let result = try await group.next() else {
                    Issue.record("Expected the writer task to return a result")
                    return false
                }
                return result
            }
            #expect(published == afterPublication)
            if afterPublication {
                #expect(try Data(contentsOf: url) == Data(attempt.source.utf8))
                #expect(try entries(in: folder) == [url.lastPathComponent])
            } else {
                #expect(try entries(in: folder).isEmpty)
            }
        }
    }

    private func makeAttempt(_ source: String) throws -> ScratchTabs.FirstSaveAttempt {
        var tabs = ScratchTabs(source: "")
        let newID = tabs.newTab()
        let id = try #require(newID)
        tabs.applyCommittedSource(source, to: id)
        return try #require(tabs.prepareFirstSave(for: id))
    }

    private func entries(in folder: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))
    }

    private func withFixture(_ test: (URL) async throws -> Void) async throws {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let folder = root.appendingPathComponent("hazakura-first-save-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await test(folder)
    }
}
