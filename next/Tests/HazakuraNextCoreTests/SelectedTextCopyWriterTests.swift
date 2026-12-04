import Darwin
import Foundation
import HazakuraNextCore
import Testing

struct SelectedTextCopyWriterTests {
    private typealias WriteError = SelectedTextCopyWriter.WriteError
    private static let bom = Data([0xEF, 0xBB, 0xBF])

    @Test func firstSaveOnlyRequestsTheExactParentAfterAnAccessDenial() async throws {
        try await withFixture { folder in
            let child = folder.appending(path: "原稿 #%.md")
            let sibling = folder.deletingLastPathComponent().appending(path: "別の場所", directoryHint: .isDirectory)
            #expect(SelectedTextCopyWriter.matchesSaveParent(folder, of: child))
            #expect(!SelectedTextCopyWriter.matchesSaveParent(sibling, of: child))
            #expect(!SelectedTextCopyWriter.matchesSaveParent(folder.deletingLastPathComponent(), of: child))
            let alias = folder.appending(path: "選択したフォルダ")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
            #expect(SelectedTextCopyWriter.matchesSaveParent(alias, of: child))
            #expect(!SelectedTextCopyWriter.matchesSaveParent(folder, of: alias.appending(path: "原稿.md")))
            #expect(await SelectedTextCopyWriter.firstSaveParentNeedingAccess(for: child) == nil)
            let missing = sibling.appending(path: "原稿.md")
            #expect(await SelectedTextCopyWriter.firstSaveParentNeedingAccess(for: missing) == nil)
            if geteuid() != 0 {
                try #require(chmod(folder.path, 0) == 0)
                defer { _ = chmod(folder.path, 0o700) }
                let requested = try #require(await SelectedTextCopyWriter.firstSaveParentNeedingAccess(for: child))
                #expect(requested.path == folder.path)
            }
        }
    }

    @Test(arguments: ["", "# か\u{3099}\r\n🌸\n\t末尾\r", "本文\u{FEFF}末尾"], [false, true])
    func writesExactUTF8WithOnlyTheRequestedPrefix(_ source: String, _ preservingBOM: Bool) async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("原稿 #%.md")
            try await SelectedTextCopyWriter.write(source: source, encoding: preservingBOM ? .utf8BOM : .utf8, to: destination)

            let expected = (preservingBOM ? Self.bom : Data()) + Data(source.utf8)
            #expect(try Data(contentsOf: destination) == expected)
            let reopened = try await SelectedTextFile.read(from: destination)
            #expect(reopened.format.encoding == (preservingBOM ? .utf8BOM : .utf8))
            #expect(reopened.source.utf8.elementsEqual(source.utf8))
            let attributes = try FileManager.default.attributesOfItem(atPath: destination.path(percentEncoded: false))
            #expect(attributes[.type] as? FileAttributeType == .typeRegular)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(try entries(in: folder) == ["原稿 #%.md"])
        }
    }

    @Test func htmlWriterRequiresItsOwnExtensionWithoutChangingTextCopyRules() async throws {
        try await withFixture { folder in
            let html = "<!doctype html><meta charset=\"utf-8\"><p>桜</p>"
            for name in ["export", "export.htm", "export.html.md", "export.pdf"] {
                let rejected = folder.appendingPathComponent(name)
                await #expect(throws: WriteError.invalidLocation) {
                    try await SelectedTextCopyWriter.writeHTML(html, to: rejected)
                }
            }
            #expect(try entries(in: folder).isEmpty)

            let exported = folder.appendingPathComponent("原稿 #%.HTML")
            try await SelectedTextCopyWriter.writeHTML(html, to: exported)
            #expect(try Data(contentsOf: exported) == Data(html.utf8))
            let copy = folder.appendingPathComponent("原稿.txt")
            try await SelectedTextCopyWriter.write(source: "原稿", encoding: .utf8, to: copy)
            #expect(try Data(contentsOf: copy) == Data("原稿".utf8))
        }
    }

    @Test func refusesABOMLessCopyThatWouldLoseItsFirstCharacterOnReopen() async throws {
        try await withFixture { folder in
            let source = "\u{FEFF}本文\r\n"
            let destination = folder.appendingPathComponent("without-mark.txt")
            await #expect(throws: WriteError.ambiguousLeadingBOM) {
                try await SelectedTextCopyWriter.write(source: source, encoding: .utf8, to: destination)
            }
            #expect(try entries(in: folder).isEmpty)

            let marked = folder.appendingPathComponent("with-mark.txt")
            try await SelectedTextCopyWriter.write(source: source, encoding: .utf8BOM, to: marked)
            #expect(try Data(contentsOf: marked) == Self.bom + Data(source.utf8))
            let reopened = try await SelectedTextFile.read(from: marked)
            #expect(reopened.format.encoding == .utf8BOM)
            #expect(reopened.source.utf8.elementsEqual(source.utf8))
        }
    }

    @Test(arguments: [SelectedTextFile.Encoding.utf16LE, .utf16BE])
    func writesExactlyOneFormatMarkAndPreservesAllBodyUnits(_ encoding: SelectedTextFile.Encoding) async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("原稿.md")
            let source = "\u{FEFF}か\u{3099}\r\n🌸\t\r"
            let expected = encoding == .utf16LE
                ? Data([255, 254, 255, 254, 75, 48, 153, 48, 13, 0, 10, 0, 60, 216, 56, 223, 9, 0, 13, 0])
                : Data([254, 255, 254, 255, 48, 75, 48, 153, 0, 13, 0, 10, 216, 60, 223, 56, 0, 9, 0, 13])
            try await SelectedTextCopyWriter.write(source: source, encoding: encoding, to: destination)
            #expect(try Data(contentsOf: destination) == expected)
            let reopened = try await SelectedTextFile.read(from: destination)
            #expect(reopened.format.encoding == encoding)
            #expect(reopened.source.utf8.elementsEqual(source.utf8))
        }
    }

    @Test(arguments: [SelectedTextFile.Encoding.utf16LE, .utf16BE])
    func utf16LimitCountsTheMarkAndBothPartsOfSurrogatePairs(_ encoding: SelectedTextFile.Encoding) async throws {
        try await withFixture { folder in
            let fits = folder.appendingPathComponent("fits.txt")
            let over = folder.appendingPathComponent("over.txt")
            let invalid = folder.appendingPathComponent("invalid.txt")
            let byteLimit = SelectedTextFile.byteLimit
            let body = String(repeating: "🌸", count: (byteLimit - 4) / 4) + "a"
            try await SelectedTextCopyWriter.write(source: body, encoding: encoding, to: fits)
            #expect(try Data(contentsOf: fits).count == byteLimit)
            await #expect(throws: WriteError.tooLarge) {
                try await SelectedTextCopyWriter.write(source: body + "a", encoding: encoding, to: over)
            }
            await #expect(throws: WriteError.invalidText) {
                try await SelectedTextCopyWriter.write(source: "\u{0000}本文", encoding: encoding, to: invalid)
            }
            #expect(try entries(in: folder) == ["fits.txt"])
        }
    }

    @Test func refusesExistingFilesAndHardLinksWithoutChangingTheSource() async throws {
        try await withFixture { folder in
            let source = folder.appendingPathComponent("source.txt")
            let linked = folder.appendingPathComponent("hard-link.txt")
            let original = Data("original\r\n".utf8)
            try original.write(to: source)
            try FileManager.default.linkItem(at: source, to: linked)

            for existing in [source, linked] {
                await #expect(throws: WriteError.alreadyExists) {
                    try await SelectedTextCopyWriter.write(source: "edited", encoding: .utf8, to: existing)
                }
                #expect(try Data(contentsOf: existing) == original)
            }
            let sourceAttributes = try FileManager.default.attributesOfItem(atPath: source.path(percentEncoded: false))
            let linkAttributes = try FileManager.default.attributesOfItem(atPath: linked.path(percentEncoded: false))
            #expect(sourceAttributes[.systemFileNumber] as? Int == linkAttributes[.systemFileNumber] as? Int)
            #expect(try entries(in: folder) == ["source.txt", "hard-link.txt"])
        }
    }

    @Test func refusesLeafAndAncestorSymlinksIncludingDanglingLinks() async throws {
        try await withFixture { folder in
            let real = folder.appendingPathComponent("real", isDirectory: true)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
            let content = real.appendingPathComponent("original.txt")
            let uncreated = real.appendingPathComponent("does-not-exist.txt")
            let original = Data("unchanged".utf8)
            try original.write(to: content)
            let leaf = folder.appendingPathComponent("link.txt")
            let dangling = folder.appendingPathComponent("dangling.txt")
            let ancestor = folder.appendingPathComponent("link-dir", isDirectory: false)
            let links = [(leaf, content), (dangling, uncreated), (ancestor, real)]
            for (link, target) in links {
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
            }
            let originalLinkTargets = try links.map { link, _ in
                try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))
            }

            for existing in [leaf, dangling] {
                await #expect(throws: WriteError.alreadyExists) {
                    try await SelectedTextCopyWriter.write(source: "new", encoding: .utf8, to: existing)
                }
            }
            await #expect(throws: WriteError.invalidLocation) {
                try await SelectedTextCopyWriter.write(
                    source: "new", encoding: .utf8, to: ancestor.appendingPathComponent("new.txt")
                )
            }

            for ((link, _), originalTarget) in zip(links, originalLinkTargets) {
                #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path(percentEncoded: false))
                    == originalTarget)
            }
            #expect(try Data(contentsOf: content) == original)
            #expect(try entries(in: real) == ["original.txt"])
            #expect(try entries(in: folder) == ["dangling.txt", "link-dir", "link.txt", "real"])
        }
    }

    @Test func refusesGroupWritableParentWithoutTouchingExistingEntries() async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("copy.txt")
            let original = folder.appendingPathComponent("original.txt")
            let originalBytes = Data("untouched".utf8)
            try originalBytes.write(to: original)
            try FileManager.default.setAttributes([.posixPermissions: 0o770],
                                                  ofItemAtPath: folder.path(percentEncoded: false))

            await #expect(throws: WriteError.accessDenied) {
                try await SelectedTextCopyWriter.write(source: "edited", encoding: .utf8, to: destination)
            }
            #expect(try Data(contentsOf: original) == originalBytes)
            #expect(try entries(in: folder) == ["original.txt"])
        }
    }

    @Test(arguments: ["deny:delete", "deny:delete_child", "allow,file_inherit:read"])
    func onlyAcceptsParentACLThatCannotGrantAccessOrPreventStageCleanup(_ rule: String) async throws {
        try await withFixture { folder in
            // The Darwin well-known UUID and group ID for everyone are account-independent.
            let aclText = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:\(rule)\n"
            let acl = try #require(acl_from_text(aclText))
            defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
            let pathname = folder.path(percentEncoded: false)
            try #require(acl_set_file(pathname, ACL_TYPE_EXTENDED, acl) == 0)
            // Clear the fixture's ACL before its enclosing temporary-directory cleanup.
            let emptyACL = try #require(acl_init(0))
            defer {
                _ = acl_set_file(pathname, ACL_TYPE_EXTENDED, emptyACL)
                _ = acl_free(UnsafeMutableRawPointer(emptyACL))
            }
            let destination = folder.appendingPathComponent("copy.txt")
            if rule == "deny:delete" {
                try await SelectedTextCopyWriter.write(source: "text", encoding: .utf8, to: destination)
                #expect(try Data(contentsOf: destination) == Data("text".utf8))
                #expect(try entries(in: folder) == ["copy.txt"])
            } else {
                await #expect(throws: WriteError.accessDenied) {
                    try await SelectedTextCopyWriter.write(source: "text", encoding: .utf8, to: destination)
                }
                let remaining = try entries(in: folder)
                #expect(remaining.isEmpty)
            }
        }
    }

    @Test func concurrentWritersToTheSameDestinationCommitExactlyOneCopy() async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("collision.txt")
            let candidates = ["桜", "菊"].map { String(repeating: $0, count: 64 * 1024) }
            let winners = try await withThrowingTaskGroup(of: String?.self) { group in
                for source in candidates {
                    group.addTask {
                        do {
                            try await SelectedTextCopyWriter.write(source: source, encoding: .utf8, to: destination)
                            return source
                        } catch WriteError.alreadyExists {
                            return nil
                        }
                    }
                }
                var winners: [String] = []
                for try await result in group {
                    if let result { winners.append(result) }
                }
                return winners
            }
            try #require(winners.count == 1)
            #expect(try Data(contentsOf: destination) == Data(winners[0].utf8))
            #expect(try entries(in: folder) == ["collision.txt"])
        }
    }

    @Test func rejectsInvalidLocationsWithoutCreatingAnyEntries() async throws {
        try await withFixture { folder in
            let fixturePath = folder.absoluteString
            let invalidURLs = [
                "https://example.invalid/new.txt", "file://remote.invalid/new.txt", "file:relative.txt",
                fixturePath + "bad%00name.txt", fixturePath + "plain.txt?query", fixturePath + "plain.txt#fragment",
                fixturePath + "new-directory/", fixturePath + "./plain.txt", fixturePath + "missing/new.txt",
                fixturePath + "nested%2Fplain.txt", fixturePath + "/plain.txt",
            ]
            for string in invalidURLs {
                let url = try #require(URL(string: string))
                await #expect(throws: WriteError.invalidLocation) {
                    try await SelectedTextCopyWriter.write(source: "text", encoding: .utf8, to: url)
                }
            }
            let remaining = try entries(in: folder)
            #expect(remaining.isEmpty)
        }
    }

    @Test(arguments: ["localhost:", "localhost:999999999999999999999999", "%FF@localhost"])
    func refusesAuthorityDecorationBeforeCreatingAFile(_ authority: String) async throws {
        try await withFixture { folder in
            let destination = folder.appending(path: "原稿 #?%:@.md")
            let path = destination.path(percentEncoded: true)
            let decorated = try #require(URL(string: "file://\(authority)\(path)"))
            let source = "# 合成原稿\r\n"

            await #expect(throws: WriteError.invalidLocation) {
                try await SelectedTextCopyWriter.write(source: source, encoding: .utf8, to: decorated)
            }
            try #require(try entries(in: folder).isEmpty)

            // Punctuation in the filename is not a URL authority or a query/fragment.
            try await SelectedTextCopyWriter.write(source: source, encoding: .utf8, to: destination)
            #expect(try Data(contentsOf: destination) == Data(source.utf8))
            #expect(try entries(in: folder) == [destination.lastPathComponent])
        }
    }

    @Test(arguments: ["a\u{0}", "a\u{1}", "a\u{B}", "a\u{1B}", "a\u{7F}"])
    func rejectsUnsupportedControlCharacters(_ source: String) async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("not-text.txt")
            await #expect(throws: WriteError.invalidText) {
                try await SelectedTextCopyWriter.write(source: source, encoding: .utf8, to: destination)
            }
            let remaining = try entries(in: folder)
            #expect(remaining.isEmpty)
        }
    }

    @Test func htmlWriterEnforcesTheIllustratedDocumentBudget() async throws {
        try await withFixture { folder in
            let fits = folder.appendingPathComponent("fits.html")
            let over = folder.appendingPathComponent("over.html")
            let limit = 32 * 1024 * 1024
            let start = "<!doctype html><p>"
            let end = "</p>"
            let bodyBytes = limit - start.utf8.count - end.utf8.count
            let html = start + String(repeating: "é", count: bodyBytes / 2) + end
            try #require(html.utf8.count == limit)

            try await SelectedTextCopyWriter.writeHTML(html, to: fits)
            #expect(try Data(contentsOf: fits) == Data(html.utf8))
            await #expect(throws: WriteError.tooLarge) {
                try await SelectedTextCopyWriter.writeHTML(html + "!", to: over)
            }
            #expect(try entries(in: folder) == ["fits.html"])
        }
    }

    @Test(arguments: [false, true])
    func limitsOnDiskBytesIncludingBOM(_ preservingBOM: Bool) async throws {
        try await withFixture { folder in
            let fits = folder.appendingPathComponent("fits.txt")
            let over = folder.appendingPathComponent("over.txt")
            let limit = 10 * 1024 * 1024
            let prefix = preservingBOM ? Self.bom : Data()
            let bodyCount = limit - prefix.count
            let body = String(repeating: "界", count: bodyCount / 3) + String(repeating: "a", count: bodyCount % 3)

            try await SelectedTextCopyWriter.write(source: body, encoding: preservingBOM ? .utf8BOM : .utf8, to: fits)
            #expect(try Data(contentsOf: fits) == prefix + Data(body.utf8))
            await #expect(throws: WriteError.tooLarge) {
                try await SelectedTextCopyWriter.write(source: body + "x", encoding: preservingBOM ? .utf8BOM : .utf8, to: over)
            }
            #expect(try entries(in: folder) == ["fits.txt"])
        }
    }

    @Test func firstSaveBaselineRejectsRereadingTheSameFileUnderAReplacementParent() async throws {
        try await withFixture { folder in
            let parent = folder.appendingPathComponent("parent", isDirectory: true)
            let movedParent = folder.appendingPathComponent("moved-parent", isDirectory: true)
            let destination = parent.appendingPathComponent("原稿.md")
            let files = FileManager.default
            try files.createDirectory(at: parent, withIntermediateDirectories: false)
            var tabs = ScratchTabs(source: "")
            let newID = tabs.newTab()
            let id = try #require(newID)
            tabs.applyCommittedSource("初回保存\n", to: id)
            let attempt = try #require(tabs.prepareFirstSave(for: id))

            let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: destination)
            guard case let .saved(saved) = receipt.outcome else {
                Issue.record("Expected a verified first save")
                return
            }
            #expect(saved.hasObservedParent)
            let latest = try await SelectedTextFile.readLatest(from: destination, matching: saved)
            #expect(latest.version == saved.version)

            // Keep the original file object and selected pathname while replacing only the parent.
            try files.moveItem(at: parent, to: movedParent)
            try files.createDirectory(at: parent, withIntermediateDirectories: false)
            try files.moveItem(at: movedParent.appendingPathComponent(destination.lastPathComponent), to: destination)
            let relocated = try await SelectedTextFile.read(from: destination)
            try #require(relocated.version.identifiesSameObject(as: saved.version))
            #expect(relocated.originalBytes == saved.originalBytes)
            await #expect(throws: SelectedTextFile.ReadError.changedWhileReading) {
                try await SelectedTextFile.readLatest(from: destination, matching: saved)
            }
        }
    }

    @Test func firstSaveVerifiesThePublishedTenMiBManuscript() async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("原稿.md")
            let limit = 10 * 1024 * 1024
            let paragraph = String(repeating: "長い原稿です。", count: 12) + "\r\n"
            let paragraphBytes = paragraph.utf8.count
            let source = String(repeating: paragraph, count: limit / paragraphBytes)
                + String(repeating: "a", count: limit % paragraphBytes)
            try #require(source.utf8.count == limit)
            var tabs = ScratchTabs(source: "")
            let newID = tabs.newTab()
            let id = try #require(newID)
            tabs.applyCommittedSource(source, to: id)
            let attempt = try #require(tabs.prepareFirstSave(for: id))

            let receipt = try await SelectedTextCopyWriter.writeFirstSave(attempt, to: destination)
            guard case let .saved(saved) = receipt.outcome else {
                Issue.record("Expected a verified first save at 10 MiB")
                return
            }
            #expect(saved.originalBytes == Data(source.utf8))
            #expect(saved.format.lineEndings == .crlf)
            #expect(try Data(contentsOf: destination) == saved.originalBytes)
            #expect(try entries(in: folder) == [destination.lastPathComponent])
        }
    }

    @Test func firstSaveParentSyncFailureLeavesTheNewFileWithoutRebindingTheOriginal() async throws {
        try await withFixture { folder in
            let original = folder.appendingPathComponent("original.md")
            let destination = folder.appendingPathComponent("new.md")
            let originalBytes = Data("既存原稿\r\n".utf8)
            let newSource = "編集後の本文\r\n"
            let expected = Data(newSource.utf8)
            try originalBytes.write(to: original)
            let baseline = try await SelectedTextFile.read(from: original)
            var tabs = ScratchTabs(source: "")
            let editableID = tabs.openEditable(baseline)
            let id = try #require(editableID)
            tabs.applyCommittedSource(newSource, to: id)
            let attempt = try #require(tabs.prepareFirstSave(for: id, replacingBinding: true))
            var syncCount = 0

            let receipt = try SelectedTextCopyWriter.writeFirstSave(
                attempt, to: destination, afterPublication: {}, syncPublishedParent: { parent in
                syncCount += 1
                var published = stat()
                #expect(fstatat(parent, destination.lastPathComponent, &published, AT_SYMLINK_NOFOLLOW) == 0)
                #expect(try Data(contentsOf: destination) == expected)
                throw WriteError.accessDenied
            })

            #expect(syncCount == 1)
            #expect(receipt.attemptID == attempt.id)
            #expect(receipt.destination == destination)
            guard case .unverifiedAfterPublication = receipt.outcome else {
                Issue.record("Expected a failed directory sync to leave the publication unverified")
                return
            }
            let recorded = tabs.recordFirstSave(attempt, receipt: receipt)
            #expect(recorded == false)
            #expect(tabs.selectedTab?.originalSaveBaseline?.version == baseline.version)
            #expect(tabs.selectedTabIsDirty)
            #expect(tabs.recoveryDraft(for: id) == attempt.draft)
            #expect(try Data(contentsOf: original) == originalBytes)
            #expect(try Data(contentsOf: destination) == expected)
            #expect(try entries(in: folder) == [original.lastPathComponent, destination.lastPathComponent])
        }
    }

    @Test func firstSaveSyncUsesThePinnedParentEvenWhenThePostPublicationHookThrows() async throws {
        try await withFixture { folder in
            let parent = folder.appendingPathComponent("parent", isDirectory: true)
            let moved = folder.appendingPathComponent("moved", isDirectory: true)
            let destination = parent.appendingPathComponent("draft.md")
            let movedFile = moved.appendingPathComponent(destination.lastPathComponent)
            let files = FileManager.default
            try files.createDirectory(at: parent, withIntermediateDirectories: false)
            var chosen = stat()
            try #require(lstat(parent.path(percentEncoded: false), &chosen) == 0)
            let attempt = try firstSaveAttempt(source: "公開済み\n")
            var syncCount = 0

            let receipt = try SelectedTextCopyWriter.writeFirstSave(attempt, to: destination, afterPublication: {
                try files.moveItem(at: parent, to: moved)
                try files.createDirectory(at: parent, withIntermediateDirectories: false)
                throw WriteError.accessDenied
            }, syncPublishedParent: { parentFD in
                syncCount += 1
                var pinned = stat()
                try #require(fstat(parentFD, &pinned) == 0)
                #expect(pinned.st_dev == chosen.st_dev)
                #expect(pinned.st_ino == chosen.st_ino)
                var published = stat()
                #expect(fstatat(parentFD, destination.lastPathComponent, &published, AT_SYMLINK_NOFOLLOW) == 0)
            })

            #expect(syncCount == 1)
            guard case .unverifiedAfterPublication = receipt.outcome else {
                Issue.record("Expected a post-publication hook failure to leave the publication unverified")
                return
            }
            #expect(try Data(contentsOf: movedFile) == Data(attempt.source.utf8))
            #expect(try entries(in: moved) == [destination.lastPathComponent])
            #expect(try entries(in: parent).isEmpty)
        }
    }

    @Test func firstSaveCancellationAfterPublicationDoesNotSkipParentSync() async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("cancelled.md")
            let attempt = try firstSaveAttempt(source: "公開済み\n")
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    var syncCount = 0
                    let receipt = try SelectedTextCopyWriter.writeFirstSave(attempt, to: destination, afterPublication: {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }, syncPublishedParent: { _ in
                        syncCount += 1
                        #expect(Task.isCancelled)
                    })
                    #expect(syncCount == 1)
                    guard case .unverifiedAfterPublication = receipt.outcome else {
                        Issue.record("Expected cancellation after publication to leave the publication unverified")
                        return
                    }
                }
                try await group.waitForAll()
            }
            #expect(try Data(contentsOf: destination) == Data(attempt.source.utf8))
            #expect(try entries(in: folder) == [destination.lastPathComponent])
        }
    }

    @Test func firstSaveDoesNotSyncOrClobberAnOccupiedDestination() async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("existing.md")
            let original = Data("既存原稿\r\n".utf8)
            try original.write(to: destination)
            let baseline = try await SelectedTextFile.read(from: destination)
            let attempt = try firstSaveAttempt(source: "上書きしない\n")

            #expect(throws: WriteError.alreadyExists) {
                try SelectedTextCopyWriter.writeFirstSave(attempt, to: destination, afterPublication: {
                    Issue.record("Unexpected publication over an existing file")
                }, syncPublishedParent: { _ in
                    Issue.record("Unexpected sync without publication")
                })
            }
            let reopened = try await SelectedTextFile.read(from: destination)
            #expect(reopened.version == baseline.version)
            #expect(reopened.originalBytes == original)
            #expect(try entries(in: folder) == [destination.lastPathComponent])
        }
    }

    @Test func preCancelledWriteDoesNotCreateADestinationOrStage() async throws {
        try await withFixture { folder in
            let destination = folder.appendingPathComponent("cancelled.txt")
            await #expect(throws: CancellationError.self) {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.cancelAll()
                    group.addTask {
                        try await SelectedTextCopyWriter.write(source: "text", encoding: .utf8, to: destination)
                    }
                    try await group.waitForAll()
                }
            }
            let remaining = try entries(in: folder)
            #expect(remaining.isEmpty)
        }
    }

    private func firstSaveAttempt(source: String) throws -> ScratchTabs.FirstSaveAttempt {
        var tabs = ScratchTabs(source: "")
        let id = try #require(tabs.selectedID)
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
        let folder = root.appendingPathComponent("hazakura-copy-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await test(folder)
    }
}
