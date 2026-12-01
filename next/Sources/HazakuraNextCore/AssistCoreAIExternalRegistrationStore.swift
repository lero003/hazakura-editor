import CryptoKit
import Darwin
import Foundation

/// One local registration, separate from editor preferences and draft recovery.
/// Cooperating callers serialize through the private directory. This is not an
/// isolation boundary against another process running as the same user.
package actor AssistCoreAIExternalRegistrationStore {
    package enum Failure: Error, Equatable {
        case unsafeLocation, ioFailure, busy, corruptRecord, unsupportedVersion, alreadyRegistered, changed
    }

    package struct Record: Sendable {
        package let id: UUID
        package let registration: AssistCoreAIExternalRegistration
    }

    private static let name = "external-model.registration"
    private static let pending = "external-model.pending"
    private static let version: UInt8 = 1
    private static let headerSize = 1 + 16
    private static let digestSize = SHA256.byteCount
    private static let maximumSize = headerSize + digestSize + AssistCoreAIExternalRegistration.maximumBookmarkBytes
    private static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
    private static let fileFlags = O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_NOCTTY
    private let directory: URL

    /// Supply a dedicated leaf under a trusted app-data parent, never a workspace or model URL.
    package init(directory: URL) { self.directory = directory }

    package static func defaultDirectory() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        return support.appending(component: "dev.hazakura.editor.next.dev.external-model", directoryHint: .isDirectory)
    }

    /// Does not create the directory or resolve or use the stored bookmark.
    package func load() throws -> Record? {
        try withDirectory(create: false) { fd in
            guard let fd else { return nil }
            return try Self.readRecord(in: fd)?.record
        }
    }

    /// Borrows a stage for one explicitly selected registration. The consumer must
    /// await all work that uses the stage before returning. Unregistering does not
    /// interrupt that work or remove the stage. A change observed at the final
    /// check prevents returning its result.
    package nonisolated func withStagedPayload<Result: Sendable>(
        for expectedID: UUID, in privateStageParent: URL,
        use: @escaping @Sendable (URL) async throws -> Result
    ) async throws -> Result {
        try await withStagedPayload(for: expectedID, stage: { registration, consume in
            try await registration.withStagedPayload(in: privateStageParent, use: consume)
        }, use: use)
    }

    nonisolated func withTransferStage<Result: Sendable>(
        for expectedID: UUID, in privateStageParent: URL,
        use: @escaping @Sendable (AssistCoreAIManagedPayload.TransferStage) async throws -> Result
    ) async throws -> Result {
        try await withCheckedStage(for: expectedID, stage: { registration, consume in
            try await registration.withTransferStage(in: privateStageParent, use: consume)
        }, use: use)
    }

    nonisolated func withStagedPayload<Result: Sendable>(
        for expectedID: UUID,
        stage: @Sendable (AssistCoreAIExternalRegistration, @escaping @Sendable (URL) async throws -> Result) async throws -> Result,
        use: @escaping @Sendable (URL) async throws -> Result
    ) async throws -> Result {
        try await withCheckedStage(for: expectedID, stage: stage, use: use)
    }

    private nonisolated func withCheckedStage<Stage: Sendable, Result: Sendable>(
        for expectedID: UUID,
        stage: @Sendable (AssistCoreAIExternalRegistration, @escaping @Sendable (Stage) async throws -> Result) async throws -> Result,
        use: @escaping @Sendable (Stage) async throws -> Result
    ) async throws -> Result {
        let selected = try await requireRegistration(expectedID)
        let result = try await stage(selected.registration) { root in
            _ = try await self.requireRegistration(expectedID, matching: selected.registration)
            try Task.checkCancellation()
            return try await use(root)
        }
        _ = try await requireRegistration(expectedID, matching: selected.registration)
        try Task.checkCancellation()
        return result
    }

    // Every check takes and releases the store lock separately. Staging and
    // consumption never hold it, and this does not make launch atomic with removal.
    private func requireRegistration(
        _ id: UUID, matching selection: AssistCoreAIExternalRegistration? = nil
    ) throws -> Record {
        guard let record = try load(), record.id == id,
              selection.map({ $0.bookmark == record.registration.bookmark }) ?? true else { throw Failure.changed }
        return record
    }

    /// A registration must already have been validated against the user's explicit selection.
    /// Never replaces a previous registration, including one this version cannot decode.
    package func save(_ registration: AssistCoreAIExternalRegistration) throws -> Record {
        try withDirectory(create: true) { directoryFD in
            guard let directoryFD else { throw Failure.ioFailure }
            guard try Self.readRecord(in: directoryFD) == nil else { throw Failure.alreadyRegistered }
            try Self.discardPending(in: directoryFD)
            let record = Record(id: UUID(), registration: registration)
            try Self.publish(record, in: directoryFD)
            return record
        }
    }

    /// Removes only the private record confirmed by the caller; never resolves a model URL.
    package func unregister(expected id: UUID) throws {
        try withDirectory(create: false) { fd in
            guard let fd, let current = try Self.readRecord(in: fd), current.record.id == id else {
                throw Failure.changed
            }
            try Task.checkCancellation()
            guard try Self.namedFile(Self.name, in: fd).map(SelectedTextFile.Version.init) == current.version else {
                throw Failure.changed
            }
            guard unlinkat(fd, Self.name, 0) == 0 else { throw Failure.ioFailure }
        }
    }

    private func withDirectory<Result>(create: Bool, _ operation: (Int32?) throws -> Result) throws -> Result {
        try Task.checkCancellation()
        return try AssistCoreAIAssetInventory.withoutMaterialization {
            try withLocalDirectory(create: create, operation)
        }
    }

    private func withLocalDirectory<Result>(create: Bool, _ operation: (Int32?) throws -> Result) throws -> Result {
        try AssistCoreAIManagedPayload.validateRoot(directory)
        let name = directory.lastPathComponent
        let path = directory.path(percentEncoded: false)
        guard !name.isEmpty, !name.utf8.contains(0x2f), !name.utf8.contains(0),
              path.utf8.split(separator: 0x2f).last?.elementsEqual(name.utf8) == true else {
            throw Failure.unsafeLocation
        }
        let parent = directory.deletingLastPathComponent()
        let parentFD = parent.withUnsafeFileSystemRepresentation { $0.map { open($0, Self.directoryFlags) } ?? -1 }
        guard parentFD >= 0 else { throw Self.openFailure(errno) }
        defer { _ = close(parentFD) }
        try Self.validateVolume(parentFD)
        if create, mkdirat(parentFD, name, 0o700) != 0, errno != EEXIST {
            throw Self.openFailure(errno)
        }
        let fd = openat(parentFD, name, Self.directoryFlags)
        if fd < 0, !create, errno == ENOENT { return try operation(nil) }
        guard fd >= 0 else { throw Self.openFailure(errno) }
        defer { _ = close(fd) }
        try Self.validateVolume(fd)
        let info = try Self.info(of: fd)
        guard info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { throw Failure.unsafeLocation }
        try Self.validateNoACL(fd)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw errno == EWOULDBLOCK ? Failure.busy : Failure.ioFailure
        }
        // Release at the end of the transaction even if a concurrent spawn
        // still holds a reference to the descriptor before close-on-exec.
        defer { _ = flock(fd, LOCK_UN) }
        var named = stat()
        guard fstatat(parentFD, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_dev == info.st_dev, named.st_ino == info.st_ino else { throw Failure.unsafeLocation }
        try Task.checkCancellation()
        return try operation(fd)
    }

    private static func readRecord(in directory: Int32) throws -> (record: Record, version: SelectedTextFile.Version)? {
        guard let named = try namedFile(name, in: directory) else { return nil }
        try validatePrivateFile(named)
        let fd = openat(directory, name, O_RDONLY | fileFlags)
        guard fd >= 0 else { throw openFailure(errno) }
        defer { _ = close(fd) }
        let opened = try info(of: fd)
        let version = SelectedTextFile.Version(opened)
        guard version == SelectedTextFile.Version(named) else { throw Failure.changed }
        try validateNoACL(fd)
        guard (headerSize + digestSize + 1...maximumSize).contains(Int(opened.st_size)) else {
            throw Failure.corruptRecord
        }
        let bytes: Data
        do {
            bytes = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: maximumSize + 1) ?? Data()
        } catch { throw Failure.ioFailure }
        guard bytes.count == opened.st_size,
              version == SelectedTextFile.Version(try info(of: fd)),
              try namedFile(name, in: directory).map(SelectedTextFile.Version.init) == version else {
            throw Failure.changed
        }
        return (try decode(bytes), version)
    }

    private static func publish(_ record: Record, in directory: Int32) throws {
        let fd = openat(directory, pending, O_WRONLY | O_CREAT | O_EXCL | fileFlags, 0o600)
        guard fd >= 0 else { throw openFailure(errno) }
        defer { _ = close(fd) }
        let info = try info(of: fd)
        var published = false
        defer {
            if !published, let named = try? namedFile(pending, in: directory), sameFile(named, info) {
                _ = unlinkat(directory, pending, 0)
            }
        }
        try validatePrivateFile(info)
        try validateNoACL(fd)
        let bytes = encode(record)
        do { try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes) }
        catch { throw Failure.ioFailure }
        while fsync(fd) != 0 {
            guard errno == EINTR else { throw Failure.ioFailure }
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
        let written = try Self.info(of: fd)
        try validatePrivateFile(written)
        try validateNoACL(fd)
        guard written.st_size == bytes.count,
              try namedFile(pending, in: directory).map(SelectedTextFile.Version.init) == SelectedTextFile.Version(written)
        else { throw Failure.changed }
        guard renameatx_np(directory, pending, directory, name, UInt32(RENAME_EXCL)) == 0 else {
            throw errno == EEXIST ? Failure.alreadyRegistered : Failure.ioFailure
        }
        published = true
    }

    private static func discardPending(in directory: Int32) throws {
        guard let pendingFile = try namedFile(pending, in: directory) else { return }
        // Only a private regular file at our fixed staging name is an interrupted write.
        try validatePrivateFile(pendingFile)
        let fd = openat(directory, pending, O_RDONLY | fileFlags)
        guard fd >= 0 else { throw openFailure(errno) }
        defer { _ = close(fd) }
        let version = SelectedTextFile.Version(pendingFile)
        guard version == SelectedTextFile.Version(try info(of: fd)) else { throw Failure.changed }
        try validateNoACL(fd)
        guard try namedFile(pending, in: directory).map(SelectedTextFile.Version.init) == version else {
            throw Failure.changed
        }
        guard unlinkat(directory, pending, 0) == 0 else { throw Failure.ioFailure }
    }

    private static func encode(_ record: Record) -> Data {
        var bytes = Data([version])
        withUnsafeBytes(of: record.id.uuid) { bytes.append(contentsOf: $0) }
        bytes.append(record.registration.bookmark)
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        return bytes
    }

    private static func decode(_ bytes: Data) throws -> Record {
        guard bytes.first == version else { throw Failure.unsupportedVersion }
        let contents = bytes.dropLast(digestSize)
        guard SHA256.hash(data: contents).elementsEqual(bytes.suffix(digestSize)) else { throw Failure.corruptRecord }
        let tuple = contents.dropFirst().prefix(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        let bookmark = try AssistCoreAIExternalRegistration(bookmark: Data(contents.dropFirst(headerSize)))
        return Record(id: UUID(uuid: tuple), registration: bookmark)
    }

    private static func validateVolume(_ fd: Int32) throws {
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0 else { throw Failure.ioFailure }
        let excluded = UInt32(MNT_UNION) | UInt32(MNT_IGNORE_OWNERSHIP)
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0, volume.f_flags & excluded == 0 else {
            throw Failure.unsafeLocation
        }
    }

    private static func validatePrivateFile(_ file: stat) throws {
        guard file.st_mode & S_IFMT == S_IFREG, file.st_mode & 0o7777 == 0o600,
              file.st_uid == geteuid(), file.st_nlink == 1,
              file.st_flags & UInt32(SF_DATALESS) == 0 else { throw Failure.unsafeLocation }
    }

    private static func validateNoACL(_ fd: Int32) throws {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            if errno == ENOENT || errno == ENOTSUP { return }
            throw Failure.ioFailure
        }
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        guard acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) == -1, errno == EINVAL else {
            throw Failure.unsafeLocation
        }
    }

    private static func namedFile(_ name: String, in directory: Int32) throws -> stat? {
        var file = stat()
        if fstatat(directory, name, &file, AT_SYMLINK_NOFOLLOW) == 0 { return file }
        if errno == ENOENT { return nil }
        throw openFailure(errno)
    }

    private static func info(of fd: Int32) throws -> stat {
        var file = stat()
        guard fstat(fd, &file) == 0 else { throw Failure.ioFailure }
        return file
    }

    private static func sameFile(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino
    }

    private static func openFailure(_ code: Int32) -> Failure {
        switch code {
        case ELOOP, ENOTDIR, EMLINK, EISDIR: .unsafeLocation
        default: .ioFailure
        }
    }
}
