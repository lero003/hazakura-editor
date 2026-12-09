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
    var showsFooterSpreadToggle: Bool = true
    var onOpenLink: ((URL) -> Void)? = nil
    var onToggleSearch: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil
    var onEscapeInTextField: (() -> Void)? = nil

    @Environment(\.self) private var environment
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewport: CGSize?
    @State private var completed: (key: LayoutKey, measurement: Measurement?)?

    private var bookSize: CGSize? {
        guard let viewport else { return nil }
        let horizontalDesk: CGFloat = viewport.width > 640 ? 44 : 12
        let verticalDesk: CGFloat = viewport.height > 400 ? 18 : 6
        let availableWidth = max(1, viewport.width - horizontalDesk)
        let maxBookWidth: CGFloat = prefersSpread ? 1_380 : 760
        return CGSize(
            width: min(availableWidth, maxBookWidth),
            height: max(1, viewport.height - verticalDesk)
        )
    }

    private var bookContentInset: (horizontal: CGFloat, vertical: CGFloat) {
        guard let bookSize else { return (0, 0) }
        return (
            bookSize.width > 640 ? (prefersSpread ? 22 : 34) : 8,
            bookSize.height > 440 ? 18 : 6
        )
    }

    private var bookContentSize: CGSize? {
        guard let bookSize else { return nil }
        let inset = bookContentInset
        return CGSize(
            width: max(1, bookSize.width - inset.horizontal * 2),
            height: max(1, bookSize.height - inset.vertical * 2)
        )
    }

    private var columns: Int {
        MarkdownReaderSpread.columns(in: bookContentSize?.width ?? 0, prefersSpread: prefersSpread)
    }

    private var layoutKey: LayoutKey? {
        guard let bookContentSize else { return nil }
        let columnWidth = MarkdownReaderSpread.columnWidth(in: bookContentSize.width, columns: columns)
        // Reserve scroller space in each column so page content never changes the row proposal.
        return LayoutKey(viewport: CGSize(width: columnWidth, height: bookContentSize.height),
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
        let previousBlock = visible.flatMap { firstBlock(ofGroupContaining: $0.lowerBound - 1, in: pages, columns: columns) }
        let nextBlock = visible.flatMap { firstBlock(ofGroupContaining: $0.upperBound, in: pages, columns: columns) }
        let firstBlockInDoc = blocks.isEmpty ? nil : blocks.startIndex
        let lastPageBlock = pages.flatMap { layout in
            layout.pages.isEmpty ? nil : firstBlock(ofGroupContaining: layout.pages.count - 1, in: layout, columns: columns)
        }
        return VStack(spacing: 10) {
            // Measure the allocated viewport, not the fixed-width pages from the previous layout.
            GeometryReader { geometry in
                let activeBook = bookSize
                let activeContent = bookContentSize
                let contentInset = bookContentInset
                ZStack {
                    if let viewport, viewport == geometry.size, let activeBook, let activeContent,
                       let key, let measurement, let visible {
                        pageColumns(measurement, visible: visible, columns: columns, width: activeContent.width, at: key)
                            .frame(width: activeContent.width, height: activeContent.height)
                            .padding(.horizontal, contentInset.horizontal)
                            .padding(.vertical, contentInset.vertical)
                            .frame(width: activeBook.width, height: activeBook.height)
                            .background(theme.paper, in: .rect(cornerRadius: 12))
                            .overlay(alignment: .top) {
                                Rectangle()
                                    .fill(theme.paperTopHighlight)
                                    .frame(height: 1)
                                    .clipShape(.rect(cornerRadius: 12))
                                    .allowsHitTesting(false)
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(theme.borderStrong.opacity(0.65), lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                            .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
                            .shadow(color: .black.opacity(0.11), radius: 16, y: 6)
                    } else if blocks.isEmpty {
                        Text(language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
                            .padding(LayoutKey.padding)
                            .frame(width: activeBook?.width, height: activeBook?.height, alignment: .topLeading)
                            .background(theme.paper, in: .rect(cornerRadius: 12))
                    } else if viewport == geometry.size, key == nil || result != nil {
                        // Even when a block cannot be measured, keep the manuscript readable a block at a time.
                        let fallbackBlock = blocks[readingBlock]
                        let fallbackAxes: Axis.Set = Self.requiresHorizontalPageScroll(fallbackBlock) ? [.horizontal, .vertical] : .vertical
                        ScrollView(fallbackAxes) {
                            MarkdownReaderBlockRow(block: fallbackBlock, isSearchResult: activeSearchBlock == readingBlock,
                                                   reveal: reveal, textSize: textSize,
                                                   availableWidth: activeContent.map { max(1, $0.width - 2 * LayoutKey.padding) },
                                                   onOpenLink: onOpenLink, language: language)
                                .padding(LayoutKey.padding)
                        }
                        .id(readingBlock)
                        .frame(width: activeBook?.width, height: activeBook?.height)
                        .background(theme.paper, in: .rect(cornerRadius: 12))
                    } else {
                        ProgressView(language.title("ページを組版中…", "Laying out pages…", "ぺーじをならべています…"))
                            .padding(LayoutKey.padding)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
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
        .background(
            ReaderKeyMonitor(
                onPrevious: {
                    if key == nil || (result != nil && measurement == nil) {
                        if isCurrent(), readingBlock > 0 { jump(readingBlock - 1) }
                    } else {
                        go(to: previousBlock, columns: columns, at: key)
                    }
                },
                onNext: {
                    if key == nil || (result != nil && measurement == nil) {
                        if isCurrent(), readingBlock + 1 < blocks.count { jump(readingBlock + 1) }
                    } else {
                        go(to: nextBlock, columns: columns, at: key)
                    }
                },
                onFirst: {
                    if let firstBlockInDoc { jump(firstBlockInDoc) }
                },
                onLast: {
                    if let lastPageBlock { jump(lastPageBlock) }
                },
                onToggleSearch: onToggleSearch,
                onClose: onClose,
                onEscapeInTextField: onEscapeInTextField
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        )
        .task(id: key, priority: .userInitiated) { await repaginate(at: key) }
    }

    private func pageColumns(_ measurement: Measurement, visible: Range<Int>, columns: Int, width: CGFloat,
                             at key: LayoutKey) -> some View {
        let columnWidth = MarkdownReaderSpread.columnWidth(in: width, columns: columns)
        return ZStack {
            HStack(alignment: .top, spacing: MarkdownReaderSpread.gap) {
                ForEach(visible, id: \.self) { index in
                    pageContent(measurement, index: index, at: key)
                        .frame(width: columnWidth)
                }
                if columns == 2, visible.count == 1 {
                    // Keep the last, unpaired page at the same width and on the leading side.
                    Color.clear.frame(width: columnWidth).accessibilityHidden(true)
                }
            }
            if columns == 2 {
                LinearGradient(
                    colors: [.clear, .black.opacity(0.08), .black.opacity(0.14), .black.opacity(0.06), .clear],
                    startPoint: .leading, endPoint: .trailing
                )
                .frame(width: 24)
                .frame(maxHeight: .infinity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        // This reader presents horizontal text: earlier pages are on the left.
        // LayoutKey restores the row environment inside each column.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func pageContent(_ measurement: Measurement, index: Int, at key: LayoutKey) -> some View {
        let page = measurement.pages.pages[index]
        let axes = Self.scrollAxes(for: blocks, in: page.range)
        let revealHeading = reveal.map { reveal in
            { (heading: MarkdownPreview.HeadingLocation) in
                guard key == layoutKey, completed?.key == key, isCurrent() else { return }
                reveal(heading)
            }
        }
        return ScrollViewReader { scroll in
            // Keep a scroll container even on fitting pages: layout variance must not clip a row.
            // Tall tables (> 64 rows) disable nested horizontal scroll and rely on the page scroll container.
            ScrollView(axes) {
                VStack(alignment: .leading, spacing: LayoutKey.spacing) {
                    ForEach(page.range, id: \.self) { index in
                        key.row(blocks[index], isSearchResult: index == activeSearchBlock, reveal: revealHeading,
                                figure: visibleFigure(at: index, key: key), onOpenLink: onOpenLink)
                            .frame(minHeight: measurement.rowHeights[index], alignment: .topLeading)
                            .id(index)
                    }
                }
                .padding(LayoutKey.padding)
                .frame(minWidth: axes.contains(.horizontal) ? key.rowWidth + 2 * LayoutKey.padding : nil,
                       maxWidth: axes.contains(.horizontal) ? nil : .infinity,
                       alignment: .leading)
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

    static func requiresHorizontalPageScroll(_ block: MarkdownPreview.Block) -> Bool {
        block.kind == .table && (block.table?.rows.count ?? 0) > 64
    }

    static func scrollAxes(for blocks: [MarkdownPreview.Block], in range: Range<Int>) -> Axis.Set {
        let hasTallTable = range.contains { index in
            blocks.indices.contains(index) && requiresHorizontalPageScroll(blocks[index])
        }
        return hasTallTable ? [.horizontal, .vertical] : .vertical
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
        let progress = if let visible, let pages, !pages.pages.isEmpty {
            Double(visible.upperBound) / Double(pages.pages.count)
        } else {
            0.0
        }
        return HStack(spacing: 12) {
            HazakuraIconButton(systemImage: "chevron.left", label: previousLabel,
                               help: previousLabel + " (←)", isDisabled: previous == nil) {
                go(to: previous, columns: columns, at: key)
            }
            Spacer(minLength: 0)
            if let visible, let pages {
                VStack(spacing: 4) {
                    pageCount(visible, total: pages.pages.count)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .monospacedDigit()
                        .foregroundStyle(theme.mutedText)
                    GeometryReader { bar in
                        ZStack(alignment: .leading) {
                            Capsule().fill(theme.border)
                            Capsule()
                                .fill(theme.accent)
                                .frame(width: max(4, bar.size.width * progress))
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: progress)
                        }
                    }
                    .frame(width: 156, height: 3.5)
                    .accessibilityHidden(true)
                }
            }
            Spacer(minLength: 0)
            HazakuraIconButton(systemImage: "chevron.right", label: nextLabel,
                               help: nextLabel + " (→ / Space)", isDisabled: next == nil) {
                go(to: next, columns: columns, at: key)
            }
            if showsFooterSpreadToggle {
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
        }
        .font(.callout)
        .frame(minHeight: 32)
        .padding(.horizontal, 8)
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
        static let spacing: CGFloat = 14

        let rowWidth: CGFloat
        let pageHeight: CGFloat
        private let rowStyle: RowStyle
        let includesSourceReveal: Bool
        let textSize: MarkdownReaderTextSize
        let language: WorkspaceMenuLanguage
        let figureBlockIndex: Int?

        var dynamicTypeScale: CGFloat {
            switch rowStyle.dynamicTypeSize {
            case .xSmall: 0.85
            case .small: 0.90
            case .medium: 0.95
            case .large: 1.00
            case .xLarge: 1.10
            case .xxLarge: 1.20
            case .xxxLarge: 1.35
            case .accessibility1: 1.50
            case .accessibility2: 1.65
            case .accessibility3: 1.80
            case .accessibility4: 1.95
            case .accessibility5: 2.10
            @unknown default: 1.00
            }
        }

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
                            figure: (image: CGImage, fallback: String)? = nil,
                            onOpenLink: ((URL) -> Void)? = nil) -> some View {
            let allowsOverflow = MarkdownReaderPagePane.requiresHorizontalPageScroll(block)
            return Group {
                if let figure {
                    MarkdownReaderWorkspaceFigure(image: figure.image, fallback: figure.fallback,
                                                  isSearchResult: isSearchResult)
                } else {
                    MarkdownReaderBlockRow(block: block, isSearchResult: isSearchResult, reveal: reveal,
                                           textSize: textSize, availableWidth: rowWidth,
                                           onOpenLink: onOpenLink, language: language)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minWidth: rowWidth,
                   maxWidth: allowsOverflow ? nil : rowWidth,
                   alignment: .leading)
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
        let batchSize = 64
        let measurer = MarkdownReaderBlockMeasurer(key: key)
        var heights: [CGFloat] = []
        heights.reserveCapacity(blocks.count)
        for (index, block) in blocks.enumerated() {
            if index.isMultiple(of: batchSize) {
                if index > 0 { await Task.yield() }
                guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
            }
            let figure: (image: CGImage, fallback: String)?
            if index == key.figureBlockIndex, let workspaceImage, let candidate = siblingFigure(in: block) {
                guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
                figure = workspaceImage(index, candidate.leaf).map { ($0, candidate.fallback) }
                guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
            } else {
                figure = nil
            }
            let height = measurer.measureHeight(of: block, figure: figure)
            heights.append(height)
        }
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        return try Measurement(rowHeights: heights, at: key)
    }
}

/// Reuses one AppKit text layout stack to measure all Markdown blocks rapidly off-screen.
@MainActor
private final class MarkdownReaderBlockMeasurer {
    private struct FontCacheKey: Hashable {
        let size: CGFloat
        let weightRaw: CGFloat
        let strong: Bool
        let emphasis: Bool
        let code: Bool
        let isSerif: Bool
    }

    private let key: MarkdownReaderPagePane.LayoutKey
    private let points: CGFloat
    private let calloutPoints: CGFloat
    private let codePoints: CGFloat
    private let bodyFont: NSFont
    private let calloutFont: NSFont
    private let calloutSemiboldFont: NSFont
    private let codeFont: NSFont
    private let markerFont: NSFont
    private let annotations: MarkdownPreviewAnnotations
    private let textStorage = NSTextStorage()
    private let layoutManager = NSLayoutManager()
    private let textContainer = NSTextContainer()
    private var fontCache: [FontCacheKey: NSFont] = [:]

    init(key: MarkdownReaderPagePane.LayoutKey) {
        self.key = key
        let scale = key.dynamicTypeScale
        let points = (key.textSize == .large ? 20 : 15) * scale
        self.points = points
        self.calloutPoints = Self.scaled(12.5, 18, points: points)
        self.codePoints = Self.scaled(12.5, 17, points: points)
        self.bodyFont = Self.serifFont(size: points, weight: .regular)
        self.calloutFont = NSFont.systemFont(ofSize: calloutPoints)
        self.calloutSemiboldFont = NSFont.systemFont(ofSize: calloutPoints, weight: .semibold)
        self.codeFont = NSFont.monospacedSystemFont(ofSize: codePoints, weight: .regular)
        self.markerFont = key.textSize == .large ? bodyFont : NSFont.systemFont(ofSize: NSFont.systemFontSize)
        self.annotations = MarkdownPreviewAnnotations(language: key.language)

        textContainer.lineFragmentPadding = 0
        textContainer.maximumNumberOfLines = 0
        layoutManager.addTextContainer(textContainer)
        textStorage.addLayoutManager(layoutManager)
    }

    private static func scaled(_ standard: CGFloat, _ large: CGFloat, points: CGFloat) -> CGFloat {
        if points <= 15 { return standard * points / 15 }
        if points >= 20 { return large * points / 20 }
        return standard + (large - standard) * (points - 15) / 5
    }

    private static func serifFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        guard let descriptor = base.fontDescriptor.withDesign(.serif),
              let serif = NSFont(descriptor: descriptor, size: size) else {
            return base
        }
        return serif
    }

    private func headingFont(level: Int) -> NSFont {
        let base: CGFloat = switch level {
        case 1: 27
        case 2: 22
        case 3: 17
        case 4: 15.5
        default: 14.5
        }
        let large: CGFloat = switch level {
        case 1: 34
        case 2: 29
        case 3: 26
        case 4: 23
        default: 21
        }
        return Self.serifFont(size: Self.scaled(base, large, points: points), weight: .semibold)
    }

    private func resolvedFont(baseSize: CGFloat, baseWeight: NSFont.Weight, isSerif: Bool,
                              strong: Bool, emphasis: Bool, code: Bool) -> NSFont {
        let cacheKey = FontCacheKey(size: baseSize, weightRaw: baseWeight.rawValue,
                                    strong: strong, emphasis: emphasis, code: code, isSerif: isSerif)
        if let cached = fontCache[cacheKey] { return cached }
        let weight: NSFont.Weight = strong ? .bold : baseWeight
        var font: NSFont
        if code {
            font = NSFont.monospacedSystemFont(ofSize: baseSize, weight: weight)
        } else if isSerif {
            font = Self.serifFont(size: baseSize, weight: weight)
        } else {
            font = NSFont.systemFont(ofSize: baseSize, weight: weight)
        }
        if emphasis {
            font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
        }
        fontCache[cacheKey] = font
        return font
    }

    func measureHeight(of block: MarkdownPreview.Block,
                       figure: (image: CGImage, fallback: String)?) -> CGFloat {
        if let figure {
            let w = CGFloat(figure.image.width)
            let h = CGFloat(figure.image.height)
            guard w > 0, h > 0 else { return 0 }
            let scale = min(1, 320 / h)
            let maxW = w * scale
            let maxH = h * scale
            let fitW = min(key.rowWidth, maxW)
            return (maxW > 0 ? maxH * (fitW / maxW) : maxH).rounded(.up)
        }

        let isQuote = block.containers.contains {
            if case .quote = $0 { return true }
            return false
        }
        let leadingIndent = CGFloat(min(block.containers.count, 4)) * 12 + (isQuote ? 10 : 0)
        let quoteHorizontalPadding: CGFloat = isQuote ? 24 : 0
        let quoteVerticalPadding: CGFloat = isQuote ? 16 : 0
        let availableWidth = max(1, key.rowWidth - leadingIndent - quoteHorizontalPadding)

        var quoteCount = 0
        let markers: [String] = block.containers.compactMap { container in
            switch container {
            case .quote:
                quoteCount += 1
                return quoteCount > 1 ? "│" : nil
            case .listItem(let item):
                return item.marker
            }
        }
        let contentWidth: CGFloat
        let markerTopHeight: CGFloat
        if markers.isEmpty {
            contentWidth = availableWidth
            markerTopHeight = 0
        } else {
            let markerString = markers.joined(separator: " ")
            if markers.count <= 3 {
                let markerWidth = ceil((markerString as NSString).size(withAttributes: [.font: markerFont]).width)
                contentWidth = max(1, availableWidth - markerWidth - 8)
                markerTopHeight = 0
            } else {
                markerTopHeight = measurePlainText(markerString, font: markerFont, lineSpacing: 0, width: availableWidth) + 4
                contentWidth = availableWidth
            }
        }

        let contentHeight: CGFloat
        switch block.kind {
        case .heading(let level):
            let lineSpacing = max(2, points * 0.14)
            let ruleExtra: CGFloat = level == 1 ? 7.5 : (level == 2 ? 7 : 0)
            let font = headingFont(level: level)
            contentHeight = measureRuns(block.runs, baseFont: font, baseWeight: .semibold, isSerif: true,
                                        lineSpacing: lineSpacing, width: contentWidth) + ruleExtra
        case .paragraph:
            let lineSpacing = max(6, points * 0.45)
            contentHeight = measureRuns(block.runs, baseFont: bodyFont, baseWeight: .regular, isSerif: true,
                                        lineSpacing: lineSpacing, width: contentWidth)
        case .codeBlock:
            let text = block.runs.map(\.text).joined()
            contentHeight = measurePlainText(text, font: codeFont, lineSpacing: 4, width: max(1, contentWidth - 28)) + 24
        case .thematicBreak:
            contentHeight = 21
        case .table:
            if let table = block.table, !table.rows.isEmpty {
                contentHeight = measureTable(table, width: contentWidth)
            } else {
                contentHeight = measureUnsupported(.table, runs: block.runs, width: contentWidth)
            }
        case .unsupported(let kind):
            contentHeight = measureUnsupported(kind, runs: block.runs, width: contentWidth)
        }

        let minRow: CGFloat = (!markers.isEmpty && markers.count <= 3) ? singleLineHeight(markerFont) : 0
        return max(1, markerTopHeight + max(contentHeight, minRow) + quoteVerticalPadding).rounded(.up)
    }

    private func measureUnsupported(_ kind: MarkdownPreview.Unsupported, runs: [MarkdownPreview.Run],
                                    width: CGFloat) -> CGFloat {
        let innerWidth = max(1, width - 20)
        var total = measurePlainText(annotations.unsupported(kind), font: calloutSemiboldFont,
                                     lineSpacing: 0, width: innerWidth)
        if !runs.isEmpty {
            let text = runs.map(\.text).joined()
            let mono = NSFont.monospacedSystemFont(ofSize: calloutPoints, weight: .regular)
            total += 4 + measurePlainText(text, font: mono, lineSpacing: 0, width: innerWidth)
        }
        return total + 20
    }

    private func measureTable(_ table: MarkdownPreview.Table, width: CGFloat) -> CGFloat {
        let columnCount = max(1, table.rows[0].count)
        let preferredWidths = MarkdownTableColumnMeasurement.measureWidths(for: table, points: calloutPoints)
        let layout = MarkdownTableColumnLayout.resolve(preferredWidths: preferredWidths, points: calloutPoints, viewport: width)
        let colWidths = layout.widths.count == columnCount
            ? layout.widths
            : Array(repeating: max(1, width - CGFloat(columnCount + 1)) / CGFloat(columnCount), count: columnCount)

        let isLargeTable = table.rows.count > 32
        let earlyExitLimit = max(key.pageHeight * 2, 1_200)
        let cellLineSpacing = max(3, calloutPoints * 0.24)
        let emptyCellHeight = singleLineHeight(calloutFont) + 16
        var totalHeight: CGFloat = (layout.overflowsViewport && table.rows.count <= 64) ? 24 : 0

        for (rowIndex, row) in table.rows.enumerated() {
            if rowIndex > 0 { totalHeight += 1 }
            let isHeader = rowIndex == 0
            let cellFont = isHeader ? calloutSemiboldFont : calloutFont
            let cellWeight: NSFont.Weight = isHeader ? .semibold : .regular
            var rowHeight = isHeader ? (singleLineHeight(calloutSemiboldFont) + 16) : emptyCellHeight
            for column in 0..<min(columnCount, row.count) {
                let cellRuns = row[column]
                if !cellRuns.isEmpty {
                    let cellWidth = max(1, colWidths[column] - 22)
                    let h = measureRuns(cellRuns, baseFont: cellFont, baseWeight: cellWeight, isSerif: false,
                                        lineSpacing: cellLineSpacing, width: cellWidth) + 16
                    rowHeight = max(rowHeight, h)
                }
            }
            totalHeight += rowHeight
            if isLargeTable, totalHeight > earlyExitLimit {
                return totalHeight + 2
            }
        }
        return totalHeight + 2
    }

    private func measureRuns(_ runs: [MarkdownPreview.Run], baseFont: NSFont, baseWeight: NSFont.Weight,
                             isSerif: Bool, lineSpacing: CGFloat, width: CGFloat) -> CGFloat {
        guard !runs.isEmpty else { return singleLineHeight(baseFont) }
        let paragraphStyle = makeParagraphStyle(lineSpacing: lineSpacing)
        let result = NSMutableAttributedString()
        let baseSize = baseFont.pointSize
        for run in runs where !run.text.isEmpty {
            let font = resolvedFont(baseSize: baseSize, baseWeight: baseWeight, isSerif: isSerif,
                                    strong: run.strong, emphasis: run.emphasis, code: run.code)
            result.append(NSAttributedString(string: run.text, attributes: [
                .font: font,
                .paragraphStyle: paragraphStyle
            ]))
        }
        return measureAttributed(result, fallbackFont: baseFont, width: width)
    }

    private func measurePlainText(_ text: String, font: NSFont, lineSpacing: CGFloat, width: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return singleLineHeight(font) }
        let paragraphStyle = makeParagraphStyle(lineSpacing: lineSpacing)
        let attributed = NSAttributedString(string: text, attributes: [
            .font: font,
            .paragraphStyle: paragraphStyle
        ])
        return measureAttributed(attributed, fallbackFont: font, width: width)
    }

    private func measureAttributed(_ attributed: NSAttributedString, fallbackFont: NSFont, width: CGFloat) -> CGFloat {
        guard attributed.length > 0 else { return singleLineHeight(fallbackFont) }
        textContainer.containerSize = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
        textStorage.setAttributedString(attributed)
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        return max(singleLineHeight(fallbackFont), ceil(used.height))
    }

    private func makeParagraphStyle(lineSpacing: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        if lineSpacing > 0 { style.lineSpacing = lineSpacing }
        return style
    }

    private func singleLineHeight(_ font: NSFont) -> CGFloat {
        ceil(layoutManager.defaultLineHeight(for: font))
    }
}

private struct ReaderKeyMonitor: NSViewRepresentable {
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onFirst: () -> Void
    let onLast: () -> Void
    let onToggleSearch: (() -> Void)?
    let onClose: (() -> Void)?
    let onEscapeInTextField: (() -> Void)?

    final class Coordinator {
        var onPrevious: () -> Void
        var onNext: () -> Void
        var onFirst: () -> Void
        var onLast: () -> Void
        var onToggleSearch: (() -> Void)?
        var onClose: (() -> Void)?
        var onEscapeInTextField: (() -> Void)?
        weak var hostView: NSView?
        private var monitor: Any?

        init(
            onPrevious: @escaping () -> Void, onNext: @escaping () -> Void,
            onFirst: @escaping () -> Void, onLast: @escaping () -> Void,
            onToggleSearch: (() -> Void)?, onClose: (() -> Void)?, onEscapeInTextField: (() -> Void)?
        ) {
            self.onPrevious = onPrevious
            self.onNext = onNext
            self.onFirst = onFirst
            self.onLast = onLast
            self.onToggleSearch = onToggleSearch
            self.onClose = onClose
            self.onEscapeInTextField = onEscapeInTextField
        }

        @MainActor
        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.hostView?.window,
                      event.window === window, window.isKeyWindow, window.attachedSheet == nil else {
                    return event
                }
                let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
                if let textView = window.firstResponder as? NSTextView {
                    if textView.hasMarkedText() {
                        return event
                    }
                    if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "f",
                       let onToggleSearch = self.onToggleSearch {
                        onToggleSearch()
                        return nil
                    }
                    if event.keyCode == 53, let onEscape = self.onEscapeInTextField {
                        onEscape()
                        return nil
                    }
                    return event
                }
                if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "f",
                   let onToggleSearch = self.onToggleSearch {
                    onToggleSearch()
                    return nil
                }
                switch event.keyCode {
                case 53: // Esc
                    let hasVisiblePopover = window.childWindows?.contains(where: \.isVisible) == true
                    if !hasVisiblePopover, let onClose = self.onClose {
                        onClose()
                        return nil
                    }
                case 123, 116: // Left Arrow, Page Up
                    if modifiers.isEmpty {
                        self.onPrevious()
                        return nil
                    }
                case 124, 121: // Right Arrow, Page Down
                    if modifiers.isEmpty {
                        self.onNext()
                        return nil
                    }
                case 49: // Space
                    if modifiers == .shift {
                        self.onPrevious()
                        return nil
                    } else if modifiers.isEmpty {
                        self.onNext()
                        return nil
                    }
                case 115: // Home
                    if modifiers.isEmpty {
                        self.onFirst()
                        return nil
                    }
                case 119: // End
                    if modifiers.isEmpty {
                        self.onLast()
                        return nil
                    }
                default:
                    break
                }
                return event
            }
        }

        @MainActor
        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPrevious: onPrevious, onNext: onNext, onFirst: onFirst, onLast: onLast,
                    onToggleSearch: onToggleSearch, onClose: onClose, onEscapeInTextField: onEscapeInTextField)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.start()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.onPrevious = onPrevious
        context.coordinator.onNext = onNext
        context.coordinator.onFirst = onFirst
        context.coordinator.onLast = onLast
        context.coordinator.onToggleSearch = onToggleSearch
        context.coordinator.onClose = onClose
        context.coordinator.onEscapeInTextField = onEscapeInTextField
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }
}
