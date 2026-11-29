import Foundation

/// Owns the implicit security scope of a URL returned by an accepted NSOpenPanel.
/// Keep the original URL (without rebuilding it from a path) and balance the scope once.
/// Tests can supply a synthetic URL with no scope. This is not a bookmark or a folder grant.
final class SelectedOpenAccess {
    let url: URL

    init(url: URL) { self.url = url }

    deinit { url.stopAccessingSecurityScopedResource() }
}
