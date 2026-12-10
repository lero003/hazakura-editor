import CryptoKit
import Foundation

/// A bounded backup archive for explicitly captured saved text, not the unsaved recovery store.
/// A key groups snapshots; it never grants file access. The archive retains neither URLs nor scopes.
package struct SavedVersionHistory: Sendable {
    package enum Failure: Error, Equatable, Sendable {
        case invalidDocument, invalidDate, capacityExceeded, corruptArchive, unsupportedArchive
        case destinationHistoryExists
    }

    package struct DocumentKey: Hashable, Sendable {
        fileprivate let bytes: Data
        fileprivate let location: Data?

        init(bytes: Data) throws {
            try self.init(bytes: bytes, location: nil)
        }

        fileprivate init(bytes: Data, location: Data?) throws {
            guard bytes.count == 32, location == nil || location?.count == 32 else { throw Failure.invalidDocument }
            self.bytes = bytes
            self.location = location
        }

        // The location is supplemental archive metadata, not part of the existing identity key.
        package static func == (lhs: Self, rhs: Self) -> Bool { lhs.bytes == rhs.bytes }

        package func hash(into hasher: inout Hasher) { hasher.combine(bytes) }

        var hasLocation: Bool { location != nil }

        func canCarryForward(to current: Self) -> Bool {
            self != current && hasLocation && location == current.location
        }

        /// Construct from an already authorized, validated original; does not inspect the filesystem.
        /// A different path or a replaced file object gets a different history by default.
        package init(exactFileURL url: URL, version: SelectedTextFile.Version) throws {
            guard SelectedFileURL.isLocalAbsolute(url),
                  let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
                  let path = raw.removingPercentEncoding, !path.utf8.contains(0) else { throw Failure.invalidDocument }
            let parts = path.utf8.split(separator: 0x2F, omittingEmptySubsequences: false)
            guard parts.count > 1, parts.first?.isEmpty == true,
                  parts.count == raw.utf8.split(separator: 0x2F, omittingEmptySubsequences: false).count,
                  parts.dropFirst().allSatisfy({ !$0.isEmpty && !$0.elementsEqual([0x2E]) && !$0.elementsEqual([0x2E, 0x2E]) })
            else { throw Failure.invalidDocument }
            let pathBytes = Data(path.utf8)
            var identityHash = SHA256()
            identityHash.update(data: version.identityFingerprint(domain: "hazakura-next/saved-version-history/document/1"))
            identityHash.update(data: pathBytes)
            bytes = Data(identityHash.finalize())

            var locationHash = SHA256()
            locationHash.update(data: Data("hazakura-next/saved-version-history/location/1".utf8))
            locationHash.update(data: pathBytes)
            location = Data(locationHash.finalize())
        }
    }

    package struct Entry: Equatable, Sendable, Identifiable {
        package let id: UUID
        package let source: String
        package let recordedAt: Date

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.recordedAt == rhs.recordedAt && SourceEquality.matches(lhs.source, rhs.source)
        }
    }

    private struct Record: Sendable {
        var key: DocumentKey
        let entry: Entry
        let sourceBytes: Int
    }

    package static let maximumSourceBytes = 1 * 1_024 * 1_024
    package static let maximumTotalSourceBytes = 8 * 1_024 * 1_024
    package static let maximumEntriesPerDocument = 8
    package static let maximumEntries = 64
    private static let legacyMagic = Data("HAZVERS1".utf8)
    private static let magic = Data("HAZVERS2".utf8)
    private static let digestBytes = 32
    private static let legacyRecordOverhead = digestBytes + 16 + 8 + 4
    private static let recordOverhead = legacyRecordOverhead + 1 + digestBytes
    static let minimumEncodedBytes = magic.count + 4 + digestBytes
    static let maximumEncodedBytes = minimumEncodedBytes + maximumEntries * recordOverhead + maximumTotalSourceBytes

    private var records: [Record] = []
    private var totalSourceBytes = 0

    package static let automaticEntriesPerDocument = 30
    private let entriesPerDocument: Int
    init(automatic: Bool = false) {
        entriesPerDocument = automatic ? Self.automaticEntriesPerDocument : Self.maximumEntriesPerDocument
    }

    /// Newest captured first, irrespective of wall-clock changes.
    func versions(for key: DocumentKey) -> [Entry] {
        records.reversed().filter { $0.key == key }.map(\.entry)
    }

    /// Read-only fallback at the exact selection; it never treats other objects as this document's versions.
    func earlierFiles(at key: DocumentKey) -> [Entry] {
        guard let location = key.location else { return [] }
        return records.reversed().filter { $0.key != key && $0.key.location == location }.map(\.entry)
    }

    /// An exact repeat of the latest record is a no-op. At capacity fail without silently evicting history.
    @discardableResult
    mutating func record(_ source: String, for key: DocumentKey, at date: Date) throws -> Entry {
        guard date.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidDate }
        let count = source.utf8.prefix(Self.maximumSourceBytes + 1).count
        guard count <= Self.maximumSourceBytes else { throw Failure.capacityExceeded }
        if let latest = records.last(where: { $0.key == key }), SourceEquality.matches(latest.entry.source, source) {
            return latest.entry
        }
        let entry = Entry(id: UUID(), source: source, recordedAt: date)
        try append(Record(key: key, entry: entry, sourceBytes: count))
        return entry
    }

    @discardableResult
    mutating func remove(_ id: UUID, for key: DocumentKey) -> Bool {
        guard let index = records.firstIndex(where: { $0.key == key && $0.entry.id == id }) else { return false }
        totalSourceBytes -= records.remove(at: index).sourceBytes
        return true
    }

    /// This is used only for the separate, rotating automatic archive.
    mutating func makeRoomForAutomaticRecord(_ source: String, for key: DocumentKey) throws {
        let size = source.utf8.prefix(Self.maximumSourceBytes + 1).count
        guard size <= Self.maximumSourceBytes else { throw Failure.capacityExceeded }
        if let last = versions(for: key).first, SourceEquality.matches(last.source, source) { return }
        if versions(for: key).count >= entriesPerDocument, let oldest = versions(for: key).last {
            remove(oldest.id, for: key)
        }
        while records.count >= Self.maximumEntries || totalSourceBytes + size > Self.maximumTotalSourceBytes {
            totalSourceBytes -= records.removeFirst().sourceBytes
        }
    }

    /// Rebinds only the exact old key, without merging histories or changing entries or budgets.
    mutating func carryForward(from previous: DocumentKey, to current: DocumentKey) throws -> Bool {
        guard previous.canCarryForward(to: current) else { return false }
        let matching = records.indices.filter { records[$0].key == previous }
        guard !matching.isEmpty else { return false }
        guard !records.contains(where: { $0.key == current }) else { throw Failure.destinationHistoryExists }
        // Only this verified transition may supply the location missing from a legacy record.
        guard matching.allSatisfy({ records[$0].key.location == nil || records[$0].key.location == previous.location }) else {
            throw Failure.corruptArchive
        }
        for index in matching { records[index].key = current }
        return true
    }

    private mutating func append(_ record: Record) throws {
        guard records.count < Self.maximumEntries,
              records.lazy.filter({ $0.key == record.key }).count < entriesPerDocument,
              record.sourceBytes <= Self.maximumTotalSourceBytes - totalSourceBytes else { throw Failure.capacityExceeded }
        if let location = record.key.location,
           records.contains(where: { $0.key == record.key && $0.key.location != nil && $0.key.location != location }) {
            throw Failure.corruptArchive
        }
        records.append(record)
        totalSourceBytes += record.sourceBytes
    }

    // v2 inserts a one-byte location flag and, when present, a 32-byte digest after each identity.
    // All other framing, including the trailing SHA-256 checksum, is shared with v1.
    func encoded() -> Data {
        var bytes = Self.magic
        bytes.reserveCapacity(Self.minimumEncodedBytes + records.count * Self.recordOverhead + totalSourceBytes)
        func appendInteger<T: FixedWidthInteger>(_ value: T) {
            Swift.withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        appendInteger(UInt32(records.count))
        for record in records {
            bytes.append(record.key.bytes)
            if let location = record.key.location {
                bytes.append(1)
                bytes.append(location)
            } else {
                bytes.append(0)
            }
            Swift.withUnsafeBytes(of: record.entry.id.uuid) { bytes.append(contentsOf: $0) }
            appendInteger(record.entry.recordedAt.timeIntervalSinceReferenceDate.bitPattern)
            appendInteger(UInt32(record.sourceBytes))
            bytes.append(contentsOf: record.entry.source.utf8)
        }
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        return bytes
    }

    static func decode(_ bytes: Data, automatic: Bool = false) throws -> Self {
        guard (minimumEncodedBytes...maximumEncodedBytes).contains(bytes.count) else { throw Failure.corruptArchive }
        let legacy = bytes.starts(with: legacyMagic)
        if legacy {
            guard bytes.count <= minimumEncodedBytes + maximumEntries * legacyRecordOverhead + maximumTotalSourceBytes else {
                throw Failure.corruptArchive
            }
        } else if !bytes.starts(with: magic) {
            throw bytes.starts(with: "HAZVERS".utf8) ? Failure.unsupportedArchive : Failure.corruptArchive
        }
        let payload = bytes.dropLast(digestBytes)
        guard SHA256.hash(data: payload).elementsEqual(bytes.suffix(digestBytes)) else { throw Failure.corruptArchive }
        var cursor = payload.startIndex + magic.count
        func take(_ count: Int) throws -> Data.SubSequence {
            guard count <= payload.endIndex - cursor else { throw Failure.corruptArchive }
            let start = cursor
            cursor += count
            return payload[start..<cursor]
        }
        func number<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
            let chunk = try take(MemoryLayout<T>.size)
            return chunk.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(as: type)) }
        }
        let count = try Int(number(UInt32.self))
        guard count <= maximumEntries else { throw Failure.corruptArchive }
        var archive = Self(automatic: automatic)
        var ids = Set<UUID>()
        for _ in 0..<count {
            let identity = try Data(take(digestBytes))
            var location: Data?
            if !legacy {
                switch try number(UInt8.self) {
                case 0: break
                case 1: location = try Data(take(digestBytes))
                default: throw Failure.corruptArchive
                }
            }
            let key = try DocumentKey(bytes: identity, location: location)
            let uuid = try take(16).withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
            let id = UUID(uuid: uuid)
            let interval = Double(bitPattern: try number(UInt64.self))
            let count = try Int(number(UInt32.self))
            guard ids.insert(id).inserted, interval.isFinite, count <= maximumSourceBytes,
                  let source = try String(validating: take(count), as: UTF8.self) else { throw Failure.corruptArchive }
            do {
                let entry = Entry(id: id, source: source, recordedAt: Date(timeIntervalSinceReferenceDate: interval))
                try archive.append(Record(key: key, entry: entry, sourceBytes: count))
            } catch {
                throw Failure.corruptArchive
            }
        }
        guard cursor == payload.endIndex else { throw Failure.corruptArchive }
        return archive
    }
}
