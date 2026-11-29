import Darwin
import System

extension AssistCoreAIManagedPayload {
    enum StagingError: Error, Equatable {
        case invalidDirectory, alreadyExists, outputUnavailable
    }

    /// Stages one pin into its already-open, private parent directory. The caller
    /// owns the unpublished tree, chooses the parent for this pin, and must keep
    /// other writers out of it. Cleanup is best effort: discard the entire tree
    /// on false or throw. Success checks the leaf only at that instant and does
    /// not authorize loading or publishing the tree. Both FDs are borrowed;
    /// the caller must own the source offset exclusively while we seek to zero
    /// and read. Call off the main actor for real assets.
    static func stageFile(_ pin: FilePin, from source: FileDescriptor, in directory: FileDescriptor) throws -> Bool {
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

            try validateOutput(output, mode: 0o600, bytes: 0)
            guard let digest = try SelectedFileBytes.hashManagedFile(source.rawValue, exactSize: pin.byteCount, consuming: {
                try writeAll($0, to: output)
            }), pin.matches(byteCount: pin.byteCount, digest: digest) else { return false }

            try Task.checkCancellation()
            guard fchmod(output, 0o400) == 0 else { throw StagingError.outputUnavailable }
            try sync(output)
            let info = try validateOutput(output, mode: 0o400, bytes: pin.byteCount)
            guard matchesLeaf(info, at: leaf, in: parent) else { throw StagingError.outputUnavailable }
            try Task.checkCancellation()
            keep = true
            return true
        }
    }

    private static func validatePrivateDirectory(_ fd: Int32) throws {
        var info = stat()
        var volume = statfs()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o700,
              info.st_flags & UInt32(SF_DATALESS) == 0,
              fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
              volume.f_flags & UInt32(MNT_UNION | MNT_IGNORE_OWNERSHIP) == 0, hasNoACL(fd) else {
            throw StagingError.invalidDirectory
        }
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
