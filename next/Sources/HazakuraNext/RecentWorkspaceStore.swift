import Foundation
import HazakuraNextCore

/// A single workspace selected in this generation. A record is never opened at startup.
@MainActor
struct RecentWorkspaceStore {
    enum Scope: Sendable {
        case local, appScoped
    }

    enum OpenError: Error, Equatable {
        case expired, changed, accessDenied
    }

    struct Record: Codable, Sendable {
        let name: String
        fileprivate let path: String
        fileprivate let folderFingerprint: Data
        fileprivate let bookmark: Data
    }

    private nonisolated static let bookmarkLimit = 64 * 1024
    private static let key = "recent-workspace-v1"
    private let defaults: UserDefaults
    private let domain: String
    let scope: Scope

    init?(suiteName: String, scope: Scope) {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
        self.domain = suiteName
        self.scope = scope
    }

    func load() -> Record? {
        guard let data = defaults.persistentDomain(forName: domain)?[Self.key] as? Data,
              data.count <= Self.bookmarkLimit + 8192,
              let record = try? PropertyListDecoder().decode(Record.self, from: data),
              !record.bookmark.isEmpty, record.bookmark.count <= Self.bookmarkLimit,
              record.folderFingerprint.count == 32 else { return nil }
        return record
    }

    func save(_ record: Record?) {
        if let record, let data = try? PropertyListEncoder().encode(record) {
            defaults.set(data, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }

    @concurrent nonisolated static func makeRecord(for url: URL, catalog: SelectedFolderCatalog, scope: Scope)
        async throws -> Record {
        try Task.checkCancellation()
        let options: URL.BookmarkCreationOptions = switch scope {
        case .local: [.withoutImplicitSecurityScope]
        case .appScoped: [.withSecurityScope]
        }
        let bookmark = try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        guard !bookmark.isEmpty, bookmark.count <= bookmarkLimit else { throw OpenError.expired }
        return Record(name: catalog.folderName ?? "", path: url.path(percentEncoded: false),
                      folderFingerprint: catalog.workspaceRootFingerprint, bookmark: bookmark)
    }

    @concurrent nonisolated static func resolve(_ record: Record, scope: Scope) async throws -> URL {
        try Task.checkCancellation()
        var options: URL.BookmarkResolutionOptions = [.withoutMounting, .withoutUI]
        if scope == .appScoped { options.insert(.withSecurityScope) }
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: record.bookmark, options: options,
                          relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            throw OpenError.expired
        }
        guard url.isFileURL, Self.folderPath(url.path(percentEncoded: false)) == Self.folderPath(record.path) else {
            throw OpenError.changed
        }
        guard !stale else { throw OpenError.expired }
        return url
    }

    // AppKit and bookmark resolution can differ in Unicode normalization and trailing slash.
    // Canonical name equality alone is insufficient; the catalog also checks the pinned identity.
    private nonisolated static func folderPath(_ path: String) -> String {
        path != "/" && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    func read(_ record: Record) async throws -> (SelectedOpenAccess, SelectedFolderCatalog) {
        let url = try await Self.resolve(record, scope: scope)
        try Task.checkCancellation()
        let scoped = scope == .appScoped
        if scoped, !url.startAccessingSecurityScopedResource() { throw OpenError.accessDenied }
        let access = SelectedOpenAccess(url: url, needsStop: scoped)
        defer { withExtendedLifetime(access) {} }
        do {
            let catalog = try await SelectedFolderCatalog.readRecentWorkspace(from: url, matching: record.folderFingerprint)
            return (access, catalog)
        } catch SelectedFolderCatalog.ScanError.selectionChanged {
            throw OpenError.changed
        } catch SelectedFolderCatalog.ScanError.accessDenied {
            throw OpenError.accessDenied
        }
    }
}
