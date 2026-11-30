import Foundation

/// Owns an explicit system selection/native file drop or keeps a selection alive
/// for a single validated descendant. It does not create a bookmark or new scope.
final class SelectedOpenAccess {
    let url: URL
    private let needsStop: Bool
    private let folderSelection: SelectedOpenAccess?

    // The OS grant remains folder-wide. App code only uses it for this file and
    // for the metadata-only refresh of its already listed parent after saving.
    var listedParentURL: URL? { folderSelection?.url }

    /// NSOpenPanel has already started the implicit scope for its accepted URL.
    init(url: URL) {
        self.url = url
        needsStop = true
        folderSelection = nil
    }

    /// A native drop is not an NSOpenPanel response. Balance only a scope started here.
    /// A false return supplies no grant; the reader still needs ordinary OS access.
    init(droppedURL: URL) {
        url = droppedURL
        needsStop = droppedURL.startAccessingSecurityScopedResource()
        folderSelection = nil
    }

    init(validatedDescendant url: URL, retaining folder: SelectedOpenAccess) {
        self.url = url
        needsStop = false
        folderSelection = folder
    }

    deinit {
        if needsStop { url.stopAccessingSecurityScopedResource() }
    }
}
