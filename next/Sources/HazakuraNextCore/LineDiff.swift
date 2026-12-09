import Darwin

/// A read-only comparison of two source strings. File identity and BOM policy are separate.
package enum LineDiff {
    package enum Result: Sendable, Equatable {
        case identical
        case rows([Row])
        case exceedsBudget
    }

    package struct Row: Sendable, Equatable, Identifiable {
        package enum Kind: Sendable, Equatable { case unchanged, removed, added }
        package enum Ending: Sendable, Equatable { case none, lf, crlf, cr }

        /// Zero-based position in this result. Source line numbers are one-based.
        package let id: Int
        package let kind: Kind
        package let beforeLine: Int?
        package let afterLine: Int?
        package let text: String
        package let ending: Ending

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.kind == rhs.kind && lhs.beforeLine == rhs.beforeLine &&
                lhs.afterLine == rhs.afterLine && lhs.ending == rhs.ending &&
                lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    /// Display projection only. Keep the comparison's row identities and source line numbers.
    package static func changedRows(in rows: [Row]) -> [Row] {
        rows.filter { $0.kind != .unchanged }
    }

    package struct UTF16Span: Sendable, Equatable {
        package let location: Int
        package let length: Int

        package init(location: Int, length: Int) {
            self.location = location
            self.length = length
        }
    }

    package struct SplitRow: Sendable, Equatable, Identifiable {
        package enum Kind: Sendable, Equatable { case unchanged, modified, removed, added }

        package let id: Int
        package let kind: Kind
        package let hunkIndex: Int?
        package let beforeLine: Int?
        package let beforeText: String?
        package let beforeEnding: Row.Ending?
        package let beforeHighlight: UTF16Span?
        package let afterLine: Int?
        package let afterText: String?
        package let afterEnding: Row.Ending?
        package let afterHighlight: UTF16Span?
    }

    package enum DisplayItem: Sendable, Equatable, Identifiable {
        case section(id: String, heading: String)
        case row(SplitRow)
        case collapsed(id: String, startRowIndex: Int, count: Int)

        package var id: String {
            switch self {
            case .section(let id, _): return id
            case .row(let row): return "row-\(row.id)"
            case .collapsed(let id, _, _): return id
            }
        }
    }

    package struct Summary: Sendable, Equatable {
        package let addedLines: Int
        package let removedLines: Int
        package let modifiedLines: Int
        package let hunkCount: Int

        package init(addedLines: Int, removedLines: Int, modifiedLines: Int, hunkCount: Int) {
            self.addedLines = addedLines
            self.removedLines = removedLines
            self.modifiedLines = modifiedLines
            self.hunkCount = hunkCount
        }
    }

    package static func splitRows(from rows: [Row]) -> [SplitRow] {
        var result: [SplitRow] = []
        result.reserveCapacity(rows.count)
        var index = 0
        var hunkCounter = 0

        while index < rows.count {
            let row = rows[index]
            if row.kind == .unchanged {
                result.append(SplitRow(
                    id: result.count,
                    kind: .unchanged,
                    hunkIndex: nil,
                    beforeLine: row.beforeLine,
                    beforeText: row.text,
                    beforeEnding: row.ending,
                    beforeHighlight: nil,
                    afterLine: row.afterLine,
                    afterText: row.text,
                    afterEnding: row.ending,
                    afterHighlight: nil
                ))
                index += 1
                continue
            }

            let hunk = hunkCounter
            hunkCounter += 1
            while index < rows.count, rows[index].kind != .unchanged {
                var removed: [Row] = []
                while index < rows.count, rows[index].kind == .removed {
                    removed.append(rows[index])
                    index += 1
                }
                var added: [Row] = []
                while index < rows.count, rows[index].kind == .added {
                    added.append(rows[index])
                    index += 1
                }
                let pairedCount = min(removed.count, added.count)
                for k in 0..<pairedCount {
                    let lhs = removed[k]
                    let rhs = added[k]
                    let highlights = inlineChangeSpans(before: lhs.text, after: rhs.text)
                    result.append(SplitRow(
                        id: result.count,
                        kind: .modified,
                        hunkIndex: hunk,
                        beforeLine: lhs.beforeLine,
                        beforeText: lhs.text,
                        beforeEnding: lhs.ending,
                        beforeHighlight: highlights.before,
                        afterLine: rhs.afterLine,
                        afterText: rhs.text,
                        afterEnding: rhs.ending,
                        afterHighlight: highlights.after
                    ))
                }
                for k in pairedCount..<removed.count {
                    let lhs = removed[k]
                    result.append(SplitRow(
                        id: result.count,
                        kind: .removed,
                        hunkIndex: hunk,
                        beforeLine: lhs.beforeLine,
                        beforeText: lhs.text,
                        beforeEnding: lhs.ending,
                        beforeHighlight: nil,
                        afterLine: nil,
                        afterText: nil,
                        afterEnding: nil,
                        afterHighlight: nil
                    ))
                }
                for k in pairedCount..<added.count {
                    let rhs = added[k]
                    result.append(SplitRow(
                        id: result.count,
                        kind: .added,
                        hunkIndex: hunk,
                        beforeLine: nil,
                        beforeText: nil,
                        beforeEnding: nil,
                        beforeHighlight: nil,
                        afterLine: rhs.afterLine,
                        afterText: rhs.text,
                        afterEnding: rhs.ending,
                        afterHighlight: nil
                    ))
                }
            }
        }
        return result
    }

    package static func displayItems(
        from splitRows: [SplitRow],
        contextRadius: Int = 3,
        expandedCollapseIDs: Set<String> = []
    ) -> (items: [DisplayItem], summary: Summary, hunkRowIDs: [Int]) {
        guard !splitRows.isEmpty else {
            return ([], Summary(addedLines: 0, removedLines: 0, modifiedLines: 0, hunkCount: 0), [])
        }

        let radius = max(0, contextRadius)
        var visible = Array(repeating: false, count: splitRows.count)
        var addedLines = 0
        var removedLines = 0
        var modifiedLines = 0
        var hunkRowIDs: [Int] = []
        var lastRecordedHunk: Int?

        for i in splitRows.indices {
            let row = splitRows[i]
            switch row.kind {
            case .unchanged:
                continue
            case .added:
                addedLines += 1
            case .removed:
                removedLines += 1
            case .modified:
                modifiedLines += 1
            }
            if let hunk = row.hunkIndex, hunk != lastRecordedHunk {
                lastRecordedHunk = hunk
                hunkRowIDs.append(row.id)
            }
            let lower = max(0, i - radius)
            let upper = min(splitRows.count - 1, i + radius)
            for k in lower...upper {
                visible[k] = true
            }
        }

        let summary = Summary(
            addedLines: addedLines,
            removedLines: removedLines,
            modifiedLines: modifiedLines,
            hunkCount: hunkRowIDs.count
        )

        // Precompute active ATX heading before each row.
        var headingAt: [String?] = Array(repeating: nil, count: splitRows.count)
        var currentHeading: String?
        for i in splitRows.indices {
            headingAt[i] = currentHeading
            let lineText = splitRows[i].afterText ?? splitRows[i].beforeText
            if let lineText, let parsed = extractATXHeading(from: lineText) {
                currentHeading = parsed
            }
        }

        var items: [DisplayItem] = []
        items.reserveCapacity(splitRows.count)
        var lastShownHeading: String?
        var recentlyVisibleHeadings: Set<String> = []
        var index = 0

        while index < splitRows.count {
            if !visible[index] {
                let start = index
                while index < splitRows.count, !visible[index] {
                    index += 1
                }
                let count = index - start
                let collapseID = "collapse-\(splitRows[start].id)"
                if expandedCollapseIDs.contains(collapseID) || count <= 2 {
                    for k in start..<index {
                        let row = splitRows[k]
                        items.append(.row(row))
                        if let text = row.afterText ?? row.beforeText,
                           let h = extractATXHeading(from: text) {
                            recentlyVisibleHeadings.insert(h)
                        }
                    }
                } else {
                    recentlyVisibleHeadings.removeAll()
                    items.append(.collapsed(id: collapseID, startRowIndex: start, count: count))
                }
                continue
            }

            let row = splitRows[index]
            if row.kind != .unchanged,
               let heading = headingAt[index],
               heading != lastShownHeading,
               !recentlyVisibleHeadings.contains(heading) {
                lastShownHeading = heading
                items.append(.section(id: "section-\(row.id)", heading: heading))
            }
            if let text = row.afterText ?? row.beforeText,
               let h = extractATXHeading(from: text) {
                lastShownHeading = h
                recentlyVisibleHeadings.insert(h)
            }
            items.append(.row(row))
            index += 1
        }

        return (items, summary, hunkRowIDs)
    }

    private static func inlineChangeSpans(
        before: String,
        after: String
    ) -> (before: UTF16Span?, after: UTF16Span?) {
        guard before.utf8.count <= 2_048, after.utf8.count <= 2_048 else {
            return (nil, nil)
        }
        var bPrefix = before.startIndex
        var aPrefix = after.startIndex
        while bPrefix < before.endIndex, aPrefix < after.endIndex, before[bPrefix] == after[aPrefix] {
            bPrefix = before.index(after: bPrefix)
            aPrefix = after.index(after: aPrefix)
        }

        var bSuffix = before.endIndex
        var aSuffix = after.endIndex
        while bSuffix > bPrefix, aSuffix > aPrefix {
            let bPrev = before.index(before: bSuffix)
            let aPrev = after.index(before: aSuffix)
            guard before[bPrev] == after[aPrev] else { break }
            bSuffix = bPrev
            aSuffix = aPrev
        }

        // Only add character-level emphasis when the lines share some unchanged prefix or suffix.
        let hasSharedAnchor = bPrefix > before.startIndex || bSuffix < before.endIndex
        guard hasSharedAnchor else { return (nil, nil) }

        func utf16Span(_ start: String.Index, _ end: String.Index, in string: String) -> UTF16Span? {
            let length = string.utf16.distance(from: start, to: end)
            guard length > 0 else { return nil }
            let location = string.utf16.distance(from: string.startIndex, to: start)
            return UTF16Span(location: location, length: length)
        }

        return (utf16Span(bPrefix, bSuffix, in: before), utf16Span(aPrefix, aSuffix, in: after))
    }

    private static func extractATXHeading(from line: String) -> String? {
        var idx = line.startIndex
        var spaces = 0
        while idx < line.endIndex, line[idx] == " ", spaces < 4 {
            spaces += 1
            idx = line.index(after: idx)
        }
        guard spaces <= 3 else { return nil }
        var hashes = 0
        while idx < line.endIndex, line[idx] == "#" {
            hashes += 1
            idx = line.index(after: idx)
        }
        guard (1...6).contains(hashes), idx < line.endIndex, line[idx] == " " || line[idx] == "\t" else {
            return nil
        }
        let raw = String(line[idx...])
        let body = trimSpacesAndTabs(raw)
        guard !body.isEmpty else { return nil }
        var end = body.endIndex
        while end > body.startIndex, body[body.index(before: end)] == "#" {
            end = body.index(before: end)
        }
        let stripped: String
        if end < body.endIndex, end > body.startIndex,
           body[body.index(before: end)] == " " || body[body.index(before: end)] == "\t" {
            stripped = trimSpacesAndTabs(String(body[..<end]))
        } else if end == body.startIndex {
            stripped = ""
        } else {
            stripped = body
        }
        let title = stripped.isEmpty ? body : stripped
        return String(title.prefix(60))
    }

    private static func trimSpacesAndTabs(_ value: String) -> String {
        var start = value.startIndex
        var end = value.endIndex
        while start < end, value[start] == " " || value[start] == "\t" {
            start = value.index(after: start)
        }
        while end > start {
            let prev = value.index(before: end)
            if value[prev] == " " || value[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(value[start..<end])
    }

    // The row budgets are combined. Exact equality can use the editor's per-source byte budget.
    private static let equalityByteLimit = RecoveryDraft.sourceByteLimit
    private static let byteLimit = 4 * 1_024 * 1_024
    private static let lineLimit = 12_000
    private static let cellLimit = 1_000_000
    private static let sortByteLimit = 128 * 1_024 * 1_024

    @concurrent
    package static func compare(before: String, after: String) async throws -> Result {
        try Task.checkCancellation()
        guard let beforeBytes = try boundedBytes(before, limit: byteLimit),
              let afterBytes = try boundedBytes(after, limit: byteLimit - beforeBytes.count),
              let beforeLines = try split(beforeBytes, limit: lineLimit),
              let afterLines = try split(afterBytes, limit: lineLimit - beforeLines.count) else {
            // Do not expand the row budget or return a partial diff for different sources.
            let identical = try matchesWithinEqualityBudget(before, after)
            try Task.checkCancellation()
            return identical ? .identical : .exceedsBudget
        }

        var leading = 0
        while leading < min(beforeLines.count, afterLines.count) {
            try Task.checkCancellation()
            guard beforeLines[leading].order(relativeTo: afterLines[leading]) == 0 else { break }
            leading += 1
        }
        if leading == beforeLines.count, leading == afterLines.count {
            try Task.checkCancellation()
            return .identical
        }

        var beforeEnd = beforeLines.count
        var afterEnd = afterLines.count
        while beforeEnd > leading, afterEnd > leading {
            try Task.checkCancellation()
            guard beforeLines[beforeEnd - 1].order(relativeTo: afterLines[afterEnd - 1]) == 0 else { break }
            beforeEnd -= 1
            afterEnd -= 1
        }

        let matches: [(Int, Int)]
        do {
            matches = try middleMatches(beforeLines[leading..<beforeEnd], afterLines[leading..<afterEnd])
        } catch is BudgetError {
            try Task.checkCancellation()
            return .exceedsBudget
        }

        var rows: [Row] = []
        rows.reserveCapacity(max(beforeLines.count, afterLines.count))
        func append(_ kind: Row.Kind, _ line: Line, before: Int? = nil, after: Int? = nil) throws {
            if rows.count.isMultiple(of: 128) { try Task.checkCancellation() }
            rows.append(Row(id: rows.count, kind: kind, beforeLine: before.map { $0 + 1 },
                            afterLine: after.map { $0 + 1 }, text: line.text, ending: line.ending))
        }
        for index in 0..<leading {
            try append(.unchanged, beforeLines[index], before: index, after: index)
        }
        var i = leading
        var j = leading
        func appendEdits(untilBefore: Int, untilAfter: Int) throws {
            while i < untilBefore {
                try append(.removed, beforeLines[i], before: i)
                i += 1
            }
            while j < untilAfter {
                try append(.added, afterLines[j], after: j)
                j += 1
            }
        }
        for (matchBefore, matchAfter) in matches {
            try appendEdits(untilBefore: matchBefore, untilAfter: matchAfter)
            try append(.unchanged, beforeLines[i], before: i, after: j)
            i += 1
            j += 1
        }
        try appendEdits(untilBefore: beforeEnd, untilAfter: afterEnd)
        while i < beforeLines.count {
            try append(.unchanged, beforeLines[i], before: i, after: j)
            i += 1
            j += 1
        }
        try Task.checkCancellation()
        return .rows(rows)
    }

    private struct Line {
        let bytes: ArraySlice<UInt8>
        let ending: Row.Ending

        var text: String {
            let terminatorLength = switch ending {
            case .none: 0
            case .lf, .cr: 1
            case .crlf: 2
            }
            return String(decoding: bytes.dropLast(terminatorLength), as: UTF8.self)
        }

        // Length-first order is enough to group equal lines. The bytes include the terminator.
        func order(relativeTo other: Self) -> Int32 {
            if bytes.count != other.bytes.count { return bytes.count < other.bytes.count ? -1 : 1 }
            return bytes.withUnsafeBufferPointer { lhs in
                other.bytes.withUnsafeBufferPointer { rhs in
                    // The splitter never produces an empty byte range.
                    memcmp(lhs.baseAddress, rhs.baseAddress, lhs.count)
                }
            }
        }
    }

    /// Compare source bytes without building rows or materializing a larger UTF-8 buffer.
    private static func matchesWithinEqualityBudget(_ before: String, _ after: String) throws -> Bool {
        if before.isContiguousUTF8, after.isContiguousUTF8 {
            var before = before
            var after = after
            return try before.withUTF8 { left in
                try after.withUTF8 { right in
                    guard left.count == right.count, left.count <= equalityByteLimit else { return false }
                    guard let lhs = left.baseAddress, let rhs = right.baseAddress else { return left.isEmpty }
                    let chunkSize = 64 * 1_024
                    for offset in stride(from: 0, to: left.count, by: chunkSize) {
                        try Task.checkCancellation()
                        if memcmp(lhs + offset, rhs + offset, min(chunkSize, left.count - offset)) != 0 { return false }
                    }
                    return true
                }
            }
        }
        // Bridged strings may not have contiguous UTF-8 storage. Walk at most the budget plus one byte.
        var left = before.utf8.makeIterator()
        var right = after.utf8.makeIterator()
        for offset in 0...equalityByteLimit {
            if offset.isMultiple(of: 4_096) { try Task.checkCancellation() }
            guard let byte = left.next() else { return right.next() == nil }
            guard offset < equalityByteLimit, right.next() == byte else { return false }
        }
        return false
    }

    private static func boundedBytes(_ source: String, limit: Int) throws -> [UInt8]? {
        // Avoid scanning an oversized native string or materializing a full UTF-8 copy of bridged text.
        if let contiguous = source.utf8.withContiguousStorageIfAvailable({ (bytes) -> [UInt8]? in
            bytes.count <= limit ? Array(bytes) : nil
        }) {
            return contiguous
        }
        var bytes: [UInt8] = []
        for byte in source.utf8 {
            guard bytes.count < limit else { return nil }
            if bytes.count.isMultiple(of: 4_096) { try Task.checkCancellation() }
            bytes.append(byte)
        }
        return bytes
    }

    private static func split(_ bytes: [UInt8], limit: Int) throws -> [Line]? {
        var lines: [Line] = []
        var start = 0
        var index = 0
        var nextCancellationCheck = 0
        while index < bytes.count {
            if index >= nextCancellationCheck {
                try Task.checkCancellation()
                nextCancellationCheck = index + 4_096
            }
            let ending: Row.Ending
            switch bytes[index] {
            case 0x0D:
                let followedByLF = index + 1 < bytes.count && bytes[index + 1] == 0x0A
                ending = followedByLF ? .crlf : .cr
                index += followedByLF ? 2 : 1
            case 0x0A:
                ending = .lf
                index += 1
            default:
                index += 1
                continue
            }
            guard lines.count < limit else { return nil }
            lines.append(Line(bytes: bytes[start..<index], ending: ending))
            start = index
        }
        if start < bytes.count {
            guard lines.count < limit else { return nil }
            lines.append(Line(bytes: bytes[start...], ending: .none))
        }
        return lines
    }

    private enum BudgetError: Error { case sortWork, cellWork }

    // Intern exact lines before building the matrix. Charge worst-case byte work of sort comparisons
    // so neither long shared line prefixes nor hash collisions can multiply the LCS cost.
    private static func lineIDs(_ lines: [Line]) throws -> [Int] {
        var remainingByteWork = sortByteLimit
        var comparisons = 0
        let sorted = try lines.indices.sorted { lhs, rhs in
            comparisons += 1
            if comparisons.isMultiple(of: 256) { try Task.checkCancellation() }
            let left = lines[lhs]
            let right = lines[rhs]
            if left.bytes.count == right.bytes.count {
                remainingByteWork -= left.bytes.count
                guard remainingByteWork >= 0 else { throw BudgetError.sortWork }
            }
            return left.order(relativeTo: right) < 0
        }
        var ids = Array(repeating: 0, count: lines.count)
        var id = 0
        for (previous, current) in zip(sorted, sorted.dropFirst()) {
            try Task.checkCancellation()
            if lines[previous].order(relativeTo: lines[current]) != 0 { id += 1 }
            ids[current] = id
        }
        return ids
    }

    private static func middleMatches(_ before: ArraySlice<Line>, _ after: ArraySlice<Line>) throws -> [(Int, Int)] {
        guard !before.isEmpty, !after.isEmpty else { return [] }
        let ids = try lineIDs(Array(before) + Array(after))
        let beforeCount = before.count
        let afterCount = after.count
        if beforeCount * afterCount > cellLimit {
            return try sparseMatches(ids, before: before.indices, after: after.indices)
        }
        let stride = afterCount + 1
        var lengths = Array(repeating: 0, count: (beforeCount + 1) * stride)
        for i in (0..<beforeCount).reversed() {
            try Task.checkCancellation()
            for j in (0..<afterCount).reversed() {
                let cell = i * stride + j
                lengths[cell] = ids[i] == ids[beforeCount + j]
                    ? 1 + lengths[cell + stride + 1]
                    : max(lengths[cell + stride], lengths[cell + 1])
            }
        }

        var matches: [(Int, Int)] = []
        var i = 0
        var j = 0
        while i < beforeCount, j < afterCount {
            try Task.checkCancellation()
            let cell = i * stride + j
            if ids[i] == ids[beforeCount + j] {
                matches.append((before.startIndex + i, after.startIndex + j))
                i += 1
                j += 1
            } else if lengths[cell + stride] >= lengths[cell + 1] {
                i += 1 // Resolve equal alternatives by consuming a before-line first.
            } else {
                j += 1
            }
        }
        return matches
    }

    /// A path with at most 64 additions/removals never leaves |i - j| <= 64.
    /// Keep the exact shortest path within that band or refuse the whole diff.
    private static func sparseMatches(_ ids: [Int], before: Range<Int>, after: Range<Int>) throws -> [(Int, Int)] {
        let radius = 64
        let width = 2 * radius + 1
        let beforeCount = before.count
        let afterCount = after.count
        let slots = (beforeCount + 1) * width
        guard abs(beforeCount - afterCount) <= radius, slots <= cellLimit else { throw BudgetError.cellWork }
        let tooFar = UInt8(radius + 1)
        var costs = Array(repeating: tooFar, count: slots)

        func index(_ i: Int, _ j: Int) -> Int { i * width + j - i + radius }
        func cost(_ i: Int, _ j: Int) -> UInt8 {
            guard i <= beforeCount, j <= afterCount, abs(i - j) <= radius else { return tooFar }
            return costs[index(i, j)]
        }

        for i in (0...beforeCount).reversed() {
            try Task.checkCancellation()
            for j in stride(from: min(afterCount, i + radius), through: max(0, i - radius), by: -1) {
                let value: UInt8
                if i == beforeCount, j == afterCount {
                    value = 0
                } else if i < beforeCount, j < afterCount, ids[i] == ids[beforeCount + j] {
                    value = cost(i + 1, j + 1)
                } else {
                    value = min(tooFar, 1 + min(cost(i + 1, j), cost(i, j + 1)))
                }
                costs[index(i, j)] = value
            }
        }
        guard cost(0, 0) < tooFar else { throw BudgetError.cellWork }

        var matches: [(Int, Int)] = []
        var i = 0
        var j = 0
        while i < beforeCount, j < afterCount {
            try Task.checkCancellation()
            if ids[i] == ids[beforeCount + j] {
                matches.append((before.lowerBound + i, after.lowerBound + j))
                i += 1
                j += 1
            } else if cost(i + 1, j) <= cost(i, j + 1) {
                i += 1 // Same remove-first tie break as the full matrix.
            } else {
                j += 1
            }
        }
        return matches
    }
}
