import CryptoKit
import Darwin
import Foundation

/// Shared bounded I/O for explicitly selected regular files. The caller owns any
/// picker access; this code neither grants nor retains access for future reads.
package enum SelectedFileBytes {
    package static let coverByteLimit = 4 * 1024 * 1024
    // These I/O error cases are shared with the existing public text-reader API.
    private typealias ReadError = SelectedTextFile.ReadError
    private typealias Version = SelectedTextFile.Version

    @concurrent
    package static func readCover(from url: URL) async throws -> Data {
        try readLocalFile(from: url, byteLimit: coverByteLimit)
    }

    static func readLocalFile(from url: URL, byteLimit: Int) throws -> Data {
        try withNonMaterializingSelectedDescriptor(from: url) { fd, before, revalidate in
            try requireLocalVolume(fd)
            let (bytes, version) = try readPinned(fd, before: before, byteLimit: byteLimit)
            try revalidate(version)
            return bytes
        }
    }

    /// Returns a digest, measured length, and observed version, never the file's contents.
    static func hashLocalFile(from url: URL, byteLimit: Int) throws -> (
        byteCount: Int, digest: SHA256.Digest, version: SelectedTextFile.Version
    ) {
        try withSelectedDescriptor(from: url) { fd, before, revalidate in
            try requireLocalVolume(fd)
            let result = try hashDescriptor(fd, before: before, byteLimit: byteLimit)
            try revalidate(result.version)
            return result
        }
    }

    /// The caller owns a freshly opened descriptor. This checks the opened
    /// file, not a path or the pack membership claimed by the resolver.
    static func hashManagedFile(
        _ fd: Int32, exactSize: Int, expectedVersion: SelectedTextFile.Version? = nil,
        consuming consume: (UnsafeRawBufferPointer) throws -> Void = { _ in }
    ) throws -> SHA256.Digest? {
        try Task.checkCancellation()
        var before = stat()
        guard fstat(fd, &before) == 0 else { throw ReadError.accessDenied }
        if let expectedVersion, Version(before) != expectedVersion { throw ReadError.changedWhileReading }
        guard before.st_mode & S_IFMT == S_IFREG, before.st_size == exactSize else { return nil }
        try requireLocalVolume(fd)
        try requireDownloaded(before)
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw ReadError.accessDenied }
        let result = try hashDescriptor(fd, before: before, byteLimit: exactSize, consuming: consume)
        return result.byteCount == exactSize ? result.digest : nil
    }

    private static func hashDescriptor(
        _ fd: Int32, before: stat, byteLimit: Int, consuming consume: (UnsafeRawBufferPointer) throws -> Void = { _ in }
    ) throws -> (byteCount: Int, digest: SHA256.Digest, version: Version) {
        let (hasher, byteCount, version) = try consumePinned(
            fd, before: before, byteLimit: byteLimit, initial: { SHA256() }
        ) { hasher, chunk in
            try consume(chunk)
            hasher.update(bufferPointer: chunk)
        }
        return (byteCount, hasher.finalize(), version)
    }

    private static func requireLocalVolume(_ fd: Int32) throws {
        // A file URL with an empty host can still select a mounted network volume.
        var volume = statfs()
        guard fstatfs(fd, &volume) == 0 else { throw ReadError.accessDenied }
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw ReadError.invalidLocation }
    }

    /// Leaves the caller's materialization policy unchanged for managed readers.
    static func withSelectedDescriptor<Result>(
        from url: URL, beforeOpen: () throws -> Void = {},
        _ body: (Int32, stat, (SelectedTextFile.Version) throws -> Void) throws -> Result
    ) throws -> Result {
        try withSelectedDescriptor(from: url, suppressMaterialization: false, beforeOpen: beforeOpen, body)
    }

    /// Normal direct reads opt out of materialization, including during pathname lookup and revalidation.
    static func withNonMaterializingSelectedDescriptor<Result>(
        from url: URL, beforeOpen: () throws -> Void = {},
        _ body: (Int32, stat, (SelectedTextFile.Version) throws -> Void) throws -> Result
    ) throws -> Result {
        try withSelectedDescriptor(from: url, suppressMaterialization: true, beforeOpen: beforeOpen, body)
    }

    // The synchronous per-read hook runs after the pathname checks, immediately before open.
    private static func withSelectedDescriptor<Result>(
        from url: URL, suppressMaterialization: Bool, beforeOpen: () throws -> Void,
        _ body: (Int32, stat, (SelectedTextFile.Version) throws -> Void) throws -> Result
    ) throws -> Result {
        try Task.checkCancellation()
        guard SelectedFileURL.isLocalAbsolute(url) else { throw ReadError.invalidLocation }

        // This scope and both callbacks are synchronous; the thread policy never crosses an await.
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previousPolicy: Int32?
        if suppressMaterialization {
            let previous = getiopolicy_np(type, scope)
            guard previous >= 0 else { throw ReadError.accessDenied }
            if previous == IOPOL_MATERIALIZE_DATALESS_FILES_OFF {
                previousPolicy = nil
            } else {
                guard setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
                    throw ReadError.accessDenied
                }
                previousPolicy = previous
            }
        } else {
            previousPolicy = nil
        }
        defer { if let previousPolicy { _ = setiopolicy_np(type, scope, previousPolicy) } }

        func lookupError(_ code: Int32) -> ReadError {
            // TN3150: lookup/open can need materialization even if the leaf looked available.
            suppressMaterialization && code == EDEADLK ? .notDownloaded : .accessDenied
        }

        let (fd, named) = try url.withUnsafeFileSystemRepresentation { pathname -> (Int32, stat) in
            guard let pathname else { throw ReadError.accessDenied }
            var named = stat()
            guard fstatat(AT_FDCWD, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
                throw lookupError(errno)
            }
            guard named.st_mode & S_IFMT != S_IFLNK else { throw ReadError.accessDenied }
            guard named.st_mode & S_IFMT == S_IFREG else { throw ReadError.notRegularFile }
            try requireDownloaded(named)
            try beforeOpen()
            try Task.checkCancellation()
            // NONBLOCK avoids waiting on a raced FIFO.
            let fd = Darwin.open(pathname, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
            guard fd >= 0 else { throw lookupError(errno) }
            return (fd, named)
        }
        defer { _ = Darwin.close(fd) }

        var before = stat()
        guard fstat(fd, &before) == 0 else { throw ReadError.accessDenied }
        guard before.st_mode & S_IFMT == S_IFREG else { throw ReadError.notRegularFile }
        // The name must still select the same object. Its opened version is the read baseline.
        guard Version(named).identifiesSameObject(as: Version(before)) else { throw ReadError.changedWhileReading }
        try requireDownloaded(before)
        try Task.checkCancellation()
        return try body(fd, before) { version in
            try Task.checkCancellation()
            // A pinned descriptor alone cannot tell if the selected name was removed or redirected.
            let pathMatches = url.withUnsafeFileSystemRepresentation { pathname in
                guard let pathname else { return false }
                var named = stat()
                return fstatat(AT_FDCWD, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0
                    && named.st_mode & S_IFMT == S_IFREG && Version(named) == version
            }
            try Task.checkCancellation()
            guard pathMatches else { throw ReadError.changedWhileReading }
        }
    }

    /// The caller owns the file descriptor and revalidates the selection before delivery.
    static func readPinned(_ fd: Int32, before: stat, byteLimit: Int) throws -> (Data, SelectedTextFile.Version) {
        let (bytes, _, version) = try consumePinned(fd, before: before, byteLimit: byteLimit, initial: {
            var bytes = Data()
            bytes.reserveCapacity(Int(before.st_size))
            return bytes
        }) { bytes, chunk in
            bytes.append(chunk.assumingMemoryBound(to: UInt8.self))
        }
        return (bytes, version)
    }

    /// Reuses one buffer. A chunk is valid only for the duration of its callback.
    private static func consumePinned<Output>(
        _ fd: Int32, before: stat, byteLimit: Int, initial: () -> Output,
        consume: (inout Output, UnsafeRawBufferPointer) throws -> Void
    ) throws -> (Output, Int, Version) {
        try Task.checkCancellation()
        guard before.st_mode & S_IFMT == S_IFREG else { throw ReadError.notRegularFile }
        try requireDownloaded(before)
        guard before.st_size >= 0, before.st_size <= byteLimit else { throw ReadError.tooLarge }

        var output = initial()
        var byteCount = 0
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            try Task.checkCancellation()
            let remaining = byteLimit - byteCount
            let maximum = remaining < buffer.count ? remaining + 1 : buffer.count
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, maximum) }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw ReadError.accessDenied
            }
            guard count <= remaining else { throw ReadError.tooLarge }
            try buffer.withUnsafeBytes { try consume(&output, UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
            byteCount += count
        }

        try Task.checkCancellation()
        var after = stat()
        guard fstat(fd, &after) == 0 else { throw ReadError.accessDenied }
        let version = Version(before)
        guard after.st_mode & S_IFMT == S_IFREG, byteCount == after.st_size,
              Version(after) == version else { throw ReadError.changedWhileReading }
        try Task.checkCancellation()
        return (output, byteCount, version)
    }

    private static func requireDownloaded(_ info: stat) throws {
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw ReadError.notDownloaded }
    }
}
