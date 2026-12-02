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

        init(bytes: Data) throws {
            guard bytes.count == 32 else { throw Failure.invalidDocument }
            self.bytes = bytes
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
            var hash = SHA256()
            hash.update(data: version.identityFingerprint(domain: "hazakura-next/saved-version-history/document/1"))
            hash.update(data: Data(path.utf8))
            bytes = Data(hash.finalize())
        }
    }

    package struct Entry: Equatable, Sendable, Identifiable {
        package let id: UUID
        package let source: String
        package let recordedAt: Date

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.recordedAt == rhs.recordedAt && lhs.source.utf8.elementsEqual(rhs.source.utf8)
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
    private static let magic = Data("HAZVERS1".utf8)
    private static let digestBytes = 32
    private static let recordOverhead = 32 + 16 + 8 + 4
    static let minimumEncodedBytes = magic.count + 4 + digestBytes
    static let maximumEncodedBytes = minimumEncodedBytes + maximumEntries * recordOverhead + maximumTotalSourceBytes

    private var records: [Record] = []
    private var totalSourceBytes = 0

    init() {}

    /// Newest captured first, irrespective of wall-clock changes.
    func versions(for key: DocumentKey) -> [Entry] {
        records.reversed().filter { $0.key == key }.map(\.entry)
    }

    /// An exact repeat of the latest record is a no-op. At capacity fail without silently evicting history.
    @discardableResult
    mutating func record(_ source: String, for key: DocumentKey, at date: Date) throws -> Entry {
        guard date.timeIntervalSinceReferenceDate.isFinite else { throw Failure.invalidDate }
        let count = source.utf8.prefix(Self.maximumSourceBytes + 1).count
        guard count <= Self.maximumSourceBytes else { throw Failure.capacityExceeded }
        if let latest = records.last(where: { $0.key == key }), latest.entry.source.utf8.elementsEqual(source.utf8) {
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

    /// Rebinds only the exact old key, without merging histories or changing entries or budgets.
    mutating func carryForward(from previous: DocumentKey, to current: DocumentKey) throws -> Bool {
        guard previous != current, records.contains(where: { $0.key == previous }) else { return false }
        guard !records.contains(where: { $0.key == current }) else { throw Failure.destinationHistoryExists }
        for index in records.indices where records[index].key == previous {
            records[index].key = current
        }
        return true
    }

    private mutating func append(_ record: Record) throws {
        guard records.count < Self.maximumEntries,
              records.lazy.filter({ $0.key == record.key }).count < Self.maximumEntriesPerDocument,
              record.sourceBytes <= Self.maximumTotalSourceBytes - totalSourceBytes else { throw Failure.capacityExceeded }
        records.append(record)
        totalSourceBytes += record.sourceBytes
    }

    func encoded() -> Data {
        var bytes = Self.magic
        bytes.reserveCapacity(Self.minimumEncodedBytes + records.count * Self.recordOverhead + totalSourceBytes)
        func appendInteger<T: FixedWidthInteger>(_ value: T) {
            Swift.withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        appendInteger(UInt32(records.count))
        for record in records {
            bytes.append(record.key.bytes)
            Swift.withUnsafeBytes(of: record.entry.id.uuid) { bytes.append(contentsOf: $0) }
            appendInteger(record.entry.recordedAt.timeIntervalSinceReferenceDate.bitPattern)
            appendInteger(UInt32(record.sourceBytes))
            bytes.append(contentsOf: record.entry.source.utf8)
        }
        bytes.append(contentsOf: SHA256.hash(data: bytes))
        return bytes
    }

    static func decode(_ bytes: Data) throws -> Self {
        guard (minimumEncodedBytes...maximumEncodedBytes).contains(bytes.count) else { throw Failure.corruptArchive }
        guard bytes.starts(with: magic) else {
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
        var archive = Self()
        var ids = Set<UUID>()
        for _ in 0..<count {
            let key = try DocumentKey(bytes: Data(take(32)))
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
