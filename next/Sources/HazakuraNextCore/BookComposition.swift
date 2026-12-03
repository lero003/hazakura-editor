import Foundation

/// An ordered list of file identity hints, not a locator or a grant to open a document.
/// Only currently open, explicitly selected file snapshots can satisfy this record.
package struct BookComposition: Equatable, Sendable {
    package enum DecodeError: Error, Equatable {
        case invalidRecord, unsupportedVersion
    }

    package enum Resolution: Equatable {
        case ready([UUID])
        /// Zero-based chapter positions; no partial selection is returned.
        case unavailable(missing: [Int], ambiguous: [Int])
    }

    private static let version: UInt8 = 1
    private static let versionOneChapterCount = 2...8
    private static let fingerprintSize = 32
    private let chapters: [Data]

    private init(chapters: [Data]) {
        self.chapters = chapters
    }

    package static func capture(_ orderedTabIDs: [UUID], in tabs: ScratchTabs) -> Self? {
        guard versionOneChapterCount.contains(orderedTabIDs.count) else { return nil }
        let eligible = fingerprints(in: tabs)
        let chapters = orderedTabIDs.compactMap { eligible[$0] }
        let candidates = Dictionary(grouping: eligible.values, by: { $0 })
        guard chapters.count == orderedTabIDs.count, Set(chapters).count == chapters.count,
              chapters.allSatisfy({ candidates[$0]?.count == 1 }) else { return nil }
        return Self(chapters: chapters)
    }

    package func resolve(in tabs: ScratchTabs) -> Resolution {
        let matches = Dictionary(grouping: Self.fingerprints(in: tabs), by: \.value)
        var orderedTabIDs: [UUID] = []
        var missing: [Int] = []
        var ambiguous: [Int] = []
        for (index, chapter) in chapters.enumerated() {
            guard let candidates = matches[chapter], let first = candidates.first else {
                missing.append(index)
                continue
            }
            if candidates.count == 1 {
                orderedTabIDs.append(first.key)
            } else {
                ambiguous.append(index)
            }
        }
        guard missing.isEmpty, ambiguous.isEmpty else { return .unavailable(missing: missing, ambiguous: ambiguous) }
        return .ready(orderedTabIDs)
    }

    // Version byte followed by two to eight fixed-width fingerprints; no names, paths or source bytes.
    package init(decoding bytes: Data) throws {
        guard let version = bytes.first else { throw DecodeError.invalidRecord }
        guard version == Self.version else { throw DecodeError.unsupportedVersion }
        let payloadSize = bytes.count - 1
        guard payloadSize.isMultiple(of: Self.fingerprintSize),
              Self.versionOneChapterCount.contains(payloadSize / Self.fingerprintSize) else {
            throw DecodeError.invalidRecord
        }
        var rest = bytes.dropFirst()
        var chapters: [Data] = []
        while !rest.isEmpty {
            chapters.append(Data(rest.prefix(Self.fingerprintSize)))
            rest = rest.dropFirst(Self.fingerprintSize)
        }
        guard Set(chapters).count == chapters.count else { throw DecodeError.invalidRecord }
        self.init(chapters: chapters)
    }

    package func encoded() -> Data {
        var bytes = Data([Self.version])
        for chapter in chapters { bytes.append(chapter) }
        return bytes
    }

    private static func fingerprints(in tabs: ScratchTabs) -> [UUID: Data] {
        let pairs: [(UUID, Data)] = tabs.tabs.compactMap { tab in
            guard !tab.isComparisonSnapshot, let file = tab.selectedFile else { return nil }
            return (tab.id, file.version.bookChapterFingerprint)
        }
        return Dictionary(uniqueKeysWithValues: pairs)
    }
}
