import CryptoKit
import Darwin
import Foundation
import HazakuraNextCore
import Testing

struct DraftRecoveryStoreTests {
    private typealias StoreError = DraftRecoveryStore.StoreError

    @Test func reopensExactBytesWithoutTouchingAnOriginalFile() async throws {
        try await withFixture { folder in
            let original = folder.appending(path: "original.md")
            let originalBytes = Data("# 原本\r\n".utf8)
            try originalBytes.write(to: original)
            let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
            let first = DraftRecoveryStore(directory: directory)
            #expect(try await first.drafts().isEmpty)
            let draft = RecoveryDraft(id: UUID(), revision: .max, source: "\u{FEFF}# か\u{3099}\r\n🌸\n\r末尾")
            try await first.checkpoint(draft)

            let reopened = DraftRecoveryStore(directory: directory)
            let recovered = try await reopened.drafts()
            #expect(recovered == [draft])
            #expect(try await reopened.discard(draft))
            #expect(try await first.drafts().isEmpty)
            #expect(try await first.discard(draft) == false)
            #expect(try Data(contentsOf: original) == originalBytes)
            #expect(try permissions(of: directory) == 0o700)
            for name in ["drafts.manifest", "drafts.lock"] {
                #expect(try permissions(of: directory.appending(path: name)) == 0o600)
            }
        }
    }

    @Test func sameRevisionAndDiscardCompareExactUTF8AcrossInstances() async throws {
        try await withFixture { directory in
            let first = DraftRecoveryStore(directory: directory)
            let second = DraftRecoveryStore(directory: directory)
            let id = UUID()
            let old = RecoveryDraft(id: id, revision: 1, source: "が")
            let latest = RecoveryDraft(id: id, revision: 2, source: "が")
            let equivalent = RecoveryDraft(id: id, revision: 2, source: "か\u{3099}")
            #expect(latest.source == equivalent.source)
            #expect(latest != equivalent)

            try await first.checkpoint(old)
            try await second.checkpoint(latest)
            let manifest = directory.appending(path: "drafts.manifest")
            let bytes = try Data(contentsOf: manifest)
            try await first.checkpoint(latest) // Exact repeat is idempotent.
            await #expect(throws: StoreError.staleRevision) { try await first.checkpoint(old) }
            await #expect(throws: StoreError.revisionConflict) { try await first.checkpoint(equivalent) }
            #expect(try await first.discard(old) == false)
            #expect(try await first.discard(equivalent) == false)
            #expect(try Data(contentsOf: manifest) == bytes)
            #expect(try await second.drafts() == [latest])
            #expect(try await first.discard(latest))
            #expect(try await second.drafts().isEmpty)
        }
    }

    @Test func confirmedDiscardRemovesExactAndOlderRevisionsButLeavesOtherIDs() async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let older = RecoveryDraft(id: UUID(), revision: 1, source: "older snapshot")
            let exact = RecoveryDraft(id: UUID(), revision: 2, source: "か\u{3099}\r\n")
            let untouched = RecoveryDraft(id: UUID(), revision: 3, source: "keep")
            for draft in [older, exact, untouched] { try await store.checkpoint(draft) }

            let newerConfirmation = RecoveryDraft(id: older.id, revision: 4, source: "confirmed edits")
            let absent = RecoveryDraft(id: UUID(), revision: 1, source: "never checkpointed")
            let confirmations = [newerConfirmation, exact, absent, exact]
            let reopened = DraftRecoveryStore(directory: directory)
            try await reopened.discardConfirmed(confirmations)
            #expect(try await store.drafts() == [untouched])

            let manifest = directory.appending(path: "drafts.manifest")
            let bytes = try Data(contentsOf: manifest)
            try await reopened.discardConfirmed(confirmations)
            #expect(try Data(contentsOf: manifest) == bytes)
        }
    }

    @Test(arguments: [false, true])
    func confirmedDiscardAbortsWholeBatchOnMismatch(sameRevision: Bool) async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let removable = RecoveryDraft(id: UUID(), revision: 1, source: "confirmed")
            let stored = RecoveryDraft(id: UUID(), revision: 2, source: "が")
            try await store.checkpoint(removable)
            try await store.checkpoint(stored)
            let manifest = directory.appending(path: "drafts.manifest")
            let bytes = try Data(contentsOf: manifest)
            let rejected = sameRevision
                ? RecoveryDraft(id: stored.id, revision: stored.revision, source: "か\u{3099}")
                : RecoveryDraft(id: stored.id, revision: 1, source: stored.source)
            let error: StoreError = sameRevision ? .revisionConflict : .staleRevision

            let reopened = DraftRecoveryStore(directory: directory)
            await #expect(throws: error) { try await reopened.discardConfirmed([removable, rejected]) }
            // An exact confirmation for the same ID must not mask a conflicting duplicate.
            await #expect(throws: error) { try await reopened.discardConfirmed([removable, stored, rejected]) }
            #expect(try Data(contentsOf: manifest) == bytes)
            #expect(try await store.drafts() == [removable, stored])
        }
    }

    @Test func manifestLockContentionIsBoundedAndAllowsReacquisition() async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "keep while locked")
            try await store.checkpoint(draft)
            let manifest = directory.appending(path: "drafts.manifest")
            let bytes = try Data(contentsOf: manifest)
            let lock = directory.appending(path: "drafts.lock")
            let lockFD = lock.withUnsafeFileSystemRepresentation { path in
                path.map { open($0, O_RDWR | O_CLOEXEC) } ?? -1
            }
            try #require(lockFD >= 0)
            defer { _ = close(lockFD) }
            try #require(flock(lockFD, LOCK_EX | LOCK_NB) == 0)

            let reopened = DraftRecoveryStore(directory: directory)
            await withTaskGroup(of: Void.self) { group in
                // A regression to blocking flock must fail instead of hanging the suite.
                group.addTask {
                    do { try await Task.sleep(for: .seconds(5)) }
                    catch { return }
                    Issue.record("Recovery operation did not return while the lock was held")
                    _ = flock(lockFD, LOCK_UN)
                }
                defer { group.cancelAll() }
                await #expect(throws: StoreError.lockContended) { try await reopened.discardConfirmed([draft]) }
            }
            #expect(try Data(contentsOf: manifest) == bytes)

            try #require(flock(lockFD, LOCK_UN) == 0)
            try await reopened.discardConfirmed([draft])
            try #require(flock(lockFD, LOCK_EX | LOCK_NB) == 0)
            try #require(flock(lockFD, LOCK_UN) == 0)
            #expect(try await store.drafts().isEmpty)
        }
    }

    @Test func applicationSessionIsExclusiveAndReleasesOnDeinit() async throws {
        try await withFixture { folder in
            let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
            let store = DraftRecoveryStore(directory: directory)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "session recovery")
            do {
                let session = try DraftRecoveryStore.claimApplicationSession(in: directory)
                defer { withExtendedLifetime(session) {} }
                #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["application.lock"])
                #expect(try permissions(of: directory.appending(path: "application.lock")) == 0o600)
                #expect(throws: StoreError.lockContended) {
                    _ = try DraftRecoveryStore.claimApplicationSession(in: directory)
                }
                // The session lease is distinct from the per-transaction manifest lock.
                try await store.checkpoint(draft)
            }

            let reopened = try DraftRecoveryStore.claimApplicationSession(in: directory)
            defer { withExtendedLifetime(reopened) {} }
            #expect(try await store.drafts() == [draft])
        }
    }

    @Test func applicationSessionRejectsLinkedLockFile() async throws {
        try await withFixture { folder in
            let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
            try makePrivateDirectory(directory)
            let outside = folder.appending(path: "outside")
            let lock = directory.appending(path: "application.lock")
            let bytes = Data("untouched".utf8)
            try bytes.write(to: outside)
            try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: outside)

            #expect(throws: StoreError.unsafeLocation) {
                _ = try DraftRecoveryStore.claimApplicationSession(in: directory)
            }
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: lock.path) == outside.path)
            #expect(try Data(contentsOf: outside) == bytes)
        }
    }

    @Test func concurrentStoresDoNotLoseUpdatesOrOverwriteNewerRevisions() async throws {
        try await withFixture { directory in
            let first = DraftRecoveryStore(directory: directory)
            let second = DraftRecoveryStore(directory: directory)
            let independent = (0..<16).map { RecoveryDraft(id: UUID(), revision: 1, source: "draft \($0)") }
            let old = RecoveryDraft(id: UUID(), revision: 1, source: "old")
            let latest = RecoveryDraft(id: old.id, revision: 2, source: "latest")
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (index, draft) in independent.enumerated() {
                    let store = index.isMultiple(of: 2) ? first : second
                    group.addTask { try await store.checkpoint(draft) }
                }
                group.addTask {
                    do { try await first.checkpoint(old) }
                    catch StoreError.staleRevision { /* The newer checkpoint won the race. */ }
                }
                group.addTask { try await second.checkpoint(latest) }
                try await group.waitForAll()
            }
            let reopened = DraftRecoveryStore(directory: directory)
            let drafts = try await reopened.drafts()
            #expect(drafts.count == independent.count + 1)
            #expect(independent.allSatisfy { drafts.contains($0) })
            #expect(drafts.contains(latest))
            #expect(try await first.discard(old) == false)
        }
    }

    @Test(arguments: [false, true])
    func corruptOrUnsupportedManifestRejectsAllOperationsWithoutReplacement(unsupportedVersion: Bool) async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "baseline")
            try await store.checkpoint(draft)
            let manifest = directory.appending(path: "drafts.manifest")
            var fixture = try Data(contentsOf: manifest)
            if unsupportedVersion {
                fixture.removeLast(SHA256.Digest.byteCount)
                fixture[11] = 2 // The big-endian version follows the eight-byte magic.
                fixture.append(contentsOf: SHA256.hash(data: fixture))
            } else {
                // Leave framing and UTF-8 intact while altering the payload.
                fixture[fixture.count - SHA256.Digest.byteCount - 1] ^= 1
            }
            try fixture.write(to: manifest)

            let reopened = DraftRecoveryStore(directory: directory)
            let error: StoreError = unsupportedVersion ? .unsupportedVersion : .corruptManifest
            await #expect(throws: error) { _ = try await reopened.drafts() }
            await #expect(throws: error) { try await reopened.checkpoint(draft) }
            await #expect(throws: error) { _ = try await reopened.discard(draft) }
            await #expect(throws: error) { try await reopened.discardConfirmed([draft]) }
            #expect(try Data(contentsOf: manifest) == fixture)
        }
    }

    @Test func rejectsRevisionZeroOnWriteAndOnRead() async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let invalid = RecoveryDraft(id: UUID(), revision: 0, source: "uncheckpointed")
            await #expect(throws: StoreError.invalidRevision) { try await store.checkpoint(invalid) }
            #expect(try await store.drafts().isEmpty)

            let valid = RecoveryDraft(id: invalid.id, revision: 1, source: invalid.source)
            try await store.checkpoint(valid)
            let manifest = directory.appending(path: "drafts.manifest")
            var bytes = try Data(contentsOf: manifest)
            bytes.removeLast(SHA256.Digest.byteCount)
            bytes[39] = 0 // Eight-byte revision after the 16-byte header and 16-byte UUID.
            let digest = SHA256.hash(data: bytes)
            bytes.append(contentsOf: digest)
            try bytes.write(to: manifest)
            await #expect(throws: StoreError.corruptManifest) { _ = try await store.drafts() }
            #expect(try Data(contentsOf: manifest) == bytes)
        }
    }

    @Test func checkpointPreservesExactVersionOneManifestBytes() async throws {
        try await withFixture { directory in
            // Independent v1 fixtures: magic, big-endian version/count, then UUID, revision,
            // byte count and UTF-8 for each entry, followed by SHA-256 of all preceding bytes.
            let legacyManifest = try #require(Data(base64Encoded:
                "SFpEUkFGVAoAAAABAAAAAf7cuph2VDIQq83vASNFZ4kBAgMEBQYHCAAAAA8jIOOB" +
                "i+OCmQ0K8J+MuA3jFRdl7kfSHxMn/qHQvrGXQ6GAojEckHXFsPHy6hTquA=="))
            let expectedManifest = try #require(Data(base64Encoded:
                "SFpEUkFGVAoAAAABAAAAAv7cuph2VDIQq83vASNFZ4kBAgMEBQYHCAAAAA8jIOOB" +
                "i+OCmQ0K8J+MuA0AESIzRFVmd4iZqrvM3e7///////////8AAAAI77u/57WCDQp6" +
                "slZPr033TfHrPHYAkwdhB+yQIrR5Cx0x+dtUL2BFZQ=="))
            let legacy = RecoveryDraft(id: try #require(UUID(uuidString: "FEDCBA98-7654-3210-ABCD-EF0123456789")),
                                       revision: 0x0102_0304_0506_0708, source: "# か\u{3099}\r\n🌸\r")
            let addition = RecoveryDraft(id: try #require(UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")),
                                         revision: .max, source: "\u{FEFF}終\r\n")
            let manifest = directory.appending(path: "drafts.manifest")
            try legacyManifest.write(to: manifest)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)

            let store = DraftRecoveryStore(directory: directory)
            let recovered = try await store.drafts()
            try #require(recovered.count == 1)
            #expect(recovered[0].id == legacy.id)
            #expect(recovered[0].revision == legacy.revision)
            #expect(recovered[0].source.utf8.elementsEqual(legacy.source.utf8))

            try await store.checkpoint(addition)
            #expect(try Data(contentsOf: manifest) == expectedManifest)
            #expect(try permissions(of: manifest) == 0o600)
            #expect(try await DraftRecoveryStore(directory: directory).drafts() == [legacy, addition])
        }
    }

    @Test func largeUTF16DraftReopensAndExportsAlongsideExistingVersionOneDraft() async throws {
        try await withFixture { directory in
            let manifest = directory.appending(path: "drafts.manifest")
            // A fixed version-1 manifest (including its checksum), not written by the store under test.
            let fixture = try #require(Data(base64Encoded:
                "SFpEUkFGVAoAAAABAAAAARAgMEBQYHCAkKCwwNDg8AAAAAAAAAAAFwAAABnvu78jIOOBi+OCmQ0K8J+MuAoN5pyr5bC+o8AML8XKAzDUu7Pw4r6AsWK1acRmzjAF2gt2kFpQgfI="))
            try fixture.write(to: manifest)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
            let legacy = RecoveryDraft(id: try #require(UUID(uuidString: "10203040-5060-7080-90A0-B0C0D0E0F000")),
                                       revision: 23, source: "\u{FEFF}# か\u{3099}\r\n🌸\n\r末尾")
            let store = DraftRecoveryStore(directory: directory)
            #expect(try await store.drafts() == [legacy])

            // This source occupies exactly 10 MiB as BOM-marked UTF-16, but almost 15 MiB as UTF-8.
            let line = String(repeating: "日", count: 254) + "\r\n"
            let source = String(repeating: line, count: 20_479) + String(repeating: "末", count: 254) + "!"
            try #require(source.utf16.count * 2 + 2 == 10 * 1024 * 1024)
            try #require(source.utf8.count > 10 * 1024 * 1024)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: source)
            try await store.checkpoint(draft)

            let reopened = DraftRecoveryStore(directory: directory)
            let recovered = try await reopened.drafts()
            #expect(recovered.count == 2)
            #expect(recovered.contains(legacy))
            let snapshot = try #require(recovered.first { $0.id == draft.id })
            let exactMatch = snapshot == draft
            #expect(exactMatch, "The reopened revision must retain all UTF-8 bytes.")

            let copy = directory.appending(path: "rescued.txt")
            try await SelectedTextCopyWriter.writeRecoveryCopy(snapshot, to: copy)
            let copyMatches = try Data(contentsOf: copy) == Data(source.utf8)
            #expect(copyMatches, "Recovery copy must not apply the ordinary encoded save limit.")
        }
    }

    @Test func byteBudgetsNeverEvictPreviouslyCommittedDrafts() async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let limit = 16 * 1024 * 1024
            let source = String(repeating: "é", count: limit / 2)
            try #require(source.utf8.count == limit)
            let first = RecoveryDraft(id: UUID(), revision: 1, source: source)
            let second = RecoveryDraft(id: UUID(), revision: 1, source: source)
            try await store.checkpoint(first)
            try await store.checkpoint(second) // 32 MiB of source in total, excluding manifest framing.

            let manifest = directory.appending(path: "drafts.manifest")
            let digest = try SHA256.hash(data: Data(contentsOf: manifest))
            let tooLarge = RecoveryDraft(id: first.id, revision: 2, source: source + "x")
            let overTotal = RecoveryDraft(id: UUID(), revision: 1, source: "x")
            await #expect(throws: StoreError.capacityExceeded) { try await store.checkpoint(tooLarge) }
            await #expect(throws: StoreError.capacityExceeded) { try await store.checkpoint(overTotal) }
            #expect(try SHA256.hash(data: Data(contentsOf: manifest)) == digest)
            let afterRejections = try await DraftRecoveryStore(directory: directory).drafts()
            let draftsIntact = afterRejections == [first, second]
            #expect(draftsIntact, "Capacity rejections must leave both committed drafts intact.")
        }
    }

    @Test func entryBudgetNeverEvictsPreviouslyCommittedDrafts() async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let drafts = (0..<32).map { _ in RecoveryDraft(id: UUID(), revision: 1, source: "") }
            for draft in drafts { try await store.checkpoint(draft) }
            await #expect(throws: StoreError.capacityExceeded) {
                try await store.checkpoint(RecoveryDraft(id: UUID(), revision: 1, source: ""))
            }
            #expect(try await store.drafts() == drafts)
        }
    }

    @Test func rejectsNonLocalAndLinkedDirectoriesIncludingAncestors() async throws {
        try await withFixture { folder in
            let real = folder.appending(path: "real", directoryHint: .isDirectory)
            try makePrivateDirectory(real)
            let link = folder.appending(path: "link", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "untouched")
            for path in [link, link.appending(path: "new-store", directoryHint: .isDirectory)] {
                let store = DraftRecoveryStore(directory: path)
                await #expect(throws: StoreError.unsafeLocation) { try await store.checkpoint(draft) }
            }
            let remote = try #require(URL(string: "https://example.invalid/recovery"))
            let store = DraftRecoveryStore(directory: remote)
            await #expect(throws: StoreError.invalidLocation) { _ = try await store.drafts() }
            #expect(try FileManager.default.contentsOfDirectory(atPath: real.path).isEmpty)
        }
    }

    enum AmbiguousRecoveryURL: String, CaseIterable {
        case relative
        case userInfo = "draft@localhost"
        case emptyPort = "localhost:"
        case oversizedPort = "localhost:999999999999999999999999"
    }

    @Test(arguments: AmbiguousRecoveryURL.allCases)
    func rejectsAmbiguousRecoveryLocationsWithoutCreatingStorage(_ variant: AmbiguousRecoveryURL) async throws {
        try await withFixture { folder in
            let directory = folder.appending(path: "復旧 #?%:@", directoryHint: .isDirectory)
            let path = directory.path(percentEncoded: true)
            let ambiguous: URL
            if variant == .relative {
                let leaf = try #require(path.split(separator: "/").last)
                ambiguous = try #require(URL(string: "./\(leaf)/", relativeTo: folder))
                try #require(ambiguous.baseURL != nil)
            } else {
                ambiguous = try #require(URL(string: "file://\(variant.rawValue)\(path)"))
            }
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "# 合成原稿\r\n")

            #expect(throws: StoreError.invalidLocation) {
                _ = try DraftRecoveryStore.claimApplicationSession(in: ambiguous)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
            await #expect(throws: StoreError.invalidLocation) {
                try await DraftRecoveryStore(directory: ambiguous).checkpoint(draft)
            }
            try #require(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

            let lease = try DraftRecoveryStore.claimApplicationSession(in: directory)
            let store = DraftRecoveryStore(directory: directory)
            try await store.checkpoint(draft)
            #expect(try await store.drafts() == [draft])
            withExtendedLifetime(lease) {}
        }
    }

    @Test(arguments: ["drafts.manifest", "drafts.lock", "drafts.pending"])
    func rejectsLinkedStorageEntriesWithoutTouchingTheirTarget(_ name: String) async throws {
        try await withFixture { folder in
            let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
            try makePrivateDirectory(directory)
            let outside = folder.appending(path: "outside.md")
            let bytes = Data("untouched".utf8)
            try bytes.write(to: outside)
            let store = DraftRecoveryStore(directory: directory)
            let baseline = RecoveryDraft(id: UUID(), revision: 1, source: "keep this draft")
            let manifest = directory.appending(path: "drafts.manifest")
            var original: Data?
            if name == "drafts.pending" {
                try await store.checkpoint(baseline)
                original = try Data(contentsOf: manifest)
            }
            let link = directory.appending(path: name)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let draft = RecoveryDraft(id: baseline.id, revision: 2, source: "cannot commit")
            await #expect(throws: StoreError.unsafeLocation) { try await store.checkpoint(draft) }
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == outside.path)
            #expect(try Data(contentsOf: outside) == bytes)
            if let original {
                #expect(try Data(contentsOf: manifest) == original)
                #expect(try await store.drafts() == [baseline])
            }
        }
    }

    @Test(arguments: ["directory", "manifest", "hard link"])
    func rejectsNonPrivateOrMultiplyLinkedStoreEntries(_ entry: String) async throws {
        try await withFixture { folder in
            let directory = folder.appending(path: "recovery", directoryHint: .isDirectory)
            let store = DraftRecoveryStore(directory: directory)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "committed")
            try await store.checkpoint(draft)
            let manifest = directory.appending(path: "drafts.manifest")
            let original = try Data(contentsOf: manifest)
            switch entry {
            case "directory":
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
            case "manifest":
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: manifest.path)
            default:
                try FileManager.default.linkItem(at: manifest, to: folder.appending(path: "another-name"))
            }
            await #expect(throws: StoreError.unsafeLocation) { _ = try await store.drafts() }
            let next = RecoveryDraft(id: draft.id, revision: 2, source: "must not replace")
            await #expect(throws: StoreError.unsafeLocation) { try await store.checkpoint(next) }
            #expect(try Data(contentsOf: manifest) == original)
        }
    }

    @Test func rejectsFIFOAtManifestWithoutReadingFromIt() async throws {
        try await withFixture { directory in
            let manifest = directory.appending(path: "drafts.manifest")
            let created = manifest.withUnsafeFileSystemRepresentation { path in
                path.map { mkfifo($0, 0o600) } ?? -1
            }
            try #require(created == 0)
            let store = DraftRecoveryStore(directory: directory)
            await #expect(throws: StoreError.unsafeLocation) { _ = try await store.drafts() }
        }
    }

    @Test func ignoresInterruptedStagingUntilNextCommit() async throws {
        try await withFixture { directory in
            let store = DraftRecoveryStore(directory: directory)
            let draft = RecoveryDraft(id: UUID(), revision: 1, source: "committed")
            try await store.checkpoint(draft)
            let stage = directory.appending(path: "drafts.pending")
            try Data("partial".utf8).write(to: stage)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)
            let reopened = DraftRecoveryStore(directory: directory)
            #expect(try await reopened.drafts() == [draft])
            #expect(try await reopened.discard(draft))
            #expect(FileManager.default.fileExists(atPath: stage.path) == false)
        }
    }

    @Test func defaultLocationIsDedicatedToTheSecondGeneration() throws {
        let url = try DraftRecoveryStore.defaultDirectory() // Resolve only; never open or create it.
        #expect(url.isFileURL)
        #expect(url.lastPathComponent == "dev.hazakura.editor.next.dev.draft-recovery")
        #expect(url.deletingLastPathComponent().lastPathComponent == "Application Support")
    }

    private func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue
    }

    private func makePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func withFixture(_ test: (URL) async throws -> Void) async throws {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let folder = root.appending(path: "hazakura-recovery-\(UUID())", directoryHint: .isDirectory)
        try makePrivateDirectory(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await test(folder)
    }
}
