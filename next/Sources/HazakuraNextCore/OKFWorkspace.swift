import Darwin
import Foundation

package struct OKFDiscovery: Encodable {
    struct File: Encodable {
        let relativePath: String
        let content: String?
        let byteLength: Int
        let unreadableReason: String?
    }

    let bundleRoot: String
    private(set) var files: [File] = []
    private(set) var scannedEntries = 0
    private(set) var totalBytesRead = 0
    private(set) var truncationReason: String?
    package var truncated: Bool { truncationReason != nil }

    package static func scan(_ catalogs: [SelectedFolderCatalog], rootURL: URL) throws -> Self {
        var result = Self(bundleRoot: catalogs.last?.folderName ?? "")
        try SelectedFolderCatalog.withOKFFolder(catalogs, rootURL: rootURL) { fd, check in
            try result.walk(fd, path: "", depth: 0)
            try check()
        }
        return result
    }

    private mutating func walk(_ fd: Int32, path: String, depth: Int) throws {
        try Task.checkCancellation()
        let copy = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard copy >= 0 else { throw POSIXError(.EACCES) }
        guard let stream = fdopendir(copy) else { close(copy); throw POSIXError(.EACCES) }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            try Task.checkCancellation()
            errno = 0
            guard var entry = readdir(stream)?.pointee else {
                if errno != 0 { throw POSIXError(.EIO) }
                break
            }
            guard let name = withUnsafeBytes(of: &entry.d_name, { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) }),
                  name != ".", name != ".." else { continue }
            guard scannedEntries < 2000 else { truncationReason = "walk-entries"; return }
            scannedEntries += 1
            names.append(name)
        }
        var parent = stat()
        guard fstat(fd, &parent) == 0 else { throw POSIXError(.EIO) }
        for name in names.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
            try Task.checkCancellation()
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == parent.st_dev else { continue }
            let relative = path.isEmpty ? name : path + "/" + name
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                guard !name.hasPrefix("."), !["node_modules", "target", "dist", "build"].contains(name) else { continue }
                guard depth < 16 else { truncationReason = "depth"; return }
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { throw POSIXError(.EACCES) }
                defer { close(child) }
                var opened = stat()
                guard fstat(child, &opened) == 0, opened.st_ino == info.st_ino, opened.st_dev == info.st_dev else {
                    throw SelectedFolderCatalog.ScanError.selectionChanged
                }
                try walk(child, path: relative, depth: depth + 1)
                var stillNamed = stat()
                guard fstatat(fd, name, &stillNamed, AT_SYMLINK_NOFOLLOW) == 0,
                      stillNamed.st_dev == opened.st_dev, stillNamed.st_ino == opened.st_ino else {
                    throw SelectedFolderCatalog.ScanError.selectionChanged
                }
            case S_IFREG where name.lowercased().hasSuffix(".md"):
                guard files.count < 200 else { truncationReason = "markdown-files"; return }
                let size = Int(info.st_size)
                if size > 10 * 1024 * 1024 || size > 32 * 1024 * 1024 - totalBytesRead {
                    files.append(.init(relativePath: relative, content: nil, byteLength: size, unreadableReason: "over-budget"))
                    truncationReason = size > 10 * 1024 * 1024 ? "file-bytes" : "total-bytes"
                    return
                }
                var content: String?
                var reason: String? = "io-error"
                if info.st_flags & UInt32(SF_DATALESS) == 0 {
                    let file = openat(fd, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
                    if file >= 0 {
                        defer { close(file) }
                        var actual = stat()
                        if fstat(file, &actual) == 0, actual.st_dev == info.st_dev, actual.st_ino == info.st_ino,
                           actual.st_size == info.st_size,
                           let (bytes, _) = try? SelectedFileBytes.readPinned(file, before: actual, byteLimit: size) {
                            totalBytesRead += bytes.count
                            content = String(data: bytes, encoding: .utf8)
                            reason = content == nil ? "non-utf8" : nil
                        }
                    }
                }
                files.append(.init(relativePath: relative, content: content, byteLength: size, unreadableReason: reason))
            default: continue
            }
            if truncated { return }
        }
    }
}

package struct OKFTemplate: Decodable {
    package struct File: Decodable { let relativePath: String; let contents: String }
    let defaultFolderName: String
    let files: [File]

    /// Prepare the complete tree privately on the target volume; publish in one exclusive rename.
    package func create(_ catalogs: [SelectedFolderCatalog], rootURL: URL, parentURL: URL) throws -> URL {
        func safe(_ name: String) -> Bool {
            !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains(":") && !name.contains("\0")
        }
        guard safe(defaultFolderName), !files.isEmpty else { throw POSIXError(.EINVAL) }
        let manager = FileManager.default
        let stage = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                    appropriateFor: parentURL, create: true)
        defer { try? manager.removeItem(at: stage) }
        let tree = stage.appending(component: "starter", directoryHint: .isDirectory)
        try manager.createDirectory(at: tree, withIntermediateDirectories: false)
        for file in files {
            try Task.checkCancellation()
            let parts = file.relativePath.components(separatedBy: "/")
            guard parts.allSatisfy(safe), file.relativePath.hasSuffix(".md") else { throw POSIXError(.EINVAL) }
            let url = parts.reduce(tree) { $0.appending(component: $1) }
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.contents.utf8).write(to: url, options: .withoutOverwriting)
        }
        return try SelectedFolderCatalog.withOKFFolder(catalogs, rootURL: rootURL) { fd, check in
            try Task.checkCancellation()
            try check()
            guard renameatx_np(AT_FDCWD, tree.path, fd, defaultFolderName, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return parentURL.appending(component: defaultFolderName).appending(component: "index.md")
        }
    }
}
