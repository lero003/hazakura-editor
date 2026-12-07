import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct OriginalFileWriterTests {
    @Test func replacesOnlyTheSelectedVersionAndReturnsTheNewBaseline() async throws {
        try await withOriginal { url, baseline in
            let source = "新しい原稿\r\n二行目\n"
            let proposed = Data(("\u{FEFF}" + source).utf8)
            let originalAttributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let outcome = try await OriginalFileWriter.save(source: source, baseline: baseline, at: url)
            guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save"); return }
            #expect(saved.originalBytes == proposed)
            #expect(saved.source == source)
            #expect(saved.format.encoding == .utf8BOM)
            #expect(saved.format.lineEndings == .mixed)
            #expect(saved.version != baseline.version)
            #expect(try Data(contentsOf: url) == proposed)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(attributes[.posixPermissions] as? Int == 0o640)
            #expect(attributes[.creationDate] as? Date == originalAttributes[.creationDate] as? Date)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
            let second = try await OriginalFileWriter.save(source: source + "続き", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("The returned baseline did not support the next save"); return }
            #expect(try Data(contentsOf: url) == Data(("\u{FEFF}" + source + "続き").utf8))
        }
    }

    @Test(arguments: [false, true])
    func metadataRetryRechecksTheOriginalBeforePublishing(externalEdit: Bool) async throws {
        try await withOriginal { url, baseline in
            var attempts = 0
            var exchanges = 0
            let result = try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                attempts += 1
                if attempts == 1 {
                    if externalEdit { try Data("外部の版".utf8).write(to: url) }
                    throw OriginalFileWriter.AttributeSnapshotChanged()
                }
            }, afterReplacement: { exchanges += 1 })
            if externalEdit {
                guard case .conflict = result else { Issue.record("Expected a conflict"); return }
                #expect(exchanges == 0)
                #expect(try Data(contentsOf: url) == Data("外部の版".utf8))
            } else {
                guard case let .saved(saved) = result else { Issue.record("Expected save after retry"); return }
                #expect(saved.source == "変更")
                #expect(attempts == 2 && exchanges == 1)
            }
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func metadataArrivingWhileSavingIsPreservedOnRetry() async throws {
        try await withOriginal { url, baseline in
            var checks = 0
            let tag = Data("同期".utf8)
            let result = try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                checks += 1
                if checks == 1 { try Self.setFinderTags(tag, at: url) }
            }, afterReplacement: {})
            guard case let .saved(saved) = result else { Issue.record("Expected a verified save"); return }
            #expect(checks == 2)
            #expect(saved.source == "変更")
            #expect(try Self.finderTags(at: url, count: tag.count) == tag)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func repeatedMetadataChangesStopBeforeExchangeAndKeepTheOriginal() async throws {
        try await withOriginal { url, baseline in
            var checks = 0
            #expect(throws: OriginalFileWriter.SaveError.unsupportedMetadata(.changing)) {
                try OriginalFileWriter.save(source: "変更", baseline: baseline, at: url, beforeFinalCheck: {
                    checks += 1
                    try Self.setFinderTags(Data("同期中\(checks)".utf8), at: url)
                }, afterReplacement: { Issue.record("Unexpected exchange") })
            }
            let bytes = try Data(contentsOf: url)
            let names = try Self.names(nextTo: url)
            #expect(checks == 2)
            #expect(bytes == baseline.originalBytes)
            #expect(names == [url.lastPathComponent])
        }
    }

    @Test func concurrentSavesFromTheSameBaselineKeepTheFirstPublishedEdit() async throws {
        try await withOriginal { url, baseline in
            async let a = OriginalFileWriter.save(source: "Aの編集", baseline: baseline, at: url)
            async let b = OriginalFileWriter.save(source: "Bの編集", baseline: baseline, at: url)
            let results = try await [a, b]
            let saved = results.compactMap { outcome -> SelectedTextFile? in
                if case let .saved(file) = outcome { return file }
                return nil
            }
            #expect(saved.count == 1)
            #expect(results.count { if case .conflict = $0 { true } else { false } } == 1)
            #expect(try Data(contentsOf: url) == saved.first?.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func verifiesPublishedBytesWhenSyncAddsALinkAfterExchange() async throws {
        try await withOriginal { url, baseline in
            let synced = url.deletingLastPathComponent().appending(path: "同期先.md")
            let outcome = try OriginalFileWriter.save(source: "更新", baseline: baseline, at: url,
                                                      beforeFinalCheck: {}, afterReplacement: {
                try FileManager.default.linkItem(at: url, to: synced)
            })
            guard case let .saved(saved) = outcome else { Issue.record("Expected verified publication"); return }
            #expect(saved.source == "更新")
            #expect(try Data(contentsOf: synced) == saved.originalBytes)
            #expect(Set(try Self.names(nextTo: url)) == Set([url.lastPathComponent, synced.lastPathComponent]))
        }
    }

    @Test func savesAtTenMiBAndReusesTheCheckedBaselineWithoutAllowingOversizedWrites() async throws {
        try await withOriginal { url, baseline in
            let mark = Data([0xEF, 0xBB, 0xBF])
            let source = String(repeating: "a", count: 10 * 1024 * 1024 - mark.count)
            let expected = mark + Data(source.utf8)

            let outcome = try await OriginalFileWriter.save(source: source, baseline: baseline, at: url)
            guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save at 10 MiB"); return }
            #expect(saved.originalBytes == expected)
            #expect(saved.format.encoding == .utf8BOM)

            await #expect(throws: SelectedTextCopyWriter.WriteError.tooLarge) {
                try await OriginalFileWriter.save(source: source + "!", baseline: saved, at: url)
            }
            let reopened = try await SelectedTextFile.read(from: url)
            #expect(reopened.originalBytes == expected)
            #expect(reopened.version == saved.version)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])

            let second = try await OriginalFileWriter.save(source: "次の版\r\n", baseline: saved, at: url)
            guard case let .saved(next) = second else {
                Issue.record("Expected to replace the 10 MiB baseline cleanly")
                return
            }
            #expect(next.originalBytes == mark + Data("次の版\r\n".utf8))
            #expect(try Data(contentsOf: url) == next.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func changeTimeDriftRequiresTheSameIdentityModificationTimeAndBytes(externalEdit: Bool) async throws {
        try await withOriginal { url, baseline in
            var initial = stat()
            try #require(lstat(url.path, &initial) == 0)
            var expectedBytes = baseline.originalBytes
            if externalEdit {
                expectedBytes[expectedBytes.count - 1] ^= 1
                try expectedBytes.write(to: url)
                let times = [initial.st_atimespec, initial.st_mtimespec]
                try #require(utimensat(AT_FDCWD, url.path, times, 0) == 0)
            }
            // Mirror the metadata-only stat change observed after Drive synchronizes.
            try #require(chmod(url.path, 0o600) == 0)
            var changed = stat()
            try #require(lstat(url.path, &changed) == 0)
            try #require(SelectedTextFile.Version(changed) != baseline.version)
            let outcome = try await OriginalFileWriter.save(source: "続けて保存", baseline: baseline, at: url)
            if externalEdit {
                guard case .conflict = outcome else { Issue.record("Same-size external edit was not protected"); return }
                #expect(try Data(contentsOf: url) == expectedBytes)
            } else {
                guard case .saved(let file) = outcome else { Issue.record("Metadata-only drift blocked saving"); return }
                #expect(file.source == "続けて保存")
                var final = stat()
                try #require(lstat(url.path, &final) == 0)
                #expect(final.st_mode & 0o777 == 0o600)
            }
        }
    }

    @Test func rejectsDiskChangesBeforeCommitAndDoesNotLeaveStage() async throws {
        try await withOriginal { url, baseline in
            let external = Data("別の原稿\r\n".utf8)
            try external.write(to: url)
            let result = try await OriginalFileWriter.save(source: "上書きしない", baseline: baseline, at: url)
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            #expect(try Data(contentsOf: url) == external)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func doesNotReplaceASecondNameForTheSameInode() async throws {
        try await withOriginal { url, _ in
            let alias = url.deletingLastPathComponent().appendingPathComponent("alias.md")
            try FileManager.default.linkItem(at: url, to: alias)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try await OriginalFileWriter.save(source: "更新", baseline: baseline, at: url)
            guard case let .saved(saved) = result else { Issue.record("Expected save"); return }
            #expect(try Data(contentsOf: url) == saved.originalBytes)
            #expect(try Data(contentsOf: alias) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url).count == 2)
        }
    }

    @Test func folderSnapshotCannotSaveThroughAnotherParentEvenWithTheSameFileVersion() async throws {
        try await withOriginal { url, _ in
            let folder = url.deletingLastPathComponent()
            let other = folder.appending(path: "other", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
            let alias = other.appending(path: url.lastPathComponent)
            try FileManager.default.linkItem(at: url, to: alias)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let entry = try #require(catalog.entries.first)
            let baseline = try await catalog.readEntry(entry.id, from: folder)
            let aliasSnapshot = try await SelectedTextFile.read(from: alias)
            try #require(aliasSnapshot.version == baseline.version)

            let outcome = try await OriginalFileWriter.save(source: baseline.source, baseline: baseline, at: alias)
            guard case .conflict = outcome else {
                Issue.record("A folder selection must not bind the same inode through another parent.")
                return
            }
            #expect(try Data(contentsOf: alias) == baseline.originalBytes)
        }
    }

    @Test func identicalBytesStillCheckTheOriginalAndDoNotReplaceIt() async throws {
        try await withOriginal { url, baseline in
            let result = try await OriginalFileWriter.save(source: baseline.source, baseline: baseline, at: url)
            guard case .unchanged = result else { Issue.record("Expected unchanged without a replacement"); return }
            let current = try await SelectedTextFile.read(from: url)
            #expect(current.version == baseline.version)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func changesDuringStagingAreNotPublishedOver() async throws {
        try await withOriginal { url, baseline in
            let external = Data("別の編集\r\n".utf8)
            let result = try OriginalFileWriter.save(source: "保存しない", baseline: baseline, at: url, beforeFinalCheck: {
                // Deterministic second edit while a save is preparing, before its final check.
                try external.write(to: url)
            }, afterReplacement: {
                Issue.record("The final check must reject this save")
            })
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            #expect(try Data(contentsOf: url) == external)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func changedWhileReadingBeforeExchangeIsAConflictWithoutPostReplacementSync() async throws {
        try await withOriginal { url, baseline in
            let result = try OriginalFileWriter.save(source: "保存しない", baseline: baseline, at: url, beforeFinalCheck: {
                throw SelectedTextFile.ReadError.changedWhileReading
            }, afterReplacement: {
                Issue.record("A pre-exchange conflict must not replace the original")
            }, syncAfterReplacement: { _ in
                Issue.record("Post-replacement sync must not run before exchange")
            })
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    enum PostReplacementFailure: CaseIterable {
        case displacedDirectorySync, parentSync, observation, cancellation
    }

    @Test(arguments: PostReplacementFailure.allCases)
    func bothDirectoriesAreSyncedInOrderAndTheDisplacedVersionIsRetained(_ failure: PostReplacementFailure) async throws {
        try await withOriginal { url, baseline in
            // Cancel only the save's task, not the test running the fixture.
            let save = Task {
                let source = "確定稿\r\n"
                let proposed = Data(("\u{FEFF}" + source).utf8)
                var synced: [SelectedTextFile.Version] = []
                var observedExchange = false
                let result = try OriginalFileWriter.save(source: source, baseline: baseline, at: url, beforeFinalCheck: {},
                    afterReplacement: {
                        #expect(try Data(contentsOf: url) == proposed)
                        observedExchange = true
                        if failure == .observation { throw SelectedTextFile.ReadError.changedWhileReading }
                        if failure == .cancellation { withUnsafeCurrentTask { $0?.cancel() } }
                    }, syncAfterReplacement: { fd in
                        #expect(observedExchange)
                        #expect(Task.isCancelled == (failure == .cancellation))
                        var info = stat()
                        try #require(fstat(fd, &info) == 0)
                        #expect(info.st_mode & S_IFMT == S_IFDIR)
                        synced.append(.init(info))
                        switch (failure, synced.count) {
                        case (.displacedDirectorySync, 1), (.parentSync, 2):
                            throw OriginalFileWriter.SaveError.accessDenied
                        default:
                            #expect(Darwin.fsync(fd) == 0)
                        }
                    })
                guard case let .unverifiedAfterReplacement(retainedDirectory) = result else {
                    Issue.record("Expected an unverified replacement"); return
                }
                try #require(synced.count == 2)
                let parent = url.deletingLastPathComponent()
                #expect(synced[0].identifiesSameObject(as: try Self.directoryVersion(at: retainedDirectory)))
                #expect(synced[1].identifiesSameObject(as: try Self.directoryVersion(at: parent)))
                #expect(try Data(contentsOf: url) == proposed)
                #expect(try Data(contentsOf: retainedDirectory.appendingPathComponent("contents")) == baseline.originalBytes)
                let attributes = try FileManager.default.attributesOfItem(atPath: retainedDirectory.path)
                #expect(attributes[.posixPermissions] as? Int == 0o700)
            }
            try await save.value
        }
    }

    @Test func aDifferentObservedModificationDateAfterExchangeIsNotConfirmed() async throws {
        try await withOriginal { url, baseline in
            let result = try OriginalFileWriter.save(source: "確定稿\n", baseline: baseline, at: url, beforeFinalCheck: {}, afterReplacement: {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                                      ofItemAtPath: url.path)
            })
            guard case let .unverifiedAfterReplacement(retainedDirectory) = result else {
                Issue.record("An unverified version must not become the new baseline"); return
            }
            #expect(try Data(contentsOf: retainedDirectory.appendingPathComponent("contents")) == baseline.originalBytes)
        }
    }

    @Test(arguments: [false, true])
    func initialSavePreflightRestoresThreadPolicyEvenOnFailure(fails: Bool) throws {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let original = getiopolicy_np(type, scope)
        try #require(original >= 0)
        try #require(setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_ON) == 0)
        defer { #expect(setiopolicy_np(type, scope, original) == 0) }
        let run = {
            try OriginalFileWriter.withNonMaterializingPreflight {
                #expect(getiopolicy_np(type, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                if fails { throw CancellationError() }
                return "preflight"
            }
        }
        if fails {
            #expect(throws: CancellationError.self) { _ = try run() }
        } else {
            #expect(try run() == "preflight")
        }
        #expect(getiopolicy_np(type, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_ON)
    }

    @Test(arguments: [EACCES, EPERM])
    func initialPermissionErrnosDistinguishParentAndSelectedLeaf(_ code: Int32) {
        #expect(OriginalFileWriter.initialParentAccessError(code) == .parentAccessDenied)
        #expect(OriginalFileWriter.initialSelectionAccessError(code) == .selectionAccessDenied)
    }

    @Test func initialMaterializationErrnoIsNotPermissionDenial() {
        #expect(OriginalFileWriter.initialParentAccessError(EDEADLK) == .materializationUnavailable)
        #expect(OriginalFileWriter.initialSelectionAccessError(EDEADLK) == .materializationUnavailable)
    }

    @Test(arguments: [ENOENT, ELOOP, ENOTDIR, ENAMETOOLONG, EINTR, EIO, ENOSPC, EROFS])
    func otherInitialErrnosDoNotImplyPermissionDenial(_ code: Int32) {
        #expect(OriginalFileWriter.initialParentAccessError(code) == nil)
        #expect(OriginalFileWriter.initialSelectionAccessError(code) == nil)
    }

    enum InitialAccessCheck: CaseIterable {
        case parentOpen, originalStat, originalOpen
    }

    @Test(arguments: InitialAccessCheck.allCases)
    func initialPermissionDenialIdentifiesTheDeniedAccessAndDoesNotReachStaging(_ check: InitialAccessCheck) async throws {
        try await withOriginal { url, baseline in
            let parentPath = url.deletingLastPathComponent().path
            let (path, restricted, restored): (String, mode_t, mode_t) = switch check {
            case .parentOpen: (parentPath, 0o300, 0o700) // No directory read.
            case .originalStat: (parentPath, 0o400, 0o700) // Open is allowed; lookup is not.
            case .originalOpen: (url.path, 0o000, 0o640) // Lookup is allowed; file read is not.
            }
            let expected: OriginalFileWriter.SaveError = check == .parentOpen ? .parentAccessDenied : .selectionAccessDenied
            do {
                try #require(chmod(path, restricted) == 0)
                defer { #expect(chmod(path, restored) == 0) }
                #expect(throws: expected) {
                    try OriginalFileWriter.save(source: "書き込まない", baseline: baseline, at: url,
                                                beforeFinalCheck: { Issue.record("Unexpected staging") },
                                                afterReplacement: { Issue.record("Unexpected exchange") })
                }
            }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func permissionDenialReopeningParentAfterStagingKeepsTheOrdinaryError() async throws {
        try await withOriginal { url, baseline in
            let parentPath = url.deletingLastPathComponent().path
            do {
                defer { #expect(chmod(parentPath, 0o700) == 0) }
                #expect(throws: SelectedTextCopyWriter.WriteError.accessDenied) {
                    try OriginalFileWriter.save(source: "書き込まない", baseline: baseline, at: url, beforeFinalCheck: {
                        // Break only the later open for reading; keep the stage removable via the already open fd.
                        try #require(chmod(parentPath, 0o300) == 0)
                    }, afterReplacement: { Issue.record("Unexpected exchange") })
                }
            }
            let finalBytes = try Data(contentsOf: url)
            let finalNames = try Self.names(nextTo: url)
            #expect(finalBytes == baseline.originalBytes)
            #expect(finalNames == [url.lastPathComponent])
        }
    }

    @Test func readOnlyOriginalFailsWithoutTryingToReplaceIt() async throws {
        try await withOriginal { url, _ in
            try FileManager.default.setAttributes([.posixPermissions: 0o440], ofItemAtPath: url.path)
            let baseline = try await SelectedTextFile.read(from: url)
            await #expect(throws: OriginalFileWriter.SaveError.accessDenied) {
                try await OriginalFileWriter.save(source: "編集内容", baseline: baseline, at: url)
            }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func cancelsAfterStagingWithoutChangingTheOriginal() async throws {
        try await withOriginal { url, baseline in
            let save = Task {
                try OriginalFileWriter.save(source: "取消する編集", baseline: baseline, at: url, beforeFinalCheck: {
                    withUnsafeCurrentTask { $0?.cancel() }
                }, afterReplacement: {
                    Issue.record("Cancelled save must not replace the original")
                })
            }
            await #expect(throws: CancellationError.self) { try await save.value }
            let current = try await SelectedTextFile.read(from: url)
            #expect(current.version == baseline.version)
            #expect(current.originalBytes == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true])
    func preservesOrderedACLEntriesOnSuccessiveOriginalSaves(parentHasACL: Bool) async throws {
        try await withOriginal { url, _ in
            if parentHasACL {
                try Self.setACL(["deny:writeextattr"], at: url.deletingLastPathComponent())
            }
            try Self.setACL(["deny:execute", "allow:readattr"], at: url)
            let originalACL = try Self.observedACL(at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let first = try await OriginalFileWriter.save(source: "変更後\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = first else { Issue.record("Expected a verified save"); return }
            #expect(try Self.observedACL(at: url) == originalACL)
            let second = try await OriginalFileWriter.save(source: "追記\r\n", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("Expected a verified second save"); return }
            #expect(try Self.observedACL(at: url) == originalACL)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}追記\r\n".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: ["write", "delete"])
    func aRestrictiveACLDoesNotPermitReplacement(permission: String) async throws {
        try await withOriginal { url, _ in
            try Self.setACL(["deny:\(permission)"], at: url)
            // The deny-delete fixture must not block its own test teardown.
            defer { try? Self.setACL(["allow:readattr"], at: url) }
            let originalACL = try Self.observedACL(at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let expected: OriginalFileWriter.SaveError = permission == "write" ? .accessDenied : .unsupportedMetadata(.acl)
            #expect(throws: expected) {
                try OriginalFileWriter.save(source: "保存不可", baseline: baseline, at: url,
                                            beforeFinalCheck: { Issue.record("Unexpected staging") },
                                            afterReplacement: { Issue.record("Unexpected exchange") })
            }
            #expect(try Self.observedACL(at: url) == originalACL)
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func aDirectoryInheritingACLIsRejectedBeforeCreatingAStageDirectory() async throws {
        try await withOriginal { url, baseline in
            let parent = url.deletingLastPathComponent()
            try Self.setACL(["deny,directory_inherit:writeextattr"], at: parent)
            defer { try? Self.setACL(["deny:writeextattr"], at: parent) }
            let fd = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            try #require(fd >= 0)
            defer { _ = close(fd) }
            // A direct file create does not inherit the directory-only rule.
            _ = try SelectedTextCopyWriter.trustedParentInfo(fd)
            #expect(throws: SelectedTextCopyWriter.WriteError.accessDenied) {
                try SelectedTextCopyWriter.trustedParentInfo(fd, createsPrivateDirectory: true)
            }
            await #expect(throws: SelectedTextCopyWriter.WriteError.accessDenied) {
                try await OriginalFileWriter.save(source: "保存不可", baseline: baseline, at: url)
            }
            #expect(try Data(contentsOf: url) == baseline.originalBytes)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [false, true]) func anACLChangeAfterExchangeKeepsTheDisplacedFile(changeDisplaced: Bool) async throws {
        try await withOriginal { url, _ in
            try Self.setACL(["allow:readattr"], at: url)
            let originalACL = try Self.observedACL(at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try OriginalFileWriter.save(source: "保存案", baseline: baseline, at: url,
                                                     beforeFinalCheck: {}, afterReplacement: {
                let changedURL = if changeDisplaced {
                    try Self.stagedOriginal(nextTo: url)
                } else {
                    url
                }
                try Self.setACL(["deny:execute"], at: changedURL)
            })
            guard case let .unverifiedAfterReplacement(retainedDirectory) = result else {
                Issue.record("Expected the changed ACL to make the save unverified"); return
            }
            let displaced = retainedDirectory.appendingPathComponent("contents")
            #expect(try Data(contentsOf: displaced) == baseline.originalBytes)
            #expect(try Self.observedACL(at: changeDisplaced ? url : displaced) == originalACL)
            #expect(try Self.observedACL(at: changeDisplaced ? displaced : url) != originalACL)
        }
    }

    @Test func preservesFinderTagsOnSuccessiveOriginalSaves() async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["確認用\n6", "草稿\n2"],
                                                          format: .binary, options: 0)
            try Self.setFinderTags(tags, at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let first = try await OriginalFileWriter.save(source: "変更後\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = first else { Issue.record("Expected a verified save"); return }
            #expect(try Self.finderTags(at: url, count: tags.count) == tags)
            let second = try await OriginalFileWriter.save(source: "追記\r\n", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("Expected a verified second save"); return }
            #expect(try Self.finderTags(at: url, count: tags.count) == tags)
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}追記\r\n".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func aTagChangeAfterExchangeDoesNotConfirmSaveOrDiscardTheDisplacedFile() async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["変更前\n6"], format: .binary, options: 0)
            let updated = try PropertyListSerialization.data(fromPropertyList: ["変更後\n6"], format: .binary, options: 0)
            try Self.setFinderTags(tags, at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try OriginalFileWriter.save(source: "保存案", baseline: baseline, at: url,
                                                     beforeFinalCheck: {}, afterReplacement: {
                try Self.setFinderTags(updated, at: url)
            })
            guard case let .unverifiedAfterReplacement(retainedDirectory) = result else {
                Issue.record("Expected the changed replacement to remain unconfirmed"); return
            }
            let displaced = retainedDirectory.appendingPathComponent("contents")
            #expect(try Self.finderTags(at: url, count: updated.count) == updated)
            #expect(try Self.finderTags(at: displaced, count: tags.count) == tags)
            #expect(try Data(contentsOf: displaced) == baseline.originalBytes)
        }
    }

    @Test(arguments: [false, true])
    func preservesFinderLabelWithOrWithoutTags(onTaggedFile: Bool) async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["確認用\n6"], format: .binary, options: 0)
            if onTaggedFile { try Self.setFinderTags(tags, at: url) }
            var finderInfo = Data(count: 32)
            finderInfo[9] = 12 // FileInfo.finderFlags: legacy Finder color label (big-endian).
            try Self.setFinderInfo(finderInfo, at: url)
            let baseline = try await SelectedTextFile.read(from: url)

            let first = try await OriginalFileWriter.save(source: "追記一\r\n", baseline: baseline, at: url)
            guard case let .saved(saved) = first else { Issue.record("Expected a verified first save"); return }
            #expect(try Self.finderInfo(at: url) == finderInfo)
            let second = try await OriginalFileWriter.save(source: "追記二\r\n", baseline: saved, at: url)
            guard case .saved = second else { Issue.record("Expected a verified second save"); return }
            #expect(try Self.finderInfo(at: url) == finderInfo)
            if onTaggedFile { #expect(try Self.finderTags(at: url, count: tags.count) == tags) }
            #expect(try Data(contentsOf: url) == Data("\u{FEFF}追記二\r\n".utf8))
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test(arguments: [0, 8, 9, 24])
    func preservesClonedFinderInfoThatAlsoContainsNonLabelBits(byte: Int) async throws {
        try await withOriginal { url, _ in
            let tags = try PropertyListSerialization.data(fromPropertyList: ["確認用\n6"], format: .binary, options: 0)
            try Self.setFinderTags(tags, at: url)
            var finderInfo = Data(count: 32)
            finderInfo[9] = 12
            finderInfo[byte] |= 1 // Outside the color bits: type, other flags, or extended flags.
            try Self.setFinderInfo(finderInfo, at: url)
            let baseline = try await SelectedTextFile.read(from: url)

            let result = try await OriginalFileWriter.save(source: "保存した原稿", baseline: baseline, at: url)
            guard case let .saved(saved) = result else { Issue.record("Expected save"); return }
            #expect(saved.source == "保存した原稿")
            #expect(try Self.finderTags(at: url, count: tags.count) == tags)
            #expect(try Self.finderInfo(at: url) == finderInfo)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func aLabelChangeAfterExchangeRetainsTheDisplacedFile() async throws {
        try await withOriginal { url, _ in
            var finderInfo = Data(count: 32)
            finderInfo[9] = 12
            var changed = finderInfo
            changed[9] = 4
            try Self.setFinderInfo(finderInfo, at: url)
            let baseline = try await SelectedTextFile.read(from: url)
            let result = try OriginalFileWriter.save(source: "保存案", baseline: baseline, at: url,
                                                     beforeFinalCheck: {}, afterReplacement: {
                try Self.setFinderInfo(changed, at: url)
            })
            guard case let .unverifiedAfterReplacement(retainedDirectory) = result else {
                Issue.record("Expected the changed label to make the save unverified"); return
            }
            let displaced = retainedDirectory.appendingPathComponent("contents")
            #expect(try Self.finderInfo(at: url) == changed)
            #expect(try Self.finderInfo(at: displaced) == finderInfo)
            #expect(try Data(contentsOf: displaced) == baseline.originalBytes)
        }
    }

    @Test func acceptsLocalDocumentStampsWhileKeepingQuarantineFlagsAndDownloadEvents() {
        let first = Data("0086;65000001;Hazakura;".utf8)
        let later = Data("0086;65000002;Hazakura;".utf8)
        #expect(OriginalFileWriter.canInheritQuarantine(from: nil, onNewFile: later))
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: later))
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: first))
        #expect(!OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: nil))
        for other in ["0086;65000002;Hazakura;event", "0086;notatime;Hazakura;"] {
            #expect(!OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: Data(other.utf8)))
        }
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: Data("0086;65000000;Other;".utf8)))
        // macOS makes its own quarantine record on the receiving machine.
        #expect(OriginalFileWriter.canInheritQuarantine(from: first, onNewFile: Data("0082;65000002;Hazakura;".utf8)))
        let download = Data("0086;65000001;Browser;event".utf8)
        #expect(OriginalFileWriter.canInheritQuarantine(from: nil, onNewFile: download))
        #expect(!OriginalFileWriter.canInheritQuarantine(from: download, onNewFile: later))
        #expect(!OriginalFileWriter.canInheritQuarantine(from: Data([255]), onNewFile: later))
    }

    @Test func displacedFileMayGainTheLocalQuarantineStampAtExchangeTime() {
        let stamp = Data("0082;65000001;Hazakura;".utf8)
        let other = Data("0082;65000002;Hazakura;".utf8)
        let event = Data("0082;65000001;Hazakura;download".utf8)
        #expect(OriginalFileWriter.acceptsDisplacedStamp(original: nil, observed: stamp, native: stamp))
        #expect(OriginalFileWriter.acceptsDisplacedStamp(original: nil, observed: other, native: stamp))
        #expect(!OriginalFileWriter.acceptsDisplacedStamp(original: event, observed: stamp, native: stamp))
        #expect(OriginalFileWriter.acceptsDisplacedStamp(original: other, observed: stamp, native: stamp))
        #expect(!OriginalFileWriter.acceptsDisplacedStamp(original: stamp, observed: nil, native: stamp))
        #expect(OriginalFileWriter.acceptsDisplacedStamp(original: nil, observed: event, native: event))
    }

    @Test func preservesOriginalQuarantineAcrossRepeatedSaves() async throws {
        try await withOriginal { url, _ in
            try Self.attachFixtureQuarantine(to: url)
            var baseline = try await SelectedTextFile.read(from: url)
            for text in ["長い原稿を短くする", "稿"] {
                let outcome = try await OriginalFileWriter.save(source: text, baseline: baseline, at: url)
                guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save"); return }
                #expect(saved.source == text)
                #expect(try Self.quarantine(at: url) == Self.fixtureQuarantine)
                #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
                baseline = saved
            }
        }
    }

    @Test func quarantineAddedToThePreparedStageDoesNotReachTheOriginal() async throws {
        try await withOriginal { url, baseline in
            try #require(try Self.quarantine(at: url) == nil)
            let result = try OriginalFileWriter.save(source: "保存しない", baseline: baseline, at: url,
                                                      beforeFinalCheck: {
                let stage = try Self.stagedOriginal(nextTo: url)
                // Change only the private stage after its initial metadata check.
                try Self.attachFixtureQuarantine(to: stage)
            }, afterReplacement: {
                Issue.record("A nonmatching stage must not replace the original")
            })
            guard case .conflict = result else { Issue.record("Expected a conflict"); return }
            let current = try await SelectedTextFile.read(from: url)
            #expect(current.version == baseline.version)
            #expect(current.originalBytes == baseline.originalBytes)
            #expect(try Self.quarantine(at: url) == nil)
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    @Test func syncedMetadataIsPreservedAcrossEditsFromSeparateOpenSessions() async throws {
        try await withOriginal { url, _ in
            let name = "com.example.hazakura-synthetic"
            let content = Data("残す属性".utf8)
            let status = content.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
            try #require(status == 0)
            for edit in ["Aで追記", "Bで変更", "再びAで保存"] {
                let reopened = try await SelectedTextFile.read(from: url)
                let outcome = try await OriginalFileWriter.save(source: edit, baseline: reopened, at: url)
                guard case let .saved(saved) = outcome else { Issue.record("Expected a verified save"); return }
                #expect(saved.source == edit)
            }
            var observed = Data(count: content.count)
            let count = observed.withUnsafeMutableBytes { getxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
            #expect(count == content.count)
            #expect(observed == content)
            #expect(try await SelectedTextFile.read(from: url).source == "再びAで保存")
            #expect(try Self.names(nextTo: url) == [url.lastPathComponent])
        }
    }

    private static func setACL(_ entries: [String], at url: URL) throws {
        // Built-in everyone group; independent of the local account name.
        let rules = entries.map { "group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:::\($0)\n" }.joined()
        let acl = try #require(acl_from_text("!#acl 1\n" + rules))
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        let result = acl_set_file(url.path, ACL_TYPE_EXTENDED, acl)
        try #require(result == 0)
    }

    private static func observedACL(at url: URL) throws -> String {
        let acl = try #require(acl_get_file(url.path, ACL_TYPE_EXTENDED))
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        let serialized = try #require(acl_to_text(acl, nil))
        defer { _ = acl_free(serialized) }
        return String(cString: serialized)
    }

    private static func stagedOriginal(nextTo url: URL) throws -> URL {
        let entries = try names(nextTo: url).filter { $0.hasPrefix(".hazakura-save-") }
        try #require(entries.count == 1)
        return url.deletingLastPathComponent().appendingPathComponent(entries[0], isDirectory: true)
            .appendingPathComponent("contents")
    }

    private static let finderTagsName = "com.apple.metadata:_kMDItemUserTags"
    private static let finderInfoName = "com.apple.FinderInfo"
    private static let quarantineName = "com.apple.quarantine"
    private static let fixtureQuarantine = Data("0081;65f1c300;HazakuraTest;".utf8)

    private static func attachFixtureQuarantine(to url: URL) throws {
        let status = fixtureQuarantine.withUnsafeBytes {
            setxattr(url.path, quarantineName, $0.baseAddress, $0.count, 0, XATTR_CREATE | XATTR_NOFOLLOW)
        }
        try #require(status == 0)
        try #require(try quarantine(at: url) == fixtureQuarantine)
    }

    private static func quarantine(at url: URL) throws -> Data? {
        var data = Data(count: 256)
        let (size, error) = data.withUnsafeMutableBytes {
            let size = getxattr(url.path, quarantineName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
            return (size, errno)
        }
        if size == -1, error == ENOATTR { return nil }
        try #require(size >= 0 && size <= data.count)
        return data.prefix(size)
    }

    private static func setFinderInfo(_ data: Data, at url: URL) throws {
        let status = data.withUnsafeBytes { setxattr(url.path, finderInfoName, $0.baseAddress, $0.count, 0, 0) }
        try #require(status == 0)
    }

    private static func finderInfo(at url: URL) throws -> Data {
        var data = Data(count: 32)
        let size = data.withUnsafeMutableBytes { getxattr(url.path, finderInfoName, $0.baseAddress, $0.count, 0, 0) }
        try #require(size == data.count)
        return data
    }

    private static func setFinderTags(_ data: Data, at url: URL) throws {
        let status = data.withUnsafeBytes { setxattr(url.path, finderTagsName, $0.baseAddress, $0.count, 0, 0) }
        try #require(status == 0)
    }

    private static func finderTags(at url: URL, count: Int) throws -> Data {
        var data = Data(count: count)
        let size = data.withUnsafeMutableBytes { getxattr(url.path, finderTagsName, $0.baseAddress, $0.count, 0, 0) }
        try #require(size == count)
        return data
    }

    private static func directoryVersion(at url: URL) throws -> SelectedTextFile.Version {
        var info = stat()
        try #require(lstat(url.path, &info) == 0)
        try #require(info.st_mode & S_IFMT == S_IFDIR)
        return .init(info)
    }

    private static func names(nextTo url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
    }

    private func withOriginal(_ run: (URL, SelectedTextFile) async throws -> Void) async throws {
        let resolvedPath = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
        let path = try #require(resolvedPath)
        defer { free(path) }
        let root = URL(filePath: String(cString: path), directoryHint: .isDirectory)
            .appendingPathComponent("next-original-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("original.md")
        try Data("\u{FEFF}原稿\r\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: url.path)
        try await run(url, SelectedTextFile.read(from: url))
    }
}
