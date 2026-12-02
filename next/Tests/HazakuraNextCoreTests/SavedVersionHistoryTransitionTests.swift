import Darwin
import Foundation
import HazakuraNextCore
import Testing

struct SavedVersionHistoryTransitionTests {
    private typealias DocumentKey = SavedVersionHistory.DocumentKey
    private static let time = Date(timeIntervalSinceReferenceDate: 123_456)

    @Test func verifiedSaveMovesOnlyTheOriginalsHistoryAndKeepsExactEntriesOnReopen() async throws {
        try await Self.withFixture { original, baseline, directory in
            let previous = try DocumentKey(exactFileURL: original, version: baseline.version)
            let other = original.deletingLastPathComponent().appending(path: "別の原稿.md")
            try baseline.originalBytes.write(to: other)
            let otherFile = try await SelectedTextFile.read(from: other)
            let otherKey = try DocumentKey(exactFileURL: other, version: otherFile.version)
            let store = SavedVersionHistoryStore(directory: directory)

            let earlierSource = "# が\r\n🌸\n\r末尾"
            try #require(earlierSource == baseline.source)
            try #require(Data(earlierSource.utf8) != Data(baseline.source.utf8))
            let earlier = try await store.record(earlierSource, for: previous, at: Self.time.addingTimeInterval(60))
            let unrelated = try await store.record(otherFile.source, for: otherKey, at: Self.time)
            let latest = try await store.record(baseline.source, for: previous, at: Self.time)
            let receipt = try await Self.save("# 保存後の本文\r\n末尾", from: baseline, at: original)
            guard case let .saved(saved) = receipt.outcome else {
                Issue.record("Expected a verified replacement of the synthetic original.")
                return
            }
            let reopenedOriginal = try await SelectedTextFile.read(from: original)
            try #require(reopenedOriginal.version == saved.version)
            let current = try DocumentKey(exactFileURL: original, version: reopenedOriginal.version)
            try #require(previous != current)
            let transition = try #require(receipt.historyTransition)
            #expect(transition.previous == previous)
            #expect(transition.current == current)
            #expect(try await store.versions(for: current).isEmpty)

            #expect(try await store.carryForward(transition))

            let reopened = SavedVersionHistoryStore(directory: directory)
            let carried = try await reopened.versions(for: current)
            #expect(carried.map(\.id) == [latest.id, earlier.id])
            #expect(carried.map(\.recordedAt) == [Self.time, Self.time.addingTimeInterval(60)])
            #expect(carried.map { Data($0.source.utf8) } == [Data(baseline.source.utf8), Data(earlierSource.utf8)])
            #expect(try await reopened.versions(for: previous).isEmpty)
            #expect(try await reopened.versions(for: otherKey) == [unrelated])
            #expect(try Data(contentsOf: original) == saved.originalBytes)
            #expect(try Data(contentsOf: other) == otherFile.originalBytes)
        }
    }

    @Test func externalReplacementConflictsWithoutIssuingAHistoryTransition() async throws {
        try await Self.withFixture { original, baseline, directory in
            let previous = try DocumentKey(exactFileURL: original, version: baseline.version)
            let store = SavedVersionHistoryStore(directory: directory)
            let recorded = try await store.record(baseline.source, for: previous, at: Self.time)
            let externalBytes = Data("# 外部で置き換えた本文\r\n".utf8)
            try externalBytes.write(to: original, options: .atomic)
            let replacement = try await SelectedTextFile.read(from: original)
            let replacementKey = try DocumentKey(exactFileURL: original, version: replacement.version)
            try #require(replacementKey != previous)

            let receipt = try await Self.save("# 保存されない本文", from: baseline, at: original)

            guard case .conflict = receipt.outcome else {
                Issue.record("An external replacement cannot confirm this save attempt.")
                return
            }
            #expect(receipt.historyTransition == nil)
            #expect(try await store.versions(for: previous) == [recorded])
            #expect(try await store.versions(for: replacementKey).isEmpty)
            #expect(try Data(contentsOf: original) == externalBytes)
        }
    }

    @Test func savingTheOriginalBytesAgainDoesNotIssueAHistoryTransition() async throws {
        try await Self.withFixture { original, baseline, _ in
            var tabs = ScratchTabs(source: "")
            let openedID = tabs.openEditable(baseline)
            let id = try #require(openedID)
            _ = tabs.applyCommittedSource("# 一時的な編集", to: id)
            _ = tabs.applyCommittedSource(baseline.source, to: id)
            let attempt = try #require(tabs.prepareOriginalSave(for: id))

            let receipt = try await OriginalFileWriter.save(attempt, at: original)

            guard case .unchanged = receipt.outcome else {
                Issue.record("Returning to the exact original bytes must not replace the file.")
                return
            }
            #expect(receipt.historyTransition == nil)
            #expect(try Data(contentsOf: original) == baseline.originalBytes)
        }
    }

    @Test func existingDestinationHistoryRejectsTheMoveWithoutChangingEitherHistory() async throws {
        try await Self.withFixture { original, baseline, directory in
            let previous = try DocumentKey(exactFileURL: original, version: baseline.version)
            let store = SavedVersionHistoryStore(directory: directory)
            let oldest = try await store.record("# 以前の版", for: previous, at: Self.time)
            let latest = try await store.record(baseline.source, for: previous, at: Self.time)
            let receipt = try await Self.save("# 新しい実体の保存版", from: baseline, at: original)
            let transition = try #require(receipt.historyTransition)
            let saved = try await SelectedTextFile.read(from: original)
            let current = try DocumentKey(exactFileURL: original, version: saved.version)
            try #require(current != previous)
            let otherInstance = SavedVersionHistoryStore(directory: directory)
            let destination = try await otherInstance.record(saved.source, for: current, at: Self.time)
            let manifest = directory.appending(path: "versions.manifest")
            let committed = try Data(contentsOf: manifest)

            await #expect(throws: SavedVersionHistory.Failure.destinationHistoryExists) {
                _ = try await store.carryForward(transition)
            }

            let reopened = SavedVersionHistoryStore(directory: directory)
            #expect(try await reopened.versions(for: previous) == [latest, oldest])
            #expect(try await reopened.versions(for: current) == [destination])
            #expect(try Data(contentsOf: manifest) == committed)
        }
    }

    @Test(arguments: [false, true])
    func verifiedSaveDoesNotInitializeAnArchive(withExistingDirectory: Bool) async throws {
        try await Self.withFixture { original, baseline, directory in
            if withExistingDirectory { try Self.makePrivateDirectory(directory) }
            let receipt = try await Self.save("# 履歴のない原稿の保存", from: baseline, at: original)
            let transition = try #require(receipt.historyTransition)
            let store = SavedVersionHistoryStore(directory: directory)
            let parent = directory.deletingLastPathComponent()
            let namesBefore = try Set(FileManager.default.contentsOfDirectory(atPath: parent.path))

            #expect(try await store.carryForward(transition) == false)

            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: parent.path)) == namesBefore)
            if withExistingDirectory {
                #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
            }
        }
    }

    private static func save(_ source: String, from baseline: SelectedTextFile, at url: URL) async throws -> OriginalFileWriter.Receipt {
        var tabs = ScratchTabs(source: "")
        let openedID = tabs.openEditable(baseline)
        let id = try #require(openedID)
        _ = tabs.applyCommittedSource(source, to: id)
        let attempt = try #require(tabs.prepareOriginalSave(for: id))
        return try await OriginalFileWriter.save(attempt, at: url)
    }

    private static func withFixture(_ body: (URL, SelectedTextFile, URL) async throws -> Void) async throws {
        let parent = try #require(canonicalPath(of: FileManager.default.temporaryDirectory))
        let folder = URL(fileURLWithPath: parent, isDirectory: true)
            .appending(path: "hazakura-history-transition-\(UUID())", directoryHint: .isDirectory)
        try makePrivateDirectory(folder)
        let created = try #require(info(at: folder))
        defer {
            if let current = info(at: folder), current.st_mode & S_IFMT == S_IFDIR,
               current.st_dev == created.st_dev, current.st_ino == created.st_ino, current.st_gen == created.st_gen,
               canonicalPath(of: folder)?.utf8.elementsEqual(folder.path.utf8) == true {
                do { try FileManager.default.removeItem(at: folder) }
                catch { Issue.record("Could not remove the verified history transition fixture: \(error)") }
            } else {
                Issue.record("History transition fixture directory changed; cleanup was refused.")
            }
        }

        let original = folder.appending(path: "原稿.md")
        try Data("\u{FEFF}# か\u{3099}\r\n🌸\n\r末尾".utf8).write(to: original)
        let baseline = try await SelectedTextFile.read(from: original)
        let history = folder.appending(path: "history", directoryHint: .isDirectory)
        try await body(original, baseline, history)
    }

    private static func makePrivateDirectory(_ url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { mkdir($0, 0o700) } ?? -1
        }
        try #require(result == 0)
    }

    private static func canonicalPath(of url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path, let resolved = Darwin.realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }
    }

    private static func info(at url: URL) -> Darwin.stat? {
        var value = Darwin.stat()
        return url.path.withCString { lstat($0, &value) } == 0 ? value : nil
    }
}
