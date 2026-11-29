import AppKit
import HazakuraNextCore
import SwiftUI

struct MarkdownReaderPagePane: View {
    // One immutable document snapshot; the parent owns the reading anchor and mode.
    let blocks: [MarkdownPreview.Block]
    let readingBlock: Int
    let jumpID: UUID
    let activeSearchBlock: Int?
    let isCurrent: () -> Bool
    let jump: (Int) -> Void
    let reveal: (MarkdownPreview.HeadingLocation) -> Void

    @Environment(\.self) private var environment
    @State private var viewport: CGSize?
    @State private var completed: (key: LayoutKey, measurement: Measurement?)?

    private var layoutKey: LayoutKey? {
        viewport.flatMap {
            // Reserve legacy scroller space even with overlay scrollers or when the page fits.
            // A change of page or scrollbar presentation must not change the row proposal.
            LayoutKey(viewport: $0, scrollerGutter: NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy),
                      environment: environment)
        }
    }

    var body: some View {
        let key = layoutKey
        let result = completed.flatMap { $0.key == key ? $0 : nil }
        let measurement = result?.measurement
        let pages = measurement?.pages
        let index = pages.flatMap { $0.pageIndex(containing: readingBlock) ?? $0.pages.indices.first }
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                if let key, let measurement, let index {
                    pageContent(measurement, page: measurement.pages.pages[index], at: key)
                } else if blocks.isEmpty {
                    Text("表示する本文がありません。")
                        .padding(LayoutKey.padding)
                } else if (viewport != nil && key == nil) || result != nil {
                    Text("ページ表示に必要な余白を確保できないか、本文の高さを計測できませんでした。全文または章表示でお読みください。")
                        .padding(LayoutKey.padding)
                } else {
                    ProgressView("ページを組版中…")
                        .padding(LayoutKey.padding)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(.background, in: .rect(cornerRadius: 8))
            .onGeometryChange(for: CGSize.self) { $0.size } action: { viewport = $0 }
            pageNavigation(pages, index: index, at: key)
        }
        .task(id: key, priority: .utility) { await repaginate(at: key) }
    }

    private func pageContent(_ measurement: Measurement, page: MarkdownReaderPages.Page, at key: LayoutKey) -> some View {
        ScrollViewReader { scroll in
            // Keep a scroll container even on fitting pages: layout variance must not clip a row.
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: LayoutKey.spacing) {
                    ForEach(page.range, id: \.self) { index in
                        key.row(blocks[index], isSearchResult: index == activeSearchBlock, reveal: reveal)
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
        .accessibilityLabel("プレビュー本文")
    }

    private func pageNavigation(_ pages: MarkdownReaderPages?, index: Int?, at key: LayoutKey?) -> some View {
        let previous = index.flatMap { firstBlock(of: $0 - 1, in: pages) }
        let next = index.flatMap { firstBlock(of: $0 + 1, in: pages) }
        return HStack(spacing: 8) {
            Button("前のページへ", systemImage: "chevron.left") { go(to: previous, at: key) }
                .disabled(previous == nil)
            Spacer(minLength: 0)
            if let index, let pages {
                Text("ページ \(index + 1) / \(pages.pages.count)").monospacedDigit()
            }
            Spacer(minLength: 0)
            Button("次のページへ", systemImage: "chevron.right") { go(to: next, at: key) }
                .disabled(next == nil)
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("ページ送り")
    }

    private func firstBlock(of index: Int, in layout: MarkdownReaderPages?) -> Int? {
        guard let layout, layout.pages.indices.contains(index) else { return nil }
        return layout.pages[index].range.lowerBound
    }

    private func go(to block: Int?, at key: LayoutKey?) {
        guard let block, key == layoutKey, isCurrent() else { return }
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
                measurement = try await Self.measure(blocks, at: key, isCurrent: isActive)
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

        private struct RowStyle: Equatable {
            let displayScale: CGFloat
            let dynamicTypeSize: DynamicTypeSize
            let controlSize: ControlSize
            let layoutDirection: LayoutDirection
            let locale: Locale
            let font: Font?
        }

        init?(viewport: CGSize, scrollerGutter: CGFloat, environment: EnvironmentValues) {
            let width = (viewport.width - scrollerGutter - 2 * Self.padding).rounded(.down)
            let height = (viewport.height - 2 * Self.padding).rounded(.down)
            guard width.isFinite, width > 0, height.isFinite, height > 0 else { return nil }
            rowWidth = width
            pageHeight = height
            rowStyle = RowStyle(displayScale: environment.displayScale, dynamicTypeSize: environment.dynamicTypeSize,
                                controlSize: environment.controlSize, layoutDirection: environment.layoutDirection,
                                locale: environment.locale, font: environment.font)
        }

        func hasSameRowLayout(as other: Self) -> Bool {
            rowWidth == other.rowWidth && rowStyle == other.rowStyle
        }

        @MainActor func row(_ block: MarkdownPreview.Block, isSearchResult: Bool,
                            reveal: @escaping (MarkdownPreview.HeadingLocation) -> Void) -> some View {
            MarkdownReaderBlockRow(block: block, isSearchResult: isSearchResult, reveal: reveal)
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
                                   isCurrent: @MainActor () -> Bool = { true }) async throws -> Measurement {
        let batchSize = 8
        var heights: [CGFloat] = []
        heights.reserveCapacity(blocks.count)
        for (index, block) in blocks.enumerated() {
            if index.isMultiple(of: batchSize) {
                if index > 0 { await Task.yield() }
                guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
            }
            let height = autoreleasepool {
                let host = NSHostingController(rootView: key.row(block, isSearchResult: false, reveal: { _ in }))
                return host.sizeThatFits(in: CGSize(width: key.rowWidth, height: .greatestFiniteMagnitude)).height
            }.rounded(.up)
            heights.append(height)
        }
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        return try Measurement(rowHeights: heights, at: key)
    }
}
