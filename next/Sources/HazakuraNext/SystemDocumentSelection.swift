import Foundation
import HazakuraNextCore

/// One explicit macOS document delivery (possibly spanning early launch callbacks).
/// Accept only the named file URLs, without interpreting launch arguments or resolving aliases.
struct SystemDocumentSelection {
    private(set) var files: [SelectedOpenAccess] = []
    private(set) var skipped = 0
    private var examined = 0
    private var urls: Set<Data> = []

    var isEmpty: Bool { files.isEmpty && skipped == 0 }

    mutating func append(_ incoming: [URL]) {
        let limit = min(ScratchTabs.limit - examined, incoming.count)
        examined += limit
        skipped += incoming.count - limit
        for url in incoming.prefix(limit) {
            guard SelectedFileURL.isLocalAbsolute(url) else { skipped += 1; continue }
            guard urls.insert(Data(url.absoluteString.utf8)).inserted else { continue }
            files.append(SelectedOpenAccess(droppedURL: url))
        }
    }
}
