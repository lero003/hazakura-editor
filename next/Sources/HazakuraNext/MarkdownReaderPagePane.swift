import AppKit
import HazakuraNextCore
import SwiftUI

struct MarkdownReaderPagePane: View {
    @Environment(\.hazakuraTheme) private var theme
    // One immutable document snapshot; the parent owns the reading anchor and mode.
    let blocks: [MarkdownPreview.Block]
    let readingBlock: Int
    let jumpID: UUID
    let activeSearchBlock: Int?
    let isCurrent: () -> Bool
    let jump: (Int) -> Void
    let reveal: ((MarkdownPreview.HeadingLocation) -> Void)?
    var textSize: MarkdownReaderTextSize = .standard
    var language: WorkspaceMenuLanguage = .japanese
    var workspaceFigureIndex: (() -> Int?)? = nil
    var workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)? = nil
    @Binding var prefersSpread: Bool

    @Environment(\.self) private var environment
    @State private var viewport: CGSize?
    @State private var completed: (key: LayoutKey, measurement: Measurement?)?

    private var columns: Int {
        MarkdownReaderSpread.columns(in: viewport?.width ?? 0, prefersSpread: prefersSpread)
    }

    private var layoutKey: LayoutKey? {
        guard let viewport else { return nil }
        let columnWidth = MarkdownReaderSpread.columnWidth(in: viewport.width, columns: columns)
        // Reserve scroller space in each column so page content never changes the row proposal.
        return LayoutKey(viewport: CGSize(width: columnWidth, height: viewport.height),
                         scrollerGutter: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy),
                         environment: environment, includesSourceReveal: reveal != nil, textSize: textSize,
                         language: language, figureBlockIndex: liveFigureBlockIndex)
    }

    private var liveFigureBlockIndex: Int? {
        guard workspaceImage != nil, let workspaceFigureIndex, isCurrent(),
              let index = workspaceFigureIndex(), blocks.indices.contains(index),
              Self.siblingFigure(in: blocks[index]) != nil else { return nil }
        return index
    }

    private static func siblingFigure(in block: MarkdownPreview.Block)
        -> (leaf: LocalMarkdownImageReference.Leaf, fallback: String)? {
        guard block.kind == .paragraph, block.containers.isEmpty, block.runs.count == 1,
              let run = block.runs.first, let leaf = run.siblingImage else { return nil }
        return (leaf, run.text)
    }

    var body: some View {
        let columns = self.columns
        let key = layoutKey
        let result = completed.flatMap { $0.key == key ? $0 : nil }
        let measurement = result?.measurement
        let pages = measurement?.pages
        let visible = pages.flatMap { layout in
            layout.pageIndex(containing: readingBlock).flatMap {
                MarkdownReaderSpread.pageRange(containing: $0, pageCount: layout.pages.count, columns: columns)
            }
        }
        return VStack(spacing: 8) {
            // Measure the allocated viewport, not the fixed-width pages from the previous layout.
            GeometryReader { geometry in
                if let viewport, viewport == geometry.size, let key, let measurement, let visible {
                    pageColumns(measurement, visible: visible, columns: columns, width: viewport.width, at: key)
                } else if blocks.isEmpty {
                    Text(language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
                        .padding(LayoutKey.padding)
                } else if viewport == geometry.size, key == nil || result != nil {
                    // Even when a block cannot be measured, keep the manuscript readable a block at a time.
                    ScrollView {
                        MarkdownReaderBlockRow(block: blocks[readingBlock], isSearchResult: activeSearchBlock == readingBlock,
                                               reveal: reveal, textSize: textSize, language: language)
                            .padding(LayoutKey.padding)
                    }
                    .id(readingBlock)
                } else {
                    ProgressView(language.title("ページを組版中…", "Laying out pages…", "ぺーじをならべています…"))
                        .padding(LayoutKey.padding)
                }
            }
            .background(theme.paper, in: .rect(cornerRadius: 8))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
            if viewport != nil, !blocks.isEmpty, key == nil || (result != nil && measurement == nil) {
                HStack {
                    Button(language.title("前のページへ", "Previous Page", "まえのぺーじへ"), systemImage: "chevron.left") {
                        if isCurrent(), readingBlock > 0 { jump(readingBlock - 1) }
                    }
                    .disabled(readingBlock == blocks.startIndex)
                    Spacer()
                    pageCount(readingBlock..<(readingBlock + 1), total: blocks.count)
                    Spacer()
                    Button(language.title("次のページへ", "Next Page", "つぎのぺーじへ"), systemImage: "chevron.right") {
                        if isCurrent(), readingBlock + 1 < blocks.count { jump(readingBlock + 1) }
                    }
                    .disabled(readingBlock + 1 >= blocks.count)
                }
                .labelStyle(.iconOnly)
            } else {
                pageNavigation(pages, visible: visible, columns: columns, at: key)
            }
        }
        .task(id: key, priority: .utility) { await repaginate(at: key) }
    }

    private func pageColumns(_ measurement: Measurement, visible: Range<Int>, columns: Int, width: CGFloat,
                             at key: LayoutKey) -> some View {
        let columnWidth = MarkdownReaderSpread.columnWidth(in: width, columns: columns)
        return HStack(alignment: .top, spacing: MarkdownReaderSpread.gap) {
            ForEach(visible, id: \.self) { index in
                pageContent(measurement, index: index, at: key)
                    .frame(width: columnWidth)
            }
            if columns == 2, visible.count == 1 {
                // Keep the last, unpaired page at the same width and on the leading side.
                Color.clear.frame(width: columnWidth).accessibilityHidden(true)
            }
        }
        // This reader presents horizontal text: earlier pages are on the left.
        // LayoutKey restores the row environment inside each column.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func pageContent(_ measurement: Measurement, index: Int, at key: LayoutKey) -> some View {
        let page = measurement.pages.pages[index]
        let revealHeading = reveal.map { reveal in
            { (heading: MarkdownPreview.HeadingLocation) in
                guard key == layoutKey, completed?.key == key, isCurrent() else { return }
                reveal(heading)
            }
        }
        return ScrollViewReader { scroll in
            // Keep a scroll container even on fitting pages: layout variance must not clip a row.
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: LayoutKey.spacing) {
                    ForEach(page.range, id: \.self) { index in
                        key.row(blocks[index], isSearchResult: index == activeSearchBlock, reveal: revealHeading,
                                figure: visibleFigure(at: index, key: key))
                            .frame(minHeight: measurement.rowHeights[index], alignment: .topLeading)
                            .id(index)
                    }
                }
                .padding(LayoutKey.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: jumpID, initial: true) {
                // A repeated outline/search jump can target the same block of a scrolled page.
                if page.range.contains(readingBlock) { scroll.scrollTo(readingBlock, anchor: .top) }
            }
        }
        .id(page.range.lowerBound)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(language.title(
            "ページ \(index + 1) の本文", "Content on page \(index + 1)", "ぺーじ \(index + 1) のほんぶん"
        )))
    }

    private func visibleFigure(at index: Int, key: LayoutKey) -> (image: CGImage, fallback: String)? {
        // Do not rely on the measurement's key alone: the raster may have been revoked since layout.
        guard index == key.figureBlockIndex, index == liveFigureBlockIndex,
              let workspaceImage, let candidate = Self.siblingFigure(in: blocks[index]),
              let image = workspaceImage(index, candidate.leaf) else { return nil }
        return (image, candidate.fallback)
    }

    private func pageNavigation(_ pages: MarkdownReaderPages?, visible: Range<Int>?, columns: Int,
                                at key: LayoutKey?) -> some View {
        let previous = visible.flatMap { firstBlock(ofGroupContaining: $0.lowerBound - 1, in: pages, columns: columns) }
        let next = visible.flatMap { firstBlock(ofGroupContaining: $0.upperBound, in: pages, columns: columns) }
        let previousLabel = columns == 2
            ? language.title("前の見開きへ", "Previous Spread", "まえのみひらきへ")
            : language.title("前のページへ", "Previous Page", "まえのぺーじへ")
        let nextLabel = columns == 2
            ? language.title("次の見開きへ", "Next Spread", "つぎのみひらきへ")
            : language.title("次のページへ", "Next Page", "つぎのぺーじへ")
        return HStack(spacing: 8) {
            Button(previousLabel, systemImage: "chevron.left") { go(to: previous, columns: columns, at: key) }
                .labelStyle(.iconOnly)
                .help(Text(previousLabel))
                .disabled(previous == nil)
            Spacer(minLength: 0)
            if let visible, let pages {
                pageCount(visible, total: pages.pages.count)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
            Button(nextLabel, systemImage: "chevron.right") { go(to: next, columns: columns, at: key) }
                .labelStyle(.iconOnly)
                .help(Text(nextLabel))
                .disabled(next == nil)
            Divider().frame(height: 16)
            Toggle(language.title("見開き", "Two-Page Spread", "みひらき"),
                   isOn: Binding(get: { prefersSpread }, set: { enabled in
                       guard isCurrent() else { return }
                       prefersSpread = enabled
                   }))
                .toggleStyle(.checkbox)
                .help(Text(language.title(
                    "横幅が足りないときは一時的に1ページで表示します。",
                    "Shows one page at a time when there isn’t enough room for two.",
                    "よこはばがたりないときは、いちじてきに1ぺーじでひょうじします。"
                )))
            if prefersSpread, columns == 1, viewport != nil {
                Text(language.title("幅不足のため1ページ", "Too narrow for two pages", "はばがたりないため1ぺーじ"))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(language.title("ページ送り", "Page Navigation", "ぺーじおくり")))
    }

    private func pageCount(_ visible: Range<Int>, total: Int) -> Text {
        let first = visible.lowerBound + 1
        if visible.count == 1 {
            return Text(language.title(
                "ページ \(first) / \(total)", "Page \(first) of \(total)", "ぺーじ \(first) / \(total)"
            ))
        }
        let last = visible.upperBound
        return Text(language.title(
            "ページ \(first)–\(last) / \(total)", "Pages \(first)–\(last) of \(total)", "ぺーじ \(first)–\(last) / \(total)"
        ))
    }

    private func firstBlock(ofGroupContaining index: Int, in layout: MarkdownReaderPages?, columns: Int) -> Int? {
        guard let layout, let range = MarkdownReaderSpread.pageRange(
            containing: index, pageCount: layout.pages.count, columns: columns
        ) else { return nil }
        return layout.pages[range.lowerBound].range.lowerBound
    }

    private func go(to block: Int?, columns: Int, at key: LayoutKey?) {
        guard let block, columns == self.columns, key == layoutKey, isCurrent() else { return }
        jump(block)
    }

    private func repaginate(at key: LayoutKey?) async {
        guard let key, !blocks.isEmpty else { return }
        let isActive: @MainActor () -> Bool = { !Task.isCancelled && key == layoutKey && isCurrent() }
        guard isActive(), completed?.key != key else { return }
        let measurement: Measurement?
        do {
            if let reflowed = try completed?.measurement?.reflow(at: key) {
                measurement = reflowed
            } else {
                measurement = try await Self.measure(blocks, at: key, workspaceImage: workspaceImage, isCurrent: isActive)
            }
        } catch is CancellationError {
            return
        } catch {
            measurement = nil
        }
        guard isActive() else { return }
        completed = (key, measurement)
    }

    struct LayoutKey: Equatable {
        static let padding: CGFloat = 12
        static let spacing: CGFloat = 12

        let rowWidth: CGFloat
        let pageHeight: CGFloat
        private let rowStyle: RowStyle
        let includesSourceReveal: Bool
        private let textSize: MarkdownReaderTextSize
        private let language: WorkspaceMenuLanguage
        let figureBlockIndex: Int?

        private struct RowStyle: Equatable {
            let displayScale: CGFloat
            let dynamicTypeSize: DynamicTypeSize
            let controlSize: ControlSize
            let layoutDirection: LayoutDirection
            let locale: Locale
            let font: Font?
        }

        init?(viewport: CGSize, scrollerGutter: CGFloat, environment: EnvironmentValues,
              includesSourceReveal: Bool = true, textSize: MarkdownReaderTextSize = .standard,
              language: WorkspaceMenuLanguage = .japanese, figureBlockIndex: Int? = nil) {
            let width = (viewport.width - scrollerGutter - 2 * Self.padding).rounded(.down)
            let height = (viewport.height - 2 * Self.padding).rounded(.down)
            guard width.isFinite, width > 0, height.isFinite, height > 0 else { return nil }
            rowWidth = width
            pageHeight = height
            self.includesSourceReveal = includesSourceReveal
            self.textSize = textSize
            self.language = language
            self.figureBlockIndex = figureBlockIndex
            rowStyle = RowStyle(displayScale: environment.displayScale, dynamicTypeSize: environment.dynamicTypeSize,
                                controlSize: environment.controlSize, layoutDirection: environment.layoutDirection,
                                locale: environment.locale, font: environment.font)
        }

        func hasSameRowLayout(as other: Self) -> Bool {
            rowWidth == other.rowWidth && rowStyle == other.rowStyle && textSize == other.textSize &&
                includesSourceReveal == other.includesSourceReveal && language == other.language &&
                figureBlockIndex == other.figureBlockIndex
        }

        @MainActor func row(_ block: MarkdownPreview.Block, isSearchResult: Bool,
                            reveal: ((MarkdownPreview.HeadingLocation) -> Void)?,
                            figure: (image: CGImage, fallback: String)? = nil) -> some View {
            Group {
                if let figure {
                    MarkdownReaderWorkspaceFigure(image: figure.image, fallback: figure.fallback,
                                                  isSearchResult: isSearchResult)
                } else {
                    MarkdownReaderBlockRow(block: block, isSearchResult: isSearchResult, reveal: reveal,
                                           textSize: textSize, language: language)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: rowWidth, alignment: .leading)
            .environment(\.displayScale, rowStyle.displayScale)
            .environment(\.dynamicTypeSize, rowStyle.dynamicTypeSize)
            .environment(\.controlSize, rowStyle.controlSize)
            .environment(\.layoutDirection, rowStyle.layoutDirection)
            .environment(\.locale, rowStyle.locale)
            .environment(\.font, rowStyle.font)
        }
    }

    struct Measurement {
        let pages: MarkdownReaderPages
        let rowHeights: [CGFloat]
        private let key: LayoutKey

        init(rowHeights: [CGFloat], at key: LayoutKey) throws {
            pages = try MarkdownReaderPages(heights: rowHeights[...], pageHeight: key.pageHeight, spacing: LayoutKey.spacing)
            self.rowHeights = rowHeights
            self.key = key
        }

        func reflow(at key: LayoutKey) throws -> Self? {
            guard key.hasSameRowLayout(as: self.key) else { return nil }
            return try Self(rowHeights: rowHeights, at: key)
        }
    }

    @MainActor static func measure(_ blocks: [MarkdownPreview.Block], at key: LayoutKey,
                                   workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)? = nil,
                                   isCurrent: @MainActor () -> Bool = { true }) async throws -> Measurement {
        let batchSize = 8
        var heights: [CGFloat] = []
        heights.reserveCapacity(blocks.count)
        for (index, block) in blocks.enumerated() {
            if index.isMultiple(of: batchSize) {
                if index > 0 { await Task.yield() }
                guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
            }
            let height = try autoreleasepool {
                let figure: (image: CGImage, fallback: String)?
                if index == key.figureBlockIndex, let workspaceImage, let candidate = siblingFigure(in: block) {
                    guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
                    figure = workspaceImage(index, candidate.leaf).map { ($0, candidate.fallback) }
                    guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
                } else {
                    figure = nil
                }
                let reveal: ((MarkdownPreview.HeadingLocation) -> Void)? = key.includesSourceReveal ? { _ in } : nil
                let host = NSHostingController(rootView: key.row(block, isSearchResult: false, reveal: reveal, figure: figure))
                return host.sizeThatFits(in: CGSize(width: key.rowWidth, height: .greatestFiniteMagnitude)).height
            }.rounded(.up)
            heights.append(height)
        }
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        return try Measurement(rowHeights: heights, at: key)
    }
}
