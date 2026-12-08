import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct SelectedFolderCatalogTests {
    @Test func visibleFolderRefreshSkipsUnchangedDirectoryAndFindsNewNames() async throws {
        try await withFixture { folder in
            let catalog = try await SelectedFolderCatalog.read(from: folder, includingSubfolders: true)
            #expect(try await catalog.refreshIfDirectoryChanged(from: folder) == nil)
            try Data().write(to: folder.appending(path: "new.md"))
            let changed = try #require(try await catalog.refreshIfDirectoryChanged(from: folder))
            #expect(changed.names == ["new.md"])
            #expect(try await changed.refreshIfDirectoryChanged(from: folder) == nil)
        }
    }

    @Test func listsImmediateRegularNamesInDeterministicOrder() async throws {
        try await withFixture { folder in
            let selected = folder.appending(path: "原稿", directoryHint: .isDirectory)
            let nested = selected.appending(path: "subfolder.md", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data().write(to: nested.appending(path: "nested.md"))
            for leaf in ["z.TxT", "A.MD", "原稿.MarkDown", "a.txt", ".private.md", "other.rtf", "fake.md.exe", "no-extension"] {
                try Data().write(to: selected.appending(path: leaf))
            }
            let hidden = selected.appending(path: "finder-hidden.txt")
            try Data().write(to: hidden)
            try #require(hidden.withUnsafeFileSystemRepresentation { chflags($0!, UInt32(UF_HIDDEN)) } == 0)
            let fifo = selected.appending(path: "pipe.txt")
            try #require(fifo.withUnsafeFileSystemRepresentation { mkfifo($0!, 0o600) } == 0)

            let first = try await SelectedFolderCatalog.read(from: selected)
            let second = try await SelectedFolderCatalog.read(from: selected)
            #expect(first.folderName == "原稿")
            #expect(first.names == ["A.MD", "a.txt", "fake.md.exe", "no-extension", "other.rtf", "z.TxT", "原稿.MarkDown"])
            #expect(first.names == second.names)
        }
    }

    @Test func listsGenericFileNamesButChecksContentsOnlyWhenChosen() async throws {
        try await withFixture { folder in
            let text = ["Makefile", "app.swift", "config.json", "events.log", "rows.csv", "text.unknown"]
            let bytes = Data("value=桜\r\nnext\n".utf8)
            for name in text { try bytes.write(to: folder.appending(path: name)) }
            let rejected: [(String, Data, SelectedTextFile.ReadError)] = [
                ("binary.md", Data([0x41, 0x00, 0x42]), .nonTextControls),
                ("encoding.unknown", Data([0xFF, 0x41]), .invalidUTF8),
                ("looks-like-text", Data("%PDF-1.7\n".utf8), .unsupportedFileFormat),
            ]
            for (name, payload, _) in rejected { try payload.write(to: folder.appending(path: name)) }

            let catalog = try await SelectedFolderCatalog.read(from: folder)
            #expect(Set(catalog.names) == Set(text + rejected.map(\.0)))
            for name in text {
                let opened = try await catalog.readEntry(Data(name.utf8), from: folder)
                #expect(opened.originalBytes == bytes)
                #expect(opened.name == name)
            }
            for (name, _, error) in rejected {
                await #expect(throws: error) { try await catalog.readEntry(Data(name.utf8), from: folder) }
            }
        }
    }

    @Test func expandingTheListDoesNotExpandTheExistingRenameOperation() async throws {
        try await withFixture { folder in
            let bytes = Data("value=1\n".utf8)
            let source = folder.appending(path: "config.json")
            try bytes.write(to: source)
            let catalog = try await SelectedFolderCatalog.read(from: folder, includingSubfolders: true)
            let entry = try #require(catalog.entries.first)
            #expect(entry.name == "config.json")
            await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                try await catalog.preflightRename(entry.id, to: "changed.json", in: folder)
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                try await catalog.renameEntry(entry.id, to: "changed.json", in: folder)
            }
            #expect(try Data(contentsOf: source) == bytes)
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["config.json"])
        }
    }

    @Test func createsOneEmptyMarkdownInTheReselectedWorkspaceRoot() async throws {
        try await withFixture { root in
            let existing = root.appending(path: "原稿.md")
            let bytes = Data([0xEF, 0xBB, 0xBF, 0x0D, 0x0A])
            try bytes.write(to: existing)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let name = "第1章 #100%.md"
            try await catalog.createEmptyMarkdown(named: name, in: root)
            let refreshed = try await catalog.refresh(from: root)
            let entry = try #require(refreshed.entries.first { $0.name == name })
            let opened = try await refreshed.readEntry(entry.id, from: root)
            #expect(opened.originalBytes.isEmpty)
            #expect(try Data(contentsOf: existing) == bytes)
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == ["原稿.md", name])
        }
    }

    @Test(arguments: ["../逃げ.md", "sub/leaf.md", "/絶対.md", ".隠し.md", "区切り:名.md", "bad\u{00}leaf.md", "改\n行.md", "逆\u{202E}順.md", "原稿.txt", String(repeating: "a", count: 256) + ".md"])
    func createEmptyMarkdownRejectsInvalidLeaves(_ name: String) async throws {
        try await withFixture { root in
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            await #expect(throws: SelectedFolderCatalog.CreateError.invalidName) {
                try await catalog.createEmptyMarkdown(named: name, in: root)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test func createEmptyMarkdownRejectsADotJoinedToThePrecedingGrapheme() async throws {
        try await withFixture { root in
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            await #expect(throws: SelectedFolderCatalog.CreateError.invalidName) {
                try await catalog.createEmptyMarkdown(named: "原稿\u{0600}.md", in: root)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test func createEmptyMarkdownDoesNotReplaceAnExistingEntryOfAnyKind() async throws {
        try await withFixture { root in
            let file = root.appending(path: "既存.md")
            let link = root.appending(path: "参照.md")
            let folder = root.appending(path: "フォルダ.md")
            let bytes = Data("上書きしない".utf8)
            try bytes.write(to: file)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            for name in ["既存.md", "参照.md", "フォルダ.md"] {
                await #expect(throws: SelectedFolderCatalog.CreateError.alreadyExists) {
                    try await catalog.createEmptyMarkdown(named: name, in: root)
                }
            }
            #expect(try Data(contentsOf: file) == bytes)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == file.path)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        }
    }

    @Test func createEmptyMarkdownRefusesAReplacementAfterOpeningTheSelectedFolder() async throws {
        try await withFixture { fixture in
            let root = fixture.appending(path: "原稿", directoryHint: .isDirectory)
            let moved = fixture.appending(path: "移動済み", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.createEmptyMarkdown(named: "新規.md", in: root, beforeCommit: {
                    try FileManager.default.moveItem(at: root, to: moved)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                })
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
            #expect(try FileManager.default.contentsOfDirectory(atPath: moved.path).isEmpty)
        }
    }

    @Test func createEmptyMarkdownRequiresTheSameRootNotALinkOrAnExpandedChild() async throws {
        try await withFixture { fixture in
            let root = fixture.appending(path: "原稿", directoryHint: .isDirectory)
            let child = root.appending(path: "章", directoryHint: .isDirectory)
            let link = fixture.appending(path: "参照", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let row = try #require(catalog.subfolders.first)
            let expanded = try await catalog.readSubfolder(row.id, from: root)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.createEmptyMarkdown(named: "新規.md", in: link)
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await expanded.createEmptyMarkdown(named: "新規.md", in: child)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["章"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: child.path).isEmpty)
        }
    }

    @Test func createEmptyMarkdownInListedChildOnlyCreatesInsideThatChild() async throws {
        try await withFixture { parent in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let original = child.appending(path: "既存.md")
            let originalBytes = Data("既存本文".utf8)
            try originalBytes.write(to: original)
            let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(root.subfolders.first)
            let opened = try await root.readSubfolder(row.id, from: parent)
            let name = "新規.md"
            let newFile = child.appending(path: name)

            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await root.createEmptyMarkdown(named: name, inListedChild: opened, from: child)
            }
            let unlisted = try await SelectedFolderCatalog.read(from: child, includingSubfolders: true)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await root.createEmptyMarkdown(named: name, inListedChild: unlisted, from: parent)
            }
            await #expect(throws: SelectedFolderCatalog.CreateError.alreadyExists) {
                try await root.createEmptyMarkdown(named: "既存.md", inListedChild: opened, from: parent)
            }
            #expect(FileManager.default.fileExists(atPath: newFile.path) == false)
            try await root.createEmptyMarkdown(named: name, inListedChild: opened, from: parent)
            #expect(try Data(contentsOf: newFile).isEmpty)
            #expect(try Data(contentsOf: original) == originalBytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == ["章"])
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await root.createEmptyMarkdown(named: "別の新規.md", inListedChild: opened, from: parent)
            }
            let refreshed = try await root.refreshSubfolder(opened, from: parent)
            let updatedParent = try #require(root.updatingSubfolder(opened, with: refreshed))
            #expect(try await updatedParent.readSubfolder(row.id, from: parent).names.contains(name))
        }
    }

    @Test func createEmptyMarkdownInListedChildRechecksAfterItIsMoved() async throws {
        try await withFixture { fixture in
            let parent = fixture.appending(path: "原稿", directoryHint: .isDirectory)
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            let elsewhere = fixture.appending(path: "移動済み", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(root.subfolders.first)
            let opened = try await root.readSubfolder(row.id, from: parent)

            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try root.createEmptyMarkdown(named: "新規.md", inListedChild: opened, from: parent, beforeCommit: {
                    try FileManager.default.moveItem(at: child, to: elsewhere)
                    try FileManager.default.createSymbolicLink(at: child, withDestinationURL: elsewhere)
                })
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: child.path) == elsewhere.path)
        }
    }

    @Test func createEmptyMarkdownInListedChildRechecksTheUnchangedChildsParentVersion() async throws {
        try await withFixture { parent in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(root.subfolders.first)
            let opened = try await root.readSubfolder(row.id, from: parent)
            let unrelated = parent.appending(path: "同時に追加された原稿.md")
            let bytes = Data("別の操作で追加された本文".utf8)

            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try root.createEmptyMarkdown(named: "新規.md", inListedChild: opened, from: parent, beforeCommit: {
                    try bytes.write(to: unrelated, options: .withoutOverwriting)
                })
            }
            #expect(try Data(contentsOf: unrelated) == bytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: child.path).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func createEmptyMarkdownInListedChildRefusesSharedWritePermissions(_ sharedParent: Bool) async throws {
        try await withFixture { parent in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: sharedParent ? parent.path : child.path)
            let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(root.subfolders.first)
            let opened = try await root.readSubfolder(row.id, from: parent)
            await #expect(throws: SelectedFolderCatalog.CreateError.accessDenied) {
                try await root.createEmptyMarkdown(named: "新規.md", inListedChild: opened, from: parent)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: child.path).isEmpty)
        }
    }

    @Test func createEmptyMarkdownRefusesAGroupWritableRoot() async throws {
        try await withFixture { root in
            try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: root.path)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            await #expect(throws: SelectedFolderCatalog.CreateError.accessDenied) {
                try await catalog.createEmptyMarkdown(named: "新規.md", in: root)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test func createEmptyMarkdownChecksCancellationAtTheCommitBoundary() async throws {
        try await withFixture { root in
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let task = Task {
                try catalog.createEmptyMarkdown(named: "新規.md", in: root, beforeCommit: {
                    withUnsafeCurrentTask { $0?.cancel() }
                })
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test(arguments: [false, true])
    func trashHandsOffOnlyTheListedFileAndVerifiesTheMove(_ inChild: Bool) async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let source = inChild ? target.source : target.parent.appending(path: "原稿.md")
            if !inChild { try target.bytes.write(to: source) }
            let root = try await SelectedFolderCatalog.read(from: target.parent, includingSubfolders: true)
            let id = try #require((inChild ? target.catalog : root).entries.first?.id)
            let destination = fixture.appending(path: "simulated-trash.md")
            let outcome = try root.trashEntry(id, inListedChild: inChild ? target.catalog : nil, from: target.parent) { url in
                var expectedPath = target.parent.withUnsafeFileSystemRepresentation { path in
                    path.map { Data(bytes: $0, count: strlen($0)) } ?? Data()
                }
                if expectedPath.last != UInt8(ascii: "/") { expectedPath.append(UInt8(ascii: "/")) }
                if inChild {
                    expectedPath.append(target.rowID)
                    expectedPath.append(UInt8(ascii: "/"))
                }
                expectedPath.append(id)
                let handedOffPath = url.withUnsafeFileSystemRepresentation { path in
                    path.map { Data(bytes: $0, count: strlen($0)) }
                }
                #expect(handedOffPath == expectedPath)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }
            #expect(outcome == .trashed)
            #expect(!FileManager.default.fileExists(atPath: source.path))
            #expect(try Data(contentsOf: destination) == target.bytes)
            if !inChild { #expect(try Data(contentsOf: target.source) == target.bytes) }
        }
    }

    @Test func trashDoesNotHandOffAnExternallyEditedFile() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            try Data("最初".utf8).write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)
            let changed = Data("外部で変更".utf8)
            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.trashEntry(id, from: root, beforeRevalidation: { try changed.write(to: original) }) { _ in
                    Issue.record("Must not request an OS move")
                    return nil
                }
            }
            #expect(try Data(contentsOf: original) == changed)
        }
    }

    @Test(arguments: [false, true])
    func trashDoesNotUndoOrRetryAnUnconfirmedMove(_ throwsAfterMoving: Bool) async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let destination = fixture.appending(path: "simulated-trash.md")
            var calls = 0
            let outcome = try target.root.trashEntry(target.id, inListedChild: target.catalog, from: target.parent) { url in
                calls += 1
                try FileManager.default.moveItem(at: url, to: destination)
                if throwsAfterMoving { throw CocoaError(.fileWriteUnknown) }
                return nil
            }
            #expect(outcome == .unconfirmed)
            #expect(calls == 1)
            #expect(!FileManager.default.fileExists(atPath: target.source.path))
            #expect(try Data(contentsOf: destination) == target.bytes)
        }
    }

    @Test(arguments: [false, true])
    func trashRequiresSourceToBeGoneAndDestinationToBeTheSameFile(_ movesSource: Bool) async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let moved = fixture.appending(path: "moved.md")
            let unrelated = fixture.appending(path: "unrelated.md")
            try target.bytes.write(to: unrelated)
            var calls = 0
            let outcome = try target.root.trashEntry(target.id, inListedChild: target.catalog, from: target.parent) { url in
                calls += 1
                guard movesSource else { return url }
                try FileManager.default.moveItem(at: url, to: moved)
                return unrelated
            }
            #expect(outcome == .unconfirmed)
            #expect(calls == 1)
            let remaining = movesSource ? moved : target.source
            #expect(try Data(contentsOf: remaining) == target.bytes)
            #expect(try Data(contentsOf: unrelated) == target.bytes)
        }
    }

    @Test func trashDoesNotConfirmAMoveAfterTheChildChangesLocation() async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let moved = fixture.appending(path: "moved.md")
            let movedChild = target.parent.appending(path: "別の章", directoryHint: .isDirectory)
            let outcome = try target.root.trashEntry(target.id, inListedChild: target.catalog, from: target.parent) { url in
                try FileManager.default.moveItem(at: url, to: moved)
                try FileManager.default.moveItem(at: target.child, to: movedChild)
                return moved
            }
            #expect(outcome == .unconfirmed)
            #expect(try Data(contentsOf: moved) == target.bytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: movedChild.path).isEmpty)
        }
    }

    @Test func trashRefusesAStaleChildAndAnIneligibleListedFile() async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture) { _, child in
                try Data("{}".utf8).write(to: child.appending(path: "設定.json"))
            }
            let ineligible = try #require(target.catalog.entries.first { $0.name == "設定.json" }?.id)
            #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                try target.root.trashEntry(ineligible, inListedChild: target.catalog, from: target.parent) { _ in
                    Issue.record("Must not move a file outside the operation's scope")
                    return nil
                }
            }
            let movedChild = target.parent.appending(path: "別の章", directoryHint: .isDirectory)
            let eligible = try #require(target.catalog.entries.first { $0.name == "原稿.md" }?.id)
            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try target.root.trashEntry(eligible, inListedChild: target.catalog, from: target.parent,
                                           beforeRevalidation: { try FileManager.default.moveItem(at: target.child, to: movedChild) }) { _ in
                    Issue.record("Must not move a file after its folder changed")
                    return nil
                }
            }
            #expect(try Data(contentsOf: movedChild.appending(path: "原稿.md")) == target.bytes)
        }
    }

    @Test func renameMovesTheListedFileWithoutChangingItsBytes() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            let renamed = root.appending(path: "改名後.MD")
            let bytes = Data([0xEF, 0xBB, 0xBF, 0x61, 0x0D, 0x0A, 0xFF])
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)
            let inode = try #require(FileManager.default.attributesOfItem(atPath: original.path)[.systemFileNumber] as? NSNumber)

            let outcome = try await catalog.renameEntry(id, to: "改名後.MD", in: root)

            #expect(outcome == .renamed)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["改名後.MD"])
            #expect(try Data(contentsOf: renamed) == bytes)
            #expect(try FileManager.default.attributesOfItem(atPath: renamed.path)[.systemFileNumber] as? NSNumber == inode)
        }
    }

    @Test func renameRefusesAnExistingDestinationWithoutChangingEitherFile() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            let destination = root.appending(path: "既存.md")
            let originalBytes = Data("原稿".utf8)
            let destinationBytes = Data("保全する".utf8)
            try originalBytes.write(to: original)
            try destinationBytes.write(to: destination)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first { $0.name == "原稿.md" }?.id)

            await #expect(throws: SelectedFolderCatalog.RenamePreflightError.alreadyExists) {
                try await catalog.renameEntry(id, to: "既存.md", in: root)
            }
            #expect(try Data(contentsOf: original) == originalBytes)
            #expect(try Data(contentsOf: destination) == destinationBytes)
        }
    }

    @Test func renameRefusesAnExternalEditBeforeCommit() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            let external = Data("外部で編集した本文".utf8)
            try Data().write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)

            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.renameEntry(id, to: "改名後.md", in: root, beforeRevalidation: {
                    try external.write(to: original)
                })
            }
            #expect(try Data(contentsOf: original) == external)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["原稿.md"])
        }
    }

    @Test func renameReportsUnconfirmedWithoutReversingAPublishedChange() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            let renamed = root.appending(path: "改名後.md")
            let external = Data("外部で編集した本文".utf8)
            try Data().write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)

            let outcome = try catalog.renameEntry(id, to: "改名後.md", in: root, afterCommit: {
                try external.write(to: renamed)
            })
            #expect(outcome == .unconfirmed)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["改名後.md"])
            #expect(try Data(contentsOf: renamed) == external)
        }
    }

    @Test func renameInListedChildPreservesBytesAndIdentityAndAllowsExplicitRefresh() async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            // The parent may contain the same source or destination name. Neither is a rename target.
            let rootBytes = Data("親の本文".utf8)
            try rootBytes.write(to: target.parent.appending(path: "原稿.md"))
            try rootBytes.write(to: target.parent.appending(path: "改名後.MD"))
            let root = try await target.root.refresh(from: target.parent)
            let inode = try #require(FileManager.default.attributesOfItem(atPath: target.source.path)[.systemFileNumber] as? NSNumber)

            let outcome = try await root.renameEntry(target.id, to: "改名後.MD", inListedChild: target.catalog, from: target.parent)

            #expect(outcome == .renamed)
            #expect(try FileManager.default.contentsOfDirectory(atPath: target.child.path) == ["改名後.MD"])
            #expect(try Data(contentsOf: target.destination) == target.bytes)
            #expect(try FileManager.default.attributesOfItem(atPath: target.destination.path)[.systemFileNumber] as? NSNumber == inode)
            for name in ["原稿.md", "改名後.MD"] {
                #expect(try Data(contentsOf: target.parent.appending(path: name)) == rootBytes)
            }
            let updated = try await root.refreshSubfolder(target.catalog, from: target.parent)
            #expect(updated.names == ["改名後.MD"])
            let updatedRoot = try #require(root.updatingSubfolder(target.catalog, with: updated))
            #expect(try await updatedRoot.readSubfolder(target.rowID, from: target.parent).names == updated.names)
        }
    }

    @Test func renameInListedChildRequiresTheReselectedParentAndItsListedChild() async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let directlySelected = try await SelectedFolderCatalog.read(from: target.child, includingSubfolders: true)
            let other = try await listedChildRenameFixture(in: fixture.appending(path: "別の作業領域", directoryHint: .isDirectory))
            for (catalog, selection) in [(directlySelected, target.parent), (other.catalog, target.parent), (target.catalog, target.child)] {
                await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                    try await target.root.renameEntry(target.id, to: "改名後.MD", inListedChild: catalog, from: selection)
                }
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await target.catalog.renameEntry(target.id, to: "改名後.MD", in: target.child)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: target.child.path) == ["原稿.md"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: other.child.path) == ["原稿.md"])
        }
    }

    @Test func childRenameUsesItsReselectedImmediateParentEvenWhenThatParentWasListed() async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let ancestor = try await SelectedFolderCatalog.read(from: fixture, includingSubfolders: true)
            let parentRowID = try #require(ancestor.subfolders.first?.id)
            let parent = try await ancestor.readSubfolder(parentRowID, from: fixture)
            let child = try await parent.readSubfolder(target.rowID, from: target.parent)

            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await parent.renameEntry(target.id, to: "改名後.MD", inListedChild: child, from: fixture)
            }
            #expect(try Data(contentsOf: target.source) == target.bytes)

            let outcome = try await parent.renameEntry(target.id, to: "改名後.MD", inListedChild: child, from: target.parent)
            #expect(outcome == .renamed)
            #expect(try FileManager.default.contentsOfDirectory(atPath: target.child.path) == ["改名後.MD"])
            #expect(try Data(contentsOf: target.destination) == target.bytes)
        }
    }

    private enum ChildRenamePrecommitChange: CaseIterable {
        case parentVersion, childMoved, fileVersion, destinationAppeared
    }

    @Test(arguments: ChildRenamePrecommitChange.allCases)
    private func childRenameRevalidatesAtCommit(_ change: ChildRenamePrecommitChange) async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let fm = FileManager.default
            let elsewhere = fixture.appending(path: "移動済み", directoryHint: .isDirectory)
            let external = Data("並行変更".utf8)
            let rename = {
                try target.root.renameEntry(target.id, to: "改名後.MD", inListedChild: target.catalog, from: target.parent,
                                            beforeRevalidation: {
                    switch change {
                    case .parentVersion: try external.write(to: target.parent.appending(path: "追加.md"))
                    case .childMoved:
                        try fm.moveItem(at: target.child, to: elsewhere)
                        try fm.createSymbolicLink(at: target.child, withDestinationURL: elsewhere)
                    case .fileVersion: try external.write(to: target.source)
                    case .destinationAppeared: try external.write(to: target.destination, options: .withoutOverwriting)
                    }
                })
            }
            if change == .destinationAppeared {
                #expect(throws: SelectedFolderCatalog.RenamePreflightError.alreadyExists) { try rename() }
                #expect(try Data(contentsOf: target.destination) == external)
            } else {
                #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) { try rename() }
                #expect(fm.fileExists(atPath: target.destination.path) == false)
            }
            let source = change == .childMoved ? elsewhere.appending(path: "原稿.md") : target.source
            #expect(try Data(contentsOf: source) == (change == .fileVersion ? external : target.bytes))
        }
    }

    @Test(arguments: [false, true])
    func childRenameRejectsSharedWritePermissionsOnEitherDirectory(_ sharedParent: Bool) async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture) { parent, child in
                try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: sharedParent ? parent.path : child.path)
            }
            await #expect(throws: SelectedFolderCatalog.RenamePreflightError.accessDenied) {
                try await target.root.renameEntry(target.id, to: "改名後.MD", inListedChild: target.catalog, from: target.parent)
            }
            #expect(try Data(contentsOf: target.source) == target.bytes)
            #expect(FileManager.default.fileExists(atPath: target.destination.path) == false)
        }
    }

    @Test(arguments: [false, true])
    func childRenameKeepsPublishedChangeButDoesNotConfirmAMovedDirectory(_ movedParent: Bool) async throws {
        try await withFixture { fixture in
            let target = try await listedChildRenameFixture(in: fixture)
            let fm = FileManager.default
            let elsewhere = fixture.appending(path: "移動済み", directoryHint: .isDirectory)
            let outcome = try target.root.renameEntry(target.id, to: "改名後.MD", inListedChild: target.catalog, from: target.parent,
                                                       afterCommit: {
                try fm.moveItem(at: movedParent ? target.parent : target.child, to: elsewhere)
            })
            let movedChild = movedParent ? elsewhere.appending(path: "章 #1", directoryHint: .isDirectory) : elsewhere
            #expect(outcome == .unconfirmed)
            #expect(try fm.contentsOfDirectory(atPath: movedChild.path) == ["改名後.MD"])
            #expect(try Data(contentsOf: movedChild.appending(path: "改名後.MD")) == target.bytes)
        }
    }

    @Test func renamePreflightChecksMetadataWithoutChangingTheSourceOrItsName() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.txt")
            // The preflight authorizes no read of manuscript bytes or decoding.
            let bytes = Data([0x00, 0xFF])
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)

            try await catalog.preflightRename(id, to: "改名後.TXT", in: root)

            #expect(try Data(contentsOf: original) == bytes)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["原稿.txt"])
        }
    }

    @Test func renamePreflightOnlyAcceptsAnASCIIExtensionLikeTheCatalog() async throws {
        try await withFixture { root in
            try Data().write(to: root.appending(path: "原稿.markdown"))
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)
            try await catalog.preflightRename(id, to: "改名後.MARKDOWN", in: root)
            await #expect(throws: SelectedFolderCatalog.RenamePreflightError.invalidName) {
                try await catalog.preflightRename(id, to: "改名後.mar\u{212A}down", in: root)
            }
        }
    }

    @Test func renamePreflightRejectsInvalidNamesUnlistedSourcesAndExistingDestinations() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            let existing = root.appending(path: "既存.md")
            let link = root.appending(path: "参照.md")
            let bytes = Data("変更しない".utf8)
            try bytes.write(to: original)
            try Data().write(to: existing)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appending(path: "不在"))
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first { $0.name == "原稿.md" }?.id)

            for name in ["../範囲外.md", ".隠し.md", "種別変更.txt", "区切り:名.md", "制御\u{0}文字.md"] {
                await #expect(throws: SelectedFolderCatalog.RenamePreflightError.invalidName) {
                    try await catalog.preflightRename(id, to: name, in: root)
                }
            }
            for name in ["原稿.md", "既存.md", "参照.md"] {
                await #expect(throws: SelectedFolderCatalog.RenamePreflightError.alreadyExists) {
                    try await catalog.preflightRename(id, to: name, in: root)
                }
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                try await catalog.preflightRename(Data("参照.md".utf8), to: "新規.md", in: root)
            }
            #expect(try Data(contentsOf: original) == bytes)
            #expect(try Data(contentsOf: existing).isEmpty)
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == ["原稿.md", "既存.md", "参照.md"])
        }
    }

    @Test func renamePreflightRechecksSourceContentChangesEvenWhenTheFolderListingDidNotChange() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            try Data().write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)
            let external = Data("外部で追加した本文".utf8)

            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.preflightRename(id, to: "改名後.md", in: root, beforeRevalidation: {
                    try external.write(to: original)
                })
            }
            #expect(try Data(contentsOf: original) == external)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["原稿.md"])
        }
    }

    @Test func renamePreflightRejectsAChangedFolderWithAnUnchangedSource() async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            let bytes = Data("移動しない本文".utf8)
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first?.id)
            let added = root.appending(path: "別の原稿.md")

            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.preflightRename(id, to: "改名後.md", in: root, beforeRevalidation: {
                    try Data().write(to: added, options: .withoutOverwriting)
                })
            }
            #expect(try Data(contentsOf: original) == bytes)
            #expect(Set(try FileManager.default.contentsOfDirectory(atPath: root.path)) == ["原稿.md", "別の原稿.md"])
        }
    }

    @Test(arguments: [false, true])
    func renamePreflightRejectsHardLinksOrSharedWritePermissions(_ sharedDirectory: Bool) async throws {
        try await withFixture { root in
            let original = root.appending(path: "原稿.md")
            try Data().write(to: original)
            if sharedDirectory {
                try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: root.path)
            } else {
                try FileManager.default.linkItem(at: original, to: root.appending(path: "別名.md"))
            }
            let catalog = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            let id = try #require(catalog.entries.first { $0.name == "原稿.md" }?.id)

            await #expect(throws: SelectedFolderCatalog.RenamePreflightError.accessDenied) {
                try await catalog.preflightRename(id, to: "改名後.md", in: root)
            }
            #expect(try Data(contentsOf: original).isEmpty)
            #expect(FileManager.default.fileExists(atPath: root.appending(path: "改名後.md").path) == false)
        }
    }

    @Test func refreshAcceptsDirectoryChangesButNotAReplacementAtTheSamePath() async throws {
        try await withFixture { fixture in
            let root = fixture.appending(path: "原稿", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let before = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            try Data([0, 255]).write(to: root.appending(path: "新しい候補.md"))
            let updated = try await before.refresh(from: root)
            #expect(updated.names == ["新しい候補.md"])
            #expect(before.names.isEmpty)

            let moved = fixture.appending(path: "元の原稿", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: root, to: moved)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await updated.refresh(from: root)
            }
        }
    }

    @Test func refreshIgnoresThousandsOfExcludedItems() async throws {
        try await withFixture { root in
            let before = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            for index in 0..<2_048 {
                try Data().write(to: root.appending(path: ".excluded-\(index)"))
            }
            let atLimit = try await before.refresh(from: root)
            #expect(atLimit.entries.isEmpty)
            #expect(atLimit.subfolders.isEmpty)

            try Data().write(to: root.appending(path: ".over-limit"))
            let refreshed = try await atLimit.refresh(from: root)
            #expect(refreshed.names.isEmpty && refreshed.subfolders.isEmpty)
        }
    }

    @Test func refreshRechecksTheNewVersionAfterEnumerating() async throws {
        try await withFixture { root in
            let before = try await SelectedFolderCatalog.read(from: root, includingSubfolders: true)
            #expect(throws: SelectedFolderCatalog.ScanError.changedWhileScanning) {
                try before.refresh(from: root, beforePathRevalidation: {
                    try Data().write(to: root.appending(path: "読み込み中の追加.md"))
                })
            }
        }
    }

    @Test func refreshesTheListedChildFromItsParentAndUpdatesTheRowForReopening() async throws {
        try await withFixture { parent in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(root.subfolders.first)
            let previous = try await root.readSubfolder(row.id, from: parent)
            try Data([0, 255]).write(to: child.appending(path: "追加.md"))
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await root.readSubfolder(row.id, from: parent)
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await root.refreshSubfolder(previous, from: child)
            }
            let directlySelected = try await SelectedFolderCatalog.read(from: child, includingSubfolders: true)
            #expect(root.updatingSubfolder(previous, with: directlySelected) == nil)
            let updated = try await root.refreshSubfolder(previous, from: parent)
            #expect(updated.names == ["追加.md"])
            let updatedParent = try #require(root.updatingSubfolder(previous, with: updated))
            let reopened = try await updatedParent.readSubfolder(row.id, from: parent)
            #expect(reopened.names == updated.names)
        }
    }

    @Test func childRefreshDoesNotKeepAFinderHiddenFolderInTheParentList() async throws {
        try await withFixture { parent in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(root.subfolders.first)
            let previous = try await root.readSubfolder(row.id, from: parent)
            let hidden = child.withUnsafeFileSystemRepresentation { path in
                path.map { chflags($0, UInt32(UF_HIDDEN)) == 0 } ?? false
            }
            try #require(hidden)
            let rescanned = try await root.refresh(from: parent)
            #expect(rescanned.subfolders.isEmpty)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await root.refreshSubfolder(previous, from: parent)
            }
        }
    }

    @Test func childRefreshRejectsAnObjectMovedAwayFromItsListedLeaf() async throws {
        try await withFixture { fixture in
            let parent = fixture.appending(path: "親", directoryHint: .isDirectory)
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(root.subfolders.first)
            let previous = try await root.readSubfolder(row.id, from: parent)
            let moved = fixture.appending(path: "移動済み", directoryHint: .isDirectory)
            try FileManager.default.moveItem(at: child, to: moved)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await root.refreshSubfolder(previous, from: parent)
            }
        }
    }

    @Test func expandsOneListedSubfolderOnlyAfterParentReselection() async throws {
        try await withFixture { root in
            let parent = root.appending(path: "親", directoryHint: .isDirectory)
            let child = parent.appending(path: "章 #1", directoryHint: .isDirectory)
            let nested = child.appending(path: "節", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try Data("本文".utf8).write(to: child.appending(path: "原稿.md"))
            try Data().write(to: nested.appending(path: "孫.md"))
            try FileManager.default.createDirectory(at: parent.appending(path: ".hidden"), withIntermediateDirectories: false)
            try FileManager.default.createSymbolicLink(at: parent.appending(path: "外部"), withDestinationURL: root)

            let ordinary = try await SelectedFolderCatalog.read(from: parent)
            #expect(ordinary.subfolders.isEmpty)
            let catalog = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            #expect(catalog.names.isEmpty)
            #expect(catalog.subfolders.map(\.name) == ["章 #1"])
            let row = try #require(catalog.subfolders.first)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readSubfolder(row.id, from: root)
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                try await catalog.readSubfolder(Data("外部".utf8), from: parent)
            }
            let expanded = try await catalog.readSubfolder(row.id, from: parent)
            #expect(expanded.folderName == row.name)
            #expect(expanded.names == ["原稿.md"])
            #expect(expanded.subfolders.map(\.name) == ["節"])
            let file = try #require(expanded.entries.first)
            let opened = try await expanded.readEntry(file.id, from: child)
            #expect(opened.source == "本文")
        }
    }

    @Test func listingSuppressesDatalessMaterializationAndRestoresTheThreadPolicyOnFailure() async throws {
        try await withFixture { folder in
            let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
            let scope = IOPOL_SCOPE_THREAD
            let initial = getiopolicy_np(type, scope)
            try #require(initial >= 0)
            try #require(setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT) == 0)
            defer { _ = setiopolicy_np(type, scope, initial) }

            #expect(throws: SelectedFolderCatalog.ScanError.changedWhileScanning) {
                try SelectedFolderCatalog.read(from: folder, beforePathRevalidation: {
                    #expect(getiopolicy_np(type, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                    throw SelectedFolderCatalog.ScanError.changedWhileScanning
                })
            }
            #expect(getiopolicy_np(type, scope) == IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT)
        }
    }

    @Test func childRefreshIgnoresThousandsOfHiddenItems() async throws {
        try await withFixture { parent in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            for index in 0..<2_048 {
                try Data().write(to: child.appending(path: ".excluded-\(index)"))
            }
            let catalog = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(catalog.subfolders.first)
            let atLimit = try await catalog.readSubfolder(row.id, from: parent)
            #expect(atLimit.entries.isEmpty)
            #expect(atLimit.subfolders.isEmpty)

            try Data().write(to: child.appending(path: ".over-limit"))
            let refreshed = try await catalog.refresh(from: parent)
            let refreshedRow = try #require(refreshed.subfolders.first)
            let updatedChild = try await refreshed.readSubfolder(refreshedRow.id, from: parent)
            #expect(updatedChild.names.isEmpty && updatedChild.subfolders.isEmpty)
        }
    }

    @Test func refusesAChildChangedDuringExpansion() async throws {
        try await withFixture { parent in
            let child = parent.appending(path: "章", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            let catalog = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
            let row = try #require(catalog.subfolders.first)
            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.readSubfolder(row.id, from: parent, beforePathRevalidation: {
                    try Data().write(to: child.appending(path: "追加.md"))
                })
            }
        }
    }

    @Test func doesNotRequireReadableOrTextualBodies() async throws {
        try await withFixture { folder in
            let unreadable = folder.appending(path: "unreadable.md")
            try Data([0x00, 0xFF, 0x80]).write(to: unreadable)
            try #require(unreadable.withUnsafeFileSystemRepresentation { chmod($0!, 0) } == 0)
            let invalid = folder.appending(path: "not-text.txt")
            try Data([0x00, 0xFF, 0x80]).write(to: invalid)

            let catalog = try await SelectedFolderCatalog.read(from: folder)
            #expect(catalog.names == ["not-text.txt", "unreadable.md"])
        }
    }

    @Test(arguments: ["\n", "\u{007F}", "\u{0085}", "\u{061C}", "\u{200F}", "\u{202E}", "\u{2066}", "\u{2028}"])
    func omitsDeceptiveNamesAndDoesNotExposeUnsafeFolderLabel(_ scalar: String) async throws {
        try await withFixture { folder in
            let selected = folder.appending(path: "selected\(scalar)folder", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
            try Data().write(to: selected.appending(path: "unsafe\(scalar)leaf.md"))
            try Data().write(to: selected.appending(path: "安全.txt"))

            let catalog = try await SelectedFolderCatalog.read(from: selected)
            #expect(catalog.folderName == nil)
            #expect(catalog.names == ["安全.txt"])
        }
    }

    @Test func ignoresSymlinkChildrenAndRejectsSelectedSymlinkLocations() async throws {
        try await withFixture { folder in
            let selected = folder.appending(path: "selected", directoryHint: .isDirectory)
            let real = selected.appending(path: "real", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            let outside = folder.appending(path: "outside.md")
            try Data().write(to: outside)
            let fm = FileManager.default
            try fm.createSymbolicLink(at: selected.appending(path: "leaf.txt"), withDestinationURL: outside)
            try fm.createSymbolicLink(at: selected.appending(path: "broken.md"), withDestinationURL: folder.appending(path: "missing"))
            try fm.createSymbolicLink(at: selected.appending(path: "folder.md"), withDestinationURL: real)
            let alias = folder.appending(path: "alias", directoryHint: .isDirectory)
            try fm.createSymbolicLink(at: alias, withDestinationURL: selected)

            let catalog = try await SelectedFolderCatalog.read(from: selected)
            #expect(catalog.names.isEmpty)
            for rejected in [alias, alias.appending(path: "real", directoryHint: .isDirectory), outside] {
                await #expect(throws: SelectedFolderCatalog.ScanError.invalidLocation) {
                    try await SelectedFolderCatalog.read(from: rejected)
                }
            }
        }
    }

    @Test(arguments: ["https://example.invalid/selected/", "file://elsewhere.invalid/selected/", "file:///selected%00suffix/"])
    func rejectsInvalidLocationWithoutExposingPath(_ input: String) async throws {
        let url = try #require(URL(string: input))
        await #expect(throws: SelectedFolderCatalog.ScanError.invalidLocation) {
            try await SelectedFolderCatalog.read(from: url)
        }
    }

    enum AmbiguousFolderURL: CaseIterable {
        case emptyPort, oversizedPort, undecodableUser, relative
    }

    @Test(arguments: AmbiguousFolderURL.allCases)
    func rejectsAmbiguousURLsForBothSelections(_ variant: AmbiguousFolderURL) async throws {
        try await withFixture { folder in
            let selected = folder.appending(path: "原稿 #?%:@", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
            let source = Data("# 合成原稿\r\n".utf8)
            try source.write(to: selected.appending(path: "sample.md"))
            let path = selected.path(percentEncoded: true)
            let ambiguous: URL
            if variant == .relative {
                let leaf = try #require(path.split(separator: "/").last)
                ambiguous = try #require(URL(string: "./\(leaf)/", relativeTo: folder))
                try #require(ambiguous.baseURL != nil)
            } else {
                let authority = switch variant {
                case .emptyPort: "localhost:"
                case .oversizedPort: "localhost:999999999999999999999999"
                case .undecodableUser: "%FF@localhost"
                case .relative: ""
                }
                ambiguous = try #require(URL(string: "file://\(authority)\(path)"))
            }

            await #expect(throws: SelectedFolderCatalog.ScanError.invalidLocation) {
                try await SelectedFolderCatalog.read(from: ambiguous)
            }
            let catalog = try await SelectedFolderCatalog.read(from: selected)
            #expect(catalog.folderName == selected.lastPathComponent)
            let id = try #require(catalog.entries.first?.id)
            await #expect(throws: SelectedFolderCatalog.ScanError.invalidLocation) {
                try await catalog.readEntry(id, from: ambiguous)
            }
            let reopened = try await catalog.readEntry(id, from: selected)
            #expect(reopened.originalBytes == source)
        }
    }

    @Test func listsAndReopensAManuscriptAmongMoreThan512ExcludedEntries() async throws {
        try await withFixture { folder in
            for number in 0...512 {
                try Data().write(to: folder.appending(path: ".hidden-\(number).txt"))
            }
            let manuscript = Data("# 合成原稿\r\n".utf8)
            try manuscript.write(to: folder.appending(path: "visible.md"))

            let catalog = try await SelectedFolderCatalog.read(from: folder, includingSubfolders: true)
            #expect(catalog.names == ["visible.md"])
            let id = try #require(catalog.entries.first?.id)
            #expect(try await catalog.readEntry(id, from: folder).originalBytes == manuscript)
        }
    }

    @Test func largeFilesOnlyListingSkipsHiddenNamesAndSubfolders() async throws {
        try await withFixture { folder in
            let empty = try await SelectedFolderCatalog.read(from: folder)
            #expect(empty.names.isEmpty)
            try Data().write(to: folder.appending(path: "visible.md"))
            for number in 1..<2_048 {
                if number.isMultiple(of: 2) {
                    try Data().write(to: folder.appending(path: ".hidden-\(number).txt"))
                } else {
                    try FileManager.default.createDirectory(
                        at: folder.appending(path: "child-\(number)", directoryHint: .isDirectory),
                        withIntermediateDirectories: false
                    )
                }
            }
            let atLimit = try await SelectedFolderCatalog.read(from: folder)
            #expect(atLimit.names == ["visible.md"])
            #expect(atLimit.subfolders.isEmpty)
            try FileManager.default.createDirectory(
                at: folder.appending(path: "extra", directoryHint: .isDirectory), withIntermediateDirectories: false
            )
            let updated = try await SelectedFolderCatalog.read(from: folder)
            #expect(updated.names == ["visible.md"])
        }
    }

    @Test func listsAllVisibleFilesAndChildFolders() async throws {
        try await withFixture { folder in
            let fileCount = 512 - 1
            for number in 0..<fileCount {
                try Data().write(to: folder.appending(path: "visible-\(number).md"))
            }
            let fm = FileManager.default
            try fm.createDirectory(at: folder.appending(path: "child", directoryHint: .isDirectory),
                                   withIntermediateDirectories: false)
            let atLimit = try await SelectedFolderCatalog.read(from: folder, includingSubfolders: true)
            #expect(atLimit.entries.count == fileCount)
            #expect(atLimit.subfolders.map(\.name) == ["child"])

            try fm.createDirectory(at: folder.appending(path: "extra", directoryHint: .isDirectory),
                                   withIntermediateDirectories: false)
            let all = try await SelectedFolderCatalog.read(from: folder, includingSubfolders: true)
            #expect(all.subfolders.count == 2 && all.entries.count == fileCount)
            // The same child folders do not consume display rows in files-only mode.
            try Data().write(to: folder.appending(path: "last-visible.md"))
            let filesOnly = try await SelectedFolderCatalog.read(from: folder)
            #expect(filesOnly.entries.count == 512)
            #expect(filesOnly.subfolders.isEmpty)

            try Data().write(to: folder.appending(path: "extra-visible.md"))
            let allFiles = try await SelectedFolderCatalog.read(from: folder)
            #expect(allFiles.entries.count == 513 && allFiles.names.contains("extra-visible.md"))
        }
    }

    @Test func listsAndOpensEveryManuscriptBeyondTheFormerFolderLimits() async throws {
        try await withFixture { folder in
            for index in 0..<2_100 {
                try Data().write(to: folder.appending(path: "章-\(index).md"))
            }
            let last = "末尾.md"
            let bytes = Data("末尾の原稿".utf8)
            try bytes.write(to: folder.appending(path: last))
            let catalog = try await SelectedFolderCatalog.read(from: folder, includingSubfolders: true)
            #expect(catalog.entries.count == 2_101)
            let id = try #require(catalog.entries.first(where: { $0.name == last })?.id)
            #expect(try await catalog.readEntry(id, from: folder).originalBytes == bytes)
        }
    }

    @Test func checksCancellationBeforeDoingIO() async throws {
        try await withFixture { folder in
            let missing = folder.appending(path: "missing", directoryHint: .isDirectory)
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await SelectedFolderCatalog.read(from: missing)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    @Test func rejectsDirectoryMutationBeforeDelivery() async throws {
        try await withFixture { folder in
            try Data().write(to: folder.appending(path: "initial.txt"))
            #expect(throws: SelectedFolderCatalog.ScanError.changedWhileScanning) {
                try SelectedFolderCatalog.read(from: folder, beforePathRevalidation: {
                    try FileManager.default.createDirectory(
                        at: folder.appending(path: "added", directoryHint: .isDirectory), withIntermediateDirectories: false
                    )
                })
            }
        }
    }

    @Test func rejectsSelectedPathRedirectedThroughAnAncestorLink() async throws {
        try await withFixture { folder in
            let parent = folder.appending(path: "parent", directoryHint: .isDirectory)
            let selected = parent.appending(path: "selected", directoryHint: .isDirectory)
            let moved = folder.appending(path: "moved", directoryHint: .isDirectory)
            let fm = FileManager.default
            try fm.createDirectory(at: selected, withIntermediateDirectories: true)
            try Data().write(to: selected.appending(path: "initial.txt"))
            #expect(throws: SelectedFolderCatalog.ScanError.changedWhileScanning) {
                try SelectedFolderCatalog.read(from: selected, beforePathRevalidation: {
                    try fm.moveItem(at: parent, to: moved)
                    try fm.createSymbolicLink(at: parent, withDestinationURL: moved)
                })
            }
        }
    }

    @Test func readsOnlyTheChosenImmediateChildAsTheSameSnapshotAsDirectOpen() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "原稿.txt")
            let bytes = Data([0xFF, 0xFE, 0x61, 0, 13, 0, 10, 0, 0x62, 0, 10, 0])
            try bytes.write(to: url)
            try Data([0xFF]).write(to: folder.appending(path: "another.md"))
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let entry = try #require(catalog.entries.first { $0.name == "原稿.txt" })
            #expect(catalog.entries.map(\.name) == catalog.names)
            #expect(entry.id == Data("原稿.txt".utf8))

            let selected = try await catalog.readEntry(entry.id, from: folder)
            let direct = try await SelectedTextFile.read(from: url)
            #expect(selected.name == entry.name)
            #expect(selected.originalBytes == bytes)
            #expect(selected.version == direct.version)
            #expect(selected.source == "a\r\nb\n")
            #expect(selected.format.encoding == .utf16LE)
            #expect(selected.format.lineEndings == .mixed)
        }
    }

    @Test func composedProviderFilenameRemainsByteExactForOriginalSave() async throws {
        try await withFixture { folder in
            // File providers can list NFC names. Avoid Foundation's decomposition when seeding the fixture.
            let name = "見本ガ.md"
            let fd = open(folder.path + "/" + name, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            try #require(fd >= 0)
            close(fd)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let entry = try #require(catalog.entries.first)
            #expect(entry.id == Data(name.utf8))
            let file = try await catalog.readEntry(entry.id, from: folder)
            let url = try catalog.resolveOriginalURL(for: entry.id, in: folder, reading: file).get()
            #expect(try Data(SelectedTextCopyWriter.Destination(url).leaf.utf8) == entry.id)
            guard case .saved(let updated) = try await OriginalFileWriter.save(source: "追記", baseline: file, at: url),
                  case .saved = try await OriginalFileWriter.save(source: "二度目", baseline: updated, at: url) else {
                Issue.record("保存後の原本を確認できませんでした")
                return
            }
            #expect(try String(contentsOf: url, encoding: .utf8) == "二度目")
        }
    }

    @Test(arguments: ["原稿.md", "Cafe\u{0301}.md", "原稿 # 50%.md", "原稿 %2F.md"])
    func originalURLPreservesTheSelectedParentAndExactListedLeaf(_ leaf: String) async throws {
        try await withFixture { root in
            let folder = root.appending(path: "章 Cafe\u{0301} # 50% %2F", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let original = folder.appending(path: leaf)
            let bytes = Data("# 原稿\r\n本文\n".utf8)
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            try #require(catalog.entries.count == 1)
            let entry = try #require(catalog.entries.first)
            // A volume may choose its own canonical spelling at creation. The observed
            // bytes, not a reconstructed or Swift-String-equal spelling, are the save key.
            #expect(entry.name == leaf)
            let file = try await catalog.readEntry(entry.id, from: folder)
            #expect(Data(file.name.utf8) == entry.id)
            #expect(file.originalBytes == bytes)

            let resolved = try catalog.resolveOriginalURL(for: entry.id, in: folder, reading: file).get()
            let parentBytes = try #require(fileSystemBytes(of: folder))
            let destination = try SelectedTextCopyWriter.Destination(resolved)
            #expect(Data(destination.parentPath.utf8) == parentBytes)
            #expect(Data(destination.leaf.utf8) == entry.id)
            let expectedPath = parentBytes + Data([UInt8(ascii: "/")]) + entry.id
            #expect(fileSystemBytes(of: resolved) == expectedPath)
            let wrapped = try #require(catalog.originalURL(for: entry.id, in: folder, reading: file))
            #expect(fileSystemBytes(of: wrapped) == expectedPath)
            let reopened = try await SelectedTextFile.read(from: resolved)
            #expect(reopened.version == file.version)
            #expect(reopened.originalBytes == bytes)
            #expect(try Data(contentsOf: original) == bytes)
        }
    }

    @Test func originalURLRefusesUnlistedBytesAndMissingOrMismatchedNameEvidence() async throws {
        try await withFixture { folder in
            let original = folder.appending(path: "Cafe\u{0301}.md")
            let bytes = Data("本文".utf8)
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let entry = try #require(catalog.entries.first)
            let file = try await catalog.readEntry(entry.id, from: folder)
            let direct = try await SelectedTextFile.read(from: original)
            try #require(direct.version == file.version)
            try #require(direct.hasObservedParent == false)
            #expect(catalog.resolveOriginalURL(for: entry.id, in: folder, reading: direct) == .failure(.missingParentObservation))
            #expect(catalog.originalURL(for: entry.id, in: folder, reading: direct) == nil)

            let composed = entry.name.precomposedStringWithCanonicalMapping
            let alias = entry.id == Data(composed.utf8) ? entry.name.decomposedStringWithCanonicalMapping : composed
            let aliasID = Data(alias.utf8)
            try #require(alias == file.name && aliasID != entry.id)
            #expect(catalog.resolveOriginalURL(for: aliasID, in: folder, reading: file) == .failure(.unknownEntry))
            // A real catalog read never changes its listed name; vary only this field.
            let wrongName = SelectedTextFile(name: alias, source: file.source, format: file.format,
                                             originalBytes: file.originalBytes, version: file.version,
                                             selectedParentVersion: file.selectedParentVersion)
            #expect(catalog.resolveOriginalURL(for: entry.id, in: folder, reading: wrongName) == .failure(.nameMismatch))
            #expect(try Data(contentsOf: original) == bytes)
        }
    }

    @Test func originalURLRefusesANewParentObservationEvenWhenTheFileIsUnchanged() async throws {
        try await withFixture { folder in
            let original = folder.appending(path: "原稿.md")
            let bytes = Data("本文".utf8)
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            let baseline = try await catalog.readEntry(id, from: folder)
            let added = folder.appending(path: "別の原稿.md")
            try Data().write(to: added, options: .withoutOverwriting)
            let fresh = try await SelectedFolderCatalog.read(from: folder)
            let file = try await fresh.readEntry(id, from: folder)
            try #require(file.version == baseline.version)
            try #require(file.selectedParentVersion != baseline.selectedParentVersion)
            #expect(catalog.resolveOriginalURL(for: id, in: folder, reading: file) == .failure(.parentChanged))
            #expect(try Data(contentsOf: original) == bytes)
            #expect(try Data(contentsOf: added).isEmpty)
        }
    }

    @Test func originalURLRefusesANewVersionOfTheSameFileWithAnUnchangedParent() async throws {
        try await withFixture { folder in
            let original = folder.appending(path: "原稿.md")
            let bytes = Data("本文".utf8)
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            let baseline = try await catalog.readEntry(id, from: folder)
            let updated = Data("外部で追記した本文".utf8)
            try updated.write(to: original)
            let fresh = try await SelectedFolderCatalog.read(from: folder)
            let file = try await fresh.readEntry(id, from: folder)
            try #require(file.selectedParentVersion == baseline.selectedParentVersion)
            try #require(file.identity == baseline.identity)
            try #require(file.version != baseline.version)
            #expect(catalog.resolveOriginalURL(for: id, in: folder, reading: file) == .failure(.fileChanged))
            #expect(try Data(contentsOf: original) == updated)
        }
    }

    @Test func originalURLDistinguishesInvalidFolderAndDestinationURLs() async throws {
        try await withFixture { folder in
            let original = folder.appending(path: "原稿.md")
            let bytes = Data("本文".utf8)
            try bytes.write(to: original)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            let file = try await catalog.readEntry(id, from: folder)
            for suffix in ["?unexpected", "#unexpected"] {
                let invalidFolder = try #require(URL(string: folder.absoluteString + suffix))
                #expect(catalog.resolveOriginalURL(for: id, in: invalidFolder, reading: file) == .failure(.invalidFolderURL))
            }
            // A single URL-encoded slash is a separator to the destination decoder,
            // unlike the literal %2F spelling used in the successful case above.
            let invalidDestinationParent = try #require(URL(string: folder.absoluteString + "invalid%2Fparent/"))
            #expect(catalog.resolveOriginalURL(for: id, in: invalidDestinationParent, reading: file) == .failure(.invalidDestinationURL))
            #expect(try Data(contentsOf: original) == bytes)
        }
    }

    @Test func rejectsInvalidAndAliasedIDsWithoutUsingFilesystemCollation() async throws {
        try await withFixture { folder in
            let name = "Caf\u{00E9}.md"
            try Data("chosen".utf8).write(to: folder.appending(path: name))
            try Data("hidden".utf8).write(to: folder.appending(path: ".hidden.txt"))
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let entry = try #require(catalog.entries.first)
            #expect(entry.name == name)
            #expect(entry.id == Data(entry.name.utf8))
            let composed = Data(name.utf8)
            let decomposed = Data(name.decomposedStringWithCanonicalMapping.utf8)
            let variant = entry.id == composed ? decomposed : composed
            let rejected = [Data(), Data([0xFF]), Data(".".utf8), Data("..".utf8), Data(".hidden.txt".utf8),
                            Data("../Café.md".utf8), Data("Café.md\0suffix".utf8), Data("café.md".utf8), variant]
            for id in rejected {
                await #expect(throws: SelectedFolderCatalog.ScanError.entryNotListed) {
                    try await catalog.readEntry(id, from: folder)
                }
            }
            #expect(try await catalog.readEntry(entry.id, from: folder).source == "chosen")
        }
    }

    @Test func rejectsAnotherOrReplacedFolderEvenWithMatchingNamesAndContents() async throws {
        try await withFixture { base in
            let fm = FileManager.default
            let selected = base.appending(path: "first/selected", directoryHint: .isDirectory)
            let twin = base.appending(path: "second/selected", directoryHint: .isDirectory)
            for folder in [selected, twin] {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("same content".utf8).write(to: folder.appending(path: "draft.md"))
            }
            let catalog = try await SelectedFolderCatalog.read(from: selected)
            let id = try #require(catalog.entries.first?.id)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readEntry(id, from: twin)
            }
            try fm.moveItem(at: selected, to: base.appending(path: "old"))
            try fm.moveItem(at: twin, to: selected)
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readEntry(id, from: selected)
            }
        }
    }

    @Test func rejectsRootVersionChangeEvenWhenChosenFileIsUnchanged() async throws {
        try await withFixture { folder in
            try Data().write(to: folder.appending(path: "draft.md"))
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            try Data().write(to: folder.appending(path: "unlisted.bin"))
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readEntry(id, from: folder)
            }
        }
    }

    @Test func rejectsEditsInPlaceBeforeAndAfterReading() async throws {
        try await withFixture { folder in
            let url = folder.appending(path: "draft.md")
            try Data("one".utf8).write(to: url)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            let changedTime = Date(timeIntervalSince1970: 1_700_000_000)
            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.readEntry(id, from: folder, beforePathRevalidation: {
                    try Data("two".utf8).write(to: url, options: [])
                    try FileManager.default.setAttributes([.modificationDate: changedTime], ofItemAtPath: url.path)
                })
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readEntry(id, from: folder)
            }
        }
    }

    private enum ChildChange: CaseIterable {
        case replacement, symlink, fifo, caseOnlyRename
    }

    @Test(arguments: ChildChange.allCases)
    private func rejectsReplacedOrRenamedChild(_ change: ChildChange) async throws {
        try await withFixture { folder in
            let fm = FileManager.default
            let url = folder.appending(path: "draft.md")
            let moved = folder.appending(path: "moved")
            try Data("same content".utf8).write(to: url)
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.readEntry(id, from: folder, beforePathRevalidation: {
                    try fm.moveItem(at: url, to: moved)
                    switch change {
                    case .replacement: try Data("same content".utf8).write(to: url)
                    case .symlink: try fm.createSymbolicLink(at: url, withDestinationURL: moved)
                    case .fifo: try #require(url.withUnsafeFileSystemRepresentation { mkfifo($0!, 0o600) } == 0)
                    case .caseOnlyRename: try fm.moveItem(at: moved, to: folder.appending(path: "Draft.md"))
                    }
                })
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readEntry(id, from: folder)
            }
        }
    }

    @Test func rejectsRootPathRedirectedThroughAnAncestorLinkAfterReading() async throws {
        try await withFixture { folder in
            let parent = folder.appending(path: "parent", directoryHint: .isDirectory)
            let selected = parent.appending(path: "selected", directoryHint: .isDirectory)
            let moved = folder.appending(path: "moved", directoryHint: .isDirectory)
            let fm = FileManager.default
            try fm.createDirectory(at: selected, withIntermediateDirectories: true)
            try Data("same file".utf8).write(to: selected.appending(path: "draft.md"))
            let catalog = try await SelectedFolderCatalog.read(from: selected)
            let id = try #require(catalog.entries.first?.id)
            #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try catalog.readEntry(id, from: selected, beforePathRevalidation: {
                    try fm.moveItem(at: parent, to: moved)
                    try fm.createSymbolicLink(at: parent, withDestinationURL: moved)
                })
            }
            await #expect(throws: SelectedFolderCatalog.ScanError.selectionChanged) {
                try await catalog.readEntry(id, from: selected)
            }
        }
    }

    @Test(arguments: [
        (Data([0xC0, 0xAF]), SelectedTextFile.ReadError.invalidUTF8),
        (Data([0xFF, 0xFE, 0x00, 0xD8]), .invalidUTF16),
        (Data([0x61, 0x00]), .nonTextControls),
        (Data(repeating: 0x61, count: SelectedTextFile.byteLimit + 1), .tooLarge),
    ])
    func sharesDirectReaderValidation(_ fixture: (Data, SelectedTextFile.ReadError)) async throws {
        try await withFixture { folder in
            try fixture.0.write(to: folder.appending(path: "invalid.txt"))
            let catalog = try await SelectedFolderCatalog.read(from: folder)
            let id = try #require(catalog.entries.first?.id)
            await #expect(throws: fixture.1) { try await catalog.readEntry(id, from: folder) }
        }
    }

    private struct ChildRenameFixture {
        let parent: URL
        let child: URL
        let root: SelectedFolderCatalog
        let catalog: SelectedFolderCatalog
        let rowID: Data
        let id: Data
        let bytes: Data

        var source: URL { child.appending(path: "原稿.md") }
        var destination: URL { child.appending(path: "改名後.MD") }
    }

    private func listedChildRenameFixture(
        in fixture: URL, prepare: (URL, URL) throws -> Void = { _, _ in }
    ) async throws -> ChildRenameFixture {
        let parent = fixture.appending(path: "親", directoryHint: .isDirectory)
        let child = parent.appending(path: "章 #1", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let bytes = Data([0xEF, 0xBB, 0xBF, 0x61, 0x0D, 0x0A, 0xFF])
        try bytes.write(to: child.appending(path: "原稿.md"))
        try prepare(parent, child)
        let root = try await SelectedFolderCatalog.read(from: parent, includingSubfolders: true)
        let rowID = try #require(root.subfolders.first?.id)
        let catalog = try await root.readSubfolder(rowID, from: parent)
        let id = try #require(catalog.entries.first?.id)
        return ChildRenameFixture(parent: parent, child: child, root: root, catalog: catalog, rowID: rowID, id: id, bytes: bytes)
    }

    private func fileSystemBytes(of url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path in
            path.map { Data(bytes: $0, count: strlen($0)) }
        }
    }

    private func withFixture(_ body: (URL) async throws -> Void) async throws {
        let fm = FileManager.default
        // Foundation may preserve /var even after resolving symlinks. Canonicalize only the fixture root.
        let resolved = fm.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "HazakuraCatalogTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        try await body(folder)
    }
}
