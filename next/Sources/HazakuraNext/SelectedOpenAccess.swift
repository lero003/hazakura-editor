import Foundation

/// Owns the exact URL and scope delivered by an explicit system selection or native file drop.
/// Releases the scope once. It does not create a bookmark or grant access to the parent.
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
