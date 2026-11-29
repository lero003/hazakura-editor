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
        try withSelectedDescriptor(from: url) { fd, before, revalidate in
            // A file URL with an empty host can still select a mounted network volume.
            var volume = statfs()
            guard fstatfs(fd, &volume) == 0 else { throw ReadError.accessDenied }
            guard volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw ReadError.invalidLocation }
            let (bytes, version) = try readPinned(fd, before: before, byteLimit: byteLimit)
            try revalidate(version)
            return bytes
        }
    }

    static func withSelectedDescriptor<Result>(
        from url: URL, _ body: (Int32, stat, (SelectedTextFile.Version) throws -> Void) throws -> Result
    ) throws -> Result {
        try Task.checkCancellation()
        let host = url.host(percentEncoded: false) ?? ""
        let path = url.path(percentEncoded: false)
        guard SelectedFileURL.hasNoExtraComponents(url), host.isEmpty || host == "localhost",
              path.hasPrefix("/"), !path.utf8.contains(0) else { throw ReadError.invalidLocation }

        let fd = try url.withUnsafeFileSystemRepresentation { pathname in
            guard let pathname else { return -1 as Int32 }
            var named = stat()
            guard fstatat(AT_FDCWD, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0 else {
                throw ReadError.accessDenied
            }
            guard named.st_mode & S_IFMT != S_IFLNK else { throw ReadError.accessDenied }
            guard named.st_mode & S_IFMT == S_IFREG else { throw ReadError.notRegularFile }
            try requireDownloaded(named)
            try Task.checkCancellation()
            // Recheck the pinned descriptor. NONBLOCK avoids waiting on a raced FIFO.
            return Darwin.open(pathname, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        }
        guard fd >= 0 else { throw ReadError.accessDenied }
        defer { _ = Darwin.close(fd) }

        var before = stat()
        guard fstat(fd, &before) == 0 else { throw ReadError.accessDenied }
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
        guard before.st_mode & S_IFMT == S_IFREG else { throw ReadError.notRegularFile }
        try requireDownloaded(before)
        guard before.st_size >= 0, before.st_size <= byteLimit else { throw ReadError.tooLarge }

        var bytes = Data()
        bytes.reserveCapacity(Int(before.st_size))
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        while true {
            try Task.checkCancellation()
            let maximum = min(buffer.count, byteLimit - bytes.count + 1)
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, maximum) }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw ReadError.accessDenied
            }
            bytes.append(contentsOf: buffer.prefix(count))
            guard bytes.count <= byteLimit else { throw ReadError.tooLarge }
        }

        try Task.checkCancellation()
        var after = stat()
        guard fstat(fd, &after) == 0 else { throw ReadError.accessDenied }
        let version = Version(before)
        guard after.st_mode & S_IFMT == S_IFREG, bytes.count == after.st_size,
              Version(after) == version else { throw ReadError.changedWhileReading }
        try Task.checkCancellation()
        return (bytes, version)
    }

    private static func requireDownloaded(_ info: stat) throws {
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw ReadError.notDownloaded }
    }
}
