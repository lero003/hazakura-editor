import Darwin
import Foundation

/// Replaces one explicitly selected original. The caller owns any security scope
/// and must protect the exact draft in recovery before invoking this writer.
package enum OriginalFileWriter {
    package enum Outcome: Sendable {
        case unchanged, conflict
        case saved(SelectedTextFile)
        // A location hint, not a claim that the displaced version is still present.
        case unverifiedAfterReplacement(retainedDirectory: URL)
    }

    /// Identifies the before and after history keys of a verified replacement, without granting file access.
    package struct HistoryTransition: Sendable {
        package let previous: SavedVersionHistory.DocumentKey
        package let current: SavedVersionHistory.DocumentKey

        fileprivate init(previous: SavedVersionHistory.DocumentKey, current: SavedVersionHistory.DocumentKey) {
            self.previous = previous
            self.current = current
        }
    }

    /// Only this writer can attach an outcome to the attempt it actually used.
    package struct Receipt: Sendable {
        package let attemptID: UUID
        package let outcome: Outcome
        package let historyTransition: HistoryTransition?

        fileprivate init(attemptID: UUID, outcome: Outcome, historyTransition: HistoryTransition?) {
            self.attemptID = attemptID
            self.outcome = outcome
            self.historyTransition = historyTransition
        }
    }

    package enum MetadataIssue: String, Sendable {
        case ownership, flags, links, clone, acl, attributes, changing, quarantine, permissions
    }

    package enum SaveError: Error, Equatable {
        case coordinationFailed, accessDenied, replacementFailed
        case unsupportedMetadata(MetadataIssue)
        /// `EACCES` or `EPERM` from opening the parent or creating the private stage there.
        case parentAccessDenied
        /// `EACCES` or `EPERM` from the selected leaf's initial `fstatat` or `openat`.
        case selectionAccessDenied
        /// The initial non-materializing lookup could not access local contents.
        /// This does not prove the cause was a cloud provider.
        case materializationUnavailable
    }

    private typealias Copy = SelectedTextCopyWriter
    private static let stageLeaf = "contents"

    @concurrent
    package static func save(_ attempt: ScratchTabs.OriginalSaveAttempt, at url: URL) async throws -> Receipt {
        try save(attempt, at: url, afterReplacement: {}, syncAfterReplacement: syncReplacementDirectory)
    }

    // Per-attempt test seam; production and tests share receipt construction.
    package static func save(
        _ attempt: ScratchTabs.OriginalSaveAttempt, at url: URL,
        afterReplacement: () throws -> Void, syncAfterReplacement: (Int32) throws -> Void
    ) throws -> Receipt {
        let outcome = try save(source: attempt.source, baseline: attempt.baseline, at: url,
                               beforeFinalCheck: {}, afterReplacement: afterReplacement,
                               syncAfterReplacement: syncAfterReplacement)
        let historyTransition: HistoryTransition?
        if case let .saved(file) = outcome,
           let previous = try? SavedVersionHistory.DocumentKey(exactFileURL: url, version: attempt.baseline.version),
           let current = try? SavedVersionHistory.DocumentKey(exactFileURL: url, version: file.version),
           previous != current {
            historyTransition = HistoryTransition(previous: previous, current: current)
        } else {
            historyTransition = nil
        }
        return Receipt(attemptID: attempt.id, outcome: outcome, historyTransition: historyTransition)
    }

    @concurrent
    static func save(source: String, baseline: SelectedTextFile, at url: URL) async throws -> Outcome {
        try save(source: source, baseline: baseline, at: url, beforeFinalCheck: {}, afterReplacement: {})
    }

    // Synchronous seams for testing the pre/post-commit outcomes with real files.
    static func save(
        source: String, baseline: SelectedTextFile, at url: URL,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void = syncReplacementDirectory
    ) throws -> Outcome {
        func attempt() throws -> Outcome {
            try coordinatedSave(source: source, baseline: baseline, at: url,
                                beforeFinalCheck: beforeFinalCheck, afterReplacement: afterReplacement,
                                syncAfterReplacement: syncAfterReplacement)
        }
        do { return try attempt() } catch is AttributeSnapshotChanged {
            // Only a pre-exchange failure escapes publish. Reopen and compare
            // the original baseline bytes again, without reusing a partial snapshot.
            do { return try attempt() } catch is AttributeSnapshotChanged { throw SaveError.unsupportedMetadata(.changing) }
        }
    }

    struct AttributeSnapshotChanged: Error {}

    private static func coordinatedSave(
        source: String, baseline: SelectedTextFile, at url: URL,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void
    ) throws -> Outcome {
        try Task.checkCancellation()
        let destination = try validatedDestination(url)
        let proposed = try Copy.encode(source, encoding: baseline.format.encoding)
        // Keep descriptors pinned through coordination, and close them even if policy restoration fails.
        var parent: Int32 = -1
        var original: Int32 = -1
        defer {
            if original >= 0 { _ = close(original) }
            if parent >= 0 { _ = close(parent) }
        }
        // Reject missing, redirected, remote and dataless selections before
        // asking Foundation to coordinate any access to the selected name.
        let observed: (parent: stat, original: SelectedTextFile.Version)? = try withNonMaterializingPreflight {
            parent = try Copy.openParent(destination.parentPath, classifyOpenFailure: initialParentAccessError)
            let parentInfo = try Copy.trustedParentInfo(parent, createsPrivateDirectory: true)
            if let selectedParent = baseline.selectedParentVersion {
                guard selectedParent.identifiesSameObject(as: .init(parentInfo)),
                      destination.leaf.utf8.elementsEqual(baseline.name.utf8) else { return nil }
            }
            guard parentInfo.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
            original = try openInitialOriginal(destination.leaf, in: parent)
            let opened = try info(original)
            var volume = statfs()
            guard fstatfs(original, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  volume.f_flags & UInt32(MNT_UNION | MNT_IGNORE_OWNERSHIP) == 0,
                  opened.st_dev == parentInfo.st_dev else { throw SaveError.accessDenied }
            guard opened.st_mode & S_IFMT == S_IFREG else { return nil }
            guard opened.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
            let version = SelectedTextFile.Version(opened)
            guard version.matchesContentVersion(of: baseline.version),
                  try matchesInitialOriginal(version, name: destination.leaf, in: parent) else { return nil }
            return (parentInfo, version)
        }
        guard let observed else { return .conflict }
        let parentInfo = observed.parent
        try Task.checkCancellation()
        var error: NSError?
        var result: Result<Outcome, any Error>?
        // This is a content update of the same document, even though it renames
        // a stage to publish it. .forReplacing signals deletion to presenters.
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &error) { coordinated in
            result = Result {
                guard let location = try? validatedDestination(coordinated),
                      location.parentPath.utf8.elementsEqual(destination.parentPath.utf8),
                      location.leaf.utf8.elementsEqual(destination.leaf.utf8),
                      try matchesParent(parentInfo, at: location.parentPath) else { return .conflict }
                return try replace(baseline, observedVersion: observed.original, with: proposed, at: coordinated, destination: location,
                                   parent: parent, parentInfo: parentInfo, original: original,
                                   beforeFinalCheck: beforeFinalCheck, afterReplacement: afterReplacement,
                                   syncAfterReplacement: syncAfterReplacement)
            }
        }
        guard let result else { throw SaveError.coordinationFailed }
        return try result.get()
    }

    /// Synchronous so the temporary thread policy never crosses an await or enters coordination.
    static func withNonMaterializingPreflight<Result>(_ body: () throws -> Result) throws -> Result {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let previous = getiopolicy_np(type, scope)
        guard previous >= 0 else { throw SaveError.accessDenied }
        if previous == IOPOL_MATERIALIZE_DATALESS_FILES_OFF { return try body() }
        guard setiopolicy_np(type, scope, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw SaveError.accessDenied
        }
        let result = Swift.Result(catching: body)
        guard setiopolicy_np(type, scope, previous) == 0 else { throw SaveError.accessDenied }
        return try result.get()
    }

    private static func validatedDestination(_ url: URL) throws -> Copy.Destination {
        if let authority = url.host(percentEncoded: true), !authority.isEmpty,
           url.host(percentEncoded: false)?.lowercased() != "localhost" { throw Copy.WriteError.invalidLocation }
        return try Copy.Destination(url)
    }

    private static func replace(
        _ baseline: SelectedTextFile, observedVersion: SelectedTextFile.Version, with proposed: Data, at url: URL, destination: Copy.Destination,
        parent: Int32, parentInfo: stat, original: Int32,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void
    ) throws -> Outcome {
        do {
            let before = try info(original)
            let versionBeforeRead = SelectedTextFile.Version(before)
            guard matches(versionBeforeRead, name: destination.leaf, in: parent),
                  versionBeforeRead.matchesContentVersion(of: observedVersion) else { return .conflict }
            guard versionBeforeRead == observedVersion else { throw AttributeSnapshotChanged() }
            let (bytes, version) = try read(original, before: before)
            guard version == observedVersion, bytes == baseline.originalBytes,
                  matches(version, name: destination.leaf, in: parent) else { return .conflict }
            guard proposed != bytes else { return .unchanged }
            try requireWritable(destination.leaf, in: parent)
            let metadata = try supportedAttributes(original, before, expectedLinks: before.st_nlink)
            guard before.st_dev == parentInfo.st_dev else { throw SaveError.accessDenied }
            return try publish(proposed, baseline: baseline, original: original, before: before, at: url,
                               destination: destination, parent: parent, parentInfo: parentInfo, attributes: metadata,
                               beforeFinalCheck: beforeFinalCheck, afterReplacement: afterReplacement,
                               syncAfterReplacement: syncAfterReplacement)
        } catch SelectedTextFile.ReadError.changedWhileReading {
            return .conflict
        }
    }

    private static func publish(
        _ proposed: Data, baseline: SelectedTextFile, original: Int32, before: stat,
        at url: URL, destination: Copy.Destination, parent: Int32, parentInfo: stat, attributes: SupportedAttributes,
        beforeFinalCheck: () throws -> Void, afterReplacement: () throws -> Void,
        syncAfterReplacement: (Int32) throws -> Void
    ) throws -> Outcome {
        let stageDirectory = ".hazakura-save-" + UUID().uuidString
        guard mkdirat(parent, stageDirectory, 0o700) == 0 else {
            throw isPermissionDenial(errno) ? SaveError.parentAccessDenied : SaveError.accessDenied
        }
        let directory = openat(parent, stageDirectory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { throw SaveError.accessDenied }
        defer { _ = close(directory) }
        let directoryInfo = try info(directory)
        var mayRemoveDirectory = true
        defer {
            if mayRemoveDirectory, identifies(directoryInfo, name: stageDirectory, in: parent) {
                _ = unlinkat(parent, stageDirectory, AT_REMOVEDIR)
            }
        }
        try requirePrivateDirectory(directory, directoryInfo, on: parentInfo.st_dev)
        // Let the filesystem carry protected origin attributes to a separate inode.
        // The ordinary staging path remains available on volumes without cloning.
        var cloned = false
        if attributes.provenance != nil || attributes.quarantine != nil || !attributes.extra.isEmpty {
            cloned = fclonefileat(original, directory, stageLeaf, UInt32(CLONE_NOFOLLOW_ANY)) == 0
            // A provider may deny cloning even when it permits creating a new file.
            if !cloned, errno == EEXIST { throw SaveError.unsupportedMetadata(.clone) }
        }
        let creation = cloned ? 0 : O_CREAT | O_EXCL
        let stage = openat(directory, stageLeaf, O_RDWR | creation | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard stage >= 0 else { throw SaveError.accessDenied }
        defer { _ = close(stage) }
        let created = try info(stage)
        var removableVersion: SelectedTextFile.Version?
        var exchanged = false
        defer {
            if !exchanged, identifies(created, name: stageLeaf, in: directory) {
                _ = unlinkat(directory, stageLeaf, 0)
            } else if let removableVersion, matches(removableVersion, name: stageLeaf, in: directory) {
                _ = unlinkat(directory, stageLeaf, 0)
                mayRemoveDirectory = true // rmdir only succeeds if still empty.
            }
        }
        let initialAttributes = try supportedAttributes(stage, created)
        // The sandbox stamps new documents. Keep its native stamp untouched. Pin the
        // original and the new inode's attributes independently through the exchange.
        guard initialAttributes.acl == nil else { throw SaveError.unsupportedMetadata(.acl) }
        guard attributes.extra.allSatisfy({ initialAttributes.extra[$0.key] == $0.value }),
              initialAttributes.finderTags == nil || initialAttributes.finderTags == attributes.finderTags,
              initialAttributes.finderLabelInfo == nil || initialAttributes.finderLabelInfo == attributes.finderLabelInfo else {
            throw SaveError.unsupportedMetadata(.attributes)
        }
        // Provenance is issued by the local OS. It is not a portable document property.
        guard canInheritQuarantine(from: attributes.quarantine, onNewFile: initialAttributes.quarantine) else {
            throw SaveError.unsupportedMetadata(.quarantine)
        }
        var replacementAttributes = attributes
        replacementAttributes.extra = initialAttributes.extra
        replacementAttributes.provenance = initialAttributes.provenance
        replacementAttributes.quarantine = initialAttributes.quarantine
        guard created.st_dev == before.st_dev, created.st_ino != before.st_ino,
              (cloned || created.st_mode & 0o777 == 0o600),
              identifies(directoryInfo, name: stageDirectory, in: parent),
              identifies(created, name: stageLeaf, in: directory) else { throw SaveError.accessDenied }
        if cloned, ftruncate(stage, 0) != 0 { throw SaveError.accessDenied }
        try Copy.writeAll(proposed, to: stage)
        if initialAttributes.finderTags == nil {
            try writeAttribute(attributes.finderTags, named: finderTagsName, to: stage)
        }
        if initialAttributes.finderLabelInfo == nil {
            try writeAttribute(attributes.finderLabelInfo, named: finderInfoName, to: stage)
        }
        try preservePlainMetadata(before, on: stage)
        try preserveACL(attributes.acl, from: original, on: stage)
        try Copy.sync(stage)
        try Copy.sync(directory)
        try Copy.sync(parent)
        let staged = try info(stage)
        let (stagedBytes, stagedVersion) = try read(stage, before: staged)
        guard stagedBytes == proposed, staged.st_uid == before.st_uid, staged.st_gid == before.st_gid,
              staged.st_mode == before.st_mode else { throw SaveError.accessDenied }
        guard try supportedAttributes(stage, staged) == replacementAttributes else { throw SaveError.unsupportedMetadata(.attributes) }
        try beforeFinalCheck()
        try requirePrivateDirectory(directory, try info(directory), on: parentInfo.st_dev)
        guard try matchesParent(parentInfo, at: destination.parentPath),
              identifies(directoryInfo, name: stageDirectory, in: parent),
              matches(stagedVersion, name: stageLeaf, in: directory) else { return .conflict }
        let latest = try info(original)
        let (latestBytes, latestVersion) = try read(original, before: latest)
        guard latestVersion.matchesContentVersion(of: baseline.version), latestBytes == baseline.originalBytes,
              matches(latestVersion, name: destination.leaf, in: parent) else { return .conflict }
        guard latestVersion == SelectedTextFile.Version(before),
              try supportedAttributes(original, latest, expectedLinks: before.st_nlink) == attributes else {
            throw AttributeSnapshotChanged()
        }
        guard try supportedAttributes(stage, try info(stage)) == replacementAttributes else { return .conflict }
        try requireWritable(destination.leaf, in: parent)
        guard matches(stagedVersion, name: stageLeaf, in: directory),
              matches(latestVersion, name: destination.leaf, in: parent) else { return .conflict }
        try Task.checkCancellation()
        // Both names must exist. This operation is atomic, but is not a
        // compare-and-swap on the version: a non-cooperating process can race it.
        guard renameatx_np(directory, stageLeaf, parent, destination.leaf,
                           UInt32(RENAME_SWAP | RENAME_NOFOLLOW_ANY)) == 0 else { throw SaveError.replacementFailed }
        exchanged = true
        mayRemoveDirectory = false

        // The exchange is already visible. Attempt both directory syncs on their
        // pinned descriptors before honoring any observation, sync, or cancellation failure.
        let observation = Result { try afterReplacement() }
        let directorySync = Result { try syncAfterReplacement(directory) }
        let parentSync = Result { try syncAfterReplacement(parent) }
        do {
            try observation.get()
            try directorySync.get()
            try parentSync.get()
            try Task.checkCancellation()
            let current = try info(stage)
            let displaced = try info(original)
            let (displacedBytes, displacedVersion) = try read(original, before: displaced)
            // Renaming may change ctime. Verify the displaced inode, full bytes,
            // and supported metadata instead of requiring the old ctime.
            guard displacedBytes == baseline.originalBytes, samePlainMetadata(displaced, latest),
                  sameTime(displaced.st_mtimespec, latest.st_mtimespec),
                  matches(displacedVersion, name: stageLeaf, in: directory),
                  SelectedTextFile.Version(current).identifiesSameObject(as: stagedVersion),
                  samePlainMetadata(current, staged), sameTime(current.st_mtimespec, staged.st_mtimespec) else {
                throw SaveError.replacementFailed
            }
            let displacedAttributes = try supportedAttributes(original, displaced, expectedLinks: displaced.st_nlink)
            var expectedDisplaced = attributes
            // Moving an unmarked inode into our sandbox-created directory can
            // stamp it with the same local quarantine flags at exchange time.
            if acceptsDisplacedStamp(original: attributes.quarantine, observed: displacedAttributes.quarantine,
                                     native: initialAttributes.quarantine) {
                expectedDisplaced.quarantine = displacedAttributes.quarantine
            }
            // The OS may add the staging inode's provenance when moving an
            // unmarked original into the private directory. Pin that exact value.
            if attributes.provenance == nil, displacedAttributes.provenance == initialAttributes.provenance {
                expectedDisplaced.provenance = displacedAttributes.provenance
            }
            guard displacedAttributes == expectedDisplaced,
                  try supportedAttributes(stage, current, expectedLinks: current.st_nlink) == replacementAttributes else { throw SaveError.unsupportedMetadata(.attributes) }
            guard lseek(stage, 0, SEEK_SET) == 0 else { throw SaveError.accessDenied }
            let legacy: SelectedTextFile.LegacyJapaneseEncoding?
            if case let .legacyJapanese(encoding) = baseline.format.encoding { legacy = encoding } else { legacy = nil }
            let saved = try SelectedTextFile.readPinned(stage, name: destination.leaf, before: current,
                                                        legacyEncoding: legacy,
                                                        selectedParentVersion: baseline.selectedParentVersion) { version in
                guard matches(version, name: destination.leaf, in: parent),
                      try matchesParent(parentInfo, at: destination.parentPath),
                      identifies(directoryInfo, name: stageDirectory, in: parent),
                      matches(displacedVersion, name: stageLeaf, in: directory) else { throw SaveError.replacementFailed }
            }
            guard saved.originalBytes == proposed, saved.format.encoding == baseline.format.encoding else {
                throw SaveError.replacementFailed
            }
            removableVersion = displacedVersion
            return .saved(saved)
        } catch {
            // Do not reverse a completed exchange or remove a potentially
            // different displaced file. Keep the caller's recovery intact.
            return .unverifiedAfterReplacement(retainedDirectory: url.deletingLastPathComponent()
                .appendingPathComponent(stageDirectory, isDirectory: true))
        }
    }

    private static func syncReplacementDirectory(_ fd: Int32) throws {
        guard Darwin.fsync(fd) == 0 else { throw SaveError.accessDenied }
    }

    static func initialParentAccessError(_ code: Int32) -> SaveError? {
        if code == EDEADLK { return .materializationUnavailable }
        return isPermissionDenial(code) ? .parentAccessDenied : nil
    }

    static func initialSelectionAccessError(_ code: Int32) -> SaveError? {
        if code == EDEADLK { return .materializationUnavailable }
        return isPermissionDenial(code) ? .selectionAccessDenied : nil
    }

    private static func isPermissionDenial(_ code: Int32) -> Bool {
        code == EACCES || code == EPERM
    }

    private static func openInitialOriginal(_ name: String, in directory: Int32) throws -> Int32 {
        var named = stat()
        guard fstatat(directory, name, &named, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw initialSelectionAccessError(errno) ?? SaveError.accessDenied
        }
        guard named.st_mode & S_IFMT == S_IFREG else { throw SaveError.accessDenied }
        guard named.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC)
        guard fd >= 0 else { throw initialSelectionAccessError(errno) ?? SaveError.accessDenied }
        return fd
    }

    private static func requireWritable(_ name: String, in parent: Int32) throws {
        guard faccessat(parent, name, W_OK, AT_EACCESS | AT_SYMLINK_NOFOLLOW) == 0 else { throw SaveError.accessDenied }
    }

    private static func info(_ fd: Int32) throws -> stat {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw SaveError.accessDenied }
        return value
    }

    private static func read(_ fd: Int32, before: stat) throws -> (Data, SelectedTextFile.Version) {
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw SaveError.accessDenied }
        return try SelectedFileBytes.readPinned(fd, before: before, byteLimit: SelectedTextFile.byteLimit)
    }

    private static func requirePrivateDirectory(_ fd: Int32, _ info: stat, on device: dev_t) throws {
        guard info.st_dev == device, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700, hasNoACL(fd) else { throw SaveError.accessDenied }
    }

    private static func hasNoACL(_ fd: Int32) -> Bool {
        (try? withExtendedACL(fd) { $0 == nil }) == true
    }

    private static let finderTagsName = "com.apple.metadata:_kMDItemUserTags"
    private static let finderInfoName = "com.apple.FinderInfo"
    private static let provenanceName = "com.apple.provenance"
    private static let quarantineName = "com.apple.quarantine"

    private struct SupportedAttributes: Equatable {
        // Additional document attributes are carried by the filesystem clone, never
        // installed by name. Compare their bytes before and after publication.
        var extra: [Data: Data] = [:]
        var acl: Data?
        var finderTags: Data?
        var finderLabelInfo: Data?
        var provenance: Data?
        var quarantine: Data?
    }

    /// Compare only values already present on the two files. An event-specific or
    /// unfamiliar record must match exactly. No security attribute is written here.
    static func canInheritQuarantine(from original: Data?, onNewFile replacement: Data?) -> Bool {
        if original == replacement { return true }
        // Nothing to inherit from an unmarked source. Keep whatever the OS
        // assigned, including a record format we do not recognize.
        guard let original else { return true }
        guard let replacement, let new = localDocumentStamp(replacement),
              let old = localDocumentStamp(original) else { return false }
        if old[0] == new[0] { return true }
        // These are the two native, event-free sandbox document stamps observed
        // on different installations. Neither attribute is written or removed.
        let sandboxFlags = [Data("0082".utf8), Data("0086".utf8)]
        return sandboxFlags.contains(Data(old[0])) && sandboxFlags.contains(Data(new[0]))
    }

    static func acceptsDisplacedStamp(original: Data?, observed: Data?, native: Data?) -> Bool {
        if original == nil, let observed, observed == native { return true }
        guard let native, let observed, localDocumentStamp(native) != nil else { return false }
        return canInheritQuarantine(from: native, onNewFile: observed)
            && canInheritQuarantine(from: original, onNewFile: observed)
    }

    private static func localDocumentStamp(_ value: Data) -> [Data.SubSequence]? {
        let fields = value.split(separator: 0x3B, omittingEmptySubsequences: false)
        func hex(_ field: Data.SubSequence, width: Int) -> Bool {
            field.count == width && field.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        // A local document has no download event. The OS records the saving
        // application and its clock, which may differ between Macs.
        guard fields.count == 4, hex(fields[0], width: 4), hex(fields[1], width: 8),
              !fields[2].isEmpty, fields[3].isEmpty else { return nil }
        return fields
    }

    private static func supportedAttributes(_ fd: Int32, _ info: stat, expectedLinks: nlink_t = 1) throws -> SupportedAttributes {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid() else { throw SaveError.unsupportedMetadata(.ownership) }
        guard expectedLinks > 0, info.st_nlink == expectedLinks else { throw SaveError.unsupportedMetadata(.links) }
        guard info.st_mode & 0o7000 == 0, info.st_flags & ~UInt32(UF_COMPRESSED | UF_TRACKED) == 0 else {
            throw SaveError.unsupportedMetadata(.flags)
        }
        // Compression is an on-disk representation, handled by normal reads/writes.
        var names = [UInt8](repeating: 0, count: 16 * 1024)
        var remainingBytes = 1024 * 1024
        let count = names.withUnsafeMutableBytes {
            flistxattr(fd, $0.baseAddress?.assumingMemoryBound(to: CChar.self), $0.count, 0)
        }
        var attributes = SupportedAttributes(acl: try aclSnapshot(fd))
        if count == 0 { return attributes }
        guard count > 0, count <= names.count, names[count - 1] == 0 else { throw SaveError.unsupportedMetadata(.attributes) }
        for name in names.prefix(count - 1).split(separator: 0, omittingEmptySubsequences: false) {
            if name.elementsEqual(finderTagsName.utf8), attributes.finderTags == nil {
                attributes.finderTags = try readAttribute(finderTagsName, from: fd, limit: 64 * 1024)
            } else if name.elementsEqual(finderInfoName.utf8), attributes.finderLabelInfo == nil {
                let bytes = try readAttribute(finderInfoName, from: fd, limit: 32)
                // Finder.h: FileInfo + ExtendedFileInfo. Allow only kColor (0x000e)
                // in the big-endian finderFlags field at bytes 8–9.
                guard bytes.count == 32 else { throw SaveError.unsupportedMetadata(.attributes) }
                if bytes[9] & 0x0e != 0, bytes.enumerated().allSatisfy({ index, byte in
                    index == 9 ? byte & 0xf1 == 0 : byte == 0
                }) {
                    attributes.finderLabelInfo = bytes
                } else {
                    // Never synthesize other Finder fields. Accept an exact filesystem clone.
                    attributes.extra[Data(name)] = bytes
                }
            } else if name.elementsEqual(provenanceName.utf8), attributes.provenance == nil {
                attributes.provenance = try readAttribute(provenanceName, from: fd, limit: 256)
            } else if name.elementsEqual(quarantineName.utf8), attributes.quarantine == nil {
                attributes.quarantine = try readAttribute(quarantineName, from: fd, limit: 4 * 1024)
            } else {
                guard let key = String(bytes: name, encoding: .utf8) else { throw SaveError.unsupportedMetadata(.attributes) }
                let bytes = try readAttribute(key, from: fd, limit: remainingBytes)
                attributes.extra[Data(name)] = bytes
                remainingBytes -= bytes.count
            }
        }
        return attributes
    }

    private static func withExtendedACL<T>(_ fd: Int32, _ use: (acl_t?) throws -> T) throws -> T {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else {
            guard errno == ENOENT || errno == ENOTSUP else { throw SaveError.unsupportedMetadata(.acl) }
            return try use(nil)
        }
        defer { _ = acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_valid(acl) == 0 else { throw SaveError.unsupportedMetadata(.acl) }
        var first: acl_entry_t?
        if acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &first) != 0 {
            guard errno == EINVAL else { throw SaveError.unsupportedMetadata(.acl) }
            return try use(nil)
        }
        return try use(acl)
    }

    private static func aclSnapshot(_ fd: Int32) throws -> Data? {
        try withExtendedACL(fd) { try $0.map(serializedACL) }
    }

    private static func serializedACL(_ acl: acl_t) throws -> Data {
        // A delete denial could prevent removing a staged or displaced inode.
        // Do not start the replacement or change an ACL to bypass that denial.
        var knownPermissions: acl_permset_mask_t = 0
        guard acl_maximal_permset_mask_np(&knownPermissions) == 0 else { throw SaveError.unsupportedMetadata(.acl) }
        var index = ACL_FIRST_ENTRY
        while true {
            var entry: acl_entry_t?
            if acl_get_entry(acl, index.rawValue, &entry) != 0 {
                guard errno == EINVAL else { throw SaveError.unsupportedMetadata(.acl) }
                break
            }
            var kind = ACL_UNDEFINED_TAG
            var permissions: acl_permset_mask_t = 0
            // Do not assume an unknown permission bit cannot grant or deny deletion.
            guard let entry, acl_get_tag_type(entry, &kind) == 0,
                  acl_get_permset_mask_np(entry, &permissions) == 0, permissions & ~knownPermissions == 0,
                  kind == ACL_EXTENDED_ALLOW || kind == ACL_EXTENDED_DENY else { throw SaveError.unsupportedMetadata(.acl) }
            if kind == ACL_EXTENDED_DENY, permissions & acl_permset_mask_t(ACL_DELETE.rawValue) != 0 {
                throw SaveError.unsupportedMetadata(.acl)
            }
            index = ACL_NEXT_ENTRY
        }

        // Compare the ordered entries and flags without principal-name lookups.
        let size = acl_size(acl)
        guard size > 0, size <= 8 * 1024 else { throw SaveError.unsupportedMetadata(.acl) }
        return try withUnsafeTemporaryAllocation(byteCount: size, alignment: MemoryLayout<UInt64>.alignment) { buffer in
            guard let base = buffer.baseAddress, acl_copy_ext(base, acl, size) == size else {
                throw SaveError.unsupportedMetadata(.acl)
            }
            return Data(bytes: base, count: size)
        }
    }

    private static func preserveACL(_ expected: Data?, from original: Int32, on stage: Int32) throws {
        guard let expected else { return }
        try withExtendedACL(original) { acl in
            guard let acl, try serializedACL(acl) == expected,
                  acl_set_fd_np(stage, acl, ACL_TYPE_EXTENDED) == 0 else { throw SaveError.unsupportedMetadata(.acl) }
        }
    }

    private static func readAttribute(_ name: String, from fd: Int32, limit: Int) throws -> Data {
        let size = fgetxattr(fd, name, nil, 0, 0, 0)
        if size < 0, errno == ENOATTR { throw AttributeSnapshotChanged() }
        guard size >= 0, size <= limit else { throw SaveError.unsupportedMetadata(.attributes) }
        var bytes = Data(count: size)
        let read = bytes.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, $0.count, 0, 0) }
        if read < 0 {
            if errno == ENOATTR || errno == ERANGE { throw AttributeSnapshotChanged() }
            throw SaveError.unsupportedMetadata(.attributes)
        }
        guard read == size else { throw AttributeSnapshotChanged() }
        return bytes
    }

    private static func writeAttribute(_ bytes: Data?, named name: String, to fd: Int32) throws {
        guard let bytes else { return }
        let result = bytes.withUnsafeBytes { fsetxattr(fd, name, $0.baseAddress, $0.count, 0, XATTR_CREATE) }
        guard result == 0 else { throw SaveError.unsupportedMetadata(.attributes) }
    }

    private static func preservePlainMetadata(_ original: stat, on stage: Int32) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = UInt32(ATTR_CMN_CRTIME)
        var birth = original.st_birthtimespec
        let initial = try info(stage)
        if initial.st_gid != original.st_gid {
            guard fchown(stage, uid_t.max, original.st_gid) == 0 else { throw SaveError.unsupportedMetadata(.permissions) }
        }
        // Some providers assign creation time themselves. It is not required to
        // publish verified text, unlike ownership and access permissions.
        if !sameTime(initial.st_birthtimespec, birth) {
            _ = fsetattrlist(stage, &attributes, &birth, MemoryLayout<timespec>.size, 0)
        }
        if initial.st_mode & 0o777 != original.st_mode & 0o777 {
            guard fchmod(stage, original.st_mode & 0o777) == 0 else { throw SaveError.unsupportedMetadata(.permissions) }
        }
    }

    private static func samePlainMetadata(_ lhs: stat, _ rhs: stat) -> Bool {
        lhs.st_uid == rhs.st_uid && lhs.st_gid == rhs.st_gid && lhs.st_mode == rhs.st_mode
            && sameTime(lhs.st_birthtimespec, rhs.st_birthtimespec)
    }

    private static func sameTime(_ lhs: timespec, _ rhs: timespec) -> Bool {
        lhs.tv_sec == rhs.tv_sec && lhs.tv_nsec == rhs.tv_nsec
    }

    private static func matchesParent(_ expected: stat, at path: String) throws -> Bool {
        let reopened = try Copy.openParent(path)
        defer { _ = close(reopened) }
        let current = try Copy.trustedParentInfo(reopened, createsPrivateDirectory: true)
        return SelectedTextFile.Version(current).identifiesSameObject(as: .init(expected))
    }

    private static func identifies(_ expected: stat, name: String, in parent: Int32) -> Bool {
        var current = stat()
        return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
            && current.st_dev == expected.st_dev && current.st_ino == expected.st_ino && current.st_gen == expected.st_gen
    }

    private static func matchesInitialOriginal(_ expected: SelectedTextFile.Version, name: String, in parent: Int32) throws -> Bool {
        var current = stat()
        guard fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0 else {
            // Opting out can make lookup fail even when the opened leaf was materialized.
            if errno == EDEADLK { throw SaveError.materializationUnavailable }
            return false
        }
        guard current.st_mode & S_IFMT == S_IFREG else { return false }
        guard current.st_flags & UInt32(SF_DATALESS) == 0 else { throw SaveError.materializationUnavailable }
        return SelectedTextFile.Version(current) == expected
    }

    private static func matches(_ expected: SelectedTextFile.Version, name: String, in parent: Int32) -> Bool {
        var current = stat()
        return fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
            && current.st_mode & S_IFMT == S_IFREG && SelectedTextFile.Version(current) == expected
    }
}
