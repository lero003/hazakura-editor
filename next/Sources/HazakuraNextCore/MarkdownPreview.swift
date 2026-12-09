import Foundation

/// A read-only projection of Markdown source: plain text, display hints and verified heading metadata.
package enum MarkdownPreview {
    package enum Result: Sendable, Equatable {
        case rendered([Block])
        case unavailable(Limit)
    }

    package enum Limit: Sendable, Equatable {
        case inputTooLarge, tooManyBlocks, tooComplex, parseFailed
    }

    package enum Unsupported: Sendable, Equatable {
        case html, table, other
    }

    package enum Container: Sendable, Equatable {
        // Identities are local to a single parsed manuscript and are never emitted in markup.
        case quote(id: Int)
        case listItem(ListItem)
    }

    package struct ListItem: Sendable, Equatable {
        package let listID: Int
        let itemID: Int
        let ordinal: Int?
        let startsItem: Bool

        /// A missing marker denotes a continuation of the same item in the preview.
        package var marker: String? {
            guard startsItem else { return nil }
            return ordinal.map { "\($0)." } ?? "•"
        }
    }

    package struct HeadingLocation: Sendable, Equatable {
        /// The start of the heading's physical line in the input snapshot.
        package let utf16Offset: Int
        /// The 1-based source line, counting CRLF as one line break.
        package let line: Int
        /// Verified ATX hashes or Setext underline, in physical source order and original UTF-16 coordinates.
        package let markerRanges: [NSRange]
        /// Original UTF-16 range of a top-level, single-line heading body whose projected text is byte-identical.
        /// This is a text-range check, not a guarantee that the parser assigned no inline attributes.
        package let plainBodyRange: NSRange?
    }

    package struct Block: Sendable, Equatable {
        package enum Kind: Sendable, Equatable {
            case paragraph, heading(level: Int), codeBlock, thematicBreak, table, unsupported(Unsupported)
        }

        package let kind: Kind
        /// Outer to inner, preserving the relative nesting of quotes and lists.
        package let containers: [Container]
        package fileprivate(set) var runs: [Run]
        package fileprivate(set) var headingLocation: HeadingLocation?
        /// Original UTF-16 range of the leading `>` in a verified simple quote, for editor presentation only.
        package fileprivate(set) var quoteMarkerRange: NSRange?
        fileprivate var readingAnchor: MarkdownReadingAnchor?
        /// Present only for the workspace pane. Source markup is parsed before display.
        fileprivate var htmlFragment: String?
        package fileprivate(set) var paneHTML: HTMLPreviewFragment?
        package fileprivate(set) var isHiddenInWorkspacePane = false
        package let table: Table?
    }

    package struct Table: Sendable, Equatable {
        package enum ColumnAlignment: Sendable, Equatable {
            case leading, center, trailing
        }

        /// Rectangular rows of cells. Row zero is the header; empty cells have no runs.
        package let rows: [[[Run]]]
        package let alignments: [ColumnAlignment]

        package init(rows: [[[Run]]], alignments: [ColumnAlignment] = []) {
            self.rows = rows
            self.alignments = alignments
        }
    }

    package struct Run: Sendable, Equatable {
        package let text: String
        var inlineMarkup: String? = nil
        fileprivate var requiresHTMLView: Bool { inlineMarkup != nil && inlineMarkup != "<br>" }
        package let emphasis: Bool
        package let strong: Bool
        package let code: Bool
        package let strikethrough: Bool
        package fileprivate(set) var imageDestination: URL? = nil
        package fileprivate(set) var imageAlt: String? = nil
        package fileprivate(set) var linkDestination: URL? = nil
        fileprivate(set) var siblingFigure: SiblingFigure? = nil
        /// Inert name only, available to opted-in projections for a later explicit file selection.
        package var siblingImage: LocalMarkdownImageReference.Leaf? { siblingFigure?.leaf }
    }

    /// Inert metadata for one standalone image, independent of the display fallback.
    struct SiblingFigure: Sendable, Equatable {
        let leaf: LocalMarkdownImageReference.Leaf
        let alt: String
    }

    package static let standardInputByteLimit = 128 * 1_024
    package static let htmlDocumentInputByteLimit = 2 * 1_024 * 1_024
    private static let readerByteLimit = 256 * 1_024
    package static let exportInputByteLimit = 1_024 * 1_024
    private static let readerProjection = ReaderProjection()

    // Foundation's parser cannot be interrupted mid-call. Keep explicit Reader
    // projections serial even when a dismissed sheet is still finishing its scan.
    private actor ReaderProjection {
        func render(
            _ source: String, includesReadingAnchors: Bool, includesSiblingImages: Bool,
            preservesSoftBreaks: Bool, includesLinkDestinations: Bool
        ) throws -> Result {
            try MarkdownPreview.project(source, includesReadingAnchors: includesReadingAnchors,
                                        includesQuoteMarkers: false, includesSiblingImages: includesSiblingImages,
                                        preservesSoftBreaks: preservesSoftBreaks,
                                        includesLinkDestinations: includesLinkDestinations)
        }
    }
    private static let blockLimit = 2_000
    private static let runsPerBlockLimit = 512
    package static let tableColumnLimit = 32
    private static let tableRowLimit = 1_001 // Header + 1,000 body rows.
    private static let intentDepthLimit = 32
    // Charge parsed runs and intent components even for fallbacks, and every cell in displayed tables.
    private static let projectionWorkLimit = 8_192

    /// Sibling image metadata is opt-in and never opens files.
    @concurrent
    package static func renderForReader(
        _ source: String, includesReadingAnchors: Bool = true, includesSiblingImages: Bool = false,
        preservesSoftBreaks: Bool = false, includesLinkDestinations: Bool = false
    ) async throws -> Result {
        try Task.checkCancellation()
        let admitted = source.utf8.prefix(readerByteLimit + 1).count <= readerByteLimit
        try Task.checkCancellation()
        guard admitted else { return .unavailable(.inputTooLarge) }
        return try await readerProjection.render(source, includesReadingAnchors: includesReadingAnchors,
                                                 includesSiblingImages: includesSiblingImages,
                                                 preservesSoftBreaks: preservesSoftBreaks,
                                                 includesLinkDestinations: includesLinkDestinations)
    }

    @concurrent
    package static func render(
        _ source: String, includesReadingAnchors: Bool = false, includesQuoteMarkers: Bool = false
    ) async throws -> Result {
        try projectBounded(source, byteLimit: standardInputByteLimit, includesReadingAnchors: includesReadingAnchors,
                           includesQuoteMarkers: includesQuoteMarkers)
    }

    /// Opt-in metadata for the right workspace pane only. Parsing does not open files.
    @concurrent
    package static func renderForWorkspacePreview(
        _ source: String, isHTMLDocument: Bool = false,
        preservesSoftBreaks: Bool = false, includesLinkDestinations: Bool = false
    ) async throws -> Result {
        if isHTMLDocument {
            try Task.checkCancellation()
            guard source.utf8.prefix(htmlDocumentInputByteLimit + 1).count <= htmlDocumentInputByteLimit else {
                return .unavailable(.inputTooLarge)
            }
            guard !source.isEmpty else { return .rendered([]) }
            guard let fragment = HTMLPreviewFragment(
                source,
                byteLimit: HTMLPreviewFragment.htmlDocumentByteLimit,
                nodeLimit: HTMLPreviewFragment.htmlDocumentNodeLimit,
                maxDepth: HTMLPreviewFragment.htmlDocumentMaxDepth,
                imageLimit: HTMLPreviewFragment.htmlDocumentImageLimit
            ) else { return .unavailable(.tooComplex) }
            guard !fragment.parts.isEmpty else { return .rendered([]) }
            return .rendered([Block(kind: .paragraph, containers: [], runs: [], paneHTML: fragment, table: nil)])
        }
        return try projectBounded(source, byteLimit: standardInputByteLimit, includesReadingAnchors: false,
                                  includesQuoteMarkers: false, includesSiblingImages: true, paneHTML: true,
                                  preservesSoftBreaks: preservesSoftBreaks,
                                  includesLinkDestinations: includesLinkDestinations)
    }

    /// Explicit manuscript exports can spend more work than the interactive preview.
    @concurrent
    package static func renderForExport(_ source: String, includesSiblingImages: Bool = false) async throws -> Result {
        try projectBounded(source, byteLimit: exportInputByteLimit, includesReadingAnchors: false,
                           includesQuoteMarkers: false, includesSiblingImages: includesSiblingImages, forExport: true)
    }

    private static func projectBounded(
        _ source: String, byteLimit: Int, includesReadingAnchors: Bool, includesQuoteMarkers: Bool,
        includesSiblingImages: Bool = false, paneHTML: Bool = false, forExport: Bool = false,
        preservesSoftBreaks: Bool = false, includesLinkDestinations: Bool = false
    ) throws -> Result {
        try Task.checkCancellation()
        let admitted = source.utf8.prefix(byteLimit + 1).count <= byteLimit
        try Task.checkCancellation()
        guard admitted else { return .unavailable(.inputTooLarge) }
        return try project(source, includesReadingAnchors: includesReadingAnchors, includesQuoteMarkers: includesQuoteMarkers,
                           includesSiblingImages: includesSiblingImages, paneHTML: paneHTML, forExport: forExport,
                           preservesSoftBreaks: preservesSoftBreaks, includesLinkDestinations: includesLinkDestinations)
    }

    private static func project(
        _ source: String, includesReadingAnchors: Bool, includesQuoteMarkers: Bool,
        includesSiblingImages: Bool = false, paneHTML: Bool = false, forExport: Bool = false,
        preservesSoftBreaks: Bool = false, includesLinkDestinations: Bool = false
    ) throws -> Result {
        try Task.checkCancellation()
        // Parse in memory with no base URL or extended attributes. The parser's attributed
        // output is never displayed or passed to the caller, even when conversion fails.
        let parsed: AttributedString
        do {
            parsed = try AttributedString(markdown: source, options: .init(
                allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError,
                appliesSourcePositionAttributes: true
            ))
        } catch {
            try Task.checkCancellation()
            return .unavailable(.parseFailed)
        }
        try Task.checkCancellation()

        var blocks: [Block] = []
        var currentKey: BlockKey?
        var currentTable: TableProjection?
        var seenListItems: Set<Int> = []
        let maximumBlocks = forExport ? 12_000 : blockLimit
        var budget = ProjectionBudget(remaining: forExport ? 65_536 : projectionWorkLimit)
        var sourceLines: SourceLines?
        var headingSpans: [HeadingSpan?] = []
        for (index, run) in parsed.runs.enumerated() {
            if index.isMultiple(of: 128) { try Task.checkCancellation() }
            let components = run.presentationIntent?.components ?? []
            let inline = run.inlinePresentationIntent ?? []
            guard components.count <= intentDepthLimit else { return .unavailable(.tooComplex) }
            let (key, kind) = blockDetails(components, isBlockHTML: inline.contains(.blockHTML))
            guard budget.charge(1 + components.count, table: kind == .table) else {
                try Task.checkCancellation()
                return .unavailable(.tooComplex)
            }
            if currentKey != key {
                guard finishTable(currentTable, in: &blocks, budget: &budget) else {
                    try Task.checkCancellation()
                    return .unavailable(.tooComplex)
                }
                guard blocks.count < maximumBlocks else {
                    try Task.checkCancellation()
                    return .unavailable(.tooManyBlocks)
                }
                currentKey = key
                currentTable = kind == .table ? TableProjection() : nil
                // Commit a table only after all of its runs have validated.
                blocks.append(Block(kind: kind == .table ? .unsupported(.table) : kind,
                                    containers: containers(components, seenListItems: &seenListItems), runs: [], table: nil))
                headingSpans.append(nil)
            }

            switch kind {
            case .unsupported(.html) where paneHTML:
                if blocks[blocks.count - 1].htmlFragment == nil { blocks[blocks.count - 1].htmlFragment = "" }
                blocks[blocks.count - 1].htmlFragment?.unicodeScalars.append(contentsOf: parsed.unicodeScalars[run.range])
            case .thematicBreak, .unsupported:
                continue
            case .table:
                if currentTable?.append(run, in: parsed, inline: inline, components: components, paneHTML: paneHTML,
                                        includesLinkDestinations: includesLinkDestinations) == false {
                    currentTable = nil
                }
            case .paragraph, .heading, .codeBlock:
                let blockIndex = blocks.count - 1
                guard blocks[blockIndex].runs.count < runsPerBlockLimit else {
                    try Task.checkCancellation()
                    return .unavailable(.tooComplex)
                }
                if case .heading = kind {
                    if sourceLines == nil { sourceLines = SourceLines(source) }
                    let position = run[AttributeScopes.FoundationAttributes.MarkdownSourcePositionAttribute.self]
                    if let position, sourceLines?.contains(position) == true {
                        if blocks[blockIndex].runs.isEmpty {
                            headingSpans[blockIndex] = HeadingSpan(first: position, last: position,
                                                                   endLine: position.endLine, endColumn: position.endColumn)
                        } else if let span = headingSpans[blockIndex],
                                  (position.startLine, position.startColumn) >= (span.last.startLine, span.last.startColumn) {
                            headingSpans[blockIndex]?.last = position
                            // The last run by start position need not extend as far as an earlier inline run.
                            if (position.endLine, position.endColumn) > (span.endLine, span.endColumn) {
                                headingSpans[blockIndex]?.endLine = position.endLine
                                headingSpans[blockIndex]?.endColumn = position.endColumn
                            }
                        } else {
                            headingSpans[blockIndex] = nil
                        }
                    } else if position != nil || inline.intersection([.softBreak, .lineBreak]).isEmpty {
                        // Synthetic breaks may have no position. Other unlocated text could
                        // conceal the first or last source line of a Setext heading.
                        headingSpans[blockIndex] = nil
                    }
                }
                var imageDestination: URL?
                var siblingImage: LocalMarkdownImageReference.Leaf?
                if includesSiblingImages, kind == .paragraph, blocks[blockIndex].containers.isEmpty {
                    // Only an image on its own qualifies. A subsequent run disqualifies the
                    // whole paragraph without changing its projected display text.
                    if blocks[blockIndex].runs.isEmpty, inline.isEmpty, run.link == nil, let destination = run.imageURL {
                        imageDestination = destination
                        siblingImage = LocalMarkdownImageReference.parse(destination)
                    } else if blocks[blockIndex].runs.count == 1 {
                        blocks[blockIndex].runs[0].imageDestination = nil
                        blocks[blockIndex].runs[0].imageAlt = nil
                        blocks[blockIndex].runs[0].siblingFigure = nil
                    }
                }
                var projected = displayRun(run, in: parsed, inline: inline, siblingImage: siblingImage,
                                           paneHTML: paneHTML,
                                           preservesSoftBreaks: preservesSoftBreaks && kind != .codeBlock,
                                           includesLinkDestinations: includesLinkDestinations)
                if let imageDestination {
                    var alt = ""
                    alt.unicodeScalars.append(contentsOf: parsed.unicodeScalars[run.range])
                    projected.imageDestination = imageDestination
                    projected.imageAlt = alt == "\u{FFFC}" ? "" : alt
                }
                if includesQuoteMarkers, kind == .paragraph, components.count == 2,
                   case .blockQuote = components[1].kind {
                    // A second run, including a synthetic line break, disqualifies the paragraph.
                    if blocks[blockIndex].runs.isEmpty, inline.isEmpty, run.link == nil, run.imageURL == nil,
                       let position = run[AttributeScopes.FoundationAttributes.MarkdownSourcePositionAttribute.self] {
                        if sourceLines == nil { sourceLines = SourceLines(source) }
                        blocks[blockIndex].quoteMarkerRange = sourceLines?.quoteMarker(at: position, text: projected.text)
                    } else {
                        blocks[blockIndex].quoteMarkerRange = nil
                    }
                }
                blocks[blockIndex].runs.append(projected)
            }
        }
        guard finishTable(currentTable, in: &blocks, budget: &budget) else {
            try Task.checkCancellation()
            return .unavailable(.tooComplex)
        }
        if let sourceLines {
            try sourceLines.locateHeadings(headingSpans, in: &blocks, includesReadingAnchors: includesReadingAnchors)
        }
        try Task.checkCancellation()
        if paneHTML, try !preparePaneHTML(&blocks) { return .unavailable(.tooComplex) }
        return .rendered(blocks)
    }

    private static func preparePaneHTML(_ blocks: inout [Block]) throws -> Bool {
        var index = 0
        while index < blocks.count {
            try Task.checkCancellation()
            let start = index
            let block = blocks[start]
            let hasInline = block.runs.contains(where: \.requiresHTMLView) ||
                block.table?.rows.contains { row in row.contains { $0.contains(where: \.requiresHTMLView) } } == true
            index += 1
            guard block.htmlFragment != nil || hasInline else { continue }
            guard let parser = HTMLPreviewFragment.Parser() else { return false }
            let markup = try block.htmlFragment ?? MarkdownHTMLExport.paneFragment(blocks[start...start])
            guard parser.append(markup) else { return false }
            blocks[start].htmlFragment = nil
            // A Markdown blank line can end a CommonMark HTML block while leaving its HTML
            // container open. Parse its contents together, preserving the following Reader indices.
            while block.htmlFragment != nil, parser.hasOpenContainer, index < blocks.count {
                if let raw = blocks[index].htmlFragment {
                    guard parser.append(raw) else { return false }
                    blocks[index].htmlFragment = nil
                    index += 1
                } else {
                    let first = index
                    while index < blocks.count, blocks[index].htmlFragment == nil { index += 1 }
                    guard try parser.append(MarkdownHTMLExport.paneFragment(blocks[first..<index])) else { return false }
                }
            }
            guard let fragment = parser.finish() else {
                try Task.checkCancellation()
                // A large Markdown table can exceed the HTML fragment's node budget.
                // Its validated cells still carry inert display text and line breaks.
                if block.table != nil && block.htmlFragment == nil { continue }
                return false
            }
            if fragment.parts.isEmpty {
                blocks[start].isHiddenInWorkspacePane = true
            } else {
                blocks[start].paneHTML = fragment
            }
            for hidden in (start + 1)..<index { blocks[hidden].isHiddenInWorkspacePane = true }
        }
        return true
    }

    private struct ProjectionBudget {
        var remaining: Int
        // Charge all tables in the document against the same allowance in every presentation.
        var tableWork = 65_536

        mutating func charge(_ cost: Int, table: Bool) -> Bool {
            if table {
                guard cost <= tableWork else { return false }
                tableWork -= cost
            } else {
                guard cost <= remaining else { return false }
                remaining -= cost
            }
            return true
        }
    }

    private static func finishTable(
        _ projection: TableProjection?, in blocks: inout [Block], budget: inout ProjectionBudget
    ) -> Bool {
        guard let projection else { return true }
        // Empty slots cost work in search and rendering even if Foundation omitted their runs.
        let cellCount = projection.rows.reduce(0) { $0 + $1.count }
        guard budget.charge(cellCount, table: true) else { return false }
        let index = blocks.count - 1
        blocks[index] = Block(kind: .table, containers: blocks[index].containers, runs: [],
                              table: Table(rows: projection.rows, alignments: projection.alignments))
        return true
    }

    private struct TableProjection {
        private(set) var rows: [[[Run]]] = []
        private(set) var alignments: [Table.ColumnAlignment] = []
        private var tableAndWrappers: [PresentationIntent.IntentType]?
        private var row: (index: Int, identity: Int)?
        private var cell: (index: Int, identity: Int)?
        private var seenIdentities: Set<Int> = []

        mutating func append(
            _ run: AttributedString.Runs.Run,
            in parsed: AttributedString,
            inline: InlinePresentationIntent,
            components: [PresentationIntent.IntentType], paneHTML: Bool,
            includesLinkDestinations: Bool = false
        ) -> Bool {
            guard !inline.contains(.blockHTML), components.count >= 3,
                  case .tableCell(let columnIndex) = components[0].kind,
                  case .table(let columns) = components[2].kind,
                  columns.count <= tableColumnLimit, columns.indices.contains(columnIndex) else { return false }
            let rowIndex: Int
            switch components[1].kind {
            case .tableHeaderRow: rowIndex = 0
            case .tableRow(let index) where index > 0: rowIndex = index
            default: return false
            }
            guard rowIndex < tableRowLimit else { return false }
            if alignments.isEmpty {
                alignments = columns.map { column in
                    switch column.alignment {
                    case .center: .center
                    case .right: .trailing
                    case .left: .leading
                    @unknown default: .leading
                    }
                }
            }

            let suffix = components[2...]
            if let tableAndWrappers {
                guard tableAndWrappers.elementsEqual(suffix) else { return false }
            } else {
                guard suffix.dropFirst().allSatisfy({ component in
                    switch component.kind {
                    case .blockQuote, .orderedList, .unorderedList, .listItem: true
                    default: false
                    }
                }) else { return false }
                tableAndWrappers = Array(suffix)
                seenIdentities = Set(suffix.map(\.identity))
                guard seenIdentities.count == suffix.count else { return false }
            }

            let rowIdentity = components[1].identity
            if rowIndex != row?.index {
                guard rowIndex > (row?.index ?? -1), seenIdentities.insert(rowIdentity).inserted else { return false }
                row = (rowIndex, rowIdentity)
                cell = nil
            } else if rowIdentity != row?.identity {
                return false
            }
            let cellIdentity = components[0].identity
            if columnIndex != cell?.index {
                guard columnIndex > (cell?.index ?? -1), seenIdentities.insert(cellIdentity).inserted else { return false }
                cell = (columnIndex, cellIdentity)
            } else if cellIdentity != cell?.identity {
                return false
            }

            // Foundation omits runs for empty cells; ordinals establish the gaps. A
            // trailing empty row or wholly empty table with no intents is not visible here.
            while rows.count <= rowIndex {
                rows.append(Array(repeating: [], count: columns.count))
            }
            let projected = displayRun(run, in: parsed, inline: inline, paneHTML: paneHTML, tableCell: true,
                                       includesLinkDestinations: includesLinkDestinations)
            rows[rowIndex][columnIndex].append(projected)
            return true
        }
    }

    private typealias SourcePosition = AttributedString.MarkdownSourcePosition

    private struct HeadingSpan {
        let first: SourcePosition
        var last: SourcePosition
        var endLine: Int
        var endColumn: Int
    }

    private struct SourceLines {
        private struct Line {
            let bytes: Range<Int>
            let utf16Offset: Int
        }

        private let bytes: [UInt8]
        private let lines: [Line]

        init(_ source: String) {
            let bytes = Array(source.utf8)
            var lines: [Line] = []
            var cursor = 0
            var start = 0
            var lineOffset = 0
            var utf16Offset = 0
            while cursor < bytes.count {
                let byte = bytes[cursor]
                if byte == 0x0D || byte == 0x0A {
                    lines.append(Line(bytes: start..<cursor, utf16Offset: lineOffset))
                    if byte == 0x0D, cursor + 1 < bytes.count, bytes[cursor + 1] == 0x0A {
                        cursor += 1
                        utf16Offset += 1
                    }
                    start = cursor + 1
                    lineOffset = utf16Offset + 1
                }
                // Count at the leading byte of each scalar only. Four-byte scalars
                // occupy two UTF-16 code units. CRLF uses two units but one line break.
                utf16Offset += Self.utf16Units(startingWith: byte)
                cursor += 1
            }
            lines.append(Line(bytes: start..<bytes.count, utf16Offset: lineOffset))
            self.bytes = bytes
            self.lines = lines
        }

        func contains(_ position: SourcePosition) -> Bool {
            // Foundation's columns are 1-based UTF-8 bytes with an inclusive end.
            // Its internal NSRange conversion need not preserve the original CRLF offsets.
            guard position.startLine > 0, position.endLine <= lines.count,
                  position.startColumn > 0, position.endColumn > 0,
                  (position.startLine, position.startColumn) <= (position.endLine, position.endColumn) else { return false }
            let first = lines[position.startLine - 1].bytes
            let last = lines[position.endLine - 1].bytes
            guard position.startColumn <= first.count, position.endColumn <= last.count else { return false }
            let start = first.lowerBound + position.startColumn - 1
            let end = last.lowerBound + position.endColumn
            return bytes[start] & 0xC0 != 0x80 && (end == last.upperBound || bytes[end] & 0xC0 != 0x80)
        }

        func locateHeadings(_ spans: [HeadingSpan?], in blocks: inout [Block], includesReadingAnchors: Bool) throws {
            // If spans overlap or are out of source order, don't expose any anchors.
            // The preview still renders, without deciding which positions to trust.
            var previousEndLine = 0
            for case let span? in spans {
                guard span.first.startLine > previousEndLine else { return }
                previousEndLine = span.endLine
            }
            for (index, span) in spans.enumerated() {
                if index.isMultiple(of: 128) { try Task.checkCancellation() }
                guard let span, case .heading(let level) = blocks[index].kind else { continue }
                let firstLine = span.first.startLine
                let containers = blocks[index].containers
                guard let first = content(of: firstLine, containers: containers, mayStartListItem: true),
                      first.startIndex < lines[firstLine - 1].bytes.lowerBound + span.first.startColumn else { continue }
                let hashes = first.prefix { $0 == 0x23 }
                let afterOpening = first.dropFirst(hashes.count)
                let start = lines[firstLine - 1]
                let lastHeadingLine: Int
                var markerRanges: [NSRange]
                let body: ArraySlice<UInt8>?
                if !hashes.isEmpty, afterOpening.first.map(Self.isIndent) == true {
                    guard hashes.count == level, span.endLine == firstLine else { continue }
                    lastHeadingLine = firstLine
                    markerRanges = [markerRange(hashes, in: start)]
                    // Columns have inclusive ends, so this byte index is just past the last parser span.
                    let parserEnd = start.bytes.lowerBound + span.endColumn
                    let closing = closingATXHashes(in: afterOpening, after: parserEnd)
                    if let closing { markerRanges.append(markerRange(closing, in: start)) }
                    body = afterOpening[..<(closing?.startIndex ?? afterOpening.endIndex)].drop(while: Self.isIndent)
                } else {
                    // A leading link reference definition can shift a Setext heading's
                    // inline positions onto the definition. Never use that line as an anchor.
                    guard first.first != 0x5B || !zip(first, first.dropFirst()).contains(where: { $0 == 0x5D && $1 == 0x3A }),
                          span.endLine < lines.count,
                          let underline = content(of: span.endLine + 1, containers: containers, mayStartListItem: false),
                          let marker = setextUnderline(underline, level: level) else { continue }
                    lastHeadingLine = span.endLine + 1
                    // Foundation can locate only the visible text of an inline construct.
                    // If raw syntax remains after the final run, the next line could still
                    // be inside a link destination, not the actual underline. Leave it unstyled.
                    // This stricter presentation check does not change navigation anchors.
                    let lastBody = lines[span.endLine - 1].bytes
                    let parserEnd = lastBody.lowerBound + span.endColumn
                    markerRanges = bytes[parserEnd..<lastBody.upperBound].allSatisfy(Self.isIndent)
                        ? [markerRange(marker, in: lines[lastHeadingLine - 1])] : []
                    let startsAfterBlank = firstLine == 1 || bytes[lines[firstLine - 2].bytes].allSatisfy(Self.isIndent)
                    body = startsAfterBlank && !markerRanges.isEmpty ? first : nil
                }
                let plainBodyRange = containers.isEmpty && span.endLine == firstLine
                    ? body.flatMap { plainHeadingBody($0, span: span, in: start, runs: blocks[index].runs) } : nil
                blocks[index].headingLocation = HeadingLocation(utf16Offset: start.utf16Offset, line: firstLine,
                                                               markerRanges: markerRanges, plainBodyRange: plainBodyRange)
                // Keep the existing heading location for editor jumps. A Setext fingerprint
                // additionally needs a boundary that rules out omitted preceding content.
                if includesReadingAnchors, lastHeadingLine == firstLine || (
                    containers.isEmpty && (firstLine == 1 || bytes[lines[firstLine - 2].bytes].allSatisfy(Self.isIndent))
                ) {
                    let extent = start.bytes.lowerBound..<lines[lastHeadingLine - 1].bytes.upperBound
                    blocks[index].readingAnchor = MarkdownReadingAnchor(sourceBytes: bytes[extent], level: level)
                }
            }
        }

        func quoteMarker(at position: SourcePosition, text: String) -> NSRange? {
            let number = position.startLine
            guard number == position.endLine, contains(position),
                  number == 1 || bytes[lines[number - 2].bytes].allSatisfy(Self.isIndent),
                  number == lines.count || bytes[lines[number].bytes].allSatisfy(Self.isIndent) else { return nil }
            let line = lines[number - 1]
            let raw = bytes[line.bytes]
            let indent = raw.prefix { $0 == 0x20 }.count
            let marker = raw.dropFirst(indent).prefix(1)
            guard indent <= 3, marker.first == 0x3E else { return nil }
            let body = raw.dropFirst(indent + 1).drop(while: Self.isIndent)
            let end = line.bytes.lowerBound + position.endColumn
            guard body.startIndex == line.bytes.lowerBound + position.startColumn - 1,
                  body.startIndex < end,
                  bytes[end..<line.bytes.upperBound].allSatisfy(Self.isIndent),
                  bytes[body.startIndex..<end].elementsEqual(text.utf8) else { return nil }
            // A combining scalar can join directly to the marker; do not color part of a grapheme.
            let localMarker = NSRange(location: indent, length: 1)
            let sourceLine = String(decoding: raw, as: UTF8.self)
            guard let range = Range(localMarker, in: sourceLine),
                  sourceLine.indices.contains(range.lowerBound),
                  sourceLine.indices.contains(range.upperBound) else { return nil }
            return markerRange(marker, in: line)
        }

        private func plainHeadingBody(_ candidate: ArraySlice<UInt8>, span: HeadingSpan, in line: Line,
                                      runs: [Run]) -> NSRange? {
            var end = candidate.endIndex
            while end > candidate.startIndex, Self.isIndent(bytes[end - 1]) { end -= 1 }
            let start = candidate.startIndex
            guard start < end,
                  start - line.bytes.lowerBound == span.first.startColumn - 1,
                  end - line.bytes.lowerBound == span.endColumn,
                  bytes[start..<end].elementsEqual(runs.lazy.flatMap { $0.text.utf8 }) else { return nil }

            let offset = utf16Count(line.bytes.lowerBound..<start)
            let length = utf16Count(start..<end)
            let localRange = NSRange(location: offset, length: length)
            // Also reject a boundary inside a grapheme, e.g. a combining mark joined to the opening space.
            let sourceLine = String(decoding: bytes[line.bytes], as: UTF8.self)
            guard let range = Range(localRange, in: sourceLine),
                  sourceLine.indices.contains(range.lowerBound),
                  range.upperBound == sourceLine.endIndex || sourceLine.indices.contains(range.upperBound) else { return nil }
            return NSRange(location: line.utf16Offset + offset, length: length)
        }

        private func utf16Count(_ range: Range<Int>) -> Int {
            bytes[range].reduce(0) { $0 + Self.utf16Units(startingWith: $1) }
        }

        // Corroborate syntax only at the parser-provided lines; never discover headings
        // by scanning or matching against their rendered labels.
        private func content(of line: Int, containers: [Container], mayStartListItem: Bool) -> ArraySlice<UInt8>? {
            var text = bytes[lines[line - 1].bytes]
            if line == 1, text.starts(with: [0xEF, 0xBB, 0xBF]) { text = text.dropFirst(3) }
            for container in containers {
                text = text.drop(while: Self.isIndent)
                switch container {
                case .quote:
                    guard text.first == 0x3E else { return nil }
                    text = text.dropFirst()
                case .listItem:
                    guard mayStartListItem else { continue }
                    let digits = text.prefix { (0x30...0x39).contains($0) }
                    let marker = text.dropFirst(digits.count)
                    let allowed: [UInt8] = digits.isEmpty ? [0x2B, 0x2D, 0x2A] : [0x2E, 0x29]
                    if let byte = marker.first, allowed.contains(byte), marker.dropFirst().first.map(Self.isIndent) == true {
                        text = marker.dropFirst()
                    }
                }
            }
            return text.drop(while: Self.isIndent)
        }

        private func closingATXHashes(in text: ArraySlice<UInt8>, after parserEnd: Int) -> ArraySlice<UInt8>? {
            var end = text.endIndex
            while end > text.startIndex, Self.isIndent(text[end - 1]) { end -= 1 }
            var start = end
            while start > text.startIndex, text[start - 1] == 0x23 { start -= 1 }
            // Require SP/HT immediately before the hash run: a backslash or any other
            // preceding content character makes these hashes literal, not a closer.
            guard start < end, start > text.startIndex, Self.isIndent(text[start - 1]),
                  start >= parserEnd else { return nil }
            return text[start..<end]
        }

        private func setextUnderline(_ text: ArraySlice<UInt8>, level: Int) -> ArraySlice<UInt8>? {
            guard level == 1 || level == 2 else { return nil }
            let marker: UInt8 = level == 1 ? 0x3D : 0x2D
            let underline = text.prefix { $0 == marker }
            guard !underline.isEmpty, text[underline.endIndex...].allSatisfy(Self.isIndent) else { return nil }
            return underline
        }

        private func markerRange(_ marker: ArraySlice<UInt8>, in line: Line) -> NSRange {
            let prefixUnits = bytes[line.bytes.lowerBound..<marker.startIndex].reduce(0) {
                $0 + Self.utf16Units(startingWith: $1)
            }
            // Each verified marker byte is also one UTF-16 code unit.
            return NSRange(location: line.utf16Offset + prefixUnits, length: marker.count)
        }

        private static func utf16Units(startingWith byte: UInt8) -> Int {
            if (0x80..<0xC0).contains(byte) { return 0 }
            return byte >= 0xF0 ? 2 : 1
        }

        private static func isIndent(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 }
    }

    private enum BlockKey: Equatable {
        case intent(Int), table(Int), html(Int?), plain
    }

    private static func blockDetails(
        _ components: [PresentationIntent.IntentType],
        isBlockHTML: Bool
    ) -> (BlockKey, Block.Kind) {
        // Group by the outer table even if an unexpected child intent makes it invalid.
        if let table = components.last(where: { if case .table = $0.kind { true } else { false } }) {
            return (.table(table.identity), .table)
        }
        if isBlockHTML { return (.html(components.first?.identity), .unsupported(.html)) }
        guard let first = components.first else { return (.plain, .paragraph) }
        let key = BlockKey.intent(first.identity)
        switch first.kind {
        case .paragraph: return (key, .paragraph)
        case .header(let level): return (key, .heading(level: level))
        case .codeBlock: return (key, .codeBlock)
        case .thematicBreak: return (key, .thematicBreak)
        case .table, .tableHeaderRow, .tableRow, .tableCell:
            return (key, .unsupported(.table))
        case .orderedList, .unorderedList, .listItem, .blockQuote:
            return (key, .unsupported(.other))
        @unknown default:
            return (key, .unsupported(.other))
        }
    }

    private static func containers(
        _ components: [PresentationIntent.IntentType],
        seenListItems: inout Set<Int>
    ) -> [Container] {
        var result: [Container] = []
        var list: (id: Int, ordered: Bool)?
        for component in components.reversed() {
            switch component.kind {
            case .blockQuote: result.append(.quote(id: component.identity))
            case .orderedList: list = (component.identity, true)
            case .unorderedList: list = (component.identity, false)
            case .listItem(let ordinal):
                guard let parent = list else { continue }
                list = nil
                result.append(.listItem(ListItem(listID: parent.id, itemID: component.identity,
                                                 ordinal: parent.ordered ? ordinal : nil,
                                                 startsItem: seenListItems.insert(component.identity).inserted)))
            default: break
            }
        }
        return result
    }

    private static func displayRun(
        _ run: AttributedString.Runs.Run,
        in parsed: AttributedString,
        inline: InlinePresentationIntent,
        siblingImage: LocalMarkdownImageReference.Leaf? = nil, paneHTML: Bool = false, tableCell: Bool = false,
        preservesSoftBreaks: Bool = false, includesLinkDestinations: Bool = false
    ) -> Run {
        var text = ""
        var style = inline
        var siblingFigure: SiblingFigure?
        var linkDestination: URL?
        if inline.contains(.inlineHTML) {
            // A plain inline break needs no WebKit view when the live preview refreshes.
            // Keep its markup for mixed HTML fragments and for exported table cells.
            let scalars = parsed.unicodeScalars[run.range]
            if (paneHTML || tableCell), scalars.prefix(7).count <= 6,
               ["<br>", "<br/>", "<br />"].contains(String(String.UnicodeScalarView(scalars)).lowercased()) {
                return Run(text: "\n", inlineMarkup: "<br>", emphasis: false, strong: false, code: false, strikethrough: false)
            }
            text = "［HTML非表示］"
            style = []
        } else if preservesSoftBreaks && inline.contains(.softBreak) {
            text = "\n"
            style = []
        } else {
            // A Foundation run can end inside a grapheme cluster. Preserve its exact scalars.
            text.unicodeScalars.append(contentsOf: parsed.unicodeScalars[run.range])
            if run.imageURL != nil {
                let alt = text == "\u{FFFC}" ? "" : text
                if let siblingImage { siblingFigure = SiblingFigure(leaf: siblingImage, alt: alt) }
                text = alt.isEmpty ? "［画像］" : "［画像：\(alt)］"
                style = []
            } else if includesLinkDestinations, let link = run.link {
                linkDestination = link
            }
            // Deliberately ignore link destinations unless opted in for preview click handling.
        }
        var markup: String?
        if paneHTML, inline.contains(.inlineHTML) {
            markup = String(String.UnicodeScalarView(parsed.unicodeScalars[run.range]))
        }
        return Run(text: text, inlineMarkup: markup, emphasis: style.contains(.emphasized), strong: style.contains(.stronglyEmphasized),
                   code: style.contains(.code), strikethrough: style.contains(.strikethrough), linkDestination: linkDestination, siblingFigure: siblingFigure)
    }
}

extension MarkdownReadingAnchor {
    /// Capture only when the source span can identify the selected heading unambiguously.
    package static func capture(blockIndex: Int, in blocks: [MarkdownPreview.Block]) -> Self? {
        guard blocks.indices.contains(blockIndex), let anchor = blocks[blockIndex].readingAnchor,
              anchor.resolve(in: blocks) == blockIndex else { return nil }
        return anchor
    }

    /// An unverified heading of the same level could be another match. Do not guess.
    package func resolve(in blocks: [MarkdownPreview.Block]) -> Int? {
        var match: Int?
        for (index, block) in blocks.enumerated() where block.kind == .heading(level: level) {
            guard let candidate = block.readingAnchor else { return nil }
            if candidate == self {
                guard match == nil else { return nil }
                match = index
            }
        }
        return match
    }
}
