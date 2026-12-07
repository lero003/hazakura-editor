// Run only through test-local-image-file-access.sh on its fresh synthetic APFS image.
// This uses the real Core writers, not a picker, sandbox grant, or persisted recovery test.
import Darwin
import Foundation

@main
struct LocalImageFileAccessProbe {
    private enum Mode: String {
        case readOnly = "apfs-ro"
        case readWrite = "apfs-rw"
        case ignoringOwnership = "apfs-ignore-ownership"
    }

    private enum Failure: String, Error {
        case arguments, mount, fixture, reader, original, first, unexpected
    }

    private typealias Version = SelectedTextFile.Version
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private static let selected = "selected.md"
    private static let sibling = "unselected.md"
    private static let copy = "copy.md"
    private static let initial = "# Synthetic\n"
    private static let untouched = "# Unselected\n"
    private static let edited = "# Synthetic edited\n"
    private static let firstSource = "# First save\n"

    static func main() async {
        let args = CommandLine.arguments
        do {
            guard args.count == 3, let mode = Mode(rawValue: args[1]) else { throw Failure.arguments }
            let (read, original, first) = try await run(mode, path: args[2], executable: args[0])
            print("\(mode.rawValue) read=\(read) original=\(original) first=\(first)")
        } catch let failure as Failure {
            fail(failure)
        } catch {
            fail(.unexpected)
        }
    }

    private static func run(_ mode: Mode, path: String, executable: String) async throws -> (String, String, String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let prefix = "p0-local-media."
        guard parts.count >= 5, parts[0].isEmpty,
              !path.utf8.contains(0), parts.dropFirst().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              parts.suffix(4).prefix(2).elementsEqual(["next", ".build"]), parts.last == "apfs",
              parts[parts.count - 2].hasPrefix(prefix) else { throw Failure.arguments }
        let nonce = parts[parts.count - 2].dropFirst(prefix.count).utf8
        let workPath = parts.dropLast().joined(separator: "/")
        guard nonce.count == 6, nonce.allSatisfy({ byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }), executable.utf8.elementsEqual((workPath + "/probe").utf8) else { throw Failure.arguments }

        let work = Darwin.open(workPath, directoryFlags)
        guard work >= 0 else { throw Failure.mount }
        defer { _ = close(work) }
        var workInfo = stat()
        guard fstat(work, &workInfo) == 0, workInfo.st_uid == geteuid(), workInfo.st_mode & 0o7777 == 0o700 else {
            throw Failure.mount
        }
        let root = openat(work, "apfs", directoryFlags)
        guard root >= 0 else { throw Failure.mount }
        defer { _ = close(root) }
        var rootInfo = stat()
        guard fstat(root, &rootInfo) == 0, rootInfo.st_dev != workInfo.st_dev else { throw Failure.mount }
        let rootVersion = Version(rootInfo)

        func requireMount() throws {
            // Validate even the absolute name the production APIs will reopen, not just the pinned directory.
            var named = stat()
            guard fstatat(work, "apfs", &named, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                  named.st_mode & S_IFMT == S_IFDIR, Version(named).identifiesSameObject(as: rootVersion),
                  lstat(path, &named) == 0, named.st_mode & S_IFMT == S_IFDIR,
                  Version(named).identifiesSameObject(as: rootVersion) else { throw Failure.mount }
            try checkVolume(root, mode: mode, mountPath: path)
        }

        func fixture(_ name: String, source: String) throws -> Version {
            try exactFile(name, source: source, in: root, device: rootInfo.st_dev, mode: mode, mountPath: path)
        }

        try requireMount()
        let selectedVersion = try fixture(selected, source: initial)
        let siblingVersion = try fixture(sibling, source: untouched)
        guard !selectedVersion.identifiesSameObject(as: siblingVersion) else { throw Failure.fixture }
        try requireAbsent(copy, in: root)
        let originalURL = URL(filePath: path + "/" + selected, directoryHint: .notDirectory)
        let firstURL = URL(filePath: path + "/" + copy, directoryHint: .notDirectory)
        let baseline: SelectedTextFile
        do {
            baseline = try await SelectedTextFile.readForEditing(from: originalURL)
        } catch let error as SelectedTextFile.ReadError {
            return (readStatus(error), "notAttempted", "notAttempted")
        }
        guard baseline.version == selectedVersion, baseline.name == selected, baseline.source == initial,
              baseline.originalBytes == Data(initial.utf8), baseline.format.encoding == .utf8,
              baseline.selectedParentVersion?.identifiesSameObject(as: rootVersion) == true else { throw Failure.reader }

        var originalTabs = ScratchTabs(source: "")
        guard let id = originalTabs.openEditable(baseline), !originalTabs.selectedTabIsDirty,
              let draft = originalTabs.applyCommittedSource(edited, to: id),
              let attempt = originalTabs.prepareOriginalSave(for: id), attempt.draft == draft else { throw Failure.original }
        try requireMount()
        guard try fixture(selected, source: initial) == selectedVersion,
              try fixture(sibling, source: untouched) == siblingVersion else { throw Failure.fixture }
        try requireAbsent(copy, in: root)

        let original: String
        var originalSource = initial
        var originalVersion = selectedVersion
        do {
            let receipt = try await OriginalFileWriter.save(attempt, at: originalURL)
            switch receipt.outcome {
            case .saved(let saved):
                guard mode == .readWrite, saved.originalBytes == Data(edited.utf8),
                      !saved.version.identifiesSameObject(as: selectedVersion),
                      originalTabs.recordOriginalSave(attempt, receipt: receipt), !originalTabs.selectedTabIsDirty,
                      originalTabs.selectedTab?.originalSaveBaseline?.version == saved.version else { throw Failure.original }
                original = "saved"
                originalSource = edited
                originalVersion = saved.version
            case .unchanged: original = "unchanged"
            case .conflict: original = "conflict"
            case .unverifiedAfterReplacement:
                // Do not assert the original is unchanged or attempt any further write.
                guard mode == .readWrite, originalTabs.recoveryDraft(for: id) == draft else { throw Failure.original }
                try requireMount()
                guard try fixture(sibling, source: untouched) == siblingVersion else { throw Failure.fixture }
                try requireAbsent(copy, in: root)
                return ("ok", "unverifiedAfterReplacement", "notAttempted")
            }
        } catch let error as OriginalFileWriter.SaveError {
            original = originalStatus(error)
        } catch let error as SelectedTextCopyWriter.WriteError {
            // Distinguish the shared parent policy from a refusal by the original writer itself.
            original = mode == .ignoringOwnership ? "shared-" + writeStatus(error) : writeStatus(error)
        }
        if original != "saved" {
            guard originalTabs.recoveryDraft(for: id) == draft,
                  originalTabs.selectedTab?.originalSaveBaseline?.version == selectedVersion else { throw Failure.original }
        }

        try requireMount()
        guard try fixture(selected, source: originalSource) == originalVersion,
              try fixture(sibling, source: untouched) == siblingVersion else { throw Failure.fixture }
        try requireAbsent(copy, in: root)
        // First save is a different, unbound tab, not a fallback from an original-save refusal.
        var firstTabs = ScratchTabs(source: "")
        guard let firstID = firstTabs.selectedID, let firstDraft = firstTabs.applyCommittedSource(firstSource, to: firstID),
              let firstAttempt = firstTabs.prepareFirstSave(for: firstID), firstAttempt.draft == firstDraft else {
            throw Failure.first
        }
        let first: String
        do {
            let receipt = try await SelectedTextCopyWriter.writeFirstSave(firstAttempt, to: firstURL)
            switch receipt.outcome {
            case .saved(let saved):
                try requireMount()
                guard mode == .readWrite, saved.originalBytes == Data(firstSource.utf8),
                      try fixture(copy, source: firstSource) == saved.version,
                      firstTabs.recordFirstSave(firstAttempt, receipt: receipt), !firstTabs.selectedTabIsDirty,
                      firstTabs.selectedTab?.originalSaveBaseline?.version == saved.version else { throw Failure.first }
                first = "saved"
            case .unverifiedAfterPublication:
                guard mode == .readWrite else { throw Failure.first }
                first = "unverifiedAfterPublication"
            }
        } catch let error as SelectedTextCopyWriter.WriteError {
            try requireAbsent(copy, in: root)
            first = writeStatus(error)
        }
        if first != "saved" {
            guard firstTabs.recoveryDraft(for: firstID) == firstDraft,
                  firstTabs.selectedTab?.originalSaveBaseline == nil else { throw Failure.first }
        }
        try requireMount()
        guard try fixture(selected, source: originalSource) == originalVersion,
              try fixture(sibling, source: untouched) == siblingVersion else { throw Failure.fixture }
        return ("ok", original, first)
    }

    private static func checkVolume(_ fd: Int32, mode: Mode, mountPath: String) throws {
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              volume.f_flags & UInt32(MNT_UNION) == 0,
              (volume.f_flags & UInt32(MNT_RDONLY) != 0) == (mode == .readOnly),
              (volume.f_flags & UInt32(MNT_IGNORE_OWNERSHIP) != 0) == (mode == .ignoringOwnership),
              withUnsafeBytes(of: volume.f_fstypename, { $0.prefix { $0 != 0 }.elementsEqual("apfs".utf8) }),
              withUnsafeBytes(of: volume.f_mntonname, { $0.prefix { $0 != 0 }.elementsEqual(mountPath.utf8) }) else {
            throw Failure.mount
        }
    }

    private static func exactFile(_ name: String, source: String, in root: Int32, device: dev_t,
                                  mode: Mode, mountPath: String) throws -> Version {
        let expected = Data(source.utf8)
        func valid(_ info: stat) -> Bool {
            info.st_dev == device && info.st_uid == geteuid() && info.st_mode & S_IFMT == S_IFREG &&
                info.st_mode & 0o7777 == 0o600 && info.st_nlink == 1 && info.st_size == expected.count &&
                info.st_flags & UInt32(SF_DATALESS) == 0
        }
        var info = stat()
        guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0, valid(info) else { throw Failure.fixture }
        let named = Version(info)
        let fd = openat(root, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.fixture }
        defer { _ = close(fd) }
        guard fstat(fd, &info) == 0, valid(info), Version(info) == named else { throw Failure.fixture }
        try checkVolume(fd, mode: mode, mountPath: mountPath)
        var bytes = Data(count: expected.count)
        let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        guard count == expected.count, bytes == expected,
              fstat(fd, &info) == 0, valid(info), Version(info) == named,
              fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0, valid(info), Version(info) == named else {
            throw Failure.fixture
        }
        return named
    }

    private static func requireAbsent(_ name: String, in root: Int32) throws {
        var info = stat()
        guard fstatat(root, name, &info, AT_SYMLINK_NOFOLLOW_ANY) != 0, errno == ENOENT else { throw Failure.fixture }
    }

    private static func readStatus(_ error: SelectedTextFile.ReadError) -> String {
        switch error {
        case .invalidLocation: "invalidLocation"
        case .accessDenied: "accessDenied"
        case .notRegularFile: "notRegularFile"
        case .notDownloaded: "notDownloaded"
        case .changedWhileReading: "changedWhileReading"
        default: "invalidContent"
        }
    }

    private static func originalStatus(_ error: OriginalFileWriter.SaveError) -> String {
        switch error {
        case .selectionAccessDenied: "selectionAccessDenied"
        case .parentAccessDenied: "parentAccessDenied"
        case .materializationUnavailable: "materializationUnavailable"
        case .accessDenied: "accessDenied"
        case .coordinationFailed: "coordinationFailed"
        case .multipleNames: "multipleNames"
        case .unsupportedMetadata: "unsupportedMetadata"
        case .replacementFailed: "replacementFailed"
        }
    }

    private static func writeStatus(_ error: SelectedTextCopyWriter.WriteError) -> String {
        switch error {
        case .invalidLocation: "invalidLocation"
        case .accessDenied: "accessDenied"
        case .alreadyExists: "alreadyExists"
        default: "invalidContent"
        }
    }

    private static func fail(_ failure: Failure) -> Never {
        FileHandle.standardError.write(Data("Synthetic APFS probe failed: \(failure.rawValue).\n".utf8))
        exit(1)
    }
}
