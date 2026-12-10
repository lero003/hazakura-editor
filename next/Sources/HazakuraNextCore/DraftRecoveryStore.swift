import CryptoKit
import Darwin
import Foundation

/// An unsaved snapshot, with no original file path or access grant.
public struct RecoveryDraft: Equatable, Sendable {
    // Count recovered text in UTF-8, independently of the original file's encoding and size.
    static let sourceByteLimit = 16 * 1024 * 1024

    public let id: UUID
    public let revision: UInt64
    public let source: String

    public init(id: UUID, revision: UInt64, source: String) {
        self.id = id
        self.revision = revision
        self.source = source
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.revision == rhs.revision && SourceEquality.matches(lhs.source, rhs.source)
    }
}

/// Bounded, local (not encrypted) recovery for unsaved drafts. Never touches a source file.
/// Cooperating instances and processes serialize the whole read/modify/replace operation.
/// Manifest lock acquisition is cancellable and sustained contention throws `StoreError.lockContended`.
public actor DraftRecoveryStore {
    public enum StoreError: Error, Equatable, Sendable {
        case invalidLocation, unsafeLocation, ioFailure, lockContended
        case corruptManifest, unsupportedVersion, capacityExceeded
        case invalidRevision, staleRevision, revisionConflict
    }

    /// An exclusive lease held until the last reference is released.
    public final class ApplicationSession: Sendable {
        private let lockFD: Int32

        fileprivate init(lockFD: Int32) {
            self.lockFD = lockFD
        }

        deinit { _ = close(lockFD) }
    }

    private let directory: URL

    /// The directory's parent must exist and be trusted. The store does not follow symlinks
    /// in the supplied path. Use a directory dedicated to this store, not a workspace.
    public init(directory: URL) {
        self.directory = directory
    }

    /// Resolves the second-generation development location without creating it or its parent.
    public static func defaultDirectory() throws -> URL {
        try PrivateManifestFiles.defaultDirectory(named: "dev.hazakura.editor.next.dev.draft-recovery")
    }

    /// Claims the cooperating app's session for this recovery directory without touching the manifest.
    /// A competing session causes `StoreError.lockContended` immediately.
    public static func claimApplicationSession(in directory: URL) throws -> ApplicationSession {
        let fd = try PrivateManifestFiles.openDirectory(directory)
        defer { _ = close(fd) }
        let lockFD = try PrivateManifestFiles.openLock(in: fd, named: applicationLockName)
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            _ = close(lockFD)
            throw error == EWOULDBLOCK ? StoreError.lockContended : StoreError.ioFailure
        }
        return ApplicationSession(lockFD: lockFD)
    }

    public func drafts() async throws -> [RecoveryDraft] {
        try await withLockedDirectory { try Self.readManifest(in: $0) }
    }

    /// A newer positive revision replaces the old one; an exact repeat is a no-op. A stale
    /// revision or different bytes at the same revision throw. Capacity failures never evict drafts.
    public func checkpoint(_ draft: RecoveryDraft) async throws {
        guard draft.revision > 0 else { throw StoreError.invalidRevision }
        guard draft.source.utf8.count <= RecoveryDraft.sourceByteLimit else { throw StoreError.capacityExceeded }
        try await withLockedDirectory { fd in
            var drafts = try Self.readManifest(in: fd)
            if let index = drafts.firstIndex(where: { $0.id == draft.id }) {
                let stored = drafts[index]
                guard draft.revision >= stored.revision else { throw StoreError.staleRevision }
                if draft.revision == stored.revision {
                    guard draft == stored else { throw StoreError.revisionConflict }
                    return
                }
                drafts[index] = draft
            } else {
                drafts.append(draft)
            }
            try Self.replaceManifest(in: fd, with: Manifest.encode(drafts))
        }
    }

    /// Removes only the exact stored ID, revision and UTF-8 bytes. There is no tombstone:
    /// the caller must serialize deletion with writes and prevent the retired revision from being
    /// checkpointed again. A live ID may still checkpoint a strictly newer revision.
    @discardableResult
    public func discard(_ draft: RecoveryDraft) async throws -> Bool {
        try await withLockedDirectory { fd in
            var drafts = try Self.readManifest(in: fd)
            guard let index = drafts.firstIndex(of: draft) else { return false }
            drafts.remove(at: index)
            try Self.replaceManifest(in: fd, with: Manifest.encode(drafts))
            return true
        }
    }

    /// Removes confirmed drafts in one transaction. Absent IDs are no-ops and older stored
    /// revisions can be removed, but every confirmation must match the exact source bytes at
    /// the same revision. A newer stored revision or a byte conflict aborts the entire batch.
    /// As with `discard`, drain pending checkpoints for these IDs before calling.
    public func discardConfirmed(_ drafts: [RecoveryDraft]) async throws {
        guard !drafts.isEmpty else { return }
        try await withLockedDirectory { fd in
            let stored = try Self.readManifest(in: fd)
            let snapshots = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })
            var removing = Set<UUID>()
            // Validate even duplicate confirmations against the original snapshot before removing any ID.
            for draft in drafts {
                guard let snapshot = snapshots[draft.id] else { continue }
                guard snapshot.revision <= draft.revision else { throw StoreError.staleRevision }
                if snapshot.revision == draft.revision, snapshot != draft {
                    throw StoreError.revisionConflict
                }
                removing.insert(draft.id)
            }
            guard !removing.isEmpty else { return }
            let remaining = stored.filter { !removing.contains($0.id) }
            try Self.replaceManifest(in: fd, with: Manifest.encode(remaining))
        }
    }
}

private extension DraftRecoveryStore {
    static let manifestName = "drafts.manifest"
    static let lockName = "drafts.lock"
    static let applicationLockName = "application.lock"
    static let stageName = "drafts.pending"

    func withLockedDirectory<Result>(_ body: (Int32) throws -> Result) async throws -> Result {
        try await PrivateManifestFiles.withLock(in: directory, named: Self.lockName, isolation: self, body)
    }

    static func readManifest(in directoryFD: Int32) throws -> [RecoveryDraft] {
        guard let file = try PrivateManifestFiles.read(in: directoryFD, named: manifestName,
                                                       size: Manifest.minimumSize...Manifest.maximumSize) else { return [] }
        return try Manifest.decode(file.bytes)
    }

    static func replaceManifest(in directoryFD: Int32, with bytes: Data) throws {
        try PrivateManifestFiles.replace(in: directoryFD, named: manifestName, stage: stageName, with: bytes)
    }
}

/// Bounded, unencrypted local backups of already saved or explicitly captured text.
/// No original URL or access grant reaches the store. It only opens its own private files.
package actor SavedVersionHistoryStore {
    private var manifestName: String { automatic ? "automatic.manifest" : "versions.manifest" }
    private let automatic: Bool
    package nonisolated var automaticArchive: SavedVersionHistoryStore {
        SavedVersionHistoryStore(directory: directory, automatic: true)
    }
    private static let lockName = "versions.lock"
    private static let stageName = "versions.pending"
    private let directory: URL

    /// Use a dedicated leaf under an existing, trusted parent, never a workspace.
    package init(directory: URL, automatic: Bool = false) {
        self.automatic = automatic
        self.directory = directory
    }

    /// Resolves the development-only leaf without creating it or its parent.
    package static func defaultDirectory() throws -> URL {
        try PrivateManifestFiles.defaultDirectory(named: "dev.hazakura.editor.next.dev.saved-version-history")
    }

    package func versions(for key: SavedVersionHistory.DocumentKey) async throws -> [SavedVersionHistory.Entry] {
        try await PrivateManifestFiles.withLock(in: directory, named: Self.lockName, localOnly: true, isolation: self) { fd in
            let (history, _) = try self.readHistory(in: fd)
            return history.versions(for: key)
        }
    }

    /// For an explicit lookup at an already validated selection. Never initializes or changes the archive.
    package func earlierFiles(at key: SavedVersionHistory.DocumentKey) async throws -> [SavedVersionHistory.Entry] {
        try Task.checkCancellation()
        guard key.hasLocation,
              let fd = try PrivateManifestFiles.openDirectory(directory, localOnly: true, create: false) else { return [] }
        defer { _ = close(fd) }
        guard try PrivateManifestFiles.namedFile(in: fd, named: manifestName) != nil else { return [] }
        return try await PrivateManifestFiles.withLock(in: fd, named: Self.lockName, createLock: false, isolation: self) { fd in
            let (history, _) = try self.readHistory(in: fd)
            return history.earlierFiles(at: key)
        }
    }

    package func record(_ source: String, for key: SavedVersionHistory.DocumentKey,
                        at date: Date) async throws -> SavedVersionHistory.Entry {
        try await PrivateManifestFiles.withLock(in: directory, named: Self.lockName, localOnly: true, isolation: self) { fd in
            var (history, current) = try self.readHistory(in: fd)
            let latest = history.versions(for: key).first?.id
            if automatic { try history.makeRoomForAutomaticRecord(source, for: key) }
            let entry = try history.record(source, for: key, at: date)
            if entry.id != latest { try self.replaceHistory(history, in: fd, current: current) }
            return entry
        }
    }

    /// Rebinds existing history only for a verified original save. Never initializes an archive.
    package func carryForward(_ transition: OriginalFileWriter.HistoryTransition) async throws -> Bool {
        guard transition.previous.canCarryForward(to: transition.current) else { return false }
        try Task.checkCancellation()
        guard let fd = try PrivateManifestFiles.openDirectory(directory, localOnly: true, create: false) else { return false }
        defer { _ = close(fd) }
        // Only probe for presence here; read and validate again under the lock before changing anything.
        guard try PrivateManifestFiles.namedFile(in: fd, named: manifestName) != nil else { return false }
        return try await PrivateManifestFiles.withLock(in: fd, named: Self.lockName, createLock: false, isolation: self) { fd in
            var (history, current) = try self.readHistory(in: fd)
            guard try history.carryForward(from: transition.previous, to: transition.current) else { return false }
            try self.replaceHistory(history, in: fd, current: current)
            return true
        }
    }

    /// Removes one explicitly chosen entry, without editing the original or a recovery draft.
    package func remove(_ id: UUID, for key: SavedVersionHistory.DocumentKey) async throws -> Bool {
        try await PrivateManifestFiles.withLock(in: directory, named: Self.lockName, localOnly: true, isolation: self) { fd in
            var (history, current) = try self.readHistory(in: fd)
            guard history.remove(id, for: key) else { return false }
            try self.replaceHistory(history, in: fd, current: current)
            return true
        }
    }

    private func readHistory(in directoryFD: Int32) throws -> (SavedVersionHistory, SelectedTextFile.Version?) {
        let size = SavedVersionHistory.minimumEncodedBytes...SavedVersionHistory.maximumEncodedBytes
        guard let file = try PrivateManifestFiles.read(in: directoryFD, named: manifestName, size: size) else {
            return (SavedVersionHistory(automatic: automatic), nil)
        }
        let history = try SavedVersionHistory.decode(file.bytes, automatic: automatic)
        try Task.checkCancellation()
        return (history, file.version)
    }

    private func replaceHistory(_ history: SavedVersionHistory, in directoryFD: Int32,
                                       current: SelectedTextFile.Version?) throws {
        try PrivateManifestFiles.replace(in: directoryFD, named: manifestName, stage: Self.stageName,
                                         with: history.encoded(), publication: .ifUnchanged(current))
    }
}

// Shared private-file I/O only. Each store owns its names, framing and byte limits.
private enum PrivateManifestFiles {
    typealias StoreError = DraftRecoveryStore.StoreError

    enum Publication {
        case replace
        case ifUnchanged(SelectedTextFile.Version?)
    }

    static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    static let fileFlags = O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_NOCTTY

    static func defaultDirectory(named name: String) throws -> URL {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory,
                                                        in: .userDomainMask, appropriateFor: nil, create: false) else {
            throw StoreError.ioFailure
        }
        return support.appending(path: name, directoryHint: .isDirectory)
    }

    static func withLock<Result>(in directory: URL, named lockName: String, localOnly: Bool = false,
                                 isolation: isolated any Actor, _ body: (Int32) throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        let fd = try openDirectory(directory, localOnly: localOnly)
        defer { _ = close(fd) }
        return try await withLock(in: fd, named: lockName, isolation: isolation, body)
    }

    static func withLock<Result>(in fd: Int32, named lockName: String, createLock: Bool = true,
                                  isolation: isolated any Actor, _ body: (Int32) throws -> Result) async throws -> Result {
        let lockFD = try openLock(in: fd, named: lockName, create: createLock)
        defer { _ = close(lockFD) }

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(1)
        while true {
            try Task.checkCancellation()
            if flock(lockFD, LOCK_EX | LOCK_NB) == 0 {
                // No suspension while the lock is held. Closing the descriptor releases it.
                try Task.checkCancellation()
                return try body(fd)
            }
            let error = errno
            guard error == EWOULDBLOCK || error == EINTR else { throw StoreError.ioFailure }
            let now = clock.now
            guard now < deadline else { throw StoreError.lockContended }
            try await clock.sleep(until: min(now + .milliseconds(5), deadline))
        }
    }

    static func openLock(in directoryFD: Int32, named name: String, create: Bool = true) throws -> Int32 {
        let fd = try openLockFile(in: directoryFD, named: name, create: create)
        do {
            let info = try stat(of: fd)
            try validatePrivateFile(info)
            try validateNoACL(on: fd)
            guard info.st_size == 0 else { throw StoreError.unsafeLocation }
            return fd
        } catch {
            _ = close(fd)
            throw error
        }
    }

    // Lock inodes are stable across all manifest replacements. Never unlink them.
    static func openLockFile(in directoryFD: Int32, named name: String, create: Bool) throws -> Int32 {
        let flags = O_RDWR | fileFlags
        // Inspect the returned descriptor, not timestamps captured during a concurrent
        // first creation. Opening the lock never truncates it or follows a symlink.
        let existing = openat(directoryFD, name, flags)
        if existing >= 0 { return existing }
        guard errno == ENOENT else { throw openError(errno) }
        guard create else { throw StoreError.unsafeLocation }

        // Distinguish a first creation race from any other error. Darwin can return
        // ENOENT when two ordinary O_CREAT opens race to create an absent name.
        let created = openat(directoryFD, name, flags | O_CREAT | O_EXCL, 0o600)
        if created >= 0 { return created }
        guard errno == EEXIST else { throw openError(errno) }
        let raced = openat(directoryFD, name, flags)
        guard raced >= 0 else { throw openError(errno) }
        return raced
    }

    static func openDirectory(_ directory: URL, localOnly: Bool = false) throws -> Int32 {
        guard let fd = try openDirectory(directory, localOnly: localOnly, create: true) else {
            throw StoreError.ioFailure
        }
        return fd
    }

    static func openDirectory(_ directory: URL, localOnly: Bool, create: Bool) throws -> Int32? {
        let host = directory.host(percentEncoded: false) ?? ""
        let path = directory.path(percentEncoded: false)
        let parts = path.split(separator: "/")
        let name = directory.lastPathComponent
        guard SelectedFileURL.hasNoExtraComponents(directory), host.isEmpty || host == "localhost",
              path.hasPrefix("/"), !path.utf8.contains(0),
              !name.isEmpty, !name.contains("/"), !name.utf8.contains(0),
              parts.last.map({ $0.utf8.elementsEqual(name.utf8) }) == true,
              !parts.contains("."), !parts.contains("..") else {
            throw StoreError.invalidLocation
        }
        let parent = directory.deletingLastPathComponent()
        let parentFD = parent.withUnsafeFileSystemRepresentation { pathname in
            pathname.map { open($0, Self.directoryFlags) } ?? -1
        }
        guard parentFD >= 0 else {
            let error = errno
            if !create, error == ENOENT { return nil }
            throw Self.openError(error)
        }
        defer { _ = close(parentFD) }

        // Refuse aliased path components before any creation. Only this leaf can be created.
        if localOnly { try validateLocalVolume(on: parentFD) }
        if create, mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST { throw Self.openError(errno) }
        let fd = openat(parentFD, name, Self.directoryFlags)
        guard fd >= 0 else {
            let error = errno
            if !create, error == ENOENT { return nil }
            throw Self.openError(error)
        }
        do {
            if localOnly { try validateLocalVolume(on: fd) }
            let info = try Self.stat(of: fd)
            guard info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700 else {
                throw StoreError.unsafeLocation
            }
            try Self.validateNoACL(on: fd)
            return fd
        } catch {
            _ = close(fd)
            throw error
        }
    }

    static func read(in directoryFD: Int32, named name: String,
                     size: ClosedRange<Int>) throws -> (bytes: Data, version: SelectedTextFile.Version)? {
        guard let (fd, info) = try openExisting(in: directoryFD, named: name) else { return nil }
        defer { _ = close(fd) }
        try validateNoACL(on: fd)
        guard size.contains(Int(info.st_size)) else { throw StoreError.corruptManifest }
        var bytes = Data(count: Int(info.st_size))
        try bytes.withUnsafeMutableBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.read(fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                if count < 0 {
                    if errno == EINTR { continue }
                    throw StoreError.ioFailure
                }
                guard count != 0 else { throw StoreError.corruptManifest }
                offset += count
            }
        }
        var extra: UInt8 = 0
        while true {
            let count = Darwin.read(fd, &extra, 1)
            if count == 0 { break }
            if count > 0 { throw StoreError.corruptManifest }
            if errno != EINTR { throw StoreError.ioFailure }
        }
        let version = SelectedTextFile.Version(info)
        guard version == SelectedTextFile.Version(try stat(of: fd)),
              try namedVersion(in: directoryFD, named: name) == version else { throw StoreError.unsafeLocation }
        return (bytes, version)
    }

    static func replace(in directoryFD: Int32, named name: String, stage stageName: String, with bytes: Data,
                        publication: Publication = .replace) throws {
        // One fixed staging name bounds leftover disk use even across repeated interruptions.
        // Interrupted staging is not a committed snapshot and is ignored on reads.
        if case .ifUnchanged = publication { try Task.checkCancellation() }
        if let orphan = try namedFile(in: directoryFD, named: stageName) {
            try validatePrivateFile(orphan)
            if case .ifUnchanged = publication {
                // The history store must not remove an unsafe, pre-existing staging entry.
                guard let (fd, info) = try openExisting(in: directoryFD, named: stageName, access: O_EVTONLY) else {
                    throw StoreError.unsafeLocation
                }
                defer { _ = close(fd) }
                let version = SelectedTextFile.Version(orphan)
                try validateNoACL(on: fd)
                guard version == SelectedTextFile.Version(info),
                      try namedVersion(in: directoryFD, named: stageName) == version else {
                    throw StoreError.unsafeLocation
                }
            }
            try retryOnInterrupt { unlinkat(directoryFD, stageName, 0) }
        }
        let fd = openat(directoryFD, stageName, O_WRONLY | O_CREAT | O_EXCL | fileFlags, 0o600)
        guard fd >= 0 else { throw openError(errno) }
        defer { _ = close(fd) }
        let stageInfo = try stat(of: fd)
        let stageVersion = SelectedTextFile.Version(stageInfo)
        var committed = false
        defer {
            if !committed, let named = try? namedFile(in: directoryFD, named: stageName),
               stageVersion.identifiesSameObject(as: SelectedTextFile.Version(named)) {
                _ = unlinkat(directoryFD, stageName, 0)
            }
        }
        try validatePrivateFile(stageInfo)
        try validateNoACL(on: fd)
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw StoreError.ioFailure }
                offset += count
            }
        }
        try retryOnInterrupt { fsync(fd) }
        var exclusive = false
        if case .ifUnchanged(let current) = publication {
            let written = try stat(of: fd)
            try validatePrivateFile(written)
            try validateNoACL(on: fd)
            guard written.st_size == bytes.count,
                  try namedVersion(in: directoryFD, named: stageName) == SelectedTextFile.Version(written),
                  try namedVersion(in: directoryFD, named: name) == current else { throw StoreError.unsafeLocation }
            exclusive = current == nil
            try Task.checkCancellation()
        }
        // The manifest is never truncated and the old contents remain until this rename.
        // This is process-crash recovery, not a guarantee of persistence after power loss.
        let status = exclusive
            ? renameatx_np(directoryFD, stageName, directoryFD, name, UInt32(RENAME_EXCL))
            : renameat(directoryFD, stageName, directoryFD, name)
        guard status == 0 else { throw StoreError.ioFailure }
        committed = true
    }

    static func openExisting(in directoryFD: Int32, named name: String,
                             access: Int32 = O_RDONLY) throws -> (fd: Int32, info: Darwin.stat)? {
        guard let named = try namedFile(in: directoryFD, named: name) else { return nil }
        // Check the name before opening it; fstat also covers an exchange between the calls.
        try validatePrivateFile(named)
        let fd = openat(directoryFD, name, access | fileFlags)
        guard fd >= 0 else { throw openError(errno) }
        do {
            let opened = try stat(of: fd)
            try validatePrivateFile(opened)
            guard SelectedTextFile.Version(opened) == SelectedTextFile.Version(named) else {
                throw StoreError.unsafeLocation
            }
            return (fd, opened)
        } catch {
            _ = close(fd)
            throw error
        }
    }

    static func namedFile(in directoryFD: Int32, named name: String) throws -> Darwin.stat? {
        var info = Darwin.stat()
        while fstatat(directoryFD, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            let error = errno
            if error == ENOENT { return nil }
            if error != EINTR { throw openError(error) }
        }
        return info
    }

    static func namedVersion(in directoryFD: Int32, named name: String) throws -> SelectedTextFile.Version? {
        guard let info = try namedFile(in: directoryFD, named: name) else { return nil }
        try validatePrivateFile(info)
        return SelectedTextFile.Version(info)
    }

    static func validateLocalVolume(on fd: Int32) throws {
        var volume = statfs()
        try retryOnInterrupt { fstatfs(fd, &volume) }
        let excluded = UInt32(MNT_UNION) | UInt32(MNT_IGNORE_OWNERSHIP)
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0, volume.f_flags & excluded == 0 else {
            throw StoreError.unsafeLocation
        }
    }

    static func stat(of fd: Int32) throws -> Darwin.stat {
        var info = Darwin.stat()
        try retryOnInterrupt { fstat(fd, &info) }
        return info
    }

    static func validatePrivateFile(_ info: Darwin.stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid(),
              info.st_mode & 0o7777 == 0o600 else { throw StoreError.unsafeLocation }
    }

    static func validateNoACL(on fd: Int32) throws {
        // A Darwin ACL can grant access that the owner-only POSIX mode does not show.
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT || errno == ENOTSUP { return }
            throw StoreError.ioFailure
        }
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, errno == EINVAL else {
            throw StoreError.unsafeLocation
        }
    }

    static func openError(_ code: Int32) -> StoreError {
        switch code {
        case ELOOP, ENOTDIR, EMLINK, EISDIR: .unsafeLocation
        default: .ioFailure
        }
    }

    static func retryOnInterrupt(_ operation: () -> Int32) throws {
        while operation() != 0 {
            if errno != EINTR { throw StoreError.ioFailure }
        }
    }
}

// Version 1 framing: magic, UInt32 version, UInt32 count, then entries of 16 UUID
// bytes, UInt64 revision, UInt32 UTF-8 byte count, and source bytes. Integers are
// big-endian. The trailing SHA-256 detects corruption, not deliberate tampering.
private enum Manifest {
    private static let magic = Data("HZDRAFT\n".utf8)
    private static let version: UInt32 = 1
    private static let totalLimit = 32 * 1024 * 1024
    private static let entryLimit = 32
    static let minimumSize = magic.count + 8 + SHA256.Digest.byteCount
    static let maximumSize = minimumSize + entryLimit * (16 + 8 + 4) + totalLimit

    static func encode(_ drafts: [RecoveryDraft]) throws -> Data {
        let total = drafts.reduce(0) { $0 + $1.source.utf8.count }
        guard drafts.count <= entryLimit, total <= totalLimit else { throw DraftRecoveryStore.StoreError.capacityExceeded }
        var bytes = magic
        append(version, to: &bytes)
        append(UInt32(drafts.count), to: &bytes)
        for draft in drafts {
            var uuid = draft.id.uuid
            withUnsafeBytes(of: &uuid) { bytes.append(contentsOf: $0) }
            append(draft.revision, to: &bytes)
            append(UInt32(draft.source.utf8.count), to: &bytes)
            bytes.append(contentsOf: draft.source.utf8)
        }
        let digest = SHA256.hash(data: bytes)
        bytes.append(contentsOf: digest)
        return bytes
    }

    static func decode(_ bytes: Data) throws -> [RecoveryDraft] {
        let payload = bytes.dropLast(SHA256.Digest.byteCount)
        guard SHA256.hash(data: payload).elementsEqual(bytes.suffix(SHA256.Digest.byteCount)) else {
            throw DraftRecoveryStore.StoreError.corruptManifest
        }
        var reader = Reader(bytes: payload)
        guard try reader.take(magic.count) == magic else { throw DraftRecoveryStore.StoreError.corruptManifest }
        guard try reader.integer(UInt32.self) == version else { throw DraftRecoveryStore.StoreError.unsupportedVersion }
        let count = Int(try reader.integer(UInt32.self))
        guard count <= entryLimit else { throw DraftRecoveryStore.StoreError.corruptManifest }
        var drafts = [RecoveryDraft]()
        var ids = Set<UUID>()
        var total = 0
        for _ in 0..<count {
            let uuid = try reader.take(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
            let id = UUID(uuid: uuid)
            let revision = try reader.integer(UInt64.self)
            let size = Int(try reader.integer(UInt32.self))
            guard revision > 0, ids.insert(id).inserted, size <= RecoveryDraft.sourceByteLimit, size <= totalLimit - total,
                  let source = String(validating: try reader.take(size), as: UTF8.self) else {
                throw DraftRecoveryStore.StoreError.corruptManifest
            }
            drafts.append(RecoveryDraft(id: id, revision: revision, source: source))
            total += size
        }
        guard reader.atEnd else { throw DraftRecoveryStore.StoreError.corruptManifest }
        return drafts
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to bytes: inout Data) {
        var bigEndian = value.bigEndian
        withUnsafeBytes(of: &bigEndian) { bytes.append(contentsOf: $0) }
    }

    private struct Reader {
        let bytes: Data
        private var offset = 0
        var atEnd: Bool { offset == bytes.count }

        init(bytes: Data) { self.bytes = bytes }

        mutating func take(_ count: Int) throws -> Data {
            guard count <= bytes.count - offset else { throw DraftRecoveryStore.StoreError.corruptManifest }
            defer { offset += count }
            return bytes[offset..<(offset + count)]
        }

        mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            try take(MemoryLayout<T>.size).withUnsafeBytes { T(bigEndian: $0.loadUnaligned(as: type)) }
        }
    }
}
