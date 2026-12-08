import Foundation
import HazakuraNextCore
import HazakuraNextEditor

/// A single workspace selected in this generation. Resolve its bookmark and validate the folder identity before reuse.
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
        func contains(_ file: URL) -> Bool {
            file.deletingLastPathComponent().pathComponents.starts(with: URL(filePath: path).pathComponents)
        }
        fileprivate let bookmark: Data
    }

    struct SavedTabs: Codable {
        struct Tab: Codable, Sendable {
            // Exact listed components; these bytes are never appended directly to a URL.
            struct Position: Codable, Sendable {
                let diskFingerprint: Data
                let editor: EditorResumePosition
            }

            struct LegacyVersion: Codable, Sendable {
                enum Encoding: String, Codable, Sendable {
                    case shiftJIS, eucJP

                    init(_ codec: SelectedTextFile.LegacyJapaneseEncoding) {
                        switch codec {
                        case .shiftJIS: self = .shiftJIS
                        case .eucJP: self = .eucJP
                        }
                    }

                    nonisolated var codec: SelectedTextFile.LegacyJapaneseEncoding {
                        switch self {
                        case .shiftJIS: .shiftJIS
                        case .eucJP: .eucJP
                        }
                    }
                }

                let encoding: Encoding
                let diskFingerprint: Data
            }

            let components: [Data]
            let fingerprint: Data
            let position: Position?
            let legacyVersion: LegacyVersion?
        }
        let rootFingerprint: Data
        let tabs: [Tab]
        let selectedIndex: Int?
    }

    private nonisolated static let bookmarkLimit = 64 * 1024
    private static let tabsLimit = ScratchTabs.limit * 4 * 1024
    private static let key = "recent-workspace-v1"
    private static let tabsKey = "recent-workspace-tabs-v1"
    private let defaults: UserDefaults
    private let domain: String
    let scope: Scope

    init?(suiteName: String, scope: Scope) {
        guard let defaults = UserDefaults(suiteName: suiteName) else { return nil }
        self.defaults = defaults
        self.domain = suiteName
        self.scope = scope
    }

    var restoresOnLaunch: Bool {
        defaults.object(forKey: "restore-workspace-on-launch") as? Bool ?? true
    }

    func setRestoresOnLaunch(_ value: Bool) {
        if value { defaults.removeObject(forKey: "restore-workspace-on-launch") }
        else { defaults.set(false, forKey: "restore-workspace-on-launch") }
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
        if record?.folderFingerprint != load()?.folderFingerprint {
            defaults.removeObject(forKey: Self.tabsKey)
        }
        if let record, let data = try? PropertyListEncoder().encode(record) {
            defaults.set(data, forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
    }

    func loadTabs(for record: Record) -> SavedTabs? {
        loadTabs(rootFingerprint: record.folderFingerprint)
    }

    func loadTabs(rootFingerprint: Data) -> SavedTabs? {
        guard let data = defaults.persistentDomain(forName: domain)?[Self.tabsKey] as? Data,
              data.count <= Self.tabsLimit,
              let saved = try? PropertyListDecoder().decode(SavedTabs.self, from: data),
              saved.rootFingerprint == rootFingerprint, saved.tabs.count <= ScratchTabs.limit,
              saved.selectedIndex.map(saved.tabs.indices.contains) != false,
              saved.tabs.allSatisfy({ tab in
                  tab.fingerprint.count == 32 && tab.legacyVersion.map({ $0.diskFingerprint.count == 32 }) != false &&
                      (1...WorkspaceSession.sidebarFolderDepthLimit + 1).contains(tab.components.count) &&
                      tab.components.allSatisfy(SelectedFolderCatalog.permitsListedName)
              }) else { return nil }
        return saved
    }

    func saveTabs(_ tabs: [SavedTabs.Tab], selectedIndex: Int?, rootFingerprint: Data) {
        guard rootFingerprint == load()?.folderFingerprint else { return }
        let saved = SavedTabs(rootFingerprint: rootFingerprint, tabs: tabs, selectedIndex: selectedIndex)
        guard let data = try? PropertyListEncoder().encode(saved), data.count <= Self.tabsLimit else { return }
        defaults.set(data, forKey: Self.tabsKey)
    }

    /// Store only relative metadata for a file already associated with an editable tab.
    static func savedTab(for file: SelectedTextFile, at url: URL, below rootPath: [String],
                         position: EditorResumePosition?) -> SavedTabs.Tab? {
        guard url.isFileURL else { return nil }
        let path = url.pathComponents
        guard path.count > rootPath.count, path.starts(with: rootPath),
              path.count - rootPath.count <= WorkspaceSession.sidebarFolderDepthLimit + 1 else { return nil }
        let components = path.dropFirst(rootPath.count).map { Data($0.utf8) }
        guard components.allSatisfy(SelectedFolderCatalog.permitsListedName) else { return nil }
        let legacyVersion: SavedTabs.Tab.LegacyVersion?
        if case let .legacyJapanese(encoding) = file.format.encoding {
            legacyVersion = .init(encoding: .init(encoding), diskFingerprint: file.workspacePositionFingerprint)
        } else {
            legacyVersion = nil
        }
        let savedPosition = position.map {
            SavedTabs.Tab.Position(diskFingerprint: legacyVersion?.diskFingerprint ?? file.workspacePositionFingerprint, editor: $0)
        }
        return SavedTabs.Tab(components: components, fingerprint: file.workspaceTabFingerprint,
                             position: savedPosition, legacyVersion: legacyVersion)
    }

    /// Walk only the listed components leading to one saved tab, never search below the root.
    @concurrent nonisolated static func readTab(_ tab: SavedTabs.Tab, from root: URL, in catalog: SelectedFolderCatalog) async throws
        -> (file: SelectedTextFile, url: URL, parent: URL, position: EditorResumePosition?) {
        var folder = root
        var listing = catalog
        for component in tab.components.dropLast() {
            guard let child = listing.subfolders.first(where: { $0.id == component }) else {
                throw SelectedFolderCatalog.ScanError.entryNotListed
            }
            listing = try await listing.readSubfolder(child.id, from: folder)
            folder.appendPathComponent(child.name, isDirectory: true)
        }
        guard let leaf = tab.components.last,
              let entry = listing.entries.first(where: { $0.id == leaf }), entry.matchesWorkspaceTab(tab.fingerprint) else {
            throw SelectedFolderCatalog.ScanError.selectionChanged
        }
        let file: SelectedTextFile
        if let legacy = tab.legacyVersion {
            file = try await listing.readEntry(leaf, from: folder, legacyEncoding: legacy.encoding.codec)
        } else {
            file = try await listing.readEntry(leaf, from: folder)
        }
        let diskFingerprint = (tab.legacyVersion != nil || tab.position != nil) ? file.workspacePositionFingerprint : nil
        // A prior explicit decoder choice applies only to the observed version, not to later contents.
        if let legacy = tab.legacyVersion, legacy.diskFingerprint != diskFingerprint {
            throw SelectedFolderCatalog.ScanError.selectionChanged
        }
        guard EditorSourceAdmission.rejection(for: file.source) == nil,
              let url = listing.originalURL(for: leaf, in: folder, reading: file) else {
            throw SelectedFolderCatalog.ScanError.selectionChanged
        }
        let position = tab.position.flatMap { saved in
            saved.diskFingerprint == diskFingerprint ? saved.editor : nil
        }
        return (file, url, folder, position)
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
