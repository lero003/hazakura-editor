import CoreGraphics
import Foundation
import HazakuraNextCore
import Synchronization
import WebKit

// Keep WebKit's diagnostics (which may contain URLs) out of user-facing errors.
enum MarkdownPDFExportError: Error, Equatable {
    case documentTooLarge, pdfTooLarge, timedOut, renderingFailed
}

/// Renders the inert HTML projection in a detached WebKit view and assembles paper pages in memory.
/// The workspace session owns admission and publication.
@MainActor
enum MarkdownPDFExport {
    static func render(source: String) async throws -> Data {
        try await render(source: source, didStartCapture: {})
    }

    /// Integration tests can observe navigation and tile requests and control assembly completion.
    static func render(
        source: String,
        didStartCapture: @MainActor () -> Void = {},
        assemblePaper: @escaping MarkdownPDFPaper.Assembly = { try await MarkdownPDFPaper.assemble($0) },
        didRequestTile: @escaping @MainActor (Int) -> Void = { _ in }
    ) async throws -> Data {
        let html = try await MarkdownHTMLExport.renderForPDF(source: source)
        try Task.checkCancellation()
        return try await Capture(assemblePaper: assemblePaper, didRequestTile: didRequestTile)
            .run(html: html, didStartCapture: didStartCapture)
    }

    static func render(source: String, captures: [MarkdownHTMLExport.CapturedImage]) async throws -> Data {
        guard source.utf8.count <= MarkdownPreview.standardInputByteLimit else {
            throw MarkdownHTMLExport.ExportError.unavailable(.inputTooLarge)
        }
        let html = try await MarkdownHTMLExport.render(source: source, captures: captures)
        return try await Capture(figureSizes: captures.map { [$0.image.width, $0.image.height] }).run(html: html)
    }

    static func renderBook(sources: [MarkdownBookPreview.Source]) async throws -> Data {
        let sections = try await MarkdownBookPreview.render(sources)
        var chapters: [Data] = []
        var total = 0
        for section in sections {
            try Task.checkCancellation()
            let html = try await MarkdownHTMLExport.renderForPDF(chapter: section)
            let bytes = try await Capture().run(html: html)
            total += bytes.count
            guard total <= SelectedTextCopyWriter.pdfByteLimit else { throw MarkdownPDFExportError.pdfTooLarge }
            chapters.append(bytes)
        }
        return try await MarkdownPDFPaper.combineChapters(chapters)
    }

    static func renderIncludingFigure(
        source: String, blockIndex: Int, leaf: LocalMarkdownImageReference.Leaf, image: CGImage
    ) async throws -> Data {
        let html = try await MarkdownHTMLExport.renderForPDFIncludingFigure(
            source: source, blockIndex: blockIndex, leaf: leaf, image: image
        )
        try Task.checkCancellation()
        return try await Capture(figureSizes: [[image.width, image.height]]).run(html: html)
    }

    nonisolated static func validateByteEnvelope(_ data: Data) throws {
        guard data.count <= SelectedTextCopyWriter.pdfByteLimit else {
            throw MarkdownPDFExportError.pdfTooLarge
        }
        guard data.starts(with: "%PDF-".utf8) else {
            throw MarkdownPDFExportError.renderingFailed
        }
    }

    @MainActor
    private final class Capture: NSObject, WKNavigationDelegate {
        private let clock = ContinuousClock()
        private nonisolated let cancelled = Mutex(false)
        private let figureSizes: [[Int]]
        private let assemblePaper: MarkdownPDFPaper.Assembly
        private let didRequestTile: @MainActor (Int) -> Void
        private var paperTask: Task<Void, Never>?
        private var tileCompletion: CheckedContinuation<Data, any Error>?
        private var view: WKWebView?
        private var navigation: WKNavigation?
        private var allowedInitialLoad = false
        private var completion: CheckedContinuation<Data, any Error>?
        private var deadline: ContinuousClock.Instant?
        private var watchdog: Task<Void, Never>?

        init(
            figureSizes: [[Int]] = [],
            assemblePaper: @escaping MarkdownPDFPaper.Assembly = { try await MarkdownPDFPaper.assemble($0) },
            didRequestTile: @escaping @MainActor (Int) -> Void = { _ in }
        ) {
            self.figureSizes = figureSizes
            self.assemblePaper = assemblePaper
            self.didRequestTile = didRequestTile
        }

        func run(html: String, didStartCapture: @MainActor () -> Void = {}) async throws -> Data {
            try await withTaskCancellationHandler {
                do {
                    let data = try await withCheckedThrowingContinuation { continuation in
                        completion = continuation
                        if Task.isCancelled {
                            finish(.failure(CancellationError()))
                        } else {
                            start(html: html)
                            if navigation != nil { didStartCapture() }
                        }
                    }
                    try Task.checkCancellation()
                    return data
                } catch {
                    try Task.checkCancellation()
                    throw error
                }
            } onCancel: {
                // Set this before queuing cleanup: WebKit can deliver a callback first.
                self.cancelled.withLock { $0 = true }
                Task { @MainActor in self.finish(.failure(CancellationError())) }
            }
        }

        private func start(html: String) {
            let deadline = clock.now.advanced(by: .seconds(8))
            self.deadline = deadline
            // Do not race WebKit's async overlay in a task group: that call need not
            // cooperate with cancellation, and a group would still wait for it to exit.
            watchdog = Task { [weak self, clock] in
                do { try await clock.sleep(until: deadline) } catch { return }
                self?.finish(.failure(MarkdownPDFExportError.timedOut))
            }

            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .nonPersistent()
            configuration.defaultWebpagePreferences.allowsContentJavaScript = false
            let view = WKWebView(frame: MarkdownPDFPaper.tile, configuration: configuration)
            self.view = view
            view.navigationDelegate = self
            // No UI delegate, window, user scripts, message handlers or URL loaders.
            // The caller is private and passes exactly the generated HTML with a fixed CSP.
            navigation = view.loadHTMLString(html, baseURL: nil)
            if navigation == nil { finish(.failure(MarkdownPDFExportError.renderingFailed)) }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard canAdvance(), !allowedInitialLoad, action.targetFrame?.isMainFrame == true,
                  action.navigationType == .other, action.request.url?.absoluteString == "about:blank" else {
                return .cancel
            }
            allowedInitialLoad = true
            return .allow
        }

        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard canAdvance(), allowedInitialLoad, response.isForMainFrame, response.canShowMIMEType,
                  response.response.url?.absoluteString == "about:blank" else { return .cancel }
            return .allow
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard canAdvance(), let navigation, navigation === self.navigation,
                  webView.url?.absoluteString == "about:blank" else { return }
            self.navigation = nil
            if !figureSizes.isEmpty {
                // PNG decode and layout share the existing watchdog and run only in the client world.
                webView.callAsyncJavaScript(
                    MarkdownPDFPaper.figureLayoutScript,
                    arguments: ["sizes": figureSizes],
                    in: nil, in: .defaultClient
                ) { [weak self] result in
                    self?.capturePaper(measurement: result)
                }
            } else {
                webView.evaluateJavaScript(MarkdownPDFPaper.layoutScript, in: nil, in: .defaultClient) { [weak self] result in
                    self?.capturePaper(measurement: result)
                }
            }
        }

        private func capturePaper(measurement: Result<Any, any Error>) {
            guard canAdvance() else { return }
            if case let .success(value) = measurement, let label = value as? String,
               let rejection = MarkdownPDFPaper.LayoutRejection(rawValue: label) {
                finish(.failure(rejection))
                return
            }
            guard case let .success(value) = measurement, let count = value as? Int else {
                finish(.failure(MarkdownPDFExportError.renderingFailed))
                return
            }
            guard (1...MarkdownPDFPaper.pageLimit).contains(count) else {
                finish(.failure(MarkdownPDFExportError.documentTooLarge))
                return
            }
            paperTask = Task { [weak self, assemblePaper] in
                let result: Result<Data, any Error>
                do {
                    result = .success(try await MarkdownPDFPaper.captureAndAssemble(pageCount: count, assemblePaper: assemblePaper) { [weak self] index in
                        guard let self else { throw CancellationError() }
                        return try await self.captureTile(at: index)
                    })
                } catch {
                    result = .failure(error)
                }
                guard let self, self.canAdvance() else { return }
                self.paperTask = nil
                self.finish(result)
            }
        }

        private func captureTile(at index: Int) async throws -> Data {
            try Task.checkCancellation()
            guard canAdvance(), let view else { throw CancellationError() }
            let configuration = WKPDFConfiguration()
            configuration.rect = MarkdownPDFPaper.captureRect(at: index)
            return try await withCheckedThrowingContinuation { continuation in
                tileCompletion = continuation
                view.createPDF(configuration: configuration) { [weak self] result in
                    guard let self, self.canAdvance(), let pending = self.tileCompletion else { return }
                    self.tileCompletion = nil
                    switch result {
                    case .success(let data): pending.resume(returning: data)
                    case .failure: pending.resume(throwing: MarkdownPDFExportError.renderingFailed)
                    }
                }
                if tileCompletion != nil { didRequestTile(index) }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            if let navigation, navigation === self.navigation { finish(.failure(MarkdownPDFExportError.renderingFailed)) }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            if let navigation, navigation === self.navigation { finish(.failure(MarkdownPDFExportError.renderingFailed)) }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            finish(.failure(MarkdownPDFExportError.renderingFailed))
        }

        private func canAdvance() -> Bool {
            guard completion != nil, let deadline else { return false }
            if cancelled.withLock({ $0 }) {
                finish(.failure(CancellationError()))
                return false
            }
            guard clock.now < deadline else {
                finish(.failure(MarkdownPDFExportError.timedOut))
                return false
            }
            return true
        }

        private func finish(_ result: Result<Data, any Error>) {
            guard let completion else { return }
            self.completion = nil
            watchdog?.cancel()
            watchdog = nil
            navigation = nil
            paperTask?.cancel()
            paperTask = nil
            let pendingTile = tileCompletion
            tileCompletion = nil
            pendingTile?.resume(throwing: CancellationError())
            // stopLoading cancels navigation; capture has no native cancellation API.
            // Release the private view and ignore late callbacks on all exit paths.
            view?.stopLoading()
            view = nil
            completion.resume(with: result)
        }
    }
}
