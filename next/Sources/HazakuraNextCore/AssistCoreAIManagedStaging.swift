import Darwin
import Foundation
import System

extension AssistCoreAIManagedPayload {
    enum StagingError: Error, Equatable {
        case invalidDirectory, alreadyExists, outputUnavailable, invalidPayload, cleanupFailed
    }

    private static let stageDirectoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC

    /// Call only after the signed service bootstrap is verified.
    package static func prepareServiceStageParent() throws -> URL {
        try prepareStageParent(leaf: "dev.hazakura.editor.next.core-ai.service.dev.stage")
    }

    /// The configured host stages into its own leaf on an explicit generation request.
    package static func prepareHostStageParent() throws -> URL {
        try prepareStageParent(leaf: "dev.hazakura.editor.next.dev.core-ai.host.stage")
    }

    /// Foundation supplies the current process's user caches location, not proof of sandboxing.
    private static func prepareStageParent(leaf: String) throws -> URL {
        try AssistCoreAIAssetInventory.withoutMaterialization {
            let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: false)
            try validateRoot(caches)
            let parent = try openPhysicalStageDirectory(at: caches)
            defer { _ = Darwin.close(parent) }
            let parentInfo = try validateLocalOwnedDirectory(parent)
            // The caches directory may be readable by others, but only the owner may write to it.
            guard parentInfo.st_mode & 0o022 == 0 else { throw StagingError.invalidDirectory }

            guard mkdirat(parent, leaf, 0o700) == 0 || errno == EEXIST else {
                throw StagingError.outputUnavailable
            }
            // Never repair or remove an existing entry. Reopen and validate it
            // exactly as found, including after racing another initializer.
            let fd = openat(parent, leaf, stageDirectoryFlags)
            guard fd >= 0 else { throw StagingError.invalidDirectory }
            defer { _ = Darwin.close(fd) }
            let opened = try validateLocalOwnedDirectory(fd)
            guard opened.st_mode & 0o7777 == 0o700, opened.st_dev == parentInfo.st_dev,
                  matchesLeaf(opened, at: leaf, in: parent) else { throw StagingError.invalidDirectory }

            // Confirm that the full URL still names the pinned child.
            let url = caches.appending(component: leaf, directoryHint: .isDirectory)
            let namedFD = try openPhysicalStageDirectory(at: url)
            defer { _ = Darwin.close(namedFD) }
            let named = try validateLocalOwnedDirectory(namedFD)
            guard named.st_mode & 0o7777 == 0o700, named.st_dev == opened.st_dev,
                  named.st_ino == opened.st_ino else { throw StagingError.invalidDirectory }
            return url
        }
    }

    /// `parent` must be a stable, private directory under the caller's control.
    /// `openFile` transfers an independently opened descriptor for each pin.
    /// `use` must read only, await all consumers (including loader teardown), and
    /// not retain the URL or start work that outlives this scope. Cancellation
    /// does not remove the tree until `use` returns or throws.
    static func withStagedTree<Result>(
        _ files: [FilePin], in parent: URL,
        openFile: (String) throws -> FileDescriptor,
        use: (URL) async throws -> Result
    ) async throws -> Result {
        try await withTransferStage(files, in: parent, openFile: openFile) { stage in
            try await use(stage.root)
        }
    }

    static func withTransferStage<Result>(
        _ files: [FilePin], in parent: URL, openFile: (String) throws -> FileDescriptor,
        use: (TransferStage) async throws -> Result
    ) async throws -> Result {
        try await withPreparedStage(files, in: parent, prepare: { contents, paths, parentFD, leaf in
            let rootFD = try contents.createRoot(leaf, in: parentFD)
            try contents.stage(files, paths: paths, in: rootFD, openFile: openFile)
        }, use: use)
    }

    // Unlike the URL used by the local loader, this carries the observed version
    // of each sealed file all the way to the actual descriptor opening.
    struct TransferStage: Sendable {
        let root: URL
        fileprivate let versions: [String: SelectedTextFile.Version]

        func open(_ pin: FilePin) throws -> FileDescriptor {
            guard let version = versions[pin.path] else { throw StagingError.invalidPayload }
            return try openPrivateStageFile(pin, in: root, matching: version)
        }
    }

    static func withStagedExternalFiles<Result>(
        in parent: URL,
        beginSourceAccess: () throws -> URL, endSourceAccess: (URL) -> Void,
        use: (URL) async throws -> Result
    ) async throws -> Result {
        try await withStagedExternalFiles(pinnedFiles, in: parent, beginSourceAccess: beginSourceAccess,
                                          endSourceAccess: endSourceAccess, use: use)
    }

    static func withStagedExternalFiles<Result>(
        _ files: [FilePin], in parent: URL,
        beginSourceAccess: () throws -> URL, endSourceAccess: (URL) -> Void,
        use: (URL) async throws -> Result
    ) async throws -> Result {
        try await withExternalTransferStage(files, in: parent, beginSourceAccess: beginSourceAccess,
                                            endSourceAccess: endSourceAccess) { stage in
            try await use(stage.root)
        }
    }

    static func withExternalTransferStage<Result>(
        _ files: [FilePin] = pinnedFiles, in parent: URL,
        beginSourceAccess: () throws -> URL, endSourceAccess: (URL) -> Void,
        use: (TransferStage) async throws -> Result
    ) async throws -> Result {
        let inventory = try AssistCoreAIAssetInventory(paths: files.map { try $0.pathComponents() })
        return try await withPreparedStage(files, in: parent, prepare: { contents, paths, parentFD, leaf in
            let root = try beginSourceAccess()
            defer { endSourceAccess(root) }
            try validateRoot(root)
            let unchanged = try inventory.verifyingUnchanged(in: root) { versions in
                var parentInfo = stat()
                guard fstat(parentFD, &parentInfo) == 0 else { throw StagingError.invalidDirectory }
                let parentVersion = SelectedTextFile.Version(parentInfo)
                // An unexpected directory under the source was already refused by
                // the inventory. Also rule out the source root and listed subfolders.
                guard !versions.values.contains(where: { $0.identifiesSameObject(as: parentVersion) }) else {
                    throw StagingError.invalidDirectory
                }
                let rootFD = try contents.createRoot(leaf, in: parentFD)
                try contents.stage(files, paths: paths, in: rootFD, expectedVersions: versions) { path in
                    guard let version = versions["/" + path] else { throw StagingError.invalidPayload }
                    return try openObservedExternalFile(path, in: root, version: version)
                }
                return true
            }
            guard unchanged else { throw StagingError.invalidPayload }
        }, use: use)
    }

    private static func openObservedExternalFile(
        _ path: String, in root: URL, version: SelectedTextFile.Version
    ) throws -> FileDescriptor {
        let url = path.split(separator: "/").reduce(root) {
            $0.appending(component: String($1), directoryHint: .notDirectory)
        }
        return try SelectedFileBytes.withSelectedDescriptor(from: url) { fd, info, revalidate in
            guard info.st_mode & S_IFMT == S_IFREG, SelectedTextFile.Version(info) == version else {
                throw SelectedTextFile.ReadError.changedWhileReading
            }
            try revalidate(version)
            // The staging code owns the duplicate. No other reader uses its offset.
            let retained = fcntl(fd, F_DUPFD_CLOEXEC, 0)
            guard retained >= 0 else { throw SelectedTextFile.ReadError.accessDenied }
            return FileDescriptor(rawValue: retained)
        }
    }

    /// Synchronously fills an unpublished tree before lending its URL to `use`.
    private static func withPreparedStage<Result>(
        _ files: [FilePin], in parent: URL,
        prepare: (inout StageContents, [[Substring]], Int32, String) throws -> Void,
        use: (TransferStage) async throws -> Result
    ) async throws -> Result {
        try validateRoot(parent)
        guard !files.isEmpty else { throw StagingError.invalidPayload }
        let paths = try files.map { try $0.pathComponents() }
        _ = try AssistCoreAIAssetInventory(paths: paths)

        let parentFD = try AssistCoreAIAssetInventory.withoutMaterialization {
            try openStageDirectory(at: parent)
        }
        defer { _ = Darwin.close(parentFD) }
        try Task.checkCancellation()
        let leaf = "hazakura-model-stage-" + UUID().uuidString
        let root = parent.appending(component: leaf, directoryHint: .isDirectory)

        var contents = StageContents()
        defer { contents.closeDirectories() }
        let result: Result
        do {
            try AssistCoreAIAssetInventory.withoutMaterialization {
                try prepare(&contents, paths, parentFD, leaf)
                guard let rootFD = contents.rootFD else { throw StagingError.invalidDirectory }
                // The loader uses a URL, not the working descriptors. Reopen it
                // without following aliases and check it names our new directory.
                let namedFD = try openStageDirectory(at: root)
                defer { _ = Darwin.close(namedFD) }
                var opened = stat()
                var named = stat()
                guard fstat(rootFD, &opened) == 0, fstat(namedFD, &named) == 0,
                      opened.st_dev == named.st_dev, opened.st_ino == named.st_ino else {
                    throw StagingError.invalidDirectory
                }
            }
            try Task.checkCancellation()
            result = try await use(TransferStage(root: root, versions: contents.versions))
            try Task.checkCancellation()
        } catch {
            // Preserve the original failure, but do not reuse this tree if the
            // filesystem refuses removal (or if this process terminates first).
            if let rootFD = contents.rootFD { _ = contents.discard(rootName: leaf, root: rootFD, in: parentFD) }
            throw error
        }
        guard let rootFD = contents.rootFD, contents.discard(rootName: leaf, root: rootFD, in: parentFD) else {
            throw StagingError.cleanupFailed
        }
        try Task.checkCancellation()
        return result
    }

    private struct StageContents {
        private struct Directory {
            let name: String
            let parent: Int32
            let fd: Int32
        }

        private(set) var rootFD: Int32?
        private(set) var versions: [String: SelectedTextFile.Version] = [:]
        private var directories: [Directory] = []
        private var files: [(name: String, parent: Int32, created: stat)] = []

        mutating func createRoot(_ leaf: String, in parent: Int32) throws -> Int32 {
            guard rootFD == nil else { throw StagingError.invalidDirectory }
            try Task.checkCancellation()
            let fd = try createStageDirectory(leaf, in: parent)
            rootFD = fd
            return fd
        }

        mutating func stage(
            _ pins: [FilePin], paths: [[Substring]], in root: Int32,
            expectedVersions: AssistCoreAIAssetInventory.Versions? = nil,
            openFile: (String) throws -> FileDescriptor
        ) throws {
            var byPath: [String: Int32] = [:]
            for (pin, path) in zip(pins, paths) {
                try Task.checkCancellation()
                var parent = root
                var key = ""
                for component in path.dropLast() {
                    let name = String(component)
                    key += "/" + name
                    if let existing = byPath[key] {
                        parent = existing
                    } else {
                        let fd = try createStageDirectory(name, in: parent)
                        directories.append(Directory(name: name, parent: parent, fd: fd))
                        byPath[key] = fd
                        parent = fd
                    }
                }
                let expectedVersion = expectedVersions?["/" + pin.path]
                guard expectedVersions == nil || expectedVersion != nil else { throw StagingError.invalidPayload }
                let source = try openFile(pin.path)
                defer { try? source.close() }
                guard let sealed = try stageFile(pin, from: source, in: FileDescriptor(rawValue: parent),
                                                 expectedVersion: expectedVersion, onCreate: { name, info in
                    files.append((name, parent, info))
                }) else { throw StagingError.invalidPayload }
                versions[pin.path] = SelectedTextFile.Version(sealed)
            }
        }

        func discard(rootName: String, root: Int32, in parent: Int32) -> Bool {
            // Unlink only recorded creations that still match, using the
            // open parents. Do not follow the returned URL or traverse new names.
            (try? AssistCoreAIAssetInventory.withoutMaterialization {
                guard matchesDirectory(root, at: rootName, in: parent), directories.allSatisfy({
                    matchesDirectory($0.fd, at: $0.name, in: $0.parent)
                }) else { return false }
                var success = true
                for file in files {
                    var named = stat()
                    if fstatat(file.parent, file.name, &named, AT_SYMLINK_NOFOLLOW) != 0 {
                        if errno != ENOENT { success = false }
                    } else if named.st_dev != file.created.st_dev || named.st_ino != file.created.st_ino
                                || unlinkat(file.parent, file.name, 0) != 0 {
                        success = false
                    }
                }
                for directory in directories.reversed() {
                    if unlinkat(directory.parent, directory.name, AT_REMOVEDIR) != 0 { success = false }
                }
                if unlinkat(parent, rootName, AT_REMOVEDIR) != 0 { success = false }
                return success
            }) ?? false
        }

        func closeDirectories() {
            for directory in directories.reversed() { _ = Darwin.close(directory.fd) }
            if let rootFD { _ = Darwin.close(rootFD) }
        }

        private func matchesDirectory(_ fd: Int32, at name: String, in parent: Int32) -> Bool {
            var info = stat()
            return fstat(fd, &info) == 0 && matchesLeaf(info, at: name, in: parent)
        }
    }

    /// Reopen only a fixed leaf of a borrowed private copy for transfer. The
    /// recipient still verifies the digest while constructing its own stage.
    private static func openPrivateStageFile(
        _ pin: FilePin, in root: URL, matching version: SelectedTextFile.Version
    ) throws -> FileDescriptor {
        try validateRoot(root)
        let components = try pin.pathComponents()
        guard let leaf = components.last else { throw StagingError.invalidPayload }
        let parent = components.dropLast().reduce(root) {
            $0.appending(component: String($1), directoryHint: .isDirectory)
        }
        return try AssistCoreAIAssetInventory.withoutMaterialization {
            let directory = try openStageDirectory(at: parent)
            defer { _ = Darwin.close(directory) }
            let fd = openat(directory, String(leaf), O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY)
            guard fd >= 0 else { throw StagingError.outputUnavailable }
            do {
                let info = try validateOutput(fd, mode: 0o400, bytes: pin.byteCount)
                guard info.st_flags & UInt32(SF_DATALESS) == 0,
                      SelectedTextFile.Version(info) == version,
                      matchesLeaf(info, at: String(leaf), in: directory) else {
                    throw StagingError.outputUnavailable
                }
                return FileDescriptor(rawValue: fd)
            } catch {
                _ = Darwin.close(fd)
                throw error
            }
        }
    }

    private static func openPhysicalStageDirectory(at url: URL) throws -> Int32 {
        let fd = url.withUnsafeFileSystemRepresentation {
            $0.map { Darwin.open($0, stageDirectoryFlags) } ?? -1
        }
        guard fd >= 0 else { throw StagingError.invalidDirectory }
        return fd
    }

    private static func openStageDirectory(at url: URL) throws -> Int32 {
        let fd = try openPhysicalStageDirectory(at: url)
        do {
            try validatePrivateDirectory(fd)
            return fd
        } catch {
            _ = Darwin.close(fd)
            throw error
        }
    }

    private static func createStageDirectory(_ name: String, in parent: Int32) throws -> Int32 {
        guard mkdirat(parent, name, 0o700) == 0 else {
            throw errno == EEXIST ? StagingError.alreadyExists : StagingError.outputUnavailable
        }
        let fd = openat(parent, name, stageDirectoryFlags)
        do {
            guard fd >= 0 else { throw StagingError.invalidDirectory }
            try validatePrivateDirectory(fd)
            return fd
        } catch {
            // Only remove an empty directory here; no staged contents exist yet.
            _ = unlinkat(parent, name, AT_REMOVEDIR)
            if fd >= 0 { _ = Darwin.close(fd) }
            throw error
        }
    }

    /// Stages one pin into its already-open, private parent directory. The caller
    /// owns the unpublished tree, chooses the parent for this pin, and must keep
    /// other writers out of it. Cleanup is best effort: discard the entire tree
    /// on false or throw. Success checks the leaf only at that instant and does
    /// not authorize loading or publishing the tree. Both FDs are borrowed;
    /// the caller must own the source offset exclusively while we seek to zero
    /// and read. Call off the main actor for real assets.
    static func stageFile(_ pin: FilePin, from source: FileDescriptor, in directory: FileDescriptor) throws -> Bool {
        try stageFile(pin, from: source, in: directory, onCreate: { _, _ in }) != nil
    }

    private static func stageFile(
        _ pin: FilePin, from source: FileDescriptor, in directory: FileDescriptor,
        expectedVersion: SelectedTextFile.Version? = nil, onCreate: (String, stat) -> Void
    ) throws -> stat? {
        try Task.checkCancellation()
        guard let leaf = try pin.pathComponents().last.map(String.init) else {
            throw StagingError.outputUnavailable
        }
        let parent = directory.rawValue
        return try AssistCoreAIAssetInventory.withoutMaterialization {
            try validatePrivateDirectory(parent)
            try Task.checkCancellation()
            let output = openat(parent, leaf, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
            guard output >= 0 else {
                throw errno == EEXIST ? StagingError.alreadyExists : StagingError.outputUnavailable
            }
            var keep = false
            defer {
                if !keep {
                    var opened = stat()
                    if fstat(output, &opened) == 0, matchesLeaf(opened, at: leaf, in: parent) {
                        _ = unlinkat(parent, leaf, 0)
                    }
                }
                _ = Darwin.close(output)
            }

            var created = stat()
            guard fstat(output, &created) == 0 else { throw StagingError.outputUnavailable }
            onCreate(leaf, created)
            try validateOutput(output, mode: 0o600, bytes: 0)
            guard let digest = try SelectedFileBytes.hashManagedFile(
                source.rawValue, exactSize: pin.byteCount, expectedVersion: expectedVersion, consuming: {
                try writeAll($0, to: output)
            }), pin.matches(byteCount: pin.byteCount, digest: digest) else { return nil }

            try Task.checkCancellation()
            guard fchmod(output, 0o400) == 0 else { throw StagingError.outputUnavailable }
            try sync(output)
            let info = try validateOutput(output, mode: 0o400, bytes: pin.byteCount)
            guard matchesLeaf(info, at: leaf, in: parent) else { throw StagingError.outputUnavailable }
            try Task.checkCancellation()
            keep = true
            return info
        }
    }

    private static func validatePrivateDirectory(_ fd: Int32) throws {
        let info = try validateLocalOwnedDirectory(fd)
        guard info.st_mode & 0o777 == 0o700 else { throw StagingError.invalidDirectory }
    }

    private static func validateLocalOwnedDirectory(_ fd: Int32) throws -> stat {
        var info = stat()
        var volume = statfs()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_flags & UInt32(SF_DATALESS) == 0,
              fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              volume.f_flags & UInt32(MNT_UNION | MNT_IGNORE_OWNERSHIP) == 0, hasNoACL(fd) else {
            throw StagingError.invalidDirectory
        }
        return info
    }

    @discardableResult
    private static func validateOutput(_ fd: Int32, mode: mode_t, bytes: Int) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o777 == mode,
              info.st_nlink == 1, info.st_size == bytes, hasNoACL(fd) else {
            throw StagingError.outputUnavailable
        }
        return info
    }

    private static func hasNoACL(_ fd: Int32) -> Bool {
        if let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) {
            _ = acl_free(UnsafeMutableRawPointer(acl))
            return false
        }
        return errno == ENOENT
    }

    private static func matchesLeaf(_ opened: stat, at name: String, in directory: Int32) -> Bool {
        var named = stat()
        return fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0
            && named.st_dev == opened.st_dev && named.st_ino == opened.st_ino
    }

    private static func writeAll(_ bytes: UnsafeRawBufferPointer, to fd: Int32) throws {
        guard let base = bytes.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            let count = Darwin.write(fd, base.advanced(by: offset), bytes.count - offset)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw StagingError.outputUnavailable }
            offset += count
        }
    }

    private static func sync(_ fd: Int32) throws {
        while true {
            try Task.checkCancellation()
            if fsync(fd) == 0 { return }
            guard errno == EINTR else { throw StagingError.outputUnavailable }
        }
    }
}
