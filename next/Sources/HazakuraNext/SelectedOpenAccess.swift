import Foundation

/// Retains the URL delivered by the system's explicit file selection, without rebuilding it.
/// Releases any borrowed scope exactly once. This is not a bookmark or a folder grant.
final class SelectedOpenAccess {
    let url: URL
    private let needsStop: Bool

    /// NSOpenPanel has already started the implicit scope for its accepted URL.
    init(url: URL) {
        self.url = url
        needsStop = true
    }

    /// A native drop is not an NSOpenPanel response. Balance only a scope started here.
    /// A false return supplies no grant; the reader still needs ordinary OS access.
    init(droppedURL: URL) {
        url = droppedURL
        needsStop = droppedURL.startAccessingSecurityScopedResource()
    }

    deinit {
        if needsStop { url.stopAccessingSecurityScopedResource() }
    }
}
