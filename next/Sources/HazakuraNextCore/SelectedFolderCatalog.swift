import Darwin
import Foundation

/// Names and versions observed in one explicitly selected folder. No retained filesystem access.
public struct SelectedFolderCatalog: Sendable {
    public struct Entry: Identifiable, Sendable {
        /// The exact UTF-8 bytes supplied by the directory, not a normalized display key.
        public let id: Data
        public let name: String
        fileprivate let version: ObservedVersion

        var observedByteCount: Int { version.byteCount }

        package func identifiesSameFile(as file: SelectedTextFile) -> Bool {
            version.identifiesSameObject(as: file.version)
        }

        package func matchesWorkspaceTab(_ fingerprint: Data) -> Bool {
            version.workspaceTabFingerprint == fingerprint
        }

        private var renameExtension: String? {
            guard let suffix = SelectedFolderCatalog.asciiExtension(of: id),
                  ["md", "markdown", "txt"].contains(suffix) else { return nil }
            return suffix
        }

        package var supportsRename: Bool { renameExtension != nil }

        package func acceptsRename(to name: String) -> Bool {
            guard let renameExtension else { return false }
            return SelectedFolderCatalog.isValidNewLeaf(name) &&
                SelectedFolderCatalog.asciiExtension(of: name.utf8) == renameExtension
        }
    }

    public struct Subfolder: Identifiable, Sendable {
        public let id: Data
        public let name: String
        fileprivate let version: ObservedVersion
    }

    /// The validated name for display, or nil when the selection has no safe leaf name.
    public let folderName: String?
    public let entries: [Entry]
    public let subfolders: [Subfolder]
    public var names: [String] { entries.map(\.name) }
    /// Maximum visible files and eligible subfolders combined.
    public static let entryLimit = 512
    /// Maximum raw entries visited, including excluded names but not `.` and `..`.
    public static let scanLimit = 2_048

    package var workspaceRootFingerprint: Data { rootVersion.workspaceRootFingerprint }

    private let rootVersion: ObservedVersion
    private let rootVolume: RealVolume?
    // Present only when a pinned parent and its listed leaf were both checked.
    private let listedLeafID: Data?

    public enum ScanError: Error, Equatable {
        case invalidLocation, accessDenied, tooManyEntries, changedWhileScanning
        case entryNotListed, selectionChanged
    }

    @concurrent
    public static func read(from url: URL, includingSubfolders: Bool = false) async throws -> Self {
        try read(from: url, includingSubfolders: includingSubfolders, beforePathRevalidation: {})
    }

    /// Recheck the remembered directory identity before walking its entries.
    @concurrent
    package static func readRecentWorkspace(from url: URL, matching fingerprint: Data) async throws -> Self {
        try scanSelection(from: url, includingSubfolders: true, replacing: nil,
                          expectedFingerprint: fingerprint, beforePathRevalidation: {})
    }

    // Per-scan test seam. The directory descriptor remains pinned through both revalidation checks.
    static func read(from url: URL, includingSubfolders: Bool = false,
                     beforePathRevalidation: () throws -> Void) throws -> Self {
        try scanSelection(from: url, includingSubfolders: includingSubfolders, replacing: nil,
                          beforePathRevalidation: beforePathRevalidation)
    }

    /// Refresh a workspace list from the selected directory, allowing its contents
    /// to change but not its identity or its exact name in a listed parent.
    @concurrent
    public func refresh(from url: URL) async throws -> Self {
        try refresh(from: url, beforePathRevalidation: {})
    }

    /// Fast path for the visible sidebar. Observe only the directory's own metadata.
    /// Enumeration still goes through the same identity and volume checks as manual refresh.
    @concurrent
    package func refreshIfDirectoryChanged(from url: URL) async throws -> Self? {
        try await directoryContentsMayHaveChanged(at: url) ? try await refresh(from: url) : nil
    }

    /// Throws if the path no longer identifies the selected root. A content change
    /// alone does not invalidate the user's selection.
    @concurrent
    package func directoryContentsMayHaveChanged(at url: URL) async throws -> Bool {
        try Self.withFolderPath(url) { path, _ in
            var current = stat()
            guard fstatat(AT_FDCWD, path, &current, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                  current.st_mode & S_IFMT == S_IFDIR,
                  rootVersion.identifiesSameObject(as: ObservedVersion(current)) else {
                throw ScanError.selectionChanged
            }
            return rootVersion != ObservedVersion(current)
        }
    }

    func refresh(from url: URL, beforePathRevalidation: () throws -> Void) throws -> Self {
        try Self.scanSelection(from: url, includingSubfolders: true, replacing: self,
                               beforePathRevalidation: beforePathRevalidation)
    }

    private static func scanSelection(from url: URL, includingSubfolders: Bool, replacing previous: Self?,
                                      expectedFingerprint: Data? = nil,
                                      beforePathRevalidation: () throws -> Void) throws -> Self {
        try Task.checkCancellation()
        return try withFolderPath(url) { pathname, leaf in
            let folderName = leaf.flatMap { String(validating: $0, as: UTF8.self) }
                .flatMap { isSafeDisplayName($0) ? $0 : nil }
            let missing: ScanError = previous == nil && expectedFingerprint == nil ? .invalidLocation : .selectionChanged
            return try withOpenedFolder(at: pathname, invalid: missing) { fd, stream, before in
                let version = ObservedVersion(before)
                if let expectedFingerprint, version.workspaceRootFingerprint != expectedFingerprint {
                    throw ScanError.selectionChanged
                }
                if let previous {
                    guard version.identifiesSameObject(as: previous.rootVersion),
                          previous.listedLeafID.map({ leaf?.elementsEqual($0) == true && before.st_flags & UInt32(UF_HIDDEN) == 0 }) != false,
                          let volume = previous.rootVolume, realVolume(of: fd) == volume else {
                        throw ScanError.selectionChanged
                    }
                }
                let catalog = try scan(folderName: folderName, in: fd, stream: stream, version: version,
                                       includingSubfolders: includingSubfolders, listedLeafID: previous?.listedLeafID)

                try Task.checkCancellation()
                try beforePathRevalidation()
                try Task.checkCancellation()
                if let previous {
                    guard let volume = previous.rootVolume, catalog.rootVolume == volume,
                          realVolume(at: pathname, relativeTo: AT_FDCWD) == volume else {
                        throw ScanError.changedWhileScanning
                    }
                }
                let unchanged = folderMatches(version, at: pathname, pinned: fd)
                try Task.checkCancellation()
                guard unchanged else { throw ScanError.changedWhileScanning }
                return catalog
            }
        }
    }

    package enum CreateError: Error, Equatable {
        case invalidName, alreadyExists, accessDenied
    }

    /// Introduce only an empty Markdown file at the verified workspace root. The caller
    /// must supply and hold a fresh explicit picker grant; the catalog holds none.
    @concurrent
    package func createEmptyMarkdown(named name: String, in selectedRoot: URL) async throws {
        try createEmptyMarkdown(named: name, in: selectedRoot, beforeCommit: {})
    }

    package static func isValidNewMarkdownName(_ name: String) -> Bool {
        // For user-entered names, the dot must begin the visible suffix, not be part
        // of the preceding grapheme. Directory enumeration does not filter by suffix.
        isValidNewLeaf(name) && name.lowercased().hasSuffix(".md")
    }

    private static func isValidNewLeaf(_ name: String) -> Bool {
        let bytes = name.utf8
        return bytes.prefix(Int(NAME_MAX) + 1).count <= NAME_MAX && bytes.first != UInt8(ascii: ".") &&
            !bytes.contains(UInt8(ascii: "/")) && !bytes.contains(UInt8(ascii: ":")) && isSafeDisplayName(name)
    }

    func createEmptyMarkdown(named name: String, in selectedRoot: URL, beforeCommit: () throws -> Void) throws {
        try Task.checkCancellation()
        guard Self.isValidNewMarkdownName(name) else { throw CreateError.invalidName }
        guard listedLeafID == nil, let rootVolume else { throw ScanError.selectionChanged }
        try Self.withFolderPath(selectedRoot) { path, _ in
            try Self.withOpenedFolder(at: path, invalid: .selectionChanged) { fd, _, info in
                guard ObservedVersion(info) == rootVersion, Self.realVolume(of: fd) == rootVolume else {
                    throw ScanError.selectionChanged
                }
                try Self.createEmptyFile(named: name, in: fd, beforeCommit: beforeCommit) {
                    guard Self.realVolume(at: path, relativeTo: AT_FDCWD) == rootVolume,
                          Self.folderMatches(rootVersion, at: path, pinned: fd) else { throw ScanError.selectionChanged }
                }
            }
        }
    }

    /// Create in an expanded child only through a fresh selection of its listed parent.
    @concurrent
    package func createEmptyMarkdown(named name: String, inListedChild child: Self, from parent: URL) async throws {
        try createEmptyMarkdown(named: name, inListedChild: child, from: parent, beforeCommit: {})
    }

    func createEmptyMarkdown(named name: String, inListedChild child: Self, from parent: URL,
                             beforeCommit: () throws -> Void) throws {
        try Task.checkCancellation()
        guard Self.isValidNewMarkdownName(name) else { throw CreateError.invalidName }
        guard let index = subfolderIndex(identifying: child),
              subfolders[index].version == child.rootVersion else { throw ScanError.selectionChanged }
        try withListedSubfolder(subfolders[index], from: parent, allowsNewVersion: false) {
            parentFD, childFD, _, childInfo, revalidate in
            try Self.requireTrustedCreationFolder(parentFD)
            try Self.createEmptyFile(named: name, in: childFD, beforeCommit: beforeCommit) {
                try revalidate(ObservedVersion(childInfo))
            }
        }
    }

    private static func requireTrustedCreationFolder(_ fd: Int32) throws {
        do {
            _ = try SelectedTextCopyWriter.trustedParentInfo(fd)
        } catch {
            throw CreateError.accessDenied
        }
    }

    private static func createEmptyFile(named name: String, in fd: Int32, beforeCommit: () throws -> Void,
                                        revalidate: () throws -> Void) throws {
        try requireTrustedCreationFolder(fd)
        try beforeCommit()
        try Task.checkCancellation()
        try revalidate()
        try Task.checkCancellation()
        // The exclusive creation publishes zero bytes all at once. The checks are not a lock;
        // if a directory moves after validation the descriptor still refers to the original.
        let created = openat(fd, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard created >= 0 else {
            if errno == EEXIST { throw CreateError.alreadyExists }
            throw CreateError.accessDenied
        }
        _ = Darwin.close(created) // No subsequent check can turn publication into a failure.
    }

    package enum RenamePreflightError: Error, Equatable {
        case invalidName, alreadyExists, accessDenied
    }

    /// Check a prospective same-folder rename in a freshly selected workspace root.
    /// Metadata only: success neither performs the rename nor authorizes a later syscall.
    @concurrent
    package func preflightRename(_ id: Data, to proposedName: String, in selectedRoot: URL) async throws {
        try preflightRename(id, to: proposedName, in: selectedRoot, beforeRevalidation: {})
    }

    func preflightRename(_ id: Data, to proposedName: String, in selectedRoot: URL,
                         beforeRevalidation: () throws -> Void) throws {
        try Task.checkCancellation()
        let entry = try renameCandidate(id, to: proposedName)
        try withValidatedRootMutation(entry, to: proposedName, in: selectedRoot, beforeRevalidation: beforeRevalidation) {
            _, _, _, _, _ in
        }
    }

    package enum RenameOutcome: Equatable, Sendable {
        case renamed
        /// The syscall may have moved the file, but the resulting state could not be verified.
        case unconfirmed
    }

    /// Rename a listed text leaf in the selected root, without opening its contents.
    /// The caller must hold the explicit folder grant. No confirmation here grants future access.
    @concurrent
    package func renameEntry(_ id: Data, to proposedName: String, in selectedRoot: URL) async throws -> RenameOutcome {
        try renameEntry(id, to: proposedName, in: selectedRoot, beforeRevalidation: {})
    }

    func renameEntry(_ id: Data, to proposedName: String, in selectedRoot: URL,
                     beforeRevalidation: () throws -> Void = {}, afterCommit: () throws -> Void = {}) throws -> RenameOutcome {
        try Task.checkCancellation()
        let entry = try renameCandidate(id, to: proposedName)
        return try withValidatedRootMutation(entry, to: proposedName, in: selectedRoot, beforeRevalidation: beforeRevalidation) {
            fd, stream, leaf, source, revalidate in
            try Self.commitRename(leaf, to: proposedName, in: fd, stream: stream, source: source,
                                  folderVersion: rootVersion, afterCommit: afterCommit, revalidate: revalidate)
        }
    }

    /// Rename only a listed file in the direct child of the explicitly selected parent.
    /// The caller holds the parent grant; no child URL or filesystem access is retained here.
    @concurrent
    package func renameEntry(_ id: Data, to proposedName: String, inListedChild child: Self,
                             from selectedParent: URL) async throws -> RenameOutcome {
        try renameEntry(id, to: proposedName, inListedChild: child, from: selectedParent, beforeRevalidation: {})
    }

    func renameEntry(_ id: Data, to proposedName: String, inListedChild child: Self, from selectedParent: URL,
                     beforeRevalidation: () throws -> Void = {}, afterCommit: () throws -> Void = {}) throws -> RenameOutcome {
        try Task.checkCancellation()
        let entry = try child.renameCandidate(id, to: proposedName)
        guard let rootVolume, let index = subfolderIndex(identifying: child),
              subfolders[index].version == child.rootVersion else { throw ScanError.selectionChanged }
        return try withListedSubfolder(subfolders[index], from: selectedParent, allowsNewVersion: false) {
            parentFD, childFD, stream, childInfo, revalidate in
            func revalidateChild(_ version: ObservedVersion) throws {
                try Self.requireTrustedMutationFolder(parentFD)
                try revalidate(version)
            }
            return try Self.withValidatedMutation(entry, to: proposedName, in: childFD, stream: stream,
                                                folder: childInfo, volume: rootVolume,
                                                beforeRevalidation: beforeRevalidation, revalidate: revalidateChild) { leaf, source in
                try Self.commitRename(leaf, to: proposedName, in: childFD, stream: stream, source: source,
                                      folderVersion: child.rootVersion, afterCommit: afterCommit, revalidate: revalidateChild)
            }
        }
    }

    package enum TrashOutcome: Equatable, Sendable {
        case trashed, unconfirmed
    }

    /// The caller holds the selected folder access. This never falls back to deletion.
    @concurrent
    package func trashEntry(_ id: Data, inListedChild child: Self? = nil, from selectedParent: URL) async throws -> TrashOutcome {
        try trashEntry(id, inListedChild: child, from: selectedParent) { source in
            var resultingURL: NSURL?
            try FileManager.default.trashItem(at: source, resultingItemURL: &resultingURL)
            return resultingURL as URL?
        }
    }

    func trashEntry(_ id: Data, inListedChild child: Self? = nil, from selectedParent: URL,
                    beforeRevalidation: () throws -> Void = {}, moveToTrash: (URL) throws -> URL?) throws -> TrashOutcome {
        try Task.checkCancellation()
        let catalog = child ?? self
        guard let entry = catalog.entries.first(where: { $0.id == id }), entry.supportsRename else {
            throw ScanError.entryNotListed
        }
        func commit(_ fd: Int32, _ leaf: UnsafePointer<CChar>, _ source: stat,
                    _ revalidate: RevalidateFolder) throws -> TrashOutcome {
            // Foundation takes a URL rather than the pinned FD. Rejoin the exact listed bytes,
            // and do not hand off a URL if Foundation's filesystem representation differs.
            let url = try Self.withFolderPath(selectedParent) { parentPath, _ in
                var bytes = Data(bytes: parentPath, count: strlen(parentPath))
                if bytes.last != UInt8(ascii: "/") { bytes.append(UInt8(ascii: "/")) }
                if let childName = child?.listedLeafID {
                    bytes.append(childName)
                    bytes.append(UInt8(ascii: "/"))
                }
                bytes.append(entry.id)
                bytes.append(0)
                return try bytes.withUnsafeBytes { raw in
                    guard let path = raw.bindMemory(to: CChar.self).baseAddress else { throw ScanError.invalidLocation }
                    let url = URL(fileURLWithFileSystemRepresentation: path, isDirectory: false, relativeTo: nil)
                    let matches = url.withUnsafeFileSystemRepresentation { roundTrip in
                        roundTrip.map { strcmp(path, $0) == 0 } ?? false
                    }
                    guard matches else { throw ScanError.selectionChanged }
                    return url
                }
            }
            try revalidate(catalog.rootVersion)
            try Self.withFolderPath(url) { path, _ in
                var named = stat()
                guard Self.realVolume(at: path, relativeTo: AT_FDCWD) == catalog.rootVolume,
                      fstatat(AT_FDCWD, path, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                      ObservedVersion(named) == ObservedVersion(source) else { throw ScanError.selectionChanged }
            }
            try Task.checkCancellation()
            // No public URL-based API can bind that call to the checked inode/version.
            // An error or an unverified return URL does not justify repeating the move.
            guard let destination = try? moveToTrash(url) else { return .unconfirmed }
            var former = stat(), directory = stat()
            guard fstat(fd, &directory) == 0 else { return .unconfirmed }
            let freshVersion = ObservedVersion(directory)
            guard catalog.rootVersion.identifiesSameObject(as: freshVersion),
                  fstatat(fd, leaf, &former, AT_SYMLINK_NOFOLLOW_ANY) != 0, errno == ENOENT,
                  (try? Self.withFolderPath(destination) { path, _ in
                      var moved = stat()
                      return Self.realVolume(at: path, relativeTo: AT_FDCWD) == catalog.rootVolume &&
                          fstatat(AT_FDCWD, path, &moved, AT_SYMLINK_NOFOLLOW_ANY) == 0 &&
                          Self.matchesAfterMove(moved, expected: source)
                  }) == true,
                  (try? revalidate(freshVersion)) != nil else { return .unconfirmed }
            return .trashed
        }
        if let child {
            guard let rootVolume, let index = subfolderIndex(identifying: child),
                  subfolders[index].version == child.rootVersion else { throw ScanError.selectionChanged }
            return try withListedSubfolder(subfolders[index], from: selectedParent, allowsNewVersion: false) {
                parentFD, childFD, stream, info, revalidate in
                func revalidateChild(_ version: ObservedVersion) throws {
                    try Self.requireTrustedMutationFolder(parentFD)
                    try revalidate(version)
                }
                return try Self.withValidatedMutation(entry, to: nil, in: childFD, stream: stream,
                                                      folder: info, volume: rootVolume,
                                                      beforeRevalidation: beforeRevalidation, revalidate: revalidateChild) { leaf, source in
                    try commit(childFD, leaf, source, revalidateChild)
                }
            }
        }
        return try withValidatedRootMutation(entry, to: nil, in: selectedParent,
                                             beforeRevalidation: beforeRevalidation) { fd, _, leaf, source, revalidate in
            try commit(fd, leaf, source, revalidate)
        }
    }

    private typealias RevalidateFolder = (ObservedVersion) throws -> Void

    private static func commitRename(
        _ leaf: UnsafePointer<CChar>, to proposedName: String, in fd: Int32, stream: UnsafeMutablePointer<DIR>,
        source: stat, folderVersion: ObservedVersion, afterCommit: () throws -> Void, revalidate: RevalidateFolder
    ) throws -> RenameOutcome {
        // The destination is protected atomically. The source is not conditional on its
        // checked version; a noncooperating writer can still win between check and syscall.
        guard renameatx_np(fd, leaf, fd, proposedName, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
            switch errno {
            case EEXIST: throw RenamePreflightError.alreadyExists
            case ENOENT, ELOOP, ENOTDIR, ESTALE: throw ScanError.selectionChanged
            case EIO: return .unconfirmed // An I/O error does not establish that no name changed.
            default: throw RenamePreflightError.accessDenied
            }
        }

        do { try afterCommit() } catch { return .unconfirmed }
        // Rename changes ctime. Verify the identity and remaining observable version
        // fields and bracket the exact-name observation with the directory's new version.
        var former = stat(), destination = stat(), folder = stat()
        guard fstat(fd, &folder) == 0 else { return .unconfirmed }
        let freshVersion = ObservedVersion(folder)
        guard folderVersion.identifiesSameObject(as: freshVersion),
              (try? hasExactLeaf(Data(proposedName.utf8), in: stream)) == true,
              fstatat(fd, leaf, &former, AT_SYMLINK_NOFOLLOW_ANY) != 0, errno == ENOENT,
              fstatat(fd, proposedName, &destination, AT_SYMLINK_NOFOLLOW_ANY) == 0,
              matchesAfterMove(destination, expected: source),
              (try? revalidate(freshVersion)) != nil else { return .unconfirmed }
        return .renamed
    }

    private static func matchesAfterMove(_ actual: stat, expected: stat) -> Bool {
        SelectedTextFile.Version(actual).identifiesSameObject(as: SelectedTextFile.Version(expected)) &&
            actual.st_mode == expected.st_mode && actual.st_flags == expected.st_flags &&
            actual.st_nlink == expected.st_nlink && actual.st_uid == expected.st_uid && actual.st_gid == expected.st_gid &&
            actual.st_size == expected.st_size && actual.st_mtimespec.tv_sec == expected.st_mtimespec.tv_sec &&
            actual.st_mtimespec.tv_nsec == expected.st_mtimespec.tv_nsec
    }

    private func renameCandidate(_ id: Data, to proposedName: String) throws -> Entry {
        // Listing a filename does not widen the existing metadata-only rename scope.
        guard let entry = entries.first(where: { $0.id == id }), entry.supportsRename else {
            throw ScanError.entryNotListed
        }
        guard entry.acceptsRename(to: proposedName) else { throw RenamePreflightError.invalidName }
        return entry
    }

    private func withValidatedRootMutation<Result>(
        _ entry: Entry, to proposedName: String?, in selectedRoot: URL, beforeRevalidation: () throws -> Void,
        _ body: (Int32, UnsafeMutablePointer<DIR>, UnsafePointer<CChar>, stat, RevalidateFolder) throws -> Result
    ) throws -> Result {
        try Task.checkCancellation()
        guard listedLeafID == nil, let rootVolume else { throw ScanError.selectionChanged }
        return try Self.withFolderPath(selectedRoot) { path, _ in
            try Self.withOpenedFolder(at: path, invalid: .selectionChanged) { fd, stream, info in
                guard ObservedVersion(info) == rootVersion, Self.realVolume(of: fd) == rootVolume else {
                    throw ScanError.selectionChanged
                }
                func revalidate(_ version: ObservedVersion) throws {
                    guard Self.realVolume(at: path, relativeTo: AT_FDCWD) == rootVolume,
                          Self.folderMatches(version, at: path, pinned: fd) else { throw ScanError.selectionChanged }
                }
                return try Self.withValidatedMutation(entry, to: proposedName, in: fd, stream: stream,
                                                    folder: info, volume: rootVolume, beforeRevalidation: beforeRevalidation,
                                                    revalidate: revalidate) { leaf, source in
                    try body(fd, stream, leaf, source, revalidate)
                }
            }
        }
    }

    private static func requireTrustedMutationFolder(_ fd: Int32) throws {
        do { _ = try SelectedTextCopyWriter.trustedParentInfo(fd) }
        catch { throw RenamePreflightError.accessDenied }
    }

    private static func withValidatedMutation<Result>(
        _ entry: Entry, to proposedName: String?, in fd: Int32, stream: UnsafeMutablePointer<DIR>,
        folder: stat, volume: RealVolume, beforeRevalidation: () throws -> Void, revalidate: RevalidateFolder,
        _ body: (UnsafePointer<CChar>, stat) throws -> Result
    ) throws -> Result {
        var source = entry.id
        source.append(0)
        return try source.withUnsafeBytes { raw in
            guard let leaf = raw.bindMemory(to: CChar.self).baseAddress else { throw ScanError.entryNotListed }
            func requireSourceVersion() throws -> stat {
                var current = stat()
                guard fstatat(fd, leaf, &current, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                      current.st_mode & S_IFMT == S_IFREG, current.st_dev == folder.st_dev,
                      ObservedVersion(current) == entry.version else { throw ScanError.selectionChanged }
                guard current.st_flags & UInt32(SF_DATALESS) == 0, current.st_nlink == 1,
                      current.st_uid == geteuid() else { throw RenamePreflightError.accessDenied }
                return current
            }
            guard try hasExactLeaf(entry.id, in: stream) else { throw ScanError.selectionChanged }
            _ = try requireSourceVersion()
            try beforeRevalidation()
            try Task.checkCancellation()
            try requireTrustedMutationFolder(fd)
            guard try hasExactLeaf(entry.id, in: stream),
                  realVolume(at: leaf, relativeTo: fd) == volume else { throw ScanError.selectionChanged }
            if let proposedName {
                var destination = stat()
                if fstatat(fd, proposedName, &destination, AT_SYMLINK_NOFOLLOW_ANY) == 0 {
                    throw RenamePreflightError.alreadyExists
                }
                guard errno == ENOENT else { throw RenamePreflightError.accessDenied }
            }
            try revalidate(ObservedVersion(folder))
            let checkedSource = try requireSourceVersion()
            try Task.checkCancellation()
            return try body(leaf, checkedSource)
        }
    }

    package func identifiesParent(of file: SelectedTextFile) -> Bool {
        file.selectedParentVersion.map { rootVersion.identifiesSameObject(as: $0) } == true
    }

    /// Form the save URL only for the snapshot just read from the explicitly selected
    /// folder. The writer rechecks the pinned parent identity and file before writing.
    package func resolveOriginalURL(for id: Data, in folder: URL, reading file: SelectedTextFile) -> Result<URL, OriginalURLRefusal> {
        guard let entry = entries.first(where: { $0.id == id }) else { return .failure(.unknownEntry) }
        guard let parent = file.selectedParentVersion else { return .failure(.missingParentObservation) }
        guard rootVersion.matches(parent) else { return .failure(.parentChanged) }
        guard entry.version.matches(file.version) else { return .failure(.fileChanged) }
        guard file.name.utf8.elementsEqual(id) else { return .failure(.nameMismatch) }
        guard SelectedFileURL.isLocalAbsolute(folder) else { return .failure(.invalidFolderURL) }
        // File providers may list precomposed UTF-8. Appending a filesystem path component
        // can decompose it even when the selected directory contains the original spelling.
        guard let url = Self.listedChildURL(entry.name, in: folder),
              let destination = try? SelectedTextCopyWriter.Destination(url),
              destination.leaf.utf8.elementsEqual(id) else { return .failure(.invalidDestinationURL) }
        return .success(url)
    }

    package static func listedChildURL(_ name: String, in folder: URL) -> URL? {
        guard SelectedFileURL.isLocalAbsolute(folder), !name.isEmpty, name != ".", name != "..",
              !name.utf8.contains(0), !name.utf8.contains(47),
              let leaf = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        let base = folder.absoluteString
        return URL(string: base + (base.hasSuffix("/") ? "" : "/") + leaf)
    }

    /// Fixed, non-identifying reasons; never includes a URL, filename, or system error.
    package enum OriginalURLRefusal: Error, Equatable {
        case unknownEntry, missingParentObservation, parentChanged, fileChanged
        case nameMismatch, invalidFolderURL, invalidDestinationURL
    }


    package func originalURL(for id: Data, in folder: URL, reading file: SelectedTextFile) -> URL? {
        try? resolveOriginalURL(for: id, in: folder, reading: file).get()
    }

    /// Requires the folder URL from an explicit picker selection. The caller owns that
    /// selection's permission; neither the catalog nor the returned snapshot carries it forward.
    @concurrent
    public func readEntry(_ id: Data, from folder: URL) async throws -> SelectedTextFile {
        try readEntry(id, from: folder, beforePathRevalidation: {})
    }

    /// Reopen a listed file using its known legacy encoding, without decoder fallback.
    @concurrent
    package func readEntry(_ id: Data, from folder: URL,
                           legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding) async throws -> SelectedTextFile {
        try readEntry(id, from: folder, legacyEncoding: legacyEncoding, beforePathRevalidation: {})
    }

    // Per-read test seam after parsing, while both descriptors remain pinned.
    func readEntry(_ id: Data, from folder: URL, legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil,
                   beforePathRevalidation: () throws -> Void) throws -> SelectedTextFile {
        try withListedFile(id, from: folder, beforePathRevalidation: beforePathRevalidation) { entry, fd, before, parent in
            try SelectedTextFile.readPinned(fd, name: entry.name, before: before, legacyEncoding: legacyEncoding,
                                            selectedParentVersion: .init(parent)) { _ in }
        }
    }

    @concurrent
    package func readImageDocument(_ id: Data, from folder: URL) async throws -> LocalImagePreview {
        try withListedFile(id, from: folder, beforePathRevalidation: {}) { entry, fd, before, _ in
            let bytes: Data
            do { (bytes, _) = try SelectedFileBytes.readPinned(fd, before: before, byteLimit: LocalImagePreview.documentByteLimit) }
            catch SelectedTextFile.ReadError.tooLarge { throw LocalImagePreview.PreparationError.inputTooLarge }
            return try LocalImagePreview.prepareDocument(bytes, named: entry.name)
        }
    }

    private func withListedFile<T>(_ id: Data, from folder: URL, beforePathRevalidation: () throws -> Void,
                                   read: (Entry, Int32, stat, stat) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard let entry = entries.first(where: { $0.id == id }) else { throw ScanError.entryNotListed }
        return try Self.withFolderPath(folder) { pathname, _ in
            var named = stat()
            guard fstatat(AT_FDCWD, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                  ObservedVersion(named) == rootVersion else { throw ScanError.selectionChanged }
            guard named.st_flags & UInt32(SF_DATALESS) == 0 else { throw ScanError.accessDenied }

            return try Self.withOpenedFolder(at: pathname, invalid: .selectionChanged) { fd, stream, before in
                try withListedFile(entry, in: fd, stream: stream, before: before, read: read,
                              beforePathRevalidation: beforePathRevalidation) {
                    guard Self.folderMatches(rootVersion, at: pathname, pinned: fd) else { throw ScanError.selectionChanged }
                }
            }
        }
    }

    private func withListedFile<T>(_ entry: Entry, in fd: Int32, stream: UnsafeMutablePointer<DIR>, before: stat,
                                   read: (Entry, Int32, stat, stat) throws -> T, beforePathRevalidation: () throws -> Void,
                                   revalidateFolder: () throws -> Void) throws -> T {
        guard ObservedVersion(before) == rootVersion,
              try Self.hasExactLeaf(entry.id, in: stream) else { throw ScanError.selectionChanged }
        // A listed ID is a validated single leaf. Only its original bytes reach openat/fstatat.
        var leaf = entry.id
        leaf.append(0)
        return try leaf.withUnsafeBytes { raw in
            guard let name = raw.bindMemory(to: CChar.self).baseAddress else { throw ScanError.entryNotListed }
            try revalidateFolder()
            return try Self.readPinnedEntry(entry, named: name, in: fd, parent: before, read: read) { child in
                try beforePathRevalidation()
                try Task.checkCancellation()
                // A case/normalization-insensitive lookup may still find a renamed inode.
                // Recheck the exact leaf bytes and named entries before delivery. Not a lock.
                var namedChild = stat()
                var pinnedChild = stat()
                guard try Self.hasExactLeaf(entry.id, in: stream),
                      fstatat(fd, name, &namedChild, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                      ObservedVersion(namedChild) == entry.version,
                      fstat(child, &pinnedChild) == 0, ObservedVersion(pinnedChild) == entry.version else {
                    throw ScanError.selectionChanged
                }
                try revalidateFolder()
                try Task.checkCancellation()
            }
        }
    }

    /// Expand a single listed child from a parent URL that the caller has retained or
    /// explicitly reselected. The parent identity and the listed child are rechecked;
    /// no path or access is stored in the returned metadata.
    @concurrent
    public func readSubfolder(_ id: Data, from parent: URL) async throws -> Self {
        try readSubfolder(id, from: parent, beforePathRevalidation: {})
    }

    func readSubfolder(_ id: Data, from parent: URL, beforePathRevalidation: () throws -> Void) throws -> Self {
        try Task.checkCancellation()
        guard let child = subfolders.first(where: { $0.id == id }) else { throw ScanError.entryNotListed }
        return try scanSubfolder(child, from: parent, allowsNewVersion: false, beforePathRevalidation: beforePathRevalidation)
    }

    /// Renew the current child through the original listed leaf, never by a path to the child.
    @concurrent
    package func refreshSubfolder(_ previous: Self, from parent: URL) async throws -> Self {
        try Task.checkCancellation()
        guard let index = subfolderIndex(identifying: previous),
              subfolders[index].version == previous.rootVersion else { throw ScanError.selectionChanged }
        return try scanSubfolder(subfolders[index], from: parent, allowsNewVersion: true, beforePathRevalidation: {})
    }

    /// Advance only the known child row so returning to this parent permits reopening the updated child.
    package func updatingSubfolder(_ previous: Self, with refreshed: Self) -> Self? {
        guard let index = subfolderIndex(identifying: previous), subfolders[index].version == previous.rootVersion,
              refreshed.listedLeafID == previous.listedLeafID, refreshed.rootVolume == previous.rootVolume,
              refreshed.rootVersion.identifiesSameObject(as: previous.rootVersion) else { return nil }
        var updated = subfolders
        let row = updated[index]
        updated[index] = Subfolder(id: row.id, name: row.name, version: refreshed.rootVersion)
        return Self(folderName: folderName, entries: entries, subfolders: updated,
                    rootVersion: rootVersion, rootVolume: rootVolume, listedLeafID: listedLeafID)
    }

    private func subfolderIndex(identifying child: Self) -> Int? {
        guard let leafID = child.listedLeafID, let rootVolume, child.rootVolume == rootVolume else { return nil }
        return subfolders.firstIndex { $0.id == leafID && $0.version.identifiesSameObject(as: child.rootVersion) }
    }

    private func scanSubfolder(_ child: Subfolder, from parent: URL, allowsNewVersion: Bool,
                               beforePathRevalidation: () throws -> Void) throws -> Self {
        try withListedSubfolder(child, from: parent, allowsNewVersion: allowsNewVersion) {
            _, childFD, childStream, childInfo, revalidate in
            try Self.scanListedChild(child, in: childFD, stream: childStream, info: childInfo,
                                    beforePathRevalidation: beforePathRevalidation, revalidate: revalidate)
        }
    }

    private static func scanListedChild(_ child: Subfolder, in fd: Int32, stream: UnsafeMutablePointer<DIR>, info: stat,
                                        beforePathRevalidation: () throws -> Void = {}, revalidate: RevalidateFolder) throws -> Self {
        let version = ObservedVersion(info)
        try revalidate(version)
        let result = try scan(folderName: child.name, in: fd, stream: stream,
                              version: version, includingSubfolders: true, listedLeafID: child.id)
        try Task.checkCancellation()
        try beforePathRevalidation()
        try Task.checkCancellation()
        try revalidate(version)
        try Task.checkCancellation()
        return result
    }

    // Keep both descriptors live. Revalidation always binds the original parent and
    // exact child name, but can take the child's fresh version after a rename.
    private func withListedSubfolder<Result>(
        _ child: Subfolder, from parent: URL, allowsNewVersion: Bool,
        _ body: (Int32, Int32, UnsafeMutablePointer<DIR>, stat, RevalidateFolder) throws -> Result
    ) throws -> Result {
        try Self.withFolderPath(parent) { path, _ in
            var namedParent = stat()
            guard fstatat(AT_FDCWD, path, &namedParent, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                  ObservedVersion(namedParent) == rootVersion else { throw ScanError.selectionChanged }
            guard namedParent.st_flags & UInt32(SF_DATALESS) == 0 else { throw ScanError.accessDenied }
            return try Self.withOpenedFolder(at: path, invalid: .selectionChanged) { parentFD, parentStream, parentInfo in
                try withListedSubfolder(child, in: parentFD, stream: parentStream, info: parentInfo,
                                        allowsNewVersion: allowsNewVersion, revalidateParent: {
                    guard Self.realVolume(at: path, relativeTo: AT_FDCWD) == rootVolume,
                          Self.folderMatches(rootVersion, at: path, pinned: parentFD) else {
                        throw ScanError.selectionChanged
                    }
                }, body)
            }
        }
    }

    private func withListedSubfolder<Result>(
        _ child: Subfolder, in parentFD: Int32, stream: UnsafeMutablePointer<DIR>, info: stat,
        allowsNewVersion: Bool, revalidateParent: @escaping () throws -> Void,
        _ body: (Int32, Int32, UnsafeMutablePointer<DIR>, stat, RevalidateFolder) throws -> Result
    ) throws -> Result {
        guard ObservedVersion(info) == rootVersion,
              let volume = rootVolume, Self.realVolume(of: parentFD) == volume,
              try Self.hasExactLeaf(child.id, in: stream) else { throw ScanError.selectionChanged }
        var leaf = child.id
        leaf.append(0)
        return try leaf.withUnsafeBytes { raw in
            guard let name = raw.bindMemory(to: CChar.self).baseAddress else { throw ScanError.entryNotListed }
            var named = stat()
            guard fstatat(parentFD, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
                  named.st_flags & UInt32(UF_HIDDEN) == 0,
                  Self.realVolume(at: name, relativeTo: parentFD) == volume else {
                throw ScanError.selectionChanged
            }
            let namedVersion = ObservedVersion(named)
            let isExpectedChild = allowsNewVersion ? child.version.identifiesSameObject(as: namedVersion)
                                                   : child.version == namedVersion
            guard isExpectedChild else { throw ScanError.selectionChanged }
            return try Self.withOpenedFolder(at: name, relativeTo: parentFD, invalid: .selectionChanged) {
                childFD, childStream, opened in
                guard ObservedVersion(opened) == namedVersion, Self.realVolume(of: childFD) == volume else {
                    throw ScanError.selectionChanged
                }
                return try body(parentFD, childFD, childStream, opened) { version in
                    guard namedVersion.identifiesSameObject(as: version),
                          try Self.hasExactLeaf(child.id, in: stream),
                          Self.realVolume(at: name, relativeTo: parentFD) == volume,
                          Self.folderMatches(version, at: name, relativeTo: parentFD, pinned: childFD) else {
                        throw ScanError.selectionChanged
                    }
                    try revalidateParent()
                }
            }
        }
    }

    struct WorkspaceFolderStep: Sendable {
        let row: Subfolder
        let catalog: SelectedFolderCatalog
    }

    func checkWorkspaceRoot(from url: URL) throws {
        try withWorkspaceFolder(in: [], from: url) { try $0.revalidate() }
    }

    func readWorkspaceSubfolder(_ id: Data, in trail: ArraySlice<WorkspaceFolderStep>, from url: URL) throws -> Self {
        try withWorkspaceFolder(in: trail, from: url) { folder in
            guard let row = folder.catalog.subfolders.first(where: { $0.id == id }) else { throw ScanError.entryNotListed }
            return try folder.catalog.withListedSubfolder(row, in: folder.fd, stream: folder.stream, info: folder.info,
                                                        allowsNewVersion: false, revalidateParent: folder.revalidate) {
                _, fd, stream, info, revalidate in
                try Self.scanListedChild(row, in: fd, stream: stream, info: info, revalidate: revalidate)
            }
        }
    }

    func readWorkspaceEntry(_ id: Data, in trail: ArraySlice<WorkspaceFolderStep>, from url: URL,
                            byteLimit: Int, beforePathRevalidation: () throws -> Void)
        throws -> (file: SelectedTextFile, url: URL, parent: URL) {
        try withWorkspaceFolder(in: trail, from: url) { folder in
            guard let entry = folder.catalog.entries.first(where: { $0.id == id }) else { throw ScanError.entryNotListed }
            // URLs are for the existing save pipeline; descriptor operations use the raw listed bytes.
            let parent = trail.reduce(url) { $0.appendingPathComponent($1.row.name, isDirectory: true) }
            let file = try folder.catalog.withListedFile(entry, in: folder.fd, stream: folder.stream, before: folder.info,
                                                       read: { row, fd, before, parent in
                try SelectedTextFile.readPinned(fd, name: row.name, before: before, selectedParentVersion: .init(parent),
                                                byteLimit: byteLimit) { _ in }
            }, beforePathRevalidation: beforePathRevalidation) {
                try folder.revalidate()
                try Self.withFolderPath(parent) { path, _ in
                    guard Self.folderMatches(folder.catalog.rootVersion, at: path, pinned: folder.fd) else {
                        throw ScanError.selectionChanged
                    }
                }
            }
            guard let original = folder.catalog.originalURL(for: id, in: parent, reading: file) else {
                throw ScanError.selectionChanged
            }
            try Task.checkCancellation()
            return (file, original, parent)
        }
    }

    // This synchronous scope keeps every descriptor alive so the same named chain can
    // be checked before and after the selected I/O; no descriptor escapes the call.
    private struct PinnedWorkspaceFolder {
        let catalog: SelectedFolderCatalog
        let fd: Int32
        let stream: UnsafeMutablePointer<DIR>
        let info: stat
        let revalidate: () throws -> Void
    }

    /// Pin the explicitly displayed workspace chain for an OKF operation.
    package static func withOKFFolder<T>(_ catalogs: [Self], rootURL: URL,
                                         _ body: (Int32, () throws -> Void) throws -> T) throws -> T {
        guard let trail = workspaceTrail(from: catalogs) else { throw ScanError.selectionChanged }
        return try trail.root.withWorkspaceFolder(in: trail.steps[...], from: rootURL) { folder in
            try folder.revalidate()
            return try body(folder.fd, folder.revalidate)
        }
    }

    private func withWorkspaceFolder<Result>(in trail: ArraySlice<WorkspaceFolderStep>, from url: URL,
                                             _ body: (PinnedWorkspaceFolder) throws -> Result) throws -> Result {
        try Task.checkCancellation()
        guard listedLeafID == nil, let volume = rootVolume else { throw ScanError.selectionChanged }
        func descend(_ folder: PinnedWorkspaceFolder, _ remaining: ArraySlice<WorkspaceFolderStep>) throws -> Result {
            try Task.checkCancellation()
            guard let step = remaining.first else { return try body(folder) }
            guard let index = folder.catalog.subfolderIndex(identifying: step.catalog),
                  folder.catalog.subfolders[index].id == step.row.id,
                  folder.catalog.subfolders[index].version == step.catalog.rootVersion else {
                throw ScanError.selectionChanged
            }
            let row = folder.catalog.subfolders[index]
            return try folder.catalog.withListedSubfolder(row, in: folder.fd, stream: folder.stream, info: folder.info,
                                                         allowsNewVersion: false, revalidateParent: folder.revalidate) {
                _, fd, stream, info, revalidate in
                // The next synchronous frame uses this only while the current descriptors stay open.
                try withoutActuallyEscaping(revalidate) { check in
                    let child = PinnedWorkspaceFolder(catalog: step.catalog, fd: fd, stream: stream, info: info) {
                        try check(step.catalog.rootVersion)
                    }
                    return try descend(child, remaining.dropFirst())
                }
            }
        }
        return try Self.withFolderPath(url) { path, _ in
            try Self.withOpenedFolder(at: path, invalid: .selectionChanged) { fd, stream, info in
                guard ObservedVersion(info) == rootVersion, Self.realVolume(of: fd) == volume else {
                    throw ScanError.selectionChanged
                }
                let root = PinnedWorkspaceFolder(catalog: self, fd: fd, stream: stream, info: info) {
                    guard Self.realVolume(at: path, relativeTo: AT_FDCWD) == volume,
                          Self.folderMatches(rootVersion, at: path, pinned: fd) else { throw ScanError.selectionChanged }
                }
                return try descend(root, trail)
            }
        }
    }

    private static func readPinnedEntry<T>(
        _ entry: Entry, named name: UnsafePointer<CChar>, in root: Int32, parent: stat,
        read: (Entry, Int32, stat, stat) throws -> T, revalidate: (Int32) throws -> Void
    ) throws -> T {
        var named = stat()
        guard fstatat(root, name, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
            throw Self.lookupError(errno, invalid: .selectionChanged)
        }
        guard named.st_mode & S_IFMT == S_IFREG, named.st_dev == parent.st_dev,
              ObservedVersion(named) == entry.version else { throw ScanError.selectionChanged }
        // Preserve the no-materialization policy; the user can make this item available and retry.
        guard named.st_flags & UInt32(SF_DATALESS) == 0 else { throw SelectedTextFile.ReadError.notDownloaded }
        try Task.checkCancellation()

        let fd = openat(root, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.lookupError(errno, invalid: .selectionChanged) }
        defer { _ = Darwin.close(fd) }
        var opened = stat()
        var volume = statfs()
        guard fstat(fd, &opened) == 0 else { throw ScanError.accessDenied }
        guard ObservedVersion(opened) == entry.version else { throw ScanError.selectionChanged }
        guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw ScanError.accessDenied }
        do {
            let value = try read(entry, fd, opened, parent)
            try revalidate(fd)
            return value
        } catch SelectedTextFile.ReadError.changedWhileReading {
            throw ScanError.selectionChanged
        }
    }

    private static func withFolderPath<T>(
        _ url: URL, _ body: (UnsafePointer<CChar>, UnsafeRawBufferPointer.SubSequence?) throws -> T
    ) throws -> T {
        let host = url.host(percentEncoded: false) ?? ""
        let path = url.path(percentEncoded: false)
        guard SelectedFileURL.hasNoExtraComponents(url), host.isEmpty || host.lowercased() == "localhost",
              path.hasPrefix("/"), !path.utf8.contains(0) else { throw ScanError.invalidLocation }

        return try url.withUnsafeFileSystemRepresentation { pathname in
            guard let pathname else { throw ScanError.invalidLocation }
            let pathBytes = UnsafeRawBufferPointer(start: pathname, count: strlen(pathname))
            let components = pathBytes.split(separator: UInt8(ascii: "/"))
            guard pathBytes.first == UInt8(ascii: "/"), !components.contains(where: isDotEntry) else {
                throw ScanError.invalidLocation
            }
            // All descriptor work below is synchronous, so this thread-local scope
            // cannot cross a suspension. Refuse the operation if we cannot opt out.
            let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
            let scope = IOPOL_SCOPE_THREAD
            let previous = getiopolicy_np(type, scope)
            guard previous >= 0 else { throw ScanError.accessDenied }
            if previous == IOPOL_MATERIALIZE_DATALESS_FILES_OFF { return try body(pathname, components.last) }
            guard setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
                throw ScanError.accessDenied
            }
            defer { _ = setiopolicy_np(type, scope, previous) }
            return try body(pathname, components.last)
        }
    }

    private static func withOpenedFolder<T>(
        at pathname: UnsafePointer<CChar>, relativeTo directory: Int32 = AT_FDCWD, invalid: ScanError,
        _ body: (Int32, UnsafeMutablePointer<DIR>, stat) throws -> T
    ) throws -> T {
        try Task.checkCancellation()
        var named = stat()
        guard fstatat(directory, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
            throw lookupError(errno, invalid: invalid)
        }
        guard named.st_mode & S_IFMT == S_IFDIR else { throw invalid }
        guard named.st_flags & UInt32(SF_DATALESS) == 0 else { throw ScanError.accessDenied }
        let fd = openat(directory, pathname, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw lookupError(errno, invalid: invalid) }
        var stream: UnsafeMutablePointer<DIR>?
        defer {
            if let stream { _ = closedir(stream) } else { _ = Darwin.close(fd) }
        }

        var before = stat()
        var volume = statfs()
        guard fstat(fd, &before) == 0, fstatfs(fd, &volume) == 0 else { throw ScanError.accessDenied }
        guard before.st_mode & S_IFMT == S_IFDIR,
              volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw invalid }
        guard before.st_flags & UInt32(SF_DATALESS) == 0 else { throw ScanError.accessDenied }
        try Task.checkCancellation()
        guard let opened = fdopendir(fd) else { throw ScanError.accessDenied }
        stream = opened // fdopendir takes ownership only on success.
        return try body(fd, opened, before)
    }

    private static func scan(folderName: String?, in fd: Int32, stream: UnsafeMutablePointer<DIR>,
                             version: ObservedVersion, includingSubfolders: Bool, listedLeafID: Data? = nil) throws -> Self {
        var entries: [Entry] = []
        var subfolders: [Subfolder] = []
        let volume = includingSubfolders ? realVolume(of: fd) : nil
        _ = try visitDirectory(stream) { bytes, namePointer in
            guard let name = listedName(bytes) else { return false }

            var info = stat()
            // A validated single component has no ancestors to follow relative to this pinned fd.
            guard fstatat(fd, namePointer, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw lookupError(errno, invalid: .changedWhileScanning)
            }
            guard info.st_flags & UInt32(UF_HIDDEN) == 0 else { return false }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                entries.append(Entry(id: Data(bytes), name: name, version: ObservedVersion(info)))
            case S_IFDIR where info.st_flags & UInt32(SF_DATALESS) == 0:
                if let volume, realVolume(at: namePointer, relativeTo: fd) == volume {
                    subfolders.append(Subfolder(id: Data(bytes), name: name, version: ObservedVersion(info)))
                }
            default: break
            }
            guard entries.count + subfolders.count <= entryLimit else { throw ScanError.tooManyEntries }
            return false
        }
        // Stable byte order; do not collapse canonically equivalent names.
        entries.sort { $0.id.lexicographicallyPrecedes($1.id) }
        subfolders.sort { $0.id.lexicographicallyPrecedes($1.id) }
        return Self(folderName: folderName, entries: entries, subfolders: subfolders,
                    rootVersion: version, rootVolume: volume, listedLeafID: listedLeafID)
    }

    private static func hasExactLeaf(_ id: Data, in stream: UnsafeMutablePointer<DIR>) throws -> Bool {
        rewinddir(stream)
        do {
            return try visitDirectory(stream) { bytes, _ in id.elementsEqual(bytes) }
        } catch ScanError.tooManyEntries {
            throw ScanError.selectionChanged
        }
    }

    /// Bound raw work separately from the number of rows the listing retains.
    private static func visitDirectory(
        _ stream: UnsafeMutablePointer<DIR>,
        _ visit: (UnsafeRawBufferPointer.SubSequence, UnsafePointer<CChar>) throws -> Bool
    ) throws -> Bool {
        var count = 0
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ScanError.accessDenied }
                return false
            }
            let length = Int(entry.pointee.d_namlen)
            let found = try withUnsafeBytes(of: &entry.pointee.d_name) { storage in
                let bytes = storage.prefix(length)
                if isDotEntry(bytes) { return false }
                // Count even invalid or excluded names, not just displayed entries.
                count += 1
                guard count <= scanLimit else { throw ScanError.tooManyEntries }
                guard length > 0, length < storage.count, storage[length] == 0,
                      let base = storage.bindMemory(to: CChar.self).baseAddress else { return false }
                return try visit(bytes, base)
            }
            if found { return true }
        }
    }

    // The packed reply is a 32-bit byte count followed by Darwin's two-word fsid_t.
    private struct RealVolume: Equatable, Sendable {
        var length: UInt32 = 0
        var firstWord: Int32 = 0
        var secondWord: Int32 = 0
    }

    private static func realVolume(of fd: Int32) -> RealVolume? {
        ".".withCString { realVolume(at: $0, relativeTo: fd) }
    }

    private static func realVolume(at name: UnsafePointer<CChar>, relativeTo directory: Int32) -> RealVolume? {
        // On an APFS volume group, stat.st_dev can be shared across firmlinks.
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.forkattr = attrgroup_t(ATTR_CMNEXT_REALFSID)
        var volume = RealVolume()
        let size = MemoryLayout<RealVolume>.size
        let options = UInt(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW_ANY)
        guard getattrlistat(directory, name, &attributes, &volume, size, options) == 0,
              volume.length == size else { return nil }
        return volume
    }

    private static func folderMatches(_ version: ObservedVersion, at pathname: UnsafePointer<CChar>,
                                      relativeTo directory: Int32 = AT_FDCWD, pinned fd: Int32) -> Bool {
        var named = stat()
        var pinned = stat()
        return fstatat(directory, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0
            && ObservedVersion(named) == version && fstat(fd, &pinned) == 0 && ObservedVersion(pinned) == version
    }

    private static func lookupError(_ code: Int32, invalid: ScanError) -> ScanError {
        switch code {
        case ELOOP, ENOENT, ENOTDIR, ENAMETOOLONG, ESTALE: invalid
        default: .accessDenied
        }
    }

    private static func isDotEntry(_ bytes: UnsafeRawBufferPointer.SubSequence) -> Bool {
        bytes.elementsEqual([UInt8(ascii: ".")]) || bytes.elementsEqual([UInt8(ascii: "."), UInt8(ascii: ".")])
    }

    /// Shared name filter for listing and for remembering relative session components.
    package static func permitsListedName(_ bytes: Data) -> Bool { listedName(bytes) != nil }

    private static func listedName(_ bytes: some Collection<UInt8>) -> String? {
        guard (1...255).contains(bytes.count), bytes.first != UInt8(ascii: "."),
              !bytes.contains(0), !bytes.contains(UInt8(ascii: "/")),
              let name = String(validating: bytes, as: UTF8.self), isSafeDisplayName(name) else { return nil }
        return name
    }

    private static func isSafeDisplayName(_ name: String) -> Bool {
        !name.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: return true
            default:
                // Also exclude deprecated bidi formatting controls that aren't in Bidi_Control.
                return scalar.properties.isBidiControl || (0x206A...0x206F).contains(scalar.value)
            }
        }
    }

    private static func asciiExtension<Bytes: BidirectionalCollection>(of bytes: Bytes) -> String? where Bytes.Element == UInt8 {
        guard let dot = bytes.lastIndex(of: UInt8(ascii: ".")) else { return nil }
        let suffix = bytes[bytes.index(after: dot)...]
        guard suffix.allSatisfy({ $0 < 128 }) else { return nil }
        return String(decoding: suffix, as: UTF8.self).lowercased()
    }

    fileprivate struct ObservedVersion: Equatable, Sendable {
        private let version: SelectedTextFile.Version
        private let mode: mode_t
        private let flags: UInt32
        private let links: nlink_t
        private let owner: uid_t
        private let group: gid_t

        func identifiesSameObject(as other: Self) -> Bool {
            identifiesSameObject(as: other.version)
        }

        func identifiesSameObject(as other: SelectedTextFile.Version) -> Bool {
            version.identifiesSameObject(as: other)
        }

        var workspaceRootFingerprint: Data {
            version.identityFingerprint(domain: "hazakura-next/workspace-root/1")
        }

        var workspaceTabFingerprint: Data { version.workspaceTabFingerprint }
        var byteCount: Int { version.byteCount }

        func matches(_ other: SelectedTextFile.Version) -> Bool { version == other }

        init(_ info: stat) {
            version = SelectedTextFile.Version(info)
            mode = info.st_mode
            flags = info.st_flags
            links = info.st_nlink
            owner = info.st_uid
            group = info.st_gid
        }
    }
}

extension SelectedFolderCatalog {
    /// Assemble only the already-listed route from the selected root to the current folder.
    /// This checks catalog metadata, not the live filesystem or the caller's grant.
    static func workspaceTrail(from catalogs: [Self]) -> (root: Self, steps: [WorkspaceFolderStep])? {
        // The sidebar allows eight levels below the selected root.
        guard (1...9).contains(catalogs.count), let root = catalogs.first,
              root.listedLeafID == nil, root.rootVolume != nil else { return nil }
        var steps: [WorkspaceFolderStep] = []
        for (parent, child) in zip(catalogs, catalogs.dropFirst()) {
            guard let index = parent.subfolderIndex(identifying: child),
                  parent.subfolders[index].version == child.rootVersion else { return nil }
            steps.append(WorkspaceFolderStep(row: parent.subfolders[index], catalog: child))
        }
        return (root, steps)
    }
}
