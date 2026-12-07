import Foundation

/// One scratch window. The native editor owns the in-flight composition and undo history;
/// these documents retain the last committed text only.
public struct ScratchTabs {
    /// An in-memory comparison baseline; a scratch copy carries no original-file access.
    public struct CopyOrigin: Sendable {
        public let baseline: SelectedTextFile
        public var name: String { baseline.name }
        public var format: SelectedTextFile.Format { baseline.format }
    }

    fileprivate enum FileAssociation {
        case readOnly(SelectedTextFile)
        case editable(baseline: SelectedTextFile, savedRevision: UInt64)
    }

    public struct Tab: Identifiable {
        public fileprivate(set) var document: ScratchDocument
        public let number: Int
        fileprivate var file: FileAssociation?
        public fileprivate(set) var copyOrigin: CopyOrigin?
        package let isComparisonSnapshot: Bool
        let recoveryID: UUID?
        // Provenance only. The restored tab always owns a separate live recovery ID.
        fileprivate var restoredFrom: (id: UUID, revision: UInt64)? = nil
        public var id: UUID { document.id }
        public var isReadOnly: Bool { selectedFile != nil }

        /// Only the read-only projection, including a comparison snapshot.
        public var selectedFile: SelectedTextFile? {
            guard case let .readOnly(snapshot) = file else { return nil }
            return snapshot
        }

        /// The bytes and version observed on editable open or verified save, not a path or grant.
        package var originalSaveBaseline: SelectedTextFile? {
            guard case let .editable(baseline, _) = file else { return nil }
            return baseline
        }

        // Undo is a new edit, not an implicit save, even if the bytes match.
        var editedScratchRevision: UInt64? {
            guard !isReadOnly else { return nil }
            let savedRevision: UInt64
            if case let .editable(_, revision) = file { savedRevision = revision } else { savedRevision = 0 }
            return document.revision != savedRevision ? document.revision : nil
        }

        /// Presentation hint only; does not claim the bytes are saved anywhere.
        public var isDirty: Bool { editedScratchRevision != nil }

        var recoveryDraft: RecoveryDraft? {
            guard let recoveryID, let revision = editedScratchRevision else { return nil }
            return RecoveryDraft(id: recoveryID, revision: revision, source: document.source)
        }
    }

    /// A confirmed buffer revision captured before starting an asynchronous save.
    /// An attempt retains neither the selected URL nor the authority to use it.
    package struct OriginalSaveAttempt: Sendable {
        package let id = UUID()
        package let documentID: UUID
        package let baseline: SelectedTextFile
        package let draft: RecoveryDraft
        package var source: String { draft.source }
        let replacesLinkedName: Bool
        fileprivate init(documentID: UUID, baseline: SelectedTextFile, draft: RecoveryDraft, replacesLinkedName: Bool) {
            self.replacesLinkedName = replacesLinkedName
            self.documentID = documentID
            self.baseline = baseline
            self.draft = draft
        }
    }

    /// A snapshot for a save to a new file. Neither the snapshot nor its receipt grants file access.
    package struct FirstSaveAttempt: Sendable {
        package let id = UUID()
        package let documentID: UUID
        package let revision: UInt64
        package let source: String
        package let encoding: SelectedTextFile.Encoding
        package let draft: RecoveryDraft?
        package let restoredSnapshot: RecoveryDraft?
        package let priorOriginal: SelectedTextFile?
        fileprivate let recoveryID: UUID

        package func matchesBinding(of tab: Tab) -> Bool {
            guard tab.id == documentID, tab.recoveryID == recoveryID, !tab.isReadOnly else { return false }
            switch (priorOriginal, tab.originalSaveBaseline) {
            case (nil, nil): return true
            case let (expected?, current?):
                return current.version == expected.version && current.originalBytes == expected.originalBytes
            default: return false
            }
        }
    }

    public struct DiscardTicket: Equatable {
        fileprivate let id: UUID
        fileprivate let revision: UInt64
    }

    public enum CloseResult: Equatable {
        case unavailable
        case closed
        case confirm(DiscardTicket)
    }

    // A scratch tab retains an entire native editor, including its undo history.
    public static let limit = 8

    public private(set) var tabs: [Tab]
    public private(set) var selectedID: UUID?
    public private(set) var isComposing = false
    private var nextNumber = 2

    public init(source: String) {
        let tab = Tab(document: ScratchDocument(source: source), number: 1,
                      file: nil, copyOrigin: nil, isComparisonSnapshot: false, recoveryID: UUID())
        tabs = [tab]
        selectedID = tab.id
    }

    public var selectedTab: Tab? { tabs.first { $0.id == selectedID } }
    /// Presentation hint only: the live document differs from its verified save baseline.
    public var selectedTabIsDirty: Bool { selectedTab?.editedScratchRevision != nil }
    public var canCreateTab: Bool { !isComposing && tabs.count < Self.limit }
    public var recoveryDrafts: [RecoveryDraft] { tabs.compactMap(\.recoveryDraft) }

    /// Looks up the current recovery draft by document ID, not by its separate recovery ID.
    public func recoveryDraft(for id: UUID) -> RecoveryDraft? {
        tabs.first { $0.id == id }?.recoveryDraft
    }

    @discardableResult
    public mutating func newTab() -> UUID? {
        appendTab(ScratchDocument(source: ""))
    }

    @discardableResult
    public mutating func openReadOnly(_ file: SelectedTextFile) -> UUID? {
        appendTab(ScratchDocument(source: file.source), file: .readOnly(file))
    }

    /// An explicit editable open begins clean and does not replace an already open draft.
    /// The workspace separately owns access and must revalidate before any disk operation.
    @discardableResult
    package mutating func openEditable(_ file: SelectedTextFile) -> UUID? {
        guard !tabs.contains(where: { $0.originalSaveBaseline?.version.identifiesSameObject(as: file.version) == true }) else {
            return nil
        }
        return appendTab(ScratchDocument(source: file.source), file: .editable(baseline: file, savedRevision: 0))
    }

    /// Transfer the editable binding only after all checks pass, leaving the draft's
    /// document, recovery ID and edit revision intact under the same tab identity.
    package mutating func openLatestOriginal(_ latest: SelectedTextFile, preserving attempt: OriginalSaveAttempt) -> UUID? {
        guard canCreateTab, selectedID == attempt.documentID, let index = tabs.firstIndex(where: { $0.id == selectedID }),
              let baseline = tabs[index].originalSaveBaseline, baseline.version == attempt.baseline.version,
              baseline.originalBytes == attempt.baseline.originalBytes, tabs[index].recoveryDraft == attempt.draft,
              baseline.version.identifiesSameObject(as: latest.version), baseline.name.utf8.elementsEqual(latest.name.utf8),
              baseline.selectedParentVersion == latest.selectedParentVersion,
              baseline.version != latest.version || baseline.originalBytes != latest.originalBytes,
              !tabs.contains(where: { $0.id != attempt.documentID &&
                  $0.originalSaveBaseline?.version.identifiesSameObject(as: latest.version) == true }) else { return nil }
        tabs[index].file = nil
        tabs[index].copyOrigin = CopyOrigin(baseline: baseline)
        return appendTab(ScratchDocument(source: latest.source), file: .editable(baseline: latest, savedRevision: 0))
    }

    package func prepareFirstSave(for id: UUID, replacingBinding: Bool = false) -> FirstSaveAttempt? {
        guard !isComposing, let tab = tabs.first(where: { $0.id == id }), !tab.isReadOnly,
              let recoveryID = tab.recoveryID else { return nil }
        let priorOriginal = tab.originalSaveBaseline
        guard replacingBinding == (priorOriginal != nil) else { return nil }
        let source = tab.document.source
        // A body-leading U+FEFF needs a separate marker to survive reopening.
        let inheritedEncoding = priorOriginal?.format.encoding ?? tab.copyOrigin?.format.encoding ?? .utf8
        let encoding: SelectedTextFile.Encoding = inheritedEncoding == .utf8 && source.unicodeScalars.first?.value == 0xFEFF
            ? .utf8BOM : inheritedEncoding
        let restoredSnapshot = tab.restoredFrom.map { RecoveryDraft(id: $0.id, revision: $0.revision, source: source) }
        return FirstSaveAttempt(documentID: id, revision: tab.document.revision, source: source,
                                encoding: encoding, draft: tab.recoveryDraft, restoredSnapshot: restoredSnapshot,
                                priorOriginal: priorOriginal, recoveryID: recoveryID)
    }

    /// Bind the same editing tab to a verified new file, without recreating its editor or draft.
    @discardableResult
    package mutating func recordFirstSave(_ attempt: FirstSaveAttempt, receipt: SelectedTextCopyWriter.FirstSaveReceipt) -> Bool {
        guard receipt.attemptID == attempt.id, case let .saved(file) = receipt.outcome,
              let index = tabs.firstIndex(where: { $0.id == attempt.documentID }),
              attempt.matchesBinding(of: tabs[index]), attempt.revision <= tabs[index].document.revision,
              (attempt.revision < tabs[index].document.revision ||
               SourceEquality.matches(tabs[index].document.source, attempt.source)),
              file.format.encoding == attempt.encoding,
              SourceEquality.matches(file.source, attempt.source),
              !tabs.contains(where: { $0.originalSaveBaseline?.version.identifiesSameObject(as: file.version) == true }) else { return false }
        tabs[index].file = .editable(baseline: file, savedRevision: attempt.revision)
        tabs[index].restoredFrom = nil
        return true
    }

    package func prepareOriginalSave(for id: UUID, replacesLinkedName: Bool = false) -> OriginalSaveAttempt? {
        guard !isComposing, let tab = tabs.first(where: { $0.id == id }),
              let baseline = tab.originalSaveBaseline, let draft = tab.recoveryDraft else { return nil }
        return OriginalSaveAttempt(documentID: id, baseline: baseline, draft: draft, replacesLinkedName: replacesLinkedName)
    }

    /// The workspace must match the completion to its active write. Advance only
    /// the observed baseline and saved revision; never replace the live document.
    /// The persisted recovery record is deliberately not removed by this method.
    @discardableResult
    package mutating func recordOriginalSave(_ attempt: OriginalSaveAttempt, receipt: OriginalFileWriter.Receipt) -> Bool {
        guard receipt.attemptID == attempt.id else { return false }
        let verified: SelectedTextFile
        switch receipt.outcome {
        case .saved(let file): verified = file
        case .unchanged: verified = attempt.baseline
        case .conflict, .unverifiedAfterReplacement: return false
        }
        guard let index = tabs.firstIndex(where: { $0.id == attempt.documentID }),
              case let .editable(baseline, savedRevision) = tabs[index].file,
              tabs[index].recoveryID == attempt.draft.id,
              baseline.version == attempt.baseline.version, baseline.originalBytes == attempt.baseline.originalBytes,
              savedRevision < attempt.draft.revision, attempt.draft.revision <= tabs[index].document.revision,
              (attempt.draft.revision < tabs[index].document.revision ||
               SourceEquality.matches(tabs[index].document.source, attempt.source)),
              verified.format.encoding == baseline.format.encoding,
              SourceEquality.matches(verified.source, attempt.source) else { return false }
        tabs[index].file = .editable(baseline: verified, savedRevision: attempt.draft.revision)
        return true
    }

    /// Reinterprets the same observed file version without inheriting the old native editor state.
    package mutating func reopenReadOnly(_ file: SelectedTextFile, replacing id: UUID) -> Bool {
        guard !isComposing, selectedID == id, let index = tabs.firstIndex(where: { $0.id == id }),
              !tabs[index].isComparisonSnapshot, let old = tabs[index].selectedFile,
              old.version == file.version, old.originalBytes == file.originalBytes else { return false }
        let replacement = Tab(document: ScratchDocument(source: file.source), number: tabs[index].number,
                              file: .readOnly(file), copyOrigin: nil, isComparisonSnapshot: false, recoveryID: nil)
        tabs[index] = replacement
        selectedID = replacement.id
        return true
    }

    /// Opens already captured bytes, marked separately from the initial file tab.
    package mutating func openComparisonSnapshot(_ file: SelectedTextFile) -> UUID? {
        appendTab(ScratchDocument(source: file.source), file: .readOnly(file), isComparisonSnapshot: true)
    }

    /// Copies the selected read-only snapshot into a separate unsaved draft, even before any edit.
    @discardableResult
    public mutating func makeEditableCopyOfSelection() -> UUID? {
        guard let file = selectedTab?.selectedFile else { return nil }
        return appendTab(ScratchDocument(recoveredSource: file.source), copyOrigin: CopyOrigin(baseline: file))
    }

    /// Opens an independent unsaved copy. The stored candidate is not consumed, reused or modified.
    @discardableResult
    public mutating func restoreDraft(_ draft: RecoveryDraft) -> UUID? {
        guard draft.revision > 0, draft.source.utf8.count <= RecoveryDraft.sourceByteLimit else { return nil }
        return appendTab(ScratchDocument(recoveredSource: draft.source), restoredFrom: (draft.id, draft.revision))
    }

    private mutating func appendTab(_ document: ScratchDocument, file: FileAssociation? = nil,
                                    copyOrigin: CopyOrigin? = nil, isComparisonSnapshot: Bool = false,
                                    restoredFrom: (id: UUID, revision: UInt64)? = nil) -> UUID? {
        guard canCreateTab else { return nil }
        let recoveryID: UUID?
        if case .readOnly = file { recoveryID = nil } else { recoveryID = UUID() }
        let tab = Tab(document: document, number: nextNumber, file: file,
                      copyOrigin: copyOrigin, isComparisonSnapshot: isComparisonSnapshot, recoveryID: recoveryID,
                      restoredFrom: restoredFrom)
        nextNumber += 1
        tabs.append(tab)
        selectedID = tab.id
        return tab.id
    }

    @discardableResult
    public mutating func select(_ id: UUID) -> Bool {
        guard !isComposing, tabs.contains(where: { $0.id == id }) else { return false }
        selectedID = id
        return true
    }

    /// Move the selected tab by one position without changing its identity or the selected document.
    package mutating func moveSelected(by step: Int) {
        guard !isComposing, step == -1 || step == 1,
              let index = tabs.firstIndex(where: { $0.id == selectedID }),
              tabs.indices.contains(index + step) else { return }
        tabs.swapAt(index, index + step)
    }

    /// Moves a tab without selecting it or replacing its document or recovery association.
    package mutating func move(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        guard !isComposing, id != targetID,
              let source = tabs.firstIndex(where: { $0.id == id }),
              let target = tabs.firstIndex(where: { $0.id == targetID }) else { return }
        let insertion = target + (after ? 1 : 0) - (source < target ? 1 : 0)
        guard insertion != source else { return }
        let tab = tabs.remove(at: source)
        tabs.insert(tab, at: insertion)
    }

    /// Accepts only the final buffer from TextKit's committed-source callback, never marked text.
    /// AppKit can report that commit before its composition-end notification.
    @discardableResult
    public mutating func applyCommittedSource(_ source: String, to id: UUID) -> RecoveryDraft? {
        guard let index = tabs.firstIndex(where: { $0.id == id }), !tabs[index].isReadOnly else { return nil }
        let revision = tabs[index].document.revision
        tabs[index].document.replaceSource(source)
        guard revision != tabs[index].document.revision else { return nil }
        // Even a later Undo to identical bytes is no longer an untouched restoration.
        tabs[index].restoredFrom = nil
        return tabs[index].recoveryDraft
    }

    public mutating func setComposing(_ composing: Bool, in id: UUID) {
        guard let tab = selectedTab, tab.id == id, !tab.isReadOnly else { return }
        isComposing = composing
    }

    public mutating func requestCloseSelected() -> CloseResult {
        guard let selectedID else { return .unavailable }
        return requestClose(selectedID)
    }

    package mutating func requestClose(_ id: UUID) -> CloseResult {
        guard !isComposing, let index = tabs.firstIndex(where: { $0.id == id }) else { return .unavailable }
        let tab = tabs[index]
        if let revision = tab.editedScratchRevision {
            // The confirmation presents the manuscript whose unsaved changes are at stake.
            _ = select(id)
            return .confirm(DiscardTicket(id: tab.id, revision: revision))
        }
        remove(at: index)
        return .closed
    }

    public func draftForDiscard(_ ticket: DiscardTicket) -> RecoveryDraft? {
        guard !isComposing, let tab = selectedTab,
              tab.id == ticket.id, tab.editedScratchRevision == ticket.revision else { return nil }
        return tab.recoveryDraft
    }

    @discardableResult
    public mutating func discard(_ ticket: DiscardTicket) -> Bool {
        guard draftForDiscard(ticket) != nil else { return false }
        removeSelected()
        return true
    }

    /// The workspace must first verify the explicit rescue confirmation and preservation of the committed version.
    package mutating func closeAfterRescue(_ id: UUID) -> Bool {
        guard !isComposing, let index = tabs.firstIndex(where: { $0.id == id && !$0.isReadOnly }) else { return false }
        remove(at: index)
        return true
    }

    private mutating func removeSelected() {
        guard let index = tabs.firstIndex(where: { $0.id == selectedID }) else { return }
        remove(at: index)
    }

    private mutating func remove(at index: Int) {
        let removed = tabs.remove(at: index)
        if selectedID == removed.id {
            selectedID = tabs.isEmpty ? nil : tabs[min(index, tabs.count - 1)].id
        }
    }
}
