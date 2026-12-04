import CryptoKit
import Darwin
import Foundation

/// A bounded, read-only snapshot. It holds no path or security scope for future I/O.
public struct SelectedTextFile: Sendable {
    /// Maximum on-disk bytes, including any byte order mark.
    public static let byteLimit = 10 * 1024 * 1024

    public enum ReadError: Error, Equatable {
        case invalidLocation, accessDenied, notRegularFile, notDownloaded, tooLarge
        case invalidUTF8, invalidUTF16, invalidLegacyEncoding, unsupportedEncoding, unsupportedFileFormat
        case nonTextControls, changedWhileReading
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

    /// An observed filesystem version, suitable for equality checks, not a lock or access grant.
    public struct Version: Equatable, Sendable {
        fileprivate let identity: Identity
        private let generation: UInt32
        private let birthTime: Timestamp
        private let modificationTime: Timestamp
        private let changeTime: Timestamp
        private let size: off_t
        var byteCount: Int { Int(size) }

        init(_ info: stat) {
            identity = Identity(device: info.st_dev, inode: info.st_ino)
            generation = info.st_gen
            birthTime = Timestamp(info.st_birthtimespec)
            modificationTime = Timestamp(info.st_mtimespec)
            changeTime = Timestamp(info.st_ctimespec)
            size = info.st_size
        }

        /// Excludes content and metadata changes while also checking for reuse of an inode.
        package func identifiesSameObject(as other: Self) -> Bool {
            identity == other.identity && generation == other.generation && birthTime == other.birthTime
        }

        /// A provider may update ctime after synchronizing. Only the original writer
        /// can use this hint: it must still compare every byte and pin the full
        /// observed version and supported attributes throughout replacement.
        func matchesContentVersion(of other: Self) -> Bool {
            identifiesSameObject(as: other) && modificationTime == other.modificationTime && size == other.size
        }

        /// Hint for matching already-open book chapters, never authority to read a file.
        /// The record may require reconfirmation if the system assigns a different device number.
        var bookChapterFingerprint: Data {
            identityFingerprint(domain: "hazakura-next/book-chapter/1")
        }

        var workspaceTabFingerprint: Data { identityFingerprint(domain: "hazakura-next/workspace-tab/1") }

        func identityFingerprint(domain: String, includingObservedVersion: Bool = false) -> Data {
            var hash = SHA256()
            hash.update(data: Data(domain.utf8))
            func add<T: FixedWidthInteger>(_ value: T) {
                Swift.withUnsafeBytes(of: value.littleEndian) { hash.update(bufferPointer: $0) }
            }
            add(Int64(identity.device))
            add(UInt64(identity.inode))
            add(generation)
            add(Int64(birthTime.seconds))
            add(Int64(birthTime.nanoseconds))
            if includingObservedVersion {
                add(Int64(modificationTime.seconds))
                add(Int64(modificationTime.nanoseconds))
                add(Int64(changeTime.seconds))
                add(Int64(changeTime.nanoseconds))
                add(Int64(size))
            }
            return Data(hash.finalize())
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
    // Parent identity observed from a folder selection or an explicit editing read.
    // Its contents and timestamps may change; observation does not grant access.
    let selectedParentVersion: Version?
    package var hasObservedParent: Bool { selectedParentVersion != nil }
    public var identity: Identity { version.identity }

    // Session metadata, never a grant or a save precondition.
    package var workspaceTabFingerprint: Data { version.workspaceTabFingerprint }

    package var workspacePositionFingerprint: Data {
        var hash = SHA256()
        hash.update(data: version.identityFingerprint(domain: "hazakura-next/workspace-position/1",
                                                     includingObservedVersion: true))
        hash.update(data: originalBytes)
        return Data(hash.finalize())
    }

    /// Accept only the URL delivered by the app's explicit open action. I/O is off the UI actor.
    @concurrent
    public static func read(from url: URL) async throws -> SelectedTextFile {
        try read(from: url, beforePathRevalidation: {})
    }

    @concurrent
    package static func read(from url: URL, legacyEncoding: LegacyJapaneseEncoding) async throws -> SelectedTextFile {
        try read(from: url, legacyEncoding: legacyEncoding, beforePathRevalidation: {})
    }

    /// Reads an explicitly selected file for editing, with best-effort parent identity.
    /// An unavailable parent observation does not invalidate readable text or grant access.
    @concurrent
    package static func readForEditing(from url: URL, legacyEncoding: LegacyJapaneseEncoding? = nil) async throws -> Self {
        try readForEditing(from: url, legacyEncoding: legacyEncoding, beforePathRevalidation: {})
    }

    /// Reread only the same authorized file object, without falling back to a new path or decoder.
    @concurrent
    package static func readLatest(from url: URL, matching baseline: Self) async throws -> Self {
        guard SelectedFileURL.isLocalAbsolute(url) else { throw ReadError.invalidLocation }
        guard url.lastPathComponent.utf8.elementsEqual(baseline.name.utf8) else { throw ReadError.changedWhileReading }
        let legacy: LegacyJapaneseEncoding?
        if case let .legacyJapanese(encoding) = baseline.format.encoding { legacy = encoding } else { legacy = nil }

        func checkParent() throws {
            guard let selected = baseline.selectedParentVersion else { return }
            guard let observed = observeParent(of: url), selected.identifiesSameObject(as: observed) else {
                throw ReadError.changedWhileReading
            }
        }

        try checkParent()
        return try SelectedFileBytes.withNonMaterializingSelectedDescriptor(from: url) { fd, before, revalidate in
            guard baseline.version.identifiesSameObject(as: Version(before)) else { throw ReadError.changedWhileReading }
            try checkParent()
            return try readPinned(fd, name: baseline.name, before: before, legacyEncoding: legacy,
                                  selectedParentVersion: baseline.selectedParentVersion) { version in
                try revalidate(version)
                try checkParent()
            }
        }
    }

    // Per-read, module-internal test seam. The selected descriptor is still pinned here.
    static func read(from url: URL, legacyEncoding: LegacyJapaneseEncoding? = nil,
                     beforePathRevalidation: () throws -> Void) throws -> SelectedTextFile {
        try SelectedFileBytes.withNonMaterializingSelectedDescriptor(from: url) { fd, before, revalidate in
            try readPinned(fd, name: url.lastPathComponent, before: before, legacyEncoding: legacyEncoding) { version in
                try beforePathRevalidation()
                try revalidate(version)
            }
        }
    }

    // As with read(from:), the path revalidation hook runs with the descriptor still pinned.
    // The metadata probe can be substituted to test a denied observation without a sandbox grant.
    static func readForEditing(
        from url: URL, legacyEncoding: LegacyJapaneseEncoding? = nil,
        observingParent: (URL) -> Version? = SelectedTextFile.observeParent(of:),
        beforePathRevalidation: () throws -> Void
    ) throws -> Self {
        try Task.checkCancellation()
        guard SelectedFileURL.isLocalAbsolute(url) else { throw ReadError.invalidLocation }
        let initialParent = observingParent(url)
        return try SelectedFileBytes.withNonMaterializingSelectedDescriptor(from: url) { fd, before, revalidate in
            try readPinnedSnapshot(fd, name: url.lastPathComponent, before: before, legacyEncoding: legacyEncoding,
                                   byteLimit: Self.byteLimit) { version in
                try beforePathRevalidation()
                try Task.checkCancellation()
                let finalParent = observingParent(url)
                try revalidate(version)
                // Both observations are needed for proof. A missing observation is
                // not a mismatch, and cannot excuse a failed file revalidation.
                guard let initialParent, let finalParent else { return nil }
                guard initialParent.identifiesSameObject(as: finalParent) else { throw ReadError.changedWhileReading }
                return finalParent
            }
        }
    }

    /// The caller has validated the selected file URL. Inspect only its exact direct
    /// parent's metadata; never open a directory or request additional access.
    private static func observeParent(of url: URL) -> Version? {
        url.withUnsafeFileSystemRepresentation { pathname in
            guard let pathname else { return nil }
            // Take the parent from the same pathname the file reader uses, with
            // no URL normalization, symlink resolution, or escape interpretation.
            let path = UnsafeBufferPointer(start: pathname, count: strlen(pathname))
            guard path.first == 0x2F, let separator = path.lastIndex(of: 0x2F), separator < path.count - 1 else { return nil }
            var parentPath = Array(path.prefix(max(1, separator)))
            parentPath.append(0)

            func metadata() -> Version? {
                var info = stat()
                guard fstatat(AT_FDCWD, parentPath, &info, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                      info.st_mode & S_IFMT == S_IFDIR else { return nil }
                return Version(info)
            }

            // Even a metadata lookup can encounter a dataless ancestor. Limit
            // this synchronous, thread-local opt-out to the added probe.
            let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
            let scope = IOPOL_SCOPE_THREAD
            let previous = getiopolicy_np(type, scope)
            guard previous >= 0 else { return nil }
            if previous == IOPOL_MATERIALIZE_DATALESS_FILES_OFF { return metadata() }
            guard setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { return nil }
            defer { _ = setiopolicy_np(type, scope, previous) }
            return metadata()
        }
    }

    /// Read only the caller's pinned descriptor, without acquiring a path or permission.
    /// The caller owns the descriptor and revalidates its selection before delivery.
    static func readPinned(
        _ fd: Int32, name: String, before: stat, legacyEncoding: LegacyJapaneseEncoding? = nil,
        selectedParentVersion: Version? = nil, byteLimit: Int = SelectedTextFile.byteLimit,
        revalidate: (Version) throws -> Void
    ) throws -> SelectedTextFile {
        try readPinnedSnapshot(fd, name: name, before: before, legacyEncoding: legacyEncoding, byteLimit: byteLimit) { version in
            try revalidate(version)
            return selectedParentVersion
        }
    }

    private static func readPinnedSnapshot(
        _ fd: Int32, name: String, before: stat, legacyEncoding: LegacyJapaneseEncoding?, byteLimit: Int,
        revalidate: (Version) throws -> Version?
    ) throws -> Self {
        let (bytes, version) = try SelectedFileBytes.readPinned(fd, before: before, byteLimit: min(byteLimit, Self.byteLimit))
        guard !hasPDFHeader(bytes) else { throw ReadError.unsupportedFileFormat }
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
        let selectedParentVersion = try revalidate(version)
        try Task.checkCancellation()
        return SelectedTextFile(name: name, source: source, format: format, originalBytes: bytes, version: version,
                                selectedParentVersion: selectedParentVersion)
    }

    // Even a PDF with no binary marker can decode as plain ASCII. This check is
    // intentionally limited to the raw first line; it is not a general format sniffer.
    static func hasPDFHeader(_ bytes: Data) -> Bool {
        let prefix = "%PDF-".utf8
        guard bytes.starts(with: prefix) else { return false }
        let suffix = Array(bytes.dropFirst(prefix.count).prefix(4))
        return suffix.count == 4 && (48...57).contains(suffix[0]) && suffix[1] == 46 &&
            (48...57).contains(suffix[2]) && (suffix[3] == 10 || suffix[3] == 13)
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
