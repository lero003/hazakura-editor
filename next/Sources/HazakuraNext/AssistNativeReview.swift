import AppKit
import HazakuraNextCore
import HazakuraNextEditor

/// One native edit for a reviewed candidate, shared by the normal workspace and the isolated demo.
@MainActor
enum AssistNativeReview {
    /// Identifies the adoption context, not the inference backend.
    enum Origin: Equatable { case syntheticFixture, workspace }
    enum Confirmation: Equatable { case nativeCallback, reconciledFromEditor }
    enum ApplyError: Error, Equatable {
        case editorUnavailable, nativeRefused, commitNotConfirmed
        case exceedsEditorLimit(EditorSourceAdmission.Rejection)
    }

    /// Evidence of an observed edit, not a permission to replay it. The caller holds it in memory.
    struct Receipt {
        let reviewID: UUID
        let origin: Origin
        let documentID: UUID
        let appliedRevision: UInt64
        let confirmation: Confirmation
        let selection: NSRange
        let before: String
        let after: String
        let rows: [LineDiff.Row]
    }

    static func approve(reviewID: UUID, flow: AssistProposalFlow, session: WorkspaceSession, origin: Origin,
                        expectedEditor: NSTextView? = nil) throws -> Receipt {
        guard let review = flow.review, review.id == reviewID else { throw AssistProposalFlow.FlowError.inactive }
        defer { flow.discardReview(id: reviewID) }
        // The fixture must never reach a recovery store. A workspace must already have its own
        // normal recovery queue; the reviewed edit does not open or manage that store.
        let recoveryMatches = switch origin {
        case .syntheticFixture: session.recovery == nil
        case .workspace: session.recovery != nil
        }
        guard !session.recoveryUnavailable, recoveryMatches,
              let window = session.window, let tab = session.tabs.selectedTab,
              let editor = window.firstResponder as? NSTextView,
              expectedEditor == nil || editor === expectedEditor else { throw ApplyError.editorUnavailable }

        func sameEditingContext() -> Bool {
            session.window === window &&
                window.isKeyWindow && window.attachedSheet == nil && window.firstResponder === editor &&
                editor.window === window && !session.isBusy && session.canEditSource && !session.tabs.isComposing &&
                session.tabs.selectedID == tab.id && session.tabs.selectedTab?.isReadOnly == false
        }

        func confirmedEditorSource() -> String? {
            guard sameEditingContext(), let text = TextKitEditor.captureReviewedEdit(in: window, documentID: tab.id),
                  sameEditingContext() else { return nil }
            return text
        }

        guard let source = confirmedEditorSource() else { throw ApplyError.editorUnavailable }
        var receipt: Receipt?
        try flow.approve(reviewID: reviewID, tabs: session.tabs, editorSource: source) { edit in
            let protectsWorkspace = origin == .workspace
            if protectsWorkspace {
                guard session.beginAssistCommit(documentID: edit.documentID, editor: editor, sourceBeforeEdit: source) else {
                    throw ApplyError.editorUnavailable
                }
            }
            var confirmed = false
            var limitRejection: EditorSourceAdmission.Rejection?
            defer { if protectsWorkspace { session.finishAssistCommit(confirmed: confirmed) } }
            guard TextKitEditor.applyReviewedEdit(in: window, documentID: edit.documentID, expectedSource: source,
                                                 selection: edit.selection, replacement: edit.replacement,
                                                 resultingSource: edit.resultingSource,
                                                 onLimitExceeded: { limitRejection = $0 }, stillCurrent: {
                sameEditingContext() && session.tabs.selectedTab?.document.revision == edit.revision
            }) else {
                // On refusal, exact unchanged bytes are sufficient even if focus moved.
                if protectsWorkspace, let model = session.tabs.tabs.first(where: { $0.id == edit.documentID })?.document {
                    confirmed = !editor.hasMarkedText() && editor.string.utf8.elementsEqual(source.utf8) &&
                        model.revision == edit.revision && model.source.utf8.elementsEqual(source.utf8)
                }
                if let limitRejection { throw ApplyError.exceedsEditorLimit(limitRejection) }
                throw ApplyError.nativeRefused
            }

            guard let native = confirmedEditorSource(), native.utf8.elementsEqual(edit.resultingSource.utf8),
                  let model = session.tabs.selectedTab?.document else { throw ApplyError.commitNotConfirmed }
            let confirmation: Confirmation
            if model.revision == edit.revision, model.source.utf8.elementsEqual(source.utf8) {
                guard origin == .syntheticFixture else { throw ApplyError.commitNotConfirmed }
                // Only in the memory-only demo, reconcile an unchanged model with the verified
                // native buffer. Do not perform another replacement or Undo automatically.
                session.applyCommittedSource(native, to: edit.documentID)
                guard let checked = confirmedEditorSource(), checked.utf8.elementsEqual(native.utf8) else {
                    throw ApplyError.commitNotConfirmed
                }
                confirmation = .reconciledFromEditor
            } else {
                confirmation = .nativeCallback
            }

            guard let committed = session.tabs.selectedTab?.document,
                  committed.id == edit.documentID, committed.revision > edit.revision,
                  committed.revision - edit.revision == 1, committed.source.utf8.elementsEqual(native.utf8) else {
                throw ApplyError.commitNotConfirmed
            }
            confirmed = true
            receipt = Receipt(reviewID: review.id, origin: origin, documentID: committed.id,
                              appliedRevision: committed.revision, confirmation: confirmation,
                              selection: edit.selection, before: review.before, after: review.after, rows: review.rows)
        }
        guard let receipt else { throw ApplyError.commitNotConfirmed }
        if origin == .workspace { session.recordAppliedAssist(receipt) }
        return receipt
    }
}
