import AppKit
import HazakuraNextCore

/// Manuscript references become file or network reads only after the matching user preference
/// or an explicit file selection. Only decoded raster pixels are shared with export.
@MainActor
final class ManuscriptImages {
    enum Reference: Hashable {
        case local(URL), remote(URL)

        init?(_ destination: URL, manuscript: URL?, permitsLocalSVG: Bool = false) {
            guard destination.baseURL == nil, destination.absoluteString.utf8.count <= 4096,
                  let parts = URLComponents(url: destination, resolvingAgainstBaseURL: false),
                  parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
            if parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty {
                self = .remote(destination)
                return
            }
            guard parts.scheme == nil, parts.host == nil, parts.query == nil, !parts.path.isEmpty,
                  !parts.path.contains("\\"), !parts.path.contains("\0"),
                  !parts.percentEncodedPath.lowercased().contains("%2f") else { return nil }
            // Standardizing a file URL may rewrite /private/tmp and decompose provider names.
            // Resolve dot segments lexically, preserving the picker spelling and the image name.
            var segments: [Substring] = []
            if !parts.path.hasPrefix("/") {
                guard let manuscript, manuscript.isFileURL else { return nil }
                segments = Array(manuscript.path(percentEncoded: false).split(separator: "/").dropLast())
            }
            for segment in parts.path.split(separator: "/") {
                switch segment {
                case ".": continue
                case "..": if !segments.isEmpty { segments.removeLast() }
                default: segments.append(segment)
                }
            }
            var location = URLComponents()
            location.scheme = "file"
            location.host = ""
            location.path = "/" + segments.joined(separator: "/")
            guard let file = location.url else { return nil }
            let ext = file.pathExtension.lowercased()
            guard ["png", "jpeg", "jpg"].contains(ext) || (permitsLocalSVG && ext == "svg") else { return nil }
            self = .local(file)
        }

        var url: URL { switch self { case .local(let u), .remote(let u): u } }
        func permits(_ options: WritingOptions) -> Bool {
            switch self { case .local: options.allowExternalFiles; case .remote: options.allowHTTPSImages }
        }
    }

    private struct Key: Hashable { let document: UUID; let reference: Reference }
    private var confirmed: [Key: CGImage] = [:]
    private let cache = NSCache<NSString, Raster>()
    private final class Raster { let image: CGImage; init(_ image: CGImage) { self.image = image } }

    init() {
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 32
    }
    func hasSelections(for id: UUID) -> Bool { confirmed.keys.contains { $0.document == id } }
    func reset() { cache.removeAllObjects(); confirmed.removeAll() }
    func retainDocuments(_ ids: Set<UUID>) {
        if confirmed.keys.contains(where: { !ids.contains($0.document) }) {
            confirmed = confirmed.filter { ids.contains($0.key.document) }
        }
    }

    func read(_ reference: Reference, for document: UUID, options: WritingOptions) async throws -> CGImage? {
        if let image = confirmed[Key(document: document, reference: reference)] { return image }
        guard reference.permits(options) else { return nil }
        let key = (document.uuidString + reference.url.absoluteString) as NSString
        if case .remote = reference, let hit = cache.object(forKey: key) { return hit.image }
        let preview: LocalImagePreview
        switch reference {
        case .local(let url): preview = try await LocalImagePreview.read(from: url)
        case .remote(let url): preview = try await Self.download(url)
        }
        try Task.checkCancellation()
        if case .remote = reference {
            cache.setObject(Raster(preview.image), forKey: key, cost: preview.image.bytesPerRow * preview.image.height)
        }
        return preview.image
    }

    func choose(_ reference: Reference, for document: UUID, in window: NSWindow) async throws -> CGImage? {
        guard case .local(let expected) = reference, window.attachedSheet == nil else { return nil }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.directoryURL = expected.deletingLastPathComponent()
        panel.nameFieldStringValue = expected.lastPathComponent
        panel.message = "原稿が参照している画像「\(expected.lastPathComponent)」を選んでください。"
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return nil }
        // NSOpenPanel starts the selected item's implicit sandbox extension.
        defer { url.stopAccessingSecurityScopedResource() }
        guard url.path(percentEncoded: false).utf8.elementsEqual(expected.path(percentEncoded: false).utf8) else { throw CocoaError(.fileReadInvalidFileName) }
        let image = try await LocalImagePreview.read(from: url).image
        try Task.checkCancellation()
        let key = Key(document: document, reference: reference)
        if confirmed[key] == nil && confirmed.count >= 8 { throw CocoaError(.fileReadTooLarge) }
        confirmed[key] = image
        return image
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    @concurrent private static func download(_ url: URL) async throws -> LocalImagePreview {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 12
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        let limit = 4 * 1024 * 1024
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var bytes = Data()
        for try await byte in stream {
            guard bytes.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            bytes.append(byte)
        }
        return try await LocalImagePreview.prepare(bytes)
    }
}
