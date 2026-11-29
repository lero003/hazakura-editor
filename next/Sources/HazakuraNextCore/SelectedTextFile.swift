import Darwin
import Foundation

/// A bounded, read-only snapshot. It holds no path or security scope for future I/O.
public struct SelectedTextFile: Sendable {
    public static let byteLimit = 2 * 1024 * 1024

    public enum ReadError: Error, Equatable {
        case invalidLocation, accessDenied, notRegularFile, notDownloaded, tooLarge
        case invalidUTF8, invalidUTF16, invalidLegacyEncoding, unsupportedEncoding, nonTextControls, changedWhileReading
    }

    /// Available only when explicitly requested, never as fallback detection.
    public enum LegacyJapaneseEncoding: Equatable, Sendable {
        case shiftJIS, eucJP

        var foundationEncoding: String.Encoding {
            self == .shiftJIS ? .shiftJIS : .japaneseEUC
        }

        func decode(_ bytes: Data) -> String? {
            guard !SelectedTextFile.hasConflictingUnicodeMark(bytes),
                  let text = String(data: bytes, encoding: foundationEncoding),
                  !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .privateUse }) else { return nil }
            return text
        }
    }

    public enum Encoding: Equatable, Sendable {
        case utf8, utf8BOM, utf16LE, utf16BE
        case legacyJapanese(LegacyJapaneseEncoding)

        var byteOrderMark: [UInt8] {
            switch self {
            case .utf8, .legacyJapanese: []
            case .utf8BOM: [0xEF, 0xBB, 0xBF]
            case .utf16LE: [0xFF, 0xFE]
            case .utf16BE: [0xFE, 0xFF]
            }
        }
    }

    public enum LineEndings: Equatable, Sendable {
        case none, lf, crlf, cr, mixed
    }

    public struct Format: Sendable {
        public let encoding: Encoding
        public let lineEndings: LineEndings
    }

    public struct Identity: Equatable, Sendable {
        fileprivate let device: dev_t
        fileprivate let inode: ino_t
    }

    /// An observed regular-file version, suitable for equality checks, not a lock or a write precondition.
    public struct Version: Equatable, Sendable {
        fileprivate let identity: Identity
        private let generation: UInt32
        private let birthTime: Timestamp
        private let modificationTime: Timestamp
        private let changeTime: Timestamp
        private let size: off_t

        init(_ info: stat) {
            identity = Identity(device: info.st_dev, inode: info.st_ino)
            generation = info.st_gen
            birthTime = Timestamp(info.st_birthtimespec)
            modificationTime = Timestamp(info.st_mtimespec)
            changeTime = Timestamp(info.st_ctimespec)
            size = info.st_size
        }

        /// Excludes content and metadata changes while also checking for reuse of an inode.
        func identifiesSameObject(as other: Self) -> Bool {
            identity == other.identity && generation == other.generation && birthTime == other.birthTime
        }

        private struct Timestamp: Equatable, Sendable {
            let seconds: time_t
            let nanoseconds: Int

            init(_ value: timespec) {
                seconds = value.tv_sec
                nanoseconds = value.tv_nsec
            }
        }
    }

    public let name: String
    public let source: String
    public let format: Format
    public let originalBytes: Data
    public let version: Version
    public var identity: Identity { version.identity }

    /// Accept only the URL delivered by the app's explicit open action. I/O is off the UI actor.
    @concurrent
    public static func read(from url: URL) async throws -> SelectedTextFile {
        try read(from: url, beforePathRevalidation: {})
    }

    @concurrent
    package static func read(from url: URL, legacyEncoding: LegacyJapaneseEncoding) async throws -> SelectedTextFile {
        try read(from: url, legacyEncoding: legacyEncoding, beforePathRevalidation: {})
    }

    // Per-read, module-internal test seam. The selected descriptor is still pinned here.
    static func read(from url: URL, legacyEncoding: LegacyJapaneseEncoding? = nil,
                     beforePathRevalidation: () throws -> Void) throws -> SelectedTextFile {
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
            // Avoid opening known placeholders, and never follow a leaf symlink.
            guard named.st_mode & S_IFMT != S_IFLNK else { throw ReadError.accessDenied }
            guard named.st_mode & S_IFMT == S_IFREG else { throw ReadError.notRegularFile }
            try requireDownloaded(named)
            try Task.checkCancellation()
            // The name can change after the metadata check. Recheck the pinned descriptor;
            // use NOFOLLOW_ANY for the whole path and NONBLOCK in case of a raced FIFO.
            return Darwin.open(pathname, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        }
        guard fd >= 0 else { throw ReadError.accessDenied }
        defer { _ = Darwin.close(fd) }

        var before = stat()
        guard fstat(fd, &before) == 0 else { throw ReadError.accessDenied }
        return try readPinned(fd, name: url.lastPathComponent, before: before, legacyEncoding: legacyEncoding) { version in
            try beforePathRevalidation()
            try Task.checkCancellation()
            // The pinned fd alone cannot tell if the selected path was removed or redirected.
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

    /// Read only the caller's pinned descriptor, without acquiring a path or permission.
    /// The caller owns the descriptor and revalidates its selection before delivery.
    static func readPinned(
        _ fd: Int32, name: String, before: stat, legacyEncoding: LegacyJapaneseEncoding? = nil,
        revalidate: (Version) throws -> Void
    ) throws -> SelectedTextFile {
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
        let source: String
        let encoding: Encoding
        if let legacyEncoding {
            guard let decoded = legacyEncoding.decode(bytes),
                  decoded.data(using: legacyEncoding.foundationEncoding, allowLossyConversion: false) == bytes else {
                throw ReadError.invalidLegacyEncoding
            }
            (source, encoding) = (decoded, .legacyJapanese(legacyEncoding))
        } else {
            (source, encoding) = try decodeUnicode(bytes)
        }
        // Inspect decoded text, whose ASCII scalar values are single UTF-8 bytes.
        // Allow tab and line separators only; reject DEL and other ASCII controls.
        guard !source.utf8.contains(where: { ($0 < 32 && $0 != 9 && $0 != 10 && $0 != 13) || $0 == 127 }) else {
            throw ReadError.nonTextControls
        }
        let format = Format(encoding: encoding, lineEndings: detectLineEndings(source.utf8))
        try Task.checkCancellation()
        try revalidate(version)
        try Task.checkCancellation()
        return SelectedTextFile(name: name, source: source, format: format, originalBytes: bytes, version: version)
    }

    private static func requireDownloaded(_ info: stat) throws {
        guard info.st_flags & UInt32(SF_DATALESS) == 0 else { throw ReadError.notDownloaded }
    }

    private static func hasUTF32Mark(_ bytes: Data) -> Bool {
        bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) || bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF])
    }

    private static func markedUnicodeEncoding(_ bytes: Data) -> Encoding? {
        [Encoding.utf8BOM, .utf16LE, .utf16BE].first { bytes.starts(with: $0.byteOrderMark) }
    }

    private static func hasConflictingUnicodeMark(_ bytes: Data) -> Bool {
        if hasUTF32Mark(bytes) { return true }
        guard let marked = markedUnicodeEncoding(bytes) else { return false }
        if marked == .utf8BOM {
            // The same three bytes can start valid EUC-JP. Only give the UTF-8 BOM
            // priority when the following body is itself valid UTF-8.
            return String(validating: bytes.dropFirst(marked.byteOrderMark.count), as: UTF8.self) != nil
        }
        return true
    }

    private static func decodeUnicode(_ bytes: Data) throws -> (String, Encoding) {
        // UTF-32 LE shares the first two bytes of UTF-16 LE. Reject both UTF-32 marks first.
        guard !hasUTF32Mark(bytes) else { throw ReadError.unsupportedEncoding }
        let encoding = markedUnicodeEncoding(bytes) ?? .utf8
        let body = bytes.dropFirst(encoding.byteOrderMark.count)
        switch encoding {
        case .utf8, .utf8BOM:
            guard let source = String(validating: body, as: UTF8.self) else { throw ReadError.invalidUTF8 }
            return (source, encoding)
        case .utf16LE, .utf16BE:
            guard body.count.isMultiple(of: 2) else { throw ReadError.invalidUTF16 }
            let units = body.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                stride(from: 0, to: raw.count, by: 2).map { offset in
                    let unit = raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                    return encoding == .utf16LE ? UInt16(littleEndian: unit) : UInt16(bigEndian: unit)
                }
            }
            // Validate rather than replace malformed surrogates; strip only the file's leading mark.
            guard let source = String(validating: units, as: UTF16.self) else { throw ReadError.invalidUTF16 }
            return (source, encoding)
        case .legacyJapanese:
            throw ReadError.unsupportedEncoding // The detector selects only Unicode formats.
        }
    }

    private static func detectLineEndings(_ bytes: String.UTF8View) -> LineEndings {
        var found = LineEndings.none
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let byte = bytes[index]
            bytes.formIndex(after: &index)
            let ending: LineEndings
            switch byte {
            case 10:
                ending = .lf
            case 13:
                if index < bytes.endIndex, bytes[index] == 10 {
                    ending = .crlf
                    bytes.formIndex(after: &index)
                } else {
                    ending = .cr
                }
            default:
                continue
            }
            if found != .none && found != ending { return .mixed }
            found = ending
        }
        return found
    }
}
