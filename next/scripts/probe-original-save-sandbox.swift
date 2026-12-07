// Opt-in App Sandbox probe for a private local fixture, not a product or picker test.
import Darwin
import Foundation

@main
struct OriginalSaveSandboxProbe {
    private static let bundleID = "dev.hazakura.editor.next.original-save-probe.dev"
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private static let fileFlags = O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC
    private typealias Version = SelectedTextFile.Version

    private enum Failure: String, Error {
        case arguments, container, markerNotDenied, fixture, reader, recovery, copyWriter
        case selectionDenied, parentAccessDenied, policyDenied, coordinationFailed, metadataRejected, replacementFailed
        case metadataRefusalChangedState
        case parentMode, parentDenialControl, parentDenialMissing, parentDenialChangedState, parentRestore
        case edit, originalNotVerified, conflict, clobber, copyNotVerified, snapshot, cleanup, unexpected
    }

    static func main() async {
        do {
            try await run()
            print("Original save sandbox probe passed.")
        } catch let failure as Failure {
            fail(failure)
        } catch is SelectedTextFile.ReadError {
            fail(.reader)
        } catch is DraftRecoveryStore.StoreError {
            fail(.recovery)
        } catch let error as OriginalFileWriter.SaveError {
            switch error {
            case .selectionAccessDenied: fail(.selectionDenied)
            case .parentAccessDenied: fail(.parentAccessDenied)
            case .accessDenied, .materializationUnavailable: fail(.policyDenied)
            case .coordinationFailed: fail(.coordinationFailed)
            case .unsupportedMetadata, .multipleNames: fail(.metadataRejected)
            case .replacementFailed: fail(.replacementFailed)
            }
        } catch is SelectedTextCopyWriter.WriteError {
            fail(.copyWriter)
        } catch {
            fail(.unexpected)
        }
    }

    private static func run() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 2 else { throw Failure.arguments }
        let outsideMarker = arguments[1]
        let parts = outsideMarker.split(separator: "/", omittingEmptySubsequences: false)
        guard outsideMarker.hasPrefix("/"), parts.count > 1, !outsideMarker.utf8.contains(0),
              parts.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !outsideMarker.contains("/Library/Containers/") else { throw Failure.arguments }
        let bundle = Bundle.main
        let home = NSHomeDirectory()
        guard bundle.bundleIdentifier == bundleID, bundle.bundleURL.pathExtension == "app", home.hasPrefix("/"),
              home.hasSuffix("/Library/Containers/\(bundleID)/Data") else { throw Failure.container }
        let marker = bundle.bundleURL.deletingLastPathComponent().appending(path: "outside.marker")
        guard marker.path(percentEncoded: false).utf8.elementsEqual(outsideMarker.utf8) else { throw Failure.arguments }

        let homeFD = Darwin.open(home, directoryFlags)
        guard homeFD >= 0 else { throw Failure.container }
        defer { _ = close(homeFD) }
        var homeInfo = stat()
        var volume = statfs()
        guard fstat(homeFD, &homeInfo) == 0, homeInfo.st_uid == geteuid(), homeInfo.st_mode & 0o022 == 0,
              fstatfs(homeFD, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              volume.f_flags & UInt32(MNT_UNION | MNT_IGNORE_OWNERSHIP) == 0 else { throw Failure.container }

        // The harness checks that this sole outside file is synthetic and host-readable.
        let outside = Darwin.open(outsideMarker, O_RDONLY | fileFlags)
        let outsideError = errno
        if outside >= 0 { _ = close(outside) } // Never read from a control that unexpectedly opens.
        guard outside < 0, outsideError == EPERM || outsideError == EACCES else { throw Failure.markerNotDenied }

        let directory = "原本保存 #%.\(UUID().uuidString)"
        let (fixtureFD, fixtureVersion) = try makeDirectory(directory, in: homeFD, on: homeInfo.st_dev)
        defer { _ = close(fixtureFD) }
        let recoveryName = "recovery"
        let (recoveryFD, recoveryVersion) = try makeDirectory(recoveryName, in: fixtureFD, on: homeInfo.st_dev)
        defer { _ = close(recoveryFD) }
        let parentPath = "\(home)/\(directory)"
        let recovery = DraftRecoveryStore(directory: URL(filePath: "\(parentPath)/\(recoveryName)", directoryHint: .isDirectory))
        let leaf = "合成原稿 #%.md"
        let copyLeaf = "別名原稿 #%.md"
        let original = URL(filePath: "\(parentPath)/\(leaf)", directoryHint: .notDirectory)
        let copy = URL(filePath: "\(parentPath)/\(copyLeaf)", directoryHint: .notDirectory)
        let source = "# 合成原稿\r\n最初の行。\r\n"
        let initial = try writeFixture(source, at: leaf, in: fixtureFD)
        // Compare the OS attribute in memory; never log, write, or decode its value.
        var savedQuarantine = try quarantine(of: leaf, in: fixtureFD)
        var baseline = try await read(original, expecting: source)
        var tabs = ScratchTabs(source: "")
        guard baseline.version == initial, let id = tabs.openEditable(baseline), !tabs.selectedTabIsDirty else { throw Failure.edit }

        // Each save uses the same tab and the baseline the previous receipt established.
        for edit in [source + "一回目。\r\n", source + "一回目。\r\n二回目。\r\n"] {
            guard let draft = tabs.applyCommittedSource(edit, to: id),
                  let attempt = tabs.prepareOriginalSave(for: id), attempt.draft == draft,
                  attempt.baseline.version == baseline.version else { throw Failure.edit }
            try await recovery.checkpoint(draft)
            guard try await recovery.drafts() == [draft] else { throw Failure.recovery }
            let receipt: OriginalFileWriter.Receipt
            do {
                receipt = try await OriginalFileWriter.save(attempt, at: original)
            } catch OriginalFileWriter.SaveError.unsupportedMetadata {
                // Confirm that a pre-publication refusal left the protected version intact.
                guard let unchanged = try? await read(original, expecting: baseline.source), unchanged.version == baseline.version,
                      tabs.selectedID == id, tabs.recoveryDraft(for: id) == draft,
                      (try? await recovery.drafts()) == [draft],
                      let names = try? FileManager.default.contentsOfDirectory(atPath: parentPath),
                      Set(names) == Set([leaf, recoveryName]) else { throw Failure.metadataRefusalChangedState }
                throw Failure.metadataRejected
            }
            guard case let .saved(saved) = receipt.outcome,
                  !saved.version.identifiesSameObject(as: baseline.version),
                  tabs.recordOriginalSave(attempt, receipt: receipt), tabs.selectedID == id, !tabs.selectedTabIsDirty,
                  tabs.selectedTab?.originalSaveBaseline?.version == saved.version else { throw Failure.originalNotVerified }
            baseline = try await read(original, expecting: edit)
            guard baseline.version == saved.version, baseline.originalBytes == saved.originalBytes,
                  OriginalFileWriter.canInheritQuarantine(from: savedQuarantine, onNewFile: try quarantine(of: leaf, in: fixtureFD))
            else { throw Failure.snapshot }
            savedQuarantine = try quarantine(of: leaf, in: fixtureFD)
            guard try await recovery.discard(draft), try await recovery.drafts().isEmpty else { throw Failure.recovery }
        }

        let unsaved = baseline.source + "手元の追記。\r\n"
        guard let draft = tabs.applyCommittedSource(unsaved, to: id),
              let attempt = tabs.prepareOriginalSave(for: id), attempt.draft == draft,
              attempt.baseline.version == baseline.version else { throw Failure.edit }
        try await recovery.checkpoint(draft)
        guard try await recovery.drafts() == [draft] else { throw Failure.recovery }

        func verifyRestrictedParentState() async throws {
            let unchanged = try await read(original, expecting: baseline.source)
            guard unchanged.version == baseline.version, unchanged.originalBytes == baseline.originalBytes,
                  unchanged.selectedParentVersion?.identifiesSameObject(as: fixtureVersion) == true,
                  try quarantine(of: leaf, in: fixtureFD) == savedQuarantine,
                  tabs.selectedID == id, tabs.selectedTabIsDirty, tabs.recoveryDraft(for: id) == draft,
                  tabs.selectedTab?.originalSaveBaseline?.version == baseline.version,
                  try await recovery.drafts() == [draft],
                  matchesPrivateDirectory(fixtureFD, named: directory, in: homeFD, version: fixtureVersion, mode: 0o500),
                  Set(try FileManager.default.contentsOfDirectory(atPath: parentPath)) == Set([leaf, recoveryName])
            else { throw Failure.parentDenialChangedState }
        }

        // Restrict just the pinned, newly made fixture parent. Its child remains writable;
        // this is a POSIX permission denial inside the container, not a picker-grant test.
        guard matchesPrivateDirectory(fixtureFD, named: directory, in: homeFD, version: fixtureVersion, mode: 0o700),
              fchmod(fixtureFD, 0o500) == 0 else { throw Failure.parentMode }
        var restored = false
        let denialResult: Result<Void, any Error>
        do {
            defer { restored = fchmod(fixtureFD, 0o700) == 0 }
            do {
                try await verifyRestrictedParentState()
                do {
                    // Prove the exact original can still be opened read/write without writing it.
                    let fd = openat(fixtureFD, leaf, O_RDWR | fileFlags)
                    guard fd >= 0 else { throw Failure.parentDenialControl }
                    defer { _ = close(fd) }
                    var info = stat()
                    guard fstat(fd, &info) == 0, Version(info) == baseline.version,
                          namedVersion(leaf, in: fixtureFD, type: S_IFREG) == baseline.version
                    else { throw Failure.parentDenialControl }
                }
                let controlLeaf = ".hazakura-save-control-" + UUID().uuidString
                let stageControl = mkdirat(fixtureFD, controlLeaf, 0o700)
                let stageError = errno
                guard stageControl < 0, stageError == EACCES || stageError == EPERM
                else { throw Failure.parentDenialControl }
                do {
                    _ = try await OriginalFileWriter.save(attempt, at: original)
                    throw Failure.parentDenialMissing
                } catch OriginalFileWriter.SaveError.parentAccessDenied {
                    // The parent could be opened, but the OS denied stage creation.
                } catch SelectedTextCopyWriter.WriteError.accessDenied {
                    // The shared parent policy can also reject before staging.
                }
                guard let deniedSaveAs = tabs.prepareFirstSave(for: id, replacingBinding: true),
                      deniedSaveAs.draft == draft else { throw Failure.edit }
                do {
                    _ = try await SelectedTextCopyWriter.writeFirstSave(deniedSaveAs, to: copy)
                    throw Failure.parentDenialMissing
                } catch SelectedTextCopyWriter.WriteError.accessDenied {
                    // An unused name in the same parent cannot be published either.
                }
                try await verifyRestrictedParentState()

                // Use the same independent copy API as the editor. Keep the original tab dirty and bound.
                guard matchesPrivateDirectory(recoveryFD, named: recoveryName, in: fixtureFD,
                                              version: recoveryVersion, mode: 0o700) else { throw Failure.fixture }
                let backupLeaf = "救出コピー #%." + UUID().uuidString + ".md"
                let backup = URL(filePath: "\(parentPath)/\(recoveryName)/\(backupLeaf)", directoryHint: .notDirectory)
                try await SelectedTextCopyWriter.write(source: draft.source, encoding: baseline.format.encoding, to: backup)
                let rescued = try await read(backup, expecting: draft.source)
                guard rescued.selectedParentVersion?.identifiesSameObject(as: recoveryVersion) == true,
                      !rescued.version.identifiesSameObject(as: baseline.version) else { throw Failure.copyNotVerified }
                guard namedVersion(backupLeaf, in: recoveryFD, type: S_IFREG) == rescued.version,
                      unlinkat(recoveryFD, backupLeaf, 0) == 0 else { throw Failure.cleanup }
                try await verifyRestrictedParentState()
                denialResult = .success(())
            } catch {
                denialResult = .failure(error)
            }
        }
        guard restored, matchesPrivateDirectory(fixtureFD, named: directory, in: homeFD,
                                                version: fixtureVersion, mode: 0o700) else { throw Failure.parentRestore }
        try denialResult.get()

        // A separate POSIX fixture write, not a writer hook or a simulated receipt.
        let external = "# 別の書込み\r\n元の名前で変更済み。\r\n"
        let changed = try writeFixture(external, at: leaf, in: fixtureFD, replacing: baseline.version)
        let conflict = try await OriginalFileWriter.save(attempt, at: original)
        guard case .conflict = conflict.outcome, !tabs.recordOriginalSave(attempt, receipt: conflict),
              tabs.selectedID == id, tabs.recoveryDraft(for: id) == draft,
              tabs.selectedTab?.originalSaveBaseline?.version == baseline.version,
              try await read(original, expecting: external).version == changed,
              try await recovery.drafts() == [draft] else { throw Failure.conflict }

        guard let saveAs = tabs.prepareFirstSave(for: id, replacingBinding: true), saveAs.draft == draft else { throw Failure.edit }
        do {
            _ = try await SelectedTextCopyWriter.writeFirstSave(saveAs, to: original)
            throw Failure.clobber
        } catch SelectedTextCopyWriter.WriteError.alreadyExists {
            guard try await read(original, expecting: external).version == changed,
                  try await recovery.drafts() == [draft] else { throw Failure.clobber }
        }
        let receipt = try await SelectedTextCopyWriter.writeFirstSave(saveAs, to: copy)
        guard case let .saved(saved) = receipt.outcome, tabs.recordFirstSave(saveAs, receipt: receipt),
              tabs.selectedID == id, !tabs.selectedTabIsDirty,
              tabs.selectedTab?.originalSaveBaseline?.version == saved.version else { throw Failure.copyNotVerified }
        let reopened = try await read(copy, expecting: unsaved)
        guard reopened.version == saved.version, reopened.originalBytes == saved.originalBytes,
              try await read(original, expecting: external).version == changed else { throw Failure.snapshot }
        guard try await recovery.discard(draft), try await recovery.drafts().isEmpty else { throw Failure.recovery }

        // Only this run's pinned directories and known synthetic files; no recursive cleanup.
        guard namedVersion(directory, in: homeFD, type: S_IFDIR)?.identifiesSameObject(as: fixtureVersion) == true,
              namedVersion(recoveryName, in: fixtureFD, type: S_IFDIR)?.identifiesSameObject(as: recoveryVersion) == true,
              namedVersion(leaf, in: fixtureFD, type: S_IFREG) == changed,
              namedVersion(copyLeaf, in: fixtureFD, type: S_IFREG) == reopened.version,
              unlinkat(fixtureFD, leaf, 0) == 0, unlinkat(fixtureFD, copyLeaf, 0) == 0 else { throw Failure.cleanup }
        for name in ["drafts.manifest", "drafts.lock"] {
            guard namedVersion(name, in: recoveryFD, type: S_IFREG) != nil,
                  unlinkat(recoveryFD, name, 0) == 0 else { throw Failure.cleanup }
        }
        guard unlinkat(fixtureFD, recoveryName, AT_REMOVEDIR) == 0, unlinkat(homeFD, directory, AT_REMOVEDIR) == 0
        else { throw Failure.cleanup }
    }

    private static func quarantine(of name: String, in directory: Int32) throws -> Data? {
        let fd = openat(directory, name, O_RDONLY | fileFlags)
        guard fd >= 0 else { throw Failure.snapshot }
        defer { _ = close(fd) }
        var bytes = Data(count: 4 * 1024)
        let count = bytes.withUnsafeMutableBytes { fgetxattr(fd, "com.apple.quarantine", $0.baseAddress, $0.count, 0, 0) }
        if count < 0, errno == ENOATTR { return nil }
        guard count > 0, count <= bytes.count else { throw Failure.snapshot }
        return bytes.prefix(count)
    }

    private static func bomBytes(_ source: String) -> Data {
        Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8)
    }

    private static func read(_ url: URL, expecting source: String) async throws -> SelectedTextFile {
        let file = try await SelectedTextFile.readForEditing(from: url)
        guard file.hasObservedParent, file.name.utf8.elementsEqual(url.lastPathComponent.utf8),
              file.source.utf8.elementsEqual(source.utf8), file.originalBytes == bomBytes(source),
              file.format.encoding == .utf8BOM, file.format.lineEndings == .crlf else { throw Failure.snapshot }
        return file
    }

    private static func makeDirectory(_ name: String, in parent: Int32, on device: dev_t) throws -> (Int32, Version) {
        guard mkdirat(parent, name, 0o700) == 0 else { throw Failure.fixture }
        let fd = openat(parent, name, directoryFlags)
        guard fd >= 0 else { throw Failure.fixture }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_dev == device,
              info.st_mode & 0o7777 == 0o700 else {
            _ = close(fd)
            throw Failure.fixture
        }
        return (fd, Version(info))
    }

    private static func matchesPrivateDirectory(_ fd: Int32, named name: String, in parent: Int32,
                                                version: Version, mode: mode_t) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              info.st_mode & 0o7777 == mode else { return false }
        let pinned = Version(info)
        return pinned.identifiesSameObject(as: version) && namedVersion(name, in: parent, type: S_IFDIR) == pinned
    }

    private static func namedVersion(_ name: String, in parent: Int32, type: mode_t) -> Version? {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              info.st_mode & S_IFMT == type, info.st_uid == geteuid() else { return nil }
        return Version(info)
    }

    private static func writeFixture(_ source: String, at leaf: String, in parent: Int32,
                                     replacing version: Version? = nil) throws -> Version {
        let flags = O_WRONLY | fileFlags | (version == nil ? O_CREAT | O_EXCL : 0)
        let fd = openat(parent, leaf, flags, 0o600)
        guard fd >= 0 else { throw Failure.fixture }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o7777 == 0o600,
              info.st_uid == geteuid(), info.st_nlink == 1 else { throw Failure.fixture }
        if let version {
            guard Version(info) == version, namedVersion(leaf, in: parent, type: S_IFREG) == version,
                  ftruncate(fd, 0) == 0 else { throw Failure.fixture }
        }
        let bytes = bomBytes(source)
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard written == bytes.count, fstat(fd, &info) == 0, info.st_size == bytes.count else { throw Failure.fixture }
        return Version(info)
    }

    private static func fail(_ failure: Failure) -> Never {
        FileHandle.standardError.write(Data("Original save sandbox probe failed: \(failure.rawValue).\n".utf8))
        exit(1)
    }
}
