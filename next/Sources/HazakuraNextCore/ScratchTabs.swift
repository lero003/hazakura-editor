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
        case editable(SelectedTextFile)
    }

    public struct Tab: Identifiable {
        public fileprivate(set) var document: ScratchDocument
        public let number: Int
        fileprivate let file: FileAssociation?
        public let copyOrigin: CopyOrigin?
        package let isComparisonSnapshot: Bool
        let recoveryID: UUID?
        public var id: UUID { document.id }
        public var isReadOnly: Bool { selectedFile != nil }

        /// Only the read-only projection, including a comparison snapshot.
        public var selectedFile: SelectedTextFile? {
            guard case let .readOnly(snapshot) = file else { return nil }
            return snapshot
        }

        /// The bytes and version observed on editable open, not a path or permission to write.
        package var originalSaveBaseline: SelectedTextFile? {
            guard case let .editable(baseline) = file else { return nil }
            return baseline
        }

        // An unsaved tab remains edited even after undo returns to its starting text.
        var editedScratchRevision: UInt64? {
            let revision = document.revision
            return !isReadOnly && revision != 0 ? revision : nil
        }

        var recoveryDraft: RecoveryDraft? {
            guard let recoveryID, let revision = editedScratchRevision else { return nil }
            return RecoveryDraft(id: recoveryID, revision: revision, source: document.source)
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
        return appendTab(ScratchDocument(source: file.source), file: .editable(file))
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
        return appendTab(ScratchDocument(recoveredSource: draft.source))
    }

    private mutating func appendTab(_ document: ScratchDocument, file: FileAssociation? = nil,
                                    copyOrigin: CopyOrigin? = nil, isComparisonSnapshot: Bool = false) -> UUID? {
        guard canCreateTab else { return nil }
        let recoveryID: UUID?
        if case .readOnly = file { recoveryID = nil } else { recoveryID = UUID() }
        let tab = Tab(document: document, number: nextNumber, file: file,
                      copyOrigin: copyOrigin, isComparisonSnapshot: isComparisonSnapshot, recoveryID: recoveryID)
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

    /// Accepts only the final buffer from TextKit's committed-source callback, never marked text.
    /// AppKit can report that commit before its composition-end notification.
    @discardableResult
    public mutating func applyCommittedSource(_ source: String, to id: UUID) -> RecoveryDraft? {
        guard let index = tabs.firstIndex(where: { $0.id == id }), !tabs[index].isReadOnly else { return nil }
        let revision = tabs[index].document.revision
        tabs[index].document.replaceSource(source)
        guard revision != tabs[index].document.revision else { return nil }
        return tabs[index].recoveryDraft
    }

    public mutating func setComposing(_ composing: Bool, in id: UUID) {
        guard let tab = selectedTab, tab.id == id, !tab.isReadOnly else { return }
        isComposing = composing
    }

    public mutating func requestCloseSelected() -> CloseResult {
        guard !isComposing, let tab = selectedTab else { return .unavailable }
        if let revision = tab.editedScratchRevision {
            return .confirm(DiscardTicket(id: tab.id, revision: revision))
        }
        removeSelected()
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
