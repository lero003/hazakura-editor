import Foundation

package enum SourceSearch {
    package struct Match: Identifiable, Sendable, Equatable {
        package let range: NSRange
        package let line: Int
        package var id: Int { range.location }
    }

    package struct Results: Sendable, Equatable {
        package let matches: [Match]
        package let hasMore: Bool
        // Only collected on request for the displayed matches, never the extra replacement matches.
        let displayUTF8Ranges: [Range<Int>]
        // Nil means the full set was not collected; a prefix is never valid for Replace All.
        package let allMatches: [Match]?
    }

    package static let inputByteLimit = 8 * 1_024
    private static let matchLimit = 64
    package static let replacementLimit = 1_024
    // Accept decoded originals (including Japanese encodings) within the recovery budget.
    package static let sourceByteLimit = RecoveryDraft.sourceByteLimit
    private static let cancellationInterval = 4_096

    package static func canSearch(_ query: String) -> Bool {
        let bytes = query.utf8
        return !bytes.isEmpty && bytes.prefix(inputByteLimit + 1).count <= inputByteLimit && !bytes.contains { $0 == 0x0D || $0 == 0x0A }
    }

    /// Literal, single-line input. Empty text deliberately deletes the chosen match.
    package static func canUseReplacement(_ text: String) -> Bool {
        let bytes = text.utf8
        return bytes.prefix(inputByteLimit + 1).count <= inputByteLimit
            && !bytes.contains { ($0 < 0x20 && $0 != 0x09) || $0 == 0x7F }
            && !text.unicodeScalars.contains(where: CharacterSet.newlines.contains)
    }

    package enum Direction: Int, Sendable { case previous = -1, next = 1 }

    /// Searches a read-only snapshot. Returns nil for invalid input or cancellation.
    package static func search(_ query: String, in source: String, collectingForReplacement: Bool = false,
                               collectingDisplayRanges: Bool = false) -> Results? {
        let limit = collectingForReplacement ? replacementLimit : matchLimit
        var matches: [Match] = []
        var displayUTF8Ranges: [Range<Int>] = []
        guard let exhausted = visitMatches(query, in: source, visit: { match, utf8Range in
            if matches.count == limit { return false }
            if collectingDisplayRanges, matches.count < matchLimit { displayUTF8Ranges.append(utf8Range) }
            matches.append(match)
            return true
        }) else { return nil }
        let listed = matches.count > matchLimit ? Array(matches.prefix(matchLimit)) : matches
        return Results(matches: listed, hasMore: !exhausted || matches.count > matchLimit,
                       displayUTF8Ranges: displayUTF8Ranges, allMatches: exhausted ? matches : nil)
    }

    /// Find a different match on the same snapshot, wrapping only at the actual end.
    /// Retain at most two matches regardless of how many the document contains.
    package static func adjacentMatch(_ query: String, in source: String, from location: Int,
                                      direction: Direction) -> Match? {
        var candidate: Match?
        var wrapped: Match?
        guard visitMatches(query, in: source, visit: { match, _ in
            switch direction {
            case .next:
                if wrapped == nil { wrapped = match }
                if match.id > location { candidate = match; return false }
            case .previous:
                if match.id < location { candidate = match }
                else if candidate != nil { return false }
                wrapped = match
            }
            return true
        }) != nil, let match = candidate ?? wrapped, match.id != location else { return nil }
        return match
    }

    /// Returns true at end of input, false when the visitor stops, and nil on rejection or cancellation.
    private static func visitMatches(_ query: String, in source: String, visit: (Match, Range<Int>) -> Bool) -> Bool? {
        guard !Task.isCancelled, canSearch(query), source.utf8.count <= sourceByteLimit else { return nil }

        let pattern = Array(query.utf8)
        let fallback = prefixTable(for: pattern)
        let matchLength = query.utf16.count
        var storage = source
        storage.makeContiguousUTF8()
        let text = storage
        return storage.withUTF8 { bytes in
            var start = BoundaryCursor(index: text.startIndex)
            var end = start
            var prefixLength = 0
            var utf16Offset = 0
            var line = 1
            var lineStart = 0
            var previous: UInt8 = 0

            for (offset, byte) in bytes.enumerated() {
                if offset.isMultiple(of: cancellationInterval), Task.isCancelled { return nil }
                switch byte {
                case 0x0D:
                    line += 1
                    lineStart = offset + 1
                case 0x0A:
                    if previous != 0x0D { line += 1 }
                    lineStart = offset + 1
                default: break
                }
                previous = byte
                // Count UTF-16 units at each UTF-8 scalar's leading byte.
                if byte & 0xC0 != 0x80 { utf16Offset += byte >= 0xF0 ? 2 : 1 }

                while prefixLength > 0, pattern[prefixLength] != byte {
                    prefixLength = fallback[prefixLength - 1]
                }
                if pattern[prefixLength] == byte { prefixLength += 1 }
                guard prefixLength == pattern.count else { continue }

                let endOffset = offset + 1
                // Queries cannot contain CR or LF. At a match, the last break has
                // ended (including both bytes of CRLF) and is a known Character boundary.
                start.advanceToLineStart(lineStart, in: text)
                end.advanceToLineStart(lineStart, in: text)
                if start.contains(endOffset - pattern.count, in: text), end.contains(endOffset, in: text) {
                    // No query contains CR or LF, so its start and end share the current line.
                    let range = NSRange(location: utf16Offset - matchLength, length: matchLength)
                    guard visit(Match(range: range, line: line), (endOffset - pattern.count)..<endOffset) else {
                        return Task.isCancelled ? nil : false
                    }
                    prefixLength = 0
                } else {
                    // Invalid candidates must not hide an overlapping valid match.
                    prefixLength = fallback[prefixLength - 1]
                }
            }
            return Task.isCancelled ? nil : true
        }
    }

    // KMP fallback lengths keep the raw search linear, including overlapping invalid candidates.
    private static func prefixTable(for pattern: [UInt8]) -> [Int] {
        var table = Array(repeating: 0, count: pattern.count)
        var prefixLength = 0
        for index in 1..<pattern.count {
            while prefixLength > 0, pattern[prefixLength] != pattern[index] {
                prefixLength = table[prefixLength - 1]
            }
            if pattern[prefixLength] == pattern[index] { prefixLength += 1 }
            table[index] = prefixLength
        }
        return table
    }

    // Start/end candidates each advance monotonically. Walk the original String's
    // Character boundaries without rescanning any prefix or storing a document-wide map.
    private struct BoundaryCursor {
        var index: String.Index
        private var offset = 0

        init(index: String.Index) { self.index = index }

        mutating func advanceToLineStart(_ target: Int, in source: String) {
            guard target > offset else { return }
            // The scanner uses the same contiguous UTF-8 storage. Jump by code units,
            // not Characters, to avoid traversing the completed lines again.
            index = source.utf8.index(index, offsetBy: target - offset)
            offset = target
        }

        mutating func contains(_ target: Int, in source: String) -> Bool {
            var nextCheck = offset + SourceSearch.cancellationInterval
            while offset < target {
                if offset >= nextCheck {
                    if Task.isCancelled { return false }
                    nextCheck = offset + SourceSearch.cancellationInterval
                }
                let next = source.index(after: index)
                offset += source.utf8.distance(from: index, to: next)
                index = next
            }
            return offset == target
        }
    }
}
