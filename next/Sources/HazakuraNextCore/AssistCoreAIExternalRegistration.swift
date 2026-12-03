import Darwin
import Foundation

/// A locally created, read-only bookmark for the fixed external payload. It
/// carries neither a verified model nor permission to skip checks at load time.
package struct AssistCoreAIExternalRegistration: Sendable {
    package enum Failure: Error, Equatable {
        case invalidBookmark, staleBookmark, selectionChanged, accessDenied, unsupportedPayload
    }

    struct Access {
        typealias CheckRoot = (SelectedTextFile.Version) throws -> Void
        let makeBookmark: (URL) throws -> (data: Data, selectedVersion: SelectedTextFile.Version)
        let resolveBookmark: (Data) throws -> (url: URL, isStale: Bool)
        let startAccess: (URL) -> Bool
        let stopAccess: (URL) -> Void
        let verifyPayload: (URL, CheckRoot) throws -> Bool

        static var platform: Self {
            Self(makeBookmark: { url in
                try AssistCoreAIAssetInventory.withoutMaterialization {
                    try createReadOnlyBookmark(for: url)
                }
            }, resolveBookmark: { bytes in
                var stale = false
                do {
                    let url = try URL(resolvingBookmarkData: bytes, options: [.withSecurityScope, .withoutMounting, .withoutUI],
                                      relativeTo: nil, bookmarkDataIsStale: &stale)
                    return (url, stale)
                } catch {
                    throw Failure.invalidBookmark
                }
            }, startAccess: { $0.startAccessingSecurityScopedResource() },
               stopAccess: { $0.stopAccessingSecurityScopedResource() },
               verifyPayload: { try AssistCoreAIManagedPayload.verifyFixedAssetSet(in: $0, checkObservedRoot: $1) })
        }

        private static func createReadOnlyBookmark(for url: URL) throws -> (Data, SelectedTextFile.Version) {
            try url.withUnsafeFileSystemRepresentation { path in
                guard let path else { throw Failure.accessDenied }
                var named = stat()
                guard fstatat(AT_FDCWD, path, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                      named.st_mode & S_IFMT == S_IFDIR, named.st_flags & UInt32(SF_DATALESS) == 0 else {
                    throw Failure.accessDenied
                }
                let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
                guard fd >= 0 else { throw Failure.accessDenied }
                defer { _ = Darwin.close(fd) }
                var opened = stat()
                var volume = statfs()
                guard fstat(fd, &opened) == 0, fstatfs(fd, &volume) == 0,
                      SelectedTextFile.Version(opened) == SelectedTextFile.Version(named),
                      opened.st_flags & UInt32(SF_DATALESS) == 0,
                      volume.f_flags & UInt32(MNT_LOCAL) != 0, volume.f_flags & UInt32(MNT_UNION) == 0 else {
                    throw Failure.accessDenied
                }
                let selectedVersion = SelectedTextFile.Version(opened)
                try Task.checkCancellation()
                let data: Data
                do {
                    data = try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                                includingResourceValuesForKeys: nil, relativeTo: nil)
                } catch {
                    throw Failure.accessDenied
                }
                try Task.checkCancellation()
                guard fstat(fd, &opened) == 0, fstatat(AT_FDCWD, path, &named, AT_SYMLINK_NOFOLLOW_ANY) == 0,
                      selectedVersion == SelectedTextFile.Version(opened),
                      selectedVersion == SelectedTextFile.Version(named),
                      named.st_flags & UInt32(SF_DATALESS) == 0 else { throw Failure.selectionChanged }
                return (data, selectedVersion)
            }
        }
    }

    static let maximumBookmarkBytes = 64 * 1024
    package let bookmark: Data

    /// Use only for bytes from this app's private registration store, not for
    /// bookmark data supplied by a document or a remote sender.
    package init(bookmark: Data) throws {
        guard (1...Self.maximumBookmarkBytes).contains(bookmark.count) else { throw Failure.invalidBookmark }
        self.bookmark = bookmark
    }

    /// The URL must come from the user's explicit folder selection.
    @concurrent
    package static func register(_ selectedFolder: URL) async throws -> Self {
        try register(selectedFolder, using: .platform)
    }

    @concurrent
    package func revalidate() async throws {
        try revalidate(using: .platform)
    }

    /// Uses only the pinned payload. `parent` must be an app-owned private staging
    /// directory, not a user selection. Source access ends before `use` starts;
    /// `use` borrows the private stage and must await any consumer it starts.
    @concurrent
    func withStagedPayload<Result: Sendable>(
        in parent: URL, use: @Sendable (URL) async throws -> Result
    ) async throws -> Result {
        let access = Access.platform
        return try await AssistCoreAIManagedPayload.withStagedExternalFiles(
            in: parent, beginSourceAccess: { try startResolvedFolder(using: access) },
            endSourceAccess: access.stopAccess, use: use
        )
    }

    @concurrent
    func withTransferStage<Result: Sendable>(
        in parent: URL, use: @Sendable (AssistCoreAIManagedPayload.TransferStage) async throws -> Result
    ) async throws -> Result {
        let access = Access.platform
        return try await AssistCoreAIManagedPayload.withExternalTransferStage(
            in: parent, beginSourceAccess: { try startResolvedFolder(using: access) },
            endSourceAccess: access.stopAccess, use: use
        )
    }

    func withStagedPayload<Result>(
        in parent: URL, using access: Access, pins: [AssistCoreAIManagedPayload.FilePin],
        use: (URL) async throws -> Result
    ) async throws -> Result {
        try await AssistCoreAIManagedPayload.withStagedExternalFiles(
            pins, in: parent, beginSourceAccess: { try startResolvedFolder(using: access) },
            endSourceAccess: access.stopAccess, use: use
        )
    }

    static func register(_ selectedFolder: URL, using access: Access) throws -> Self {
        try AssistCoreAIManagedPayload.validateRoot(selectedFolder)
        let created: (data: Data, selectedVersion: SelectedTextFile.Version)
        do {
            // The Powerbox may already have scoped this selection; balance only
            // access that we actually start on the original URL.
            let started = access.startAccess(selectedFolder)
            defer { if started { access.stopAccess(selectedFolder) } }
            try Task.checkCancellation()
            created = try access.makeBookmark(selectedFolder)
        }
        let registration = try Self(bookmark: created.data)
        try registration.revalidate(using: access, matchingSelection: (selectedFolder, created.selectedVersion))
        return registration
    }

    func revalidate(using access: Access) throws {
        try revalidate(using: access, matchingSelection: nil)
    }

    private func revalidate(
        using access: Access, matchingSelection selection: (url: URL, version: SelectedTextFile.Version)?
    ) throws {
        let root = try startResolvedFolder(using: access, matchingSelection: selection?.url)
        defer { access.stopAccess(root) }
        try Task.checkCancellation()
        let verified = try access.verifyPayload(root) { observedRoot in
            if let selection, selection.version != observedRoot { throw Failure.selectionChanged }
        }
        try Task.checkCancellation()
        guard verified else { throw Failure.unsupportedPayload }
    }

    /// The caller balances every successful start synchronously.
    private func startResolvedFolder(using access: Access, matchingSelection selection: URL? = nil) throws -> URL {
        try Task.checkCancellation()
        let resolved = try access.resolveBookmark(bookmark)
        guard !resolved.isStale else { throw Failure.staleBookmark }
        try AssistCoreAIManagedPayload.validateRoot(resolved.url)
        if let selection, !selection.path(percentEncoded: false).utf8.elementsEqual(
            resolved.url.path(percentEncoded: false).utf8
        ) { throw Failure.selectionChanged }
        try Task.checkCancellation()
        guard access.startAccess(resolved.url) else { throw Failure.accessDenied }
        return resolved.url
    }
}
