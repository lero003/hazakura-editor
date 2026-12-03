import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct SavedVersionHistoryStoreTests {
    private typealias StoreError = DraftRecoveryStore.StoreError
    private typealias DocumentKey = SavedVersionHistory.DocumentKey
    private static let time = Date(timeIntervalSinceReferenceDate: 123_456)

    @Test func automaticRecordsRotateWithoutEvictingExplicitSavedVersions() async throws {
        try await Self.withFixture { directory in
            let key = try Self.key(1)
            let manual = SavedVersionHistoryStore(directory: directory)
            _ = try await manual.record("手動版", for: key, at: Self.time)
            let automatic = manual.automaticArchive
            for index in 0...SavedVersionHistory.automaticEntriesPerDocument {
                _ = try await automatic.record("編集中 \(index)", for: key, at: Self.time)
            }
            let versions = try await automatic.versions(for: key)
            #expect(versions.count == SavedVersionHistory.automaticEntriesPerDocument)
            #expect(versions.last?.source == "編集中 1")
            #expect(try await manual.versions(for: key).map(\.source) == ["手動版"])
        }
    }

    @Test func reopensExactUTF8AndDeduplicatesOnlyTheLatestVersionForThatKey() async throws {
        try await Self.withFixture { directory in
            let key = try Self.key(1)
            let otherKey = try Self.key(2)
            let first = SavedVersionHistoryStore(directory: directory)
            let reopened = SavedVersionHistoryStore(directory: directory)
            let source = "\u{FEFF}# が\r\n🌸\n\r末尾"
            let equivalent = "\u{FEFF}# か\u{3099}\r\n🌸\n\r末尾"
            try #require(source == equivalent)
            try #require(Data(source.utf8) != Data(equivalent.utf8))
            let later = Self.time.addingTimeInterval(60)

            let original = try await first.record(source, for: key, at: Self.time)
            let other = try await first.record(source, for: otherKey, at: later)
            let manifest = directory.appending(path: "versions.manifest")
            let committed = try Data(contentsOf: manifest)
            let inode = try #require(Self.entryInfo(at: manifest)).st_ino
            let duplicate = try await reopened.record(source, for: key, at: later)
            #expect(duplicate.id == original.id)
            #expect(duplicate.recordedAt == Self.time)
            #expect(try Data(contentsOf: manifest) == committed)
            #expect(Self.entryInfo(at: manifest)?.st_ino == inode)

            let changed = try await reopened.record(equivalent, for: key, at: later)
            // An earlier wall-clock time and previously seen bytes do not make this a duplicate.
            let returned = try await first.record(source, for: key, at: Self.time)
            let latest = try await SavedVersionHistoryStore(directory: directory).versions(for: key)
            #expect(latest.map(\.id) == [returned.id, changed.id, original.id])
            #expect(Set(latest.map(\.id)).count == 3)
            #expect(latest.map { Data($0.source.utf8) } == [Data(source.utf8), Data(equivalent.utf8), Data(source.utf8)])
            #expect(latest.map(\.recordedAt) == [Self.time, later, Self.time])
            #expect(other.id != original.id)
            #expect(try await reopened.versions(for: otherKey).map(\.id) == [other.id])
            #expect(try await reopened.remove(original.id, for: otherKey) == false)
            #expect(try await reopened.remove(original.id, for: key))
            #expect(try await first.versions(for: key).map(\.id) == [returned.id, changed.id])
            #expect(try await first.versions(for: otherKey).map(\.id) == [other.id])
        }
    }

    @Test func concurrentInstancesPreserveEveryCommittedVersion() async throws {
        try await Self.withFixture { directory in
            let key = try Self.key(3)
            let first = SavedVersionHistoryStore(directory: directory)
            let second = SavedVersionHistoryStore(directory: directory)
            let sources = (0..<8).map { "# 保存版 \($0)\r\n" }
            let committed = try await withThrowingTaskGroup(of: UUID.self) { group in
                for (index, source) in sources.enumerated() {
                    let writer = index.isMultiple(of: 2) ? first : second
                    group.addTask {
                        try await writer.record(source, for: key, at: Self.time).id
                    }
                }
                var ids: Set<UUID> = []
                for try await id in group { ids.insert(id) }
                return ids
            }

            let reopened = SavedVersionHistoryStore(directory: directory)
            let readBack = try await reopened.versions(for: key)
            #expect(committed.count == sources.count)
            #expect(readBack.count == sources.count)
            #expect(Set(readBack.map(\.source)) == Set(sources))
            #expect(Set(readBack.map(\.id)) == committed)
        }
    }

    @Test func fullHistoryLeavesTheManifestIntactUntilExplicitRemoval() async throws {
        try await Self.withFixture { directory in
            let key = try Self.key(4)
            let store = SavedVersionHistoryStore(directory: directory)
            var retained: [UUID] = []
            for index in 0..<SavedVersionHistory.maximumEntriesPerDocument {
                let entry = try await store.record("version \(index)", for: key, at: Self.time)
                retained.append(entry.id)
            }
            let manifest = directory.appending(path: "versions.manifest")
            let committed = try Data(contentsOf: manifest)
            let reopened = SavedVersionHistoryStore(directory: directory)
            await #expect(throws: SavedVersionHistory.Failure.capacityExceeded) {
                _ = try await reopened.record("must not evict", for: key, at: Self.time)
            }
            #expect(try Data(contentsOf: manifest) == committed)
            #expect(try await reopened.versions(for: key).map(\.id) == Array(retained.reversed()))

            let oldest = try #require(retained.first)
            #expect(try await reopened.remove(oldest, for: key))
            let added = try await store.record("capacity explicitly freed", for: key, at: Self.time)
            #expect(try await reopened.versions(for: key).map(\.id) == [added.id] + Array(retained.dropFirst().reversed()))
        }
    }

    @Test(arguments: [false, true])
    func historyListAndMutationsLeaveWorkspaceAndRecoveryUntouched(sharedDirectory: Bool) async throws {
        try await Self.withFixture { folder in
            let key = try Self.key(5)
            let workspace = folder.appending(path: "workspace", directoryHint: .isDirectory)
            try Self.makePrivateDirectory(workspace)
            let original = workspace.appending(path: "original.md")
            let originalBytes = Data("# 原本\r\n".utf8)
            try originalBytes.write(to: original)

            let recoveryDirectory = folder.appending(path: "recovery", directoryHint: .isDirectory)
            let recovery = DraftRecoveryStore(directory: recoveryDirectory)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "unsaved recovery only")
            try await recovery.checkpoint(draft)
            let draftManifest = recoveryDirectory.appending(path: "drafts.manifest")
            let draftBytes = try Data(contentsOf: draftManifest)
            let draftStage = recoveryDirectory.appending(path: "drafts.pending")
            let interrupted = Data("interrupted recovery write".utf8)
            try Self.writePrivate(interrupted, to: draftStage)
            let draftLock = recoveryDirectory.appending(path: "drafts.lock")
            let lockInfo = try #require(Self.entryInfo(at: draftLock))
            let historyDirectory = sharedDirectory ? recoveryDirectory : folder.appending(path: "history", directoryHint: .isDirectory)
            let history = SavedVersionHistoryStore(directory: historyDirectory)
            let recoveryNames: Set<String> = ["drafts.manifest", "drafts.lock", "drafts.pending"]
            let originalNames: Set<String> = ["original.md"]

            // A foreign lock must not prevent either listing or mutating the history.
            do {
                let fd = draftLock.withUnsafeFileSystemRepresentation { path in
                    path.map { open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) } ?? -1
                }
                try #require(fd >= 0)
                defer { _ = close(fd) }
                try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)

                #expect(try await history.versions(for: key).isEmpty)
                let readNames: Set<String> = ["versions.lock"]
                #expect(try Self.names(in: historyDirectory) == (sharedDirectory ? readNames.union(recoveryNames) : readNames))
                #expect(try Self.names(in: workspace) == originalNames)
                #expect(try Data(contentsOf: original) == originalBytes)
                #expect(try Data(contentsOf: draftManifest) == draftBytes)
                #expect(try Data(contentsOf: draftStage) == interrupted)

                let entry = try await history.record("saved history only", for: key, at: Self.time)
                let historyManifest = historyDirectory.appending(path: "versions.manifest")
                let historyBytes = try Data(contentsOf: historyManifest)
                let versionStage = historyDirectory.appending(path: "versions.pending")
                try Self.writePrivate(Data("interrupted history write".utf8), to: versionStage)
                #expect(try await history.versions(for: key) == [entry])
                #expect(try Data(contentsOf: historyManifest) == historyBytes)
                #expect(try Data(contentsOf: versionStage) == Data("interrupted history write".utf8))
                #expect(try await history.remove(entry.id, for: key))
            }

            let committedNames: Set<String> = ["versions.lock", "versions.manifest"]
            #expect(try Self.names(in: historyDirectory) == (sharedDirectory ? committedNames.union(recoveryNames) : committedNames))
            #expect(try Self.names(in: recoveryDirectory) == (sharedDirectory ? recoveryNames.union(committedNames) : recoveryNames))
            #expect(try Self.names(in: workspace) == originalNames)
            #expect(try Data(contentsOf: original) == originalBytes)
            #expect(try Data(contentsOf: draftManifest) == draftBytes)
            #expect(try Data(contentsOf: draftStage) == interrupted)
            #expect(Self.entryInfo(at: draftLock)?.st_ino == lockInfo.st_ino)
            #expect(try Data(contentsOf: draftLock).isEmpty)
            #expect(try await recovery.drafts() == [draft])
        }
    }

    enum StorageEntry: String, CaseIterable, Sendable {
        case manifest = "versions.manifest"
        case lock = "versions.lock"
        case pending = "versions.pending"
    }

    @Test(arguments: StorageEntry.allCases, [false, true])
    func refusesLinksWithoutReplacingThemOrTheirTargets(_ name: StorageEntry, symbolic: Bool) async throws {
        try await Self.withFixture { folder in
            let key = try Self.key(6)
            let directory = folder.appending(path: "history", directoryHint: .isDirectory)
            try Self.makePrivateDirectory(directory)
            let store = SavedVersionHistoryStore(directory: directory)
            let target = folder.appending(path: "linked-fixture")
            let entry = directory.appending(path: name.rawValue)
            let targetBytes: Data
            let baseline: SavedVersionHistory.Entry?
            switch name {
            case .manifest:
                var archive = SavedVersionHistory()
                try archive.record("valid but linked", for: key, at: Self.time)
                targetBytes = archive.encoded()
                baseline = nil
            case .lock:
                targetBytes = Data() // A valid private lock file except for its link count.
                baseline = nil
            case .pending:
                targetBytes = Data("partial history".utf8)
                baseline = try await store.record("already committed", for: key, at: Self.time)
            }
            try Self.writePrivate(targetBytes, to: target)
            if symbolic {
                try FileManager.default.createSymbolicLink(at: entry, withDestinationURL: target)
            } else {
                try FileManager.default.linkItem(at: target, to: entry)
            }
            let linkInfo = try #require(Self.entryInfo(at: entry))
            if let baseline {
                #expect(try await store.versions(for: key) == [baseline])
            } else {
                await #expect(throws: StoreError.unsafeLocation) {
                    _ = try await store.versions(for: key)
                }
            }
            await #expect(throws: StoreError.unsafeLocation) {
                _ = try await store.record("must not commit", for: key, at: Self.time)
            }
            if let baseline {
                await #expect(throws: StoreError.unsafeLocation) {
                    _ = try await store.remove(baseline.id, for: key)
                }
                #expect(try await store.versions(for: key) == [baseline])
            }
            let after = try #require(Self.entryInfo(at: entry))
            #expect(after.st_ino == linkInfo.st_ino)
            #expect(after.st_mode == linkInfo.st_mode)
            #expect(after.st_nlink == linkInfo.st_nlink)
            if symbolic {
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: entry.path) == target.path)
            }
            #expect(try Data(contentsOf: target) == targetBytes)
        }
    }

    @Test func corruptManifestIsNotReadAsEmptyOrOverwritten() async throws {
        try await Self.withFixture { directory in
            let key = try Self.key(7)
            let store = SavedVersionHistoryStore(directory: directory)
            let original = try await store.record("committed before corruption", for: key, at: Self.time)
            let manifest = directory.appending(path: "versions.manifest")
            var damaged = try Data(contentsOf: manifest)
            try #require(damaged.isEmpty == false)
            damaged[damaged.endIndex - 1] ^= 1
            try damaged.write(to: manifest)
            let inode = try #require(Self.entryInfo(at: manifest)).st_ino
            let reopened = SavedVersionHistoryStore(directory: directory)
            await #expect(throws: SavedVersionHistory.Failure.corruptArchive) {
                _ = try await reopened.versions(for: key)
            }
            await #expect(throws: SavedVersionHistory.Failure.corruptArchive) {
                _ = try await reopened.record("must not replace", for: key, at: Self.time)
            }
            await #expect(throws: SavedVersionHistory.Failure.corruptArchive) {
                _ = try await reopened.remove(original.id, for: key)
            }
            #expect(try Data(contentsOf: manifest) == damaged)
            #expect(Self.entryInfo(at: manifest)?.st_ino == inode)
            #expect(try Self.names(in: directory) == ["versions.manifest", "versions.lock"])
        }
    }

    @Test func resolvesDedicatedDefaultLocationWithoutOpeningIt() throws {
        let history = try SavedVersionHistoryStore.defaultDirectory()
        let recovery = try DraftRecoveryStore.defaultDirectory()
        #expect(history.isFileURL)
        #expect(history.deletingLastPathComponent() == recovery.deletingLastPathComponent())
        #expect(history.deletingLastPathComponent().lastPathComponent == "Application Support")
        #expect(history.lastPathComponent == "dev.hazakura.editor.next.dev.saved-version-history")
        #expect(history != recovery)
    }

    private static func key(_ byte: UInt8) throws -> DocumentKey {
        try DocumentKey(bytes: Data(repeating: byte, count: 32))
    }

    private static func names(in url: URL) throws -> Set<String> {
        try Set(FileManager.default.contentsOfDirectory(atPath: url.path))
    }

    private static func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func makePrivateDirectory(_ url: URL) throws {
        let result = url.withUnsafeFileSystemRepresentation { path in
            path.map { mkdir($0, 0o700) } ?? -1
        }
        try #require(result == 0)
    }

    private static func entryInfo(at url: URL) -> Darwin.stat? {
        var info = Darwin.stat()
        // `path` omits the directory hint's trailing slash, so lstat never follows the last entry.
        let result = url.path.withCString { lstat($0, &info) }
        return result == 0 ? info : nil
    }

    private static func canonicalPath(of url: URL) -> String? {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path, let canonical = Darwin.realpath(path, nil) else { return nil }
            defer { free(canonical) }
            return String(cString: canonical)
        }
    }

    private static func withFixture(_ test: @Sendable (URL) async throws -> Void) async throws {
        let parent = try #require(canonicalPath(of: FileManager.default.temporaryDirectory))
        let folder = URL(fileURLWithPath: parent, isDirectory: true)
            .appending(path: "hazakura-versions-\(UUID())", directoryHint: .isDirectory)
        try makePrivateDirectory(folder)
        let created = try #require(entryInfo(at: folder))
        defer {
            // The only test cleanup target is the newly created directory, never a link or its destination.
            if let current = entryInfo(at: folder), current.st_mode & S_IFMT == S_IFDIR,
               current.st_dev == created.st_dev, current.st_ino == created.st_ino,
               canonicalPath(of: folder) == folder.path {
                do { try FileManager.default.removeItem(at: folder) }
                catch { Issue.record("Could not remove the verified version history fixture: \(error)") }
            } else {
                Issue.record("Version history fixture directory changed; cleanup was refused.")
            }
        }
        try await test(folder)
    }
}
