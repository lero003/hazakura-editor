import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct CandidateSavedHistoryIsolationTests {
    private static let storeID = "dev.hazakura.editor"
    private static let qaID = "dev.hazakura.editor.next.device-qa.dev"
    private static let recoveryLeaf = "HazakuraSecondGenerationV5Recovery"
    private static let historyLeaf = "HazakuraSecondGenerationV5SavedVersionHistory"
    private static let time = Date(timeIntervalSinceReferenceDate: 123_456)

    @Test(arguments: [HazakuraNextApp.CandidateLane.store, .deviceQA, .direct])
    func candidateHistoryRequiresTheMatchingSandboxHome(lane: HazakuraNextApp.CandidateLane) throws {
        let container = "/synthetic/Library/Containers/"
        let expected = container + lane.rawValue + "/Data"
        let other = container + (lane == .store ? Self.qaID : Self.storeID) + "/Data"
        for (path, sandboxed) in [
            (expected, false), (other, true), ("/synthetic", true),
            (container + "dev.hazakura.editor.next.dev/Data", true),
            (String(expected.dropFirst()), true), (expected + "/../Data", true),
        ] {
            #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) {
                _ = try HazakuraNextApp.makeCandidate(home: path, hasSandboxEntitlement: sandboxed,
                                                      lane: lane, title: "Synthetic candidate")
            }
        }
    }

    @Test func directCandidateSavesOriginalAndOffersRecoveryWithoutAssist() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let home = try fixture.makeHome(HazakuraNextApp.CandidateLane.direct.rawValue)
        let original = fixture.root.appending(path: "original.md")
        try Data("# 合成原本\r\n".utf8).write(to: original, options: .withoutOverwriting)
        let launch = try HazakuraNextApp.makeCandidate(home: home.path, hasSandboxEntitlement: true,
                                                     lane: .direct, title: "Synthetic candidate")
        defer { withExtendedLifetime(launch.lease) {} }
        let window = launch.delegate.prepareWindow()
        defer { window.close() }
        let session = try #require(launch.delegate.session)
        #expect(session.assistSystemCoordinator == nil)
        #expect(session.canRequestCoreAIManagement == false)
        let edit = try #require(launch.delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
        #expect(edit.item(withTitle: "選択範囲を自然な文に整える（オンデバイス）") == nil)
        #expect(edit.item(withTitle: "Core AIモデルを管理…") == nil)

        session.requestOpenForEditing()
        let open = try #require(session.openRequest)
        await session.openSelectedFileForEditing(open, choose: { _ in SelectedOpenAccess(url: original) })
        let tab = try #require(session.tabs.selectedTab)
        let edited = "# 合成原本\r\n追記\r\n"
        session.applyCommittedSource(edited, to: tab.id)
        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: original) == Data(edited.utf8))

        let recovery = DraftRecoveryStore(directory: home.appending(path: Self.recoveryLeaf, directoryHint: .isDirectory))
        let draft = RecoveryDraft(id: UUID(), revision: 1, source: "直接配布版の下書き")
        try await recovery.checkpoint(draft)
        let queue = try #require(session.recovery)
        #expect(try await queue.candidates().contains(draft))
    }

    @Test func eachLaneLazilyCreatesItsOwnHistoryWithoutChangingRecoveryOrOtherArchives() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let storeHome = try fixture.makeHome(Self.storeID)
        let qaHome = try fixture.makeHome(Self.qaID)
        let original = fixture.root.appending(path: "synthetic.md")
        let source = "# 合成原本\r\n"
        let originalBytes = Data(source.utf8)
        try originalBytes.write(to: original, options: .withoutOverwriting)
        let version = try await SelectedTextFile.read(from: original).version
        let key = try SavedVersionHistory.DocumentKey(exactFileURL: original, version: version)
        // Both seeds use the same document key, so using either archive by mistake is detectable.
        let oldDirectory = storeHome.appending(path: "Library/Application Support/previous-generation-history")
        let devDirectory = fixture.root.appending(path: "Library/Application Support/dev.hazakura.editor.next.dev.saved-version-history")
        var seededManifests: [(url: URL, bytes: Data)] = []
        for directory in [oldDirectory, devDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let history = SavedVersionHistoryStore(directory: directory)
            _ = try await history.record("既存の履歴", for: key, at: Self.time)
            let manifest = directory.appending(path: "versions.manifest")
            seededManifests.append((manifest, try Data(contentsOf: manifest)))
        }

        let store = try fixture.launch(home: storeHome, isStore: true)
        let qa = try fixture.launch(home: qaHome, isStore: false)
        defer { withExtendedLifetime((store.lease, qa.lease)) {} }
        let storeHistory = try #require(store.delegate.savedVersionHistoryStore)
        let qaHistory = try #require(qa.delegate.savedVersionHistoryStore)
        let storeDirectory = storeHome.appending(path: Self.historyLeaf, directoryHint: .isDirectory)
        let qaDirectory = qaHome.appending(path: Self.historyLeaf, directoryHint: .isDirectory)
        for home in [storeHome, qaHome] {
            let directory = home.appending(path: Self.recoveryLeaf, directoryHint: .isDirectory)
            let recovery = DraftRecoveryStore(directory: directory)
            try await recovery.checkpoint(RecoveryDraft(id: UUID(), revision: 1, source: "未保存の合成下書き"))
            let manifest = directory.appending(path: "drafts.manifest")
            seededManifests.append((manifest, try Data(contentsOf: manifest)))
        }
        #expect(FileManager.default.fileExists(atPath: storeDirectory.path) == false)
        #expect(FileManager.default.fileExists(atPath: qaDirectory.path) == false)
        let seededDirectories = try seededManifests.map { manifest in
            let directory = manifest.url.deletingLastPathComponent()
            return (directory, try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)))
        }

        #expect(try await storeHistory.versions(for: key) == [])
        let recorded = try await storeHistory.record(source, for: key, at: Self.time)
        #expect(try await SavedVersionHistoryStore(directory: storeDirectory).versions(for: key) == [recorded])
        #expect(FileManager.default.fileExists(atPath: qaDirectory.path) == false)
        #expect(try await qaHistory.versions(for: key) == [])
        let qaRecorded = try await qaHistory.record("別IDの合成保存版", for: key, at: Self.time)
        #expect(try await SavedVersionHistoryStore(directory: qaDirectory).versions(for: key) == [qaRecorded])
        #expect(try await storeHistory.versions(for: key) == [recorded])
        for (manifest, bytes) in seededManifests {
            #expect(try Data(contentsOf: manifest) == bytes)
        }
        for (directory, names) in seededDirectories {
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) == names)
        }
        #expect(try Data(contentsOf: original) == originalBytes)
    }

    @Test func linkedHistoryLeafIsRejectedWithoutFollowingItOrDisablingRecovery() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let home = try fixture.makeHome(Self.qaID)
        let target = fixture.root.appending(path: "unrelated", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let link = home.appending(path: Self.historyLeaf)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let launch = try fixture.launch(home: home, isStore: false)
        defer { withExtendedLifetime(launch.lease) {} }
        let history = try #require(launch.delegate.savedVersionHistoryStore)
        let original = fixture.root.appending(path: "synthetic.md")
        try Data("合成原本\n".utf8).write(to: original, options: .withoutOverwriting)
        let version = try await SelectedTextFile.read(from: original).version
        let key = try SavedVersionHistory.DocumentKey(exactFileURL: original, version: version)
        await #expect(throws: DraftRecoveryStore.StoreError.unsafeLocation) {
            _ = try await history.record("到達してはいけない記録", for: key, at: Self.time)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        let recovery = home.appending(path: Self.recoveryLeaf, directoryHint: .isDirectory)
        let draft = RecoveryDraft(id: UUID(), revision: 1, source: "履歴とは別の復旧")
        let recoveryStore = DraftRecoveryStore(directory: recovery)
        try await recoveryStore.checkpoint(draft)
        #expect(try await recoveryStore.drafts() == [draft])
    }

    @MainActor private struct Fixture {
        let root: URL

        init() throws {
            let canonical = Darwin.realpath(FileManager.default.temporaryDirectory.path, nil)
            let resolved = try #require(canonical)
            defer { free(resolved) }
            root = URL(filePath: String(cString: resolved), directoryHint: .isDirectory)
                .appending(path: "hazakura-candidate-history-\(UUID())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func makeHome(_ id: String) throws -> URL {
            let home = root.appending(path: "Library/Containers/\(id)/Data", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            return home
        }

        func launch(home: URL, isStore: Bool) throws
            -> (delegate: ScratchApplicationDelegate, lease: DraftRecoveryStore.ApplicationSession) {
            try HazakuraNextApp.makeCandidate(home: home.path, hasSandboxEntitlement: true,
                                              lane: isStore ? .store : .deviceQA, title: "Synthetic candidate")
        }

        func cleanUp() {
            guard let resolved = Darwin.realpath(root.path, nil) else { return }
            defer { free(resolved) }
            if String(cString: resolved).utf8.elementsEqual(root.path.utf8) {
                try? FileManager.default.removeItem(at: root)
            }
        }
    }
}
