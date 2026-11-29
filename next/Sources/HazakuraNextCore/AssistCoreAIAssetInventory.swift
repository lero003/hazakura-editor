import Darwin
import Foundation

/// Inspects only the tree implied by the fixed payload pins. An unexpected
/// name stops the walk without opening or descending into that entry.
struct AssistCoreAIAssetInventory {
    typealias Versions = [String: SelectedTextFile.Version]
    private enum Kind: Equatable { case file, directory }
    private let children: [String: [String: Kind]]
    private static let manifest = "hazakura-resource-manifest.json"
    private static let manifestLimit = 512 * 1024
    private typealias ReadError = SelectedTextFile.ReadError

    init(paths: [[Substring]]) throws {
        var tree: [String: [String: Kind]] = [:]
        for path in paths {
            var parent = ""
            for (index, component) in path.enumerated() {
                let name = String(component)
                let kind: Kind = index == path.count - 1 ? .file : .directory
                if (parent.isEmpty && name == Self.manifest)
                    || (tree[parent]?[name].map { $0 != .directory || kind != .directory } ?? false) {
                    throw ReadError.invalidLocation
                }
                tree[parent, default: [:]][name] = kind
                parent += "/" + name
            }
        }
        children = tree
    }

    /// A matching pair of observations is not an atomic snapshot or permission to load.
    func verifyingUnchanged(in root: URL, _ verify: (Versions) throws -> Bool) throws -> Bool {
        try Self.withoutMaterialization {
            guard let before = try observe(root), try verify(before) else { return false }
            let after = try observe(root)
            try Task.checkCancellation()
            return after == before
        }
    }

    /// The scope is synchronous: this thread-local policy never crosses an await.
    private static func withoutMaterialization<Result>(_ body: () throws -> Result) throws -> Result {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        guard previous >= 0 else { throw ReadError.accessDenied }
        if previous == IOPOL_MATERIALIZE_DATALESS_FILES_OFF { return try body() }
        guard setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw ReadError.accessDenied
        }
        defer { _ = setiopolicy_np(type, scope, previous) }
        return try body()
    }

    private func observe(_ root: URL) throws -> Versions? {
        try root.withUnsafeFileSystemRepresentation { pathname in
            guard let pathname else { throw ReadError.invalidLocation }
            let bytes = UnsafeRawBufferPointer(start: pathname, count: strlen(pathname))
            guard bytes.first == 0x2F, !bytes.split(separator: 0x2F).contains(where: Self.isDotEntry) else {
                throw ReadError.invalidLocation
            }
            var versions: Versions = [:]
            guard try observeDirectory(at: pathname, relativeTo: AT_FDCWD, key: "", device: nil,
                                       versions: &versions) else { return nil }
            return versions
        }
    }

    private func observeDirectory(
        at pathname: UnsafePointer<CChar>, relativeTo parent: Int32, key: String, device: dev_t?,
        versions: inout Versions
    ) throws -> Bool {
        try Task.checkCancellation()
        guard var remaining = children[key] else { return false }
        var named = stat()
        guard fstatat(parent, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0 else { throw ReadError.accessDenied }
        guard named.st_mode & S_IFMT == S_IFDIR, Self.isMaterialized(named) else { return false }
        let fd = openat(parent, pathname, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw ReadError.accessDenied }
        var ownsDescriptor = true
        defer { if ownsDescriptor { _ = Darwin.close(fd) } }

        var before = stat()
        var volume = statfs()
        guard fstat(fd, &before) == 0, fstatfs(fd, &volume) == 0 else { throw ReadError.accessDenied }
        let stamp = SelectedTextFile.Version(before)
        // fdopendir can read entries before returning, and union mounts can
        // make it enumerate the entire directory. Validate before transfer.
        guard stamp == SelectedTextFile.Version(named), Self.isMaterialized(before),
              volume.f_flags & UInt32(MNT_LOCAL) != 0, volume.f_flags & UInt32(MNT_UNION) == 0,
              device == nil || before.st_dev == device else { return false }
        try Task.checkCancellation()
        guard let stream = fdopendir(fd) else { throw ReadError.accessDenied }
        ownsDescriptor = false
        defer { _ = closedir(stream) }

        var sawManifest = false
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw ReadError.accessDenied }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { storage -> String? in
                guard length > 0, length < storage.count, storage[length] == 0 else { return nil }
                let bytes = storage.prefix(length)
                guard bytes.allSatisfy({ (1..<128).contains($0) && $0 != 0x2F }) else { return nil }
                return String(decoding: bytes, as: UTF8.self)
            }
            guard let name else { return false }
            if name == "." || name == ".." { continue }
            let isManifest = key.isEmpty && name == Self.manifest && !sawManifest
            let kind = remaining.removeValue(forKey: name)
            guard isManifest || kind != nil else { return false }
            let childKey = key + "/" + name
            let accepted = try name.withCString { childName in
                var info = stat()
                guard fstatat(fd, childName, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw ReadError.accessDenied }
                guard info.st_dev == before.st_dev, Self.isMaterialized(info) else { return false }
                if kind == .directory {
                    guard info.st_mode & S_IFMT == S_IFDIR else { return false }
                    return try observeDirectory(at: childName, relativeTo: fd, key: childKey, device: before.st_dev,
                                                versions: &versions)
                }
                guard info.st_mode & S_IFMT == S_IFREG,
                      !isManifest || (0...Self.manifestLimit).contains(Int(info.st_size)) else { return false }
                versions[childKey] = SelectedTextFile.Version(info)
                return true
            }
            guard accepted else { return false }
            if isManifest { sawManifest = true }
        }
        guard remaining.isEmpty else { return false }
        try Task.checkCancellation()
        var after = stat()
        guard fstat(fd, &after) == 0,
              fstatat(parent, pathname, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0 else { throw ReadError.accessDenied }
        guard stamp == SelectedTextFile.Version(after), stamp == SelectedTextFile.Version(named),
              Self.isMaterialized(after), Self.isMaterialized(named) else { return false }
        versions[key] = stamp
        return true
    }

    private static func isMaterialized(_ info: stat) -> Bool {
        info.st_flags & UInt32(SF_DATALESS) == 0
    }

    private static func isDotEntry(_ bytes: UnsafeRawBufferPointer.SubSequence) -> Bool {
        bytes.elementsEqual(".".utf8) || bytes.elementsEqual("..".utf8)
    }
}
