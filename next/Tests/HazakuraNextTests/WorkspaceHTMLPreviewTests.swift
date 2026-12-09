import SwiftUI
import WebKit
import HazakuraNextCore
@testable import HazakuraNext
import Testing

@MainActor
struct WorkspaceHTMLPreviewTests {
    @Test func readmeCrestUsesItsLocalImageAndLayout() async throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manuscript = root.appending(path: "README.md")
        let source = try String(contentsOf: manuscript, encoding: .utf8)
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
            Issue.record("Expected README preview")
            return
        }
        let fragment = try #require(blocks.first?.paneHTML)
        let markup = fragment.parts.compactMap { if case .markup(let text) = $0 { text } else { nil } }.joined()
        #expect(markup.contains("<p align=\"center\">"))
        #expect(markup.contains("width=\"104\""))
        #expect(markup.contains("alt=\"葉桜の紋\""))
        let destination = try #require(fragment.parts.compactMap { if case .imageSource(let url) = $0 { url } else { nil } }.first)
        let ref = try #require(ManuscriptImages.Reference(destination, manuscript: manuscript, permitsLocalSVG: true))
        #expect(!ref.permits(.init()))
        let data = try await StaticSVGPreview.read(from: ref.url)
        #expect(String(decoding: data, as: UTF8.self).contains("ring-gradient"))
        #expect(blocks[1].headingLocation?.line == 5)
    }

    @Test func projectsBlockAndInlinePresentationOnlyInTheWorkspace() async throws {
        let source = """
        <details open><summary>目次</summary><ol><li><ruby>春<rt>はる</rt></ruby></li></ol>
        <table><tr><td>甲</td><td>乙</td></tr></table></details>

        本文に <mark>印</mark> と **太字** と `<b>例</b>`。

        ```html
        <img src="ignored.png">
        ```
        """
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source),
              case .rendered(let reader) = try await MarkdownPreview.renderForReader(source) else {
            Issue.record("Expected preview"); return
        }
        let markup = blocks.compactMap(\.paneHTML).flatMap(\.parts).compactMap {
            if case .markup(let text) = $0 { text } else { nil }
        }.joined()
        for element in ["<details open>", "<summary>", "<ol>", "<rt>", "<table>", "<mark>", "<strong>", "&lt;b&gt;例"] {
            #expect(markup.contains(element))
        }
        #expect(blocks.last?.paneHTML == nil)
        #expect(reader.allSatisfy { $0.paneHTML == nil })
    }

    @Test func editingMarkdownWithStandaloneCommentsNeedsNoWebContent() async throws {
        for cell in ["初稿", "改稿"] {
            let source = "# メモ\n\n<!--\n非表示のメモ\n-->\n\n| 状態 |\n| --- |\n| \(cell) |\n\n<!-- ここまで -->\n"
            guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
                Issue.record("Expected a Markdown preview")
                return
            }
            #expect(blocks.allSatisfy { $0.paneHTML == nil })
            let visible = blocks.filter { !$0.isHiddenInWorkspacePane }
            #expect(visible.map(\.kind) == [.heading(level: 1), .table])
            #expect(visible.last?.table?.rows.last?.first?.map(\.text).joined() == cell)
        }
    }

    @Test func detailsKeepsMarkdownAcrossBlankLines() async throws {
        let source = "<details>\n<summary>説明</summary>\n\n本文の **強調**。\n\n</details>\n\n# 次の章"
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source) else {
            Issue.record("Expected a rendered details block")
            return
        }
        let first = try #require(blocks.first?.paneHTML)
        #expect(first.parts.contains { part in
            guard case .markup(let text) = part else { return false }
            return text.contains("<details>") && text.contains("<strong>強調</strong>") && text.contains("</details>")
        })
        #expect(blocks.dropFirst().dropLast().allSatisfy { $0.isHiddenInWorkspacePane })
        #expect(blocks.last?.isHiddenInWorkspacePane == false)
        #expect(blocks.last?.headingLocation?.line == 8)
    }

    @Test func htmlDocumentKeepsLiteralMarkdownAndIgnoresHead() async throws {
        let source = "<html><head><title>非表示</title></head><body><p>**本文**</p>\n\n<p>末尾</p></body></html>"
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source, isHTMLDocument: true)
        else { Issue.record("Expected HTML document"); return }
        #expect(blocks.count == 1)
        let fragment = try #require(blocks.first?.paneHTML)
        #expect(fragment.parts == [.markup("<p>**本文**</p>\n\n<p>末尾</p>")])
    }

    @Test func staticSVGAdmissionRejectsUnsupportedContentAndDimensions() async throws {
        let file = URL(filePath: "/private/tmp", directoryHint: .isDirectory).appending(path: UUID().uuidString + ".svg")
        defer { try? FileManager.default.removeItem(at: file) }
        for element in ["<script/>", "<image/>", "<rect width='99999'/>", "<path style='fill:red'/>"] {
            let source = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'>" + element + "</svg>"
            try Data(source.utf8).write(to: file)
            await #expect(throws: LocalImagePreview.PreparationError.unsupportedImage) {
                try await StaticSVGPreview.read(from: file)
            }
        }
    }

    @Test func webKitDisplaysTheCrestAndExpandsDetails() async throws {
        _ = NSApplication.shared
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let svg = try await StaticSVGPreview.read(from: root.appending(path: "next/Resources/HazakuraEditor.icon/Assets/hazakura-mark-color.svg"))
        let readme = try String(contentsOf: root.appending(path: "README.md"), encoding: .utf8)
        let prefix = try #require(readme.components(separatedBy: "\n\n").first)
        let fragment = try #require(HTMLPreviewFragment(prefix + """
            \n<details><summary>説明</summary><table><tr><td>本文</td></tr></table></details>
            """))
        let content = fragment.markup(imageDataSources: [0: "data:image/svg+xml;base64," + svg.base64EncodedString()])
        var reportedHeight: CGFloat = 0
        let view = HTMLPaneWebView(content: content, points: 15, ink: "#222222", paper: "#ffffff",
                                   height: Binding(get: { reportedHeight }, set: { reportedHeight = $0 }))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func findWeb(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.lazy.compactMap(findWeb).first
        }
        let web = try #require(findWeb(host))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while reportedHeight < 104, clock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try #require(reportedHeight >= 104)
        let result = try await web.callAsyncJavaScript("""
            const img = document.querySelector('img'), box = img.getBoundingClientRect();
            document.querySelector('summary').click();
            return img.naturalWidth > 0 && box.width === 104 &&
                Math.abs(box.x + box.width / 2 - document.body.clientWidth / 2) < 1 &&
                document.querySelector('details').open && document.querySelector('td').getBoundingClientRect().height > 0;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)
        #expect(result as? Bool == true)
        #expect(web.configuration.defaultWebpagePreferences.allowsContentJavaScript == false)
    }

    @Test func includesOnlyDisplayMarkupAndSeparateImageReferences() throws {
        let fragment = try #require(HTMLPreviewFragment("""
            <div style="color:red"><a href="https://example.invalid">本文</a>
            <script>ignored()</script><iframe src="unavailable"></iframe><form><input></form>
            <img alt="図" src="art.png" srcset="other.png" onload="ignored()"></div>
            """))
        let markup = fragment.parts.compactMap { if case .markup(let text) = $0 { text } else { nil } }.joined()
        #expect(markup.contains("<a>本文</a>"))
        #expect(markup.contains("<img alt=\"図\">"))
        for excluded in ["style=", "href=", "script", "iframe", "src=", "srcset=", "form", "onload", "ignored"] {
            #expect(!markup.contains(excluded))
        }
        #expect(fragment.parts.contains(.imageSource(try #require(URL(string: "art.png")))))
    }

    @Test func largeHTMLDocumentExceeding128KiBRendersSanitizedWithinTwoMiBBudget() async throws {
        let row = "<p style=\"color:red\" onclick=\"bad()\">本文の段落テスト</p><script>bad()</script>\n"
        let repeated = String(repeating: row, count: 4_500)
        let source = "<!doctype html><html><body>" + repeated + "</body></html>"
        try #require(source.utf8.count > MarkdownPreview.standardInputByteLimit)
        try #require(source.utf8.count <= MarkdownPreview.htmlDocumentInputByteLimit)
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source, isHTMLDocument: true) else {
            Issue.record("Expected large HTML document to render within 2 MiB budget.")
            return
        }
        #expect(blocks.count == 1)
        let markup = try #require(blocks.first?.paneHTML?.parts.compactMap {
            if case .markup(let text) = $0 { text } else { nil }
        }.joined())
        #expect(markup.contains("<p>本文の段落テスト</p>"))
        #expect(!markup.contains("<script>"))
        #expect(!markup.contains("onclick"))
        #expect(!markup.contains("style="))

        let oversized = "<html><body>" + String(repeating: "a", count: MarkdownPreview.htmlDocumentInputByteLimit) + "</body></html>"
        #expect(try await MarkdownPreview.renderForWorkspacePreview(oversized, isHTMLDocument: true) == .unavailable(.inputTooLarge))
    }
}
