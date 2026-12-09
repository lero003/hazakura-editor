import SwiftUI
import WebKit
import HazakuraNextCore

/// One HTML fragment occupies the same scrolling/Reader position as its original Markdown block.
struct WorkspaceHTMLFragmentView: View {
    let fragment: HTMLPreviewFragment
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let points: CGFloat
    var isFullDocument: Bool = false
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.self) private var environment
    @State private var visible = false
    @State private var height: CGFloat = 32

    var body: some View {
        let images = fragment.parts.compactMap { part -> HTMLPaneImage? in
            guard case .imageSource(let url) = part else { return nil }
            let reference = ManuscriptImages.Reference(url, manuscript: session.mediaBase(for: revision.documentID),
                                                      permitsLocalSVG: true)
            return HTMLPaneImage(reference: reference, allowed: reference.map {
                $0.permits(session.imageOptions(for: $0, document: revision.documentID))
            } ?? false)
        }
        Group {
            if isFullDocument || visible {
                HTMLPaneContent(fragment: fragment, images: images, session: session, revision: revision,
                                points: points, ink: cssColor(theme.text), paper: cssColor(theme.paper),
                                accent: cssColor(theme.accent), border: cssColor(theme.borderStrong),
                                surface: cssColor(theme.navigation), isFullDocument: isFullDocument, height: $height)
                    .id(images)
                    // Text-only HTML updates in place. Loaded image data belongs to one revision.
                    .id(images.isEmpty ? nil : revision)
            } else { Color.clear }
        }
        .frame(height: isFullDocument ? nil : height)
        .frame(maxWidth: isFullDocument ? .infinity : nil, maxHeight: isFullDocument ? .infinity : nil)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }

    private func cssColor(_ color: Color) -> String {
        let resolved = color.resolve(in: environment)
        let r = min(255, max(0, Int((resolved.red * 255).rounded())))
        let g = min(255, max(0, Int((resolved.green * 255).rounded())))
        let b = min(255, max(0, Int((resolved.blue * 255).rounded())))
        return String(format: "#%02x%02x%02x", r, g, b)
    }
}

private struct HTMLPaneImage: Hashable {
    let reference: ManuscriptImages.Reference?
    let allowed: Bool
}

private struct HTMLPaneContent: View {
    let fragment: HTMLPreviewFragment
    let images: [HTMLPaneImage]
    let session: WorkspaceSession
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let points: CGFloat
    let ink: String
    let paper: String
    let accent: String
    let border: String
    let surface: String
    let isFullDocument: Bool
    @Binding var height: CGFloat
    @State private var sources: [Int: String] = [:]

    var body: some View {
        HTMLPaneWebView(
            content: fragment.markup(imageDataSources: sources),
            points: points,
            ink: ink,
            paper: paper,
            accent: accent,
            border: border,
            surface: surface,
            isFullDocument: isFullDocument,
            height: $height
        )
            .task {
                var loaded: [Int: String] = [:]
                var total = 0
                for (index, image) in images.enumerated() {
                    guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
                    guard let reference = image.reference else { continue }
                    do {
                        let data: Data
                        let mime: String
                        if case .local(let url) = reference, url.pathExtension.lowercased() == "svg" {
                            guard image.allowed else { continue }
                            data = try await StaticSVGPreview.read(from: url)
                            mime = "image/svg+xml"
                        } else {
                            let options = session.imageOptions(for: reference, document: revision.documentID)
                            guard let raster = try await session.manuscriptImages.read(reference, for: revision.documentID,
                                                                                      options: options) else { continue }
                            data = try await Self.png(raster)
                            mime = "image/png"
                        }
                        total += data.count
                        guard total <= 8 * 1024 * 1024 else { break }
                        loaded[index] = "data:\(mime);base64," + data.base64EncodedString()
                    } catch { continue } // The img retains its original alt label.
                }
                guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
                sources = loaded
            }
    }

    @concurrent private static func png(_ image: CGImage) async throws -> Data {
        try MarkdownHTMLExport.encodePNG(image)
    }
}

extension HTMLPreviewFragment {
    /// Data URLs in this map have already passed the host image loader.
    func markup(imageDataSources: [Int: String]) -> String {
        var index = 0
        return parts.map { part in
            switch part {
            case .markup(let markup): return markup
            case .imageSource:
                defer { index += 1 }
                return imageDataSources[index].map { " src=\"\($0)\"" } ?? ""
            }
        }.joined()
    }
}

struct HTMLPaneWebView: NSViewRepresentable {
    let content: String
    let points: CGFloat
    let ink: String
    let paper: String
    var accent: String? = nil
    var border: String? = nil
    var surface: String? = nil
    var isFullDocument: Bool = false
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $height, isFullDocument: isFullDocument) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        let controller = configuration.userContentController
        if !isFullDocument {
            // The isolated observer reports only geometry, including after expanding a details element.
            controller.add(context.coordinator, contentWorld: .defaultClient, name: "size")
            controller.addUserScript(WKUserScript(source: """
                new ResizeObserver(() => webkit.messageHandlers.size.postMessage(
                    document.body.getBoundingClientRect().height
                )).observe(document.body);
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = context.coordinator
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        context.coordinator.isFullDocument = isFullDocument
        let borderColor = border ?? "currentColor"
        let headerBg = surface ?? "transparent"
        let linkColor = accent ?? "currentColor"
        let bodyLayout = isFullDocument
            ? "margin: 0 auto; max-width: 860px; padding: 24px 28px 48px;"
            : "margin: 0;"
        let tableLayout = isFullDocument
            ? "display: block; max-width: 100%; overflow-x: auto; margin: 1em 0;"
            : "width: 100%;"
        let html = """
            <!doctype html><html><head><meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
            <style>
            html { background: \(paper); color: \(ink) }
            body { \(bodyLayout) display: flow-root; font: \(points)px/1.6 Georgia, serif; overflow-wrap: anywhere }
            body > :first-child { margin-top: 0 } body > :last-child { margin-bottom: 0 }
            a { color: \(linkColor) }
            img { max-width: 100%; max-height: \(isFullDocument ? "640px" : "320px"); height: auto; object-fit: contain; vertical-align: middle }
            table { border-collapse: collapse; \(tableLayout) }
            th { background: \(headerBg); font-weight: 600 }
            td, th { border: 1px solid \(borderColor); padding: .35em .65em; vertical-align: top }
            pre { white-space: pre-wrap } summary { cursor: pointer }
            </style></head><body>\(content)</body></html>
            """
        guard context.coordinator.document != html else { return }
        context.coordinator.document = html
        web.loadHTMLString(html, baseURL: nil)
    }

    static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
        web.stopLoading()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "size", contentWorld: .defaultClient)
        web.navigationDelegate = nil
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let height: Binding<CGFloat>
        var isFullDocument: Bool
        var document: String?
        init(height: Binding<CGFloat>, isFullDocument: Bool = false) {
            self.height = height
            self.isFullDocument = isFullDocument
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard !isFullDocument, message.frameInfo.isMainFrame,
                  let value = message.body as? Double, value.isFinite else { return }
            height.wrappedValue = min(4_800, max(1, ceil(value)))
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.navigationType == .other, action.targetFrame?.isMainFrame == true,
                  action.request.url?.absoluteString == "about:blank" else { return .cancel }
            return .allow
        }
    }
}
