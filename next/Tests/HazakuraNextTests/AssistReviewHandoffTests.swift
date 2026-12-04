import AppKit
@testable import HazakuraNext
import HazakuraNextCore
@testable import HazakuraNextEditor
import Synchronization
import Testing

@MainActor
struct AssistReviewHandoffTests {
    @Test(.timeLimit(.minutes(1)))
    func workspaceSystemPreparationPublishesOnlyTheSelectedTextDiff() async throws {
        let requests = AsyncStream<AssistGenerationRequest>.makeStream()
        defer { requests.continuation.finish() }
        let candidate = "新しい文"
        let generation = AssistGenerationCoordinator(backend: { job in
            requests.continuation.yield(job)
            return .init(requestID: job.requestID, result: .success(candidate))
        })
        let checkpoints = CheckpointRecorder()
        let recovery = checkpoints.makeQueue()
        let fixture = try Fixture(recovery: recovery, assistSystemCoordinator: generation)
        defer { fixture.window.contentView = nil }

        #expect(throws: AssistReviewHandoff.HandoffError.editorUnavailable) {
            _ = try AssistReviewHandoff.begin(in: fixture.session)
        }
        let handoff = try AssistReviewHandoff.beginWorkspace(in: fixture.session)
        let instruction = "短く、自然な文に整えて"
        let deadline = ContinuousClock().now.advanced(by: .seconds(120))
        await #expect(throws: AssistReviewHandoff.HandoffError.inactive) {
            _ = try await handoff.prepare(using: generation, deadline: deadline)
        }
        let movedCursor = NSRange(location: 0, length: 0)
        fixture.editor.setSelectedRange(movedCursor)
        let review = try await handoff.prepareWorkspaceReview(instruction: instruction, deadline: deadline)
        requests.continuation.finish()
        var jobs = requests.stream.makeAsyncIterator()
        let received = await jobs.next()
        let job = try #require(received)
        #expect(job.backend == .systemDefault)
        #expect(job.operation == .rewrite)
        #expect(job.selectedSource.utf8.elementsEqual("古い文".utf8))
        #expect(job.instruction.utf8.elementsEqual(instruction.utf8))
        let extraJob = await jobs.next()
        #expect(extraJob == nil)
        #expect(review.before.utf8.elementsEqual(job.selectedSource.utf8))
        #expect(review.after.utf8.elementsEqual(candidate.utf8))
        #expect(review.rows.count == 2)
        #expect(review.rows.filter { $0.kind == .removed }.map(\.text) == ["古い文"])
        #expect(review.rows.filter { $0.kind == .added }.map(\.text) == [candidate])
        fixture.expectUnchanged()

        try handoff.present(review)
        fixture.expectUnchanged()
        #expect(fixture.editor.selectedRange() == movedCursor)
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func configuredCoreAIUsesThePinnedSelectionAndSameUndoableReview() async throws {
        let backend = AssistGenerationRequest.Backend.coreAI(.gemma4E4BProviderV2)
        let candidate = "新しい文"
        let instruction = "短く整えて"
        let backends = AssistGenerationBackends(system: { _ in
            Issue.record("Core AI must not fall back to System.")
            return nil
        }, coreAI: { job, _, _ in
            #expect(job.model == .gemma4E4BProviderV2)
            #expect(job.selectedSource.utf8.elementsEqual("古い文".utf8))
            #expect(job.instruction == instruction)
            return .init(requestID: job.requestID, result: .success(candidate))
        })
        let checkpoints = CheckpointRecorder()
        let recovery = checkpoints.makeQueue()
        let domain = "test.gemma." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let preferences = try #require(AppearancePreferenceStore(suiteName: domain))
        let fixture = try Fixture(recovery: recovery, appearanceStore: preferences,
                                  assistSystemCoordinator: AssistGenerationCoordinator(backends: backends))
        defer { fixture.window.contentView = nil }
        let controller = WorkspaceAssistController(session: fixture.session)
        #expect(!controller.canRequest(backend: backend))
        fixture.session.requestAppearanceSettings(opensAssist: true)
        let off = try #require(fixture.session.appearanceSettingsRequest)
        #expect(off.opensAssistSettings)
        var disabled = fixture.session.writingOptions
        disabled.localAssistEnabled = false
        disabled.coreAIEnabled = true
        try #require(fixture.session.confirmAppearanceSettings(off.id, choice: off.initialChoice,
                            readerTextSize: off.initialReaderTextSize, hiddenSidePanes: off.initialHiddenSidePanes, writing: disabled))
        #expect(!preferences.writingOptions().localAssistEnabled)
        #expect(!controller.canRequest && !controller.openPanel())
        fixture.session.requestAppearanceSettings()
        let settings = try #require(fixture.session.appearanceSettingsRequest)
        var writing = fixture.session.writingOptions
        writing.localAssistEnabled = true
        writing.coreAIEnabled = true
        #expect(fixture.session.confirmAppearanceSettings(settings.id, choice: settings.initialChoice,
                                                         readerTextSize: settings.initialReaderTextSize,
                                                         hiddenSidePanes: settings.initialHiddenSidePanes, writing: writing))
        #expect(preferences.writingOptions().coreAIEnabled)
        #expect(controller.canRequest(backend: backend))
        let handoff = try AssistReviewHandoff.beginWorkspace(in: fixture.session)
        let review = try await handoff.prepareWorkspaceReview(
            backend: backend, instruction: instruction, deadline: ContinuousClock().now.advanced(by: .seconds(120)))
        #expect(review.before == "古い文")
        #expect(review.after == candidate)
        fixture.expectUnchanged()
        #expect(await checkpoints.writes.isEmpty)
        let sheet = try fixture.attachSimulatedSheet(for: handoff, review: review)
        try #require(handoff.approve(reviewID: review.id, in: sheet))
        fixture.endSimulatedSheet()
        let committed = try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK)
        #expect(committed?.confirmation == .nativeCallback)
        let expected = "前\r\n" + candidate + "\n後ろ"
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes.map(\.source) == [expected])
        let undo = try #require(fixture.editor.undoManager)
        try #require(undo.canUndo)
        undo.undo()
        await recovery.waitForCurrentWorker()
        #expect(fixture.editor.string.utf8.elementsEqual(Fixture.source.utf8))
        #expect(await checkpoints.writes.map(\.source) == [expected, Fixture.source])
    }

    @Test(.timeLimit(.minutes(1)))
    func unconfiguredCoreAIRejectsTheRequestWithoutCallingSystem() async throws {
        let generation = AssistGenerationCoordinator(backend: { _ in
            Issue.record("An unavailable choice must not dispatch any generation.")
            return nil
        })
        let fixture = try Fixture(recovery: CheckpointRecorder().makeQueue(), assistSystemCoordinator: generation)
        defer { fixture.window.contentView = nil }
        let backend = AssistGenerationRequest.Backend.coreAI(.gemma4E4BProviderV2)
        #expect(!WorkspaceAssistController(session: fixture.session).canRequest(backend: backend))
        let handoff = try AssistReviewHandoff.beginWorkspace(in: fixture.session)
        await #expect(throws: AssistGenerationResponse.Failure.unavailable) {
            _ = try await handoff.prepareWorkspaceReview(backend: backend, instruction: "", deadline: ContinuousClock().now.advanced(by: .seconds(120)))
        }
        fixture.expectUnchanged()
    }

    @Test(.timeLimit(.minutes(1)))
    func workspaceSystemApprovalAfterSheetDetachmentCheckpointsOneUndoableEdit() async throws {
        let candidate = "書き直したか\u{3099}"
        let expected = "前\r\n" + candidate + "\n後ろ"
        let checkpoints = CheckpointRecorder()
        let recovery = checkpoints.makeQueue()
        let fixture = try Fixture(recovery: recovery, systemCandidate: candidate)
        defer { fixture.window.contentView = nil }
        let undo = try #require(fixture.editor.undoManager)
        let (handoff, review, sheet) = try await fixture.openSystemReview()
        fixture.expectUnchanged()
        #expect(!fixture.session.canShowAppliedAssistReview)
        try #require(handoff.approve(reviewID: review.id, in: sheet))
        try #require(fixture.window.attachedSheet === sheet)
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        fixture.expectUnchanged()
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes.isEmpty)

        fixture.endSimulatedSheet()
        try #require(fixture.window.attachedSheet == nil && fixture.window.firstResponder === fixture.editor)
        // Approval targets the pinned range, not the caret after returning to the editor.
        fixture.editor.setSelectedRange(NSRange(location: 0, length: 0))
        let committed = try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK)
        let receipt = try #require(committed)
        #expect(receipt.reviewID == review.id)
        #expect(receipt.origin == .workspace)
        #expect(receipt.confirmation == .nativeCallback)
        #expect(receipt.documentID == fixture.documentID)
        #expect(receipt.selection == Fixture.selection)
        #expect(receipt.appliedRevision == 1)
        try #require(fixture.session.canShowAppliedAssistReview)
        fixture.session.requestAppliedAssistReview()
        let record = try #require(fixture.session.appliedAssistReview)
        #expect(record.receipt.reviewID == review.id)
        #expect(record.receipt.before.utf8.elementsEqual("古い文".utf8))
        #expect(record.receipt.after.utf8.elementsEqual(candidate.utf8))
        #expect(!fixture.session.canShowAppliedAssistReview)
        #expect(!fixture.session.canSaveCopy)
        fixture.session.dismissAppliedAssistReview(UUID())
        #expect(fixture.session.appliedAssistReview?.id == record.id)
        fixture.session.dismissAppliedAssistReview(record.id)
        #expect(fixture.session.appliedAssistReview == nil)
        #expect(fixture.editor.string.utf8.elementsEqual(expected.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(expected.utf8) == true)
        #expect(fixture.session.tabs.selectedTab?.document.revision == 1)
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)

        let liveDraft = try #require(fixture.session.tabs.recoveryDraft(for: fixture.documentID))
        let applied = RecoveryDraft(id: liveDraft.id, revision: 1, source: expected)
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes == [applied])
        #expect(recovery.hasCheckpointed(applied))

        try #require(fixture.editor.undoManager === undo && undo.canUndo)
        undo.undo()
        #expect(fixture.editor.string.utf8.elementsEqual(Fixture.source.utf8))
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(Fixture.source.utf8) == true)
        #expect(fixture.session.tabs.selectedTab?.document.revision == 2)
        #expect(undo.canUndo == false)
        let restored = RecoveryDraft(id: liveDraft.id, revision: 2, source: Fixture.source)
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes == [applied, restored])
        #expect(recovery.hasCheckpointed(restored))

        // A historical receipt survives Undo, but is never shown from a different tab or window.
        fixture.session.requestAppliedAssistReview()
        let reopened = try #require(fixture.session.appliedAssistReview)
        #expect(reopened.receipt.reviewID == record.receipt.reviewID)
        #expect(reopened.id != record.id)
        fixture.session.dismissAppliedAssistReview(record.id)
        #expect(fixture.session.appliedAssistReview?.id == reopened.id)
        try #require(fixture.session.tabs.newTab() != nil)
        #expect(fixture.session.appliedAssistReview == nil)
        #expect(!fixture.session.canShowAppliedAssistReview)
        fixture.session.tabs.select(fixture.documentID)
        #expect(fixture.session.canShowAppliedAssistReview)
        fixture.session.window = nil
        fixture.session.window = fixture.window
        #expect(!fixture.session.canShowAppliedAssistReview)
    }

    enum NonAdoptingWorkspaceDismissal: CaseIterable, Sendable {
        case unapprovedOK, cancelledAfterApproval
    }

    @Test(.timeLimit(.minutes(1)), arguments: NonAdoptingWorkspaceDismissal.allCases)
    func workspaceSystemDismissalRequiresBothApprovalAndOK(_ dismissal: NonAdoptingWorkspaceDismissal) async throws {
        let checkpoints = CheckpointRecorder()
        let recovery = checkpoints.makeQueue()
        let fixture = try Fixture(recovery: recovery, systemCandidate: "新しい文")
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openSystemReview()
        let response: NSApplication.ModalResponse
        switch dismissal {
        case .unapprovedOK:
            response = .OK
        case .cancelledAfterApproval:
            try #require(handoff.approve(reviewID: review.id, in: sheet))
            response = .cancel
        }

        fixture.endSimulatedSheet()
        try #require(fixture.window.attachedSheet == nil && fixture.window.firstResponder === fixture.editor)
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: response) == nil)
        #expect(!fixture.session.canShowAppliedAssistReview)
        // A subsequent .OK cannot replay a consumed dismissal.
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        fixture.expectUnchanged()
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes.isEmpty)
    }

    @Test func workspaceCommandRequiresTheActiveEditableTextKitSelection() throws {
        let fixture = try Fixture(recovery: CheckpointRecorder().makeQueue(), systemCandidate: "新しい文")
        let host = fixture.window
        host.reportsVisible = true
        defer { host.contentView = nil }
        let controller = WorkspaceAssistController(session: fixture.session)
        try #require(controller.canRequest)

        let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        other.string = "別の入力欄"
        host.contentView?.addSubview(other)
        try #require(host.makeFirstResponder(other))
        other.setSelectedRange(NSRange(location: 0, length: 1))
        try #require(host.firstResponder === other && other.selectedRange().length == 1)
        #expect(!controller.canRequest)

        try #require(host.makeFirstResponder(fixture.editor))
        fixture.editor.setSelectedRange(Fixture.selection)
        #expect(controller.canRequest)
        fixture.editor.isEditable = false
        #expect(!controller.canRequest)
        fixture.expectUnchanged()
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func systemConcisePresetUsesFixedInstructionAndTheExistingReview(_ concise: Bool) async throws {
        let requests = AsyncStream<AssistGenerationRequest>.makeStream()
        let presentations = AsyncStream<Void>.makeStream()
        defer { requests.continuation.finish(); presentations.continuation.finish() }
        let candidate = "短い文"
        let generation = AssistGenerationCoordinator(backends: .init(system: { job in
            requests.continuation.yield(job)
            return .init(requestID: job.requestID, result: .success(candidate))
        }, coreAI: { _, _, _ in
            Issue.record("The System preset cannot call Core AI.")
            return nil
        }))
        let checkpoints = CheckpointRecorder()
        let recovery = checkpoints.makeQueue()
        let fixture = try Fixture(recovery: recovery, assistSystemCoordinator: generation)
        let host = fixture.window
        let controller = WorkspaceAssistController(session: fixture.session)
        defer { controller.abandon(); host.contentView = nil }
        host.reportsVisible = true
        host.onSimulatedSheetBegin = { presentations.continuation.yield(()) }
        try #require(controller.canRequest)
        if concise { controller.requestConciseSystemRewrite() } else { controller.request() }
        for await _ in presentations.stream { break }
        requests.continuation.finish()
        var received = requests.stream.makeAsyncIterator()
        let first = await received.next()
        let job = try #require(first)
        let extra = await received.next()
        #expect(extra == nil)
        #expect(job.backend == .systemDefault && job.operation == .rewrite)
        #expect(job.selectedSource.utf8.elementsEqual("古い文".utf8))
        #expect(job.instruction == (concise ? "意味・事実・語り口を保ち、重複や回りくどい表現を減らして短く整えてください。" : ""))
        fixture.expectUnchanged()
        #expect(await checkpoints.writes.isEmpty)

        let sheet = try #require(host.attachedSheet)
        let layout = try #require(sheet.contentView as? NSStackView)
        let row = try #require(layout.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
        let approve = try #require(row.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent.isEmpty })
        try sendButtonAction(approve)
        try #require(host.endSheetResponses == [.OK])
        fixture.endSimulatedSheet() // A normal AppKit dismissal restores the editor before the deferred callback.
        await drainControllerCompletion()
        let applied = "前\r\n" + candidate + "\n後ろ"
        #expect(fixture.editor.string.utf8.elementsEqual(applied.utf8))
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes.map(\.source) == [applied])
        let undo = try #require(fixture.editor.undoManager)
        try #require(undo.canUndo)
        undo.undo()
        await recovery.waitForCurrentWorker()
        #expect(fixture.editor.string.utf8.elementsEqual(Fixture.source.utf8))
        #expect(await checkpoints.writes.map(\.source) == [applied, Fixture.source])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [AssistGenerationRequest.Backend.systemDefault, .coreAI(.gemma4E4BProviderV2)], [false, true])
    func explicitInstructionSendsThePinnedSelectionOnlyToTheChosenBackend(_ backend: AssistGenerationRequest.Backend, panel: Bool) async throws {
        typealias Invocation = (backend: AssistGenerationRequest.Backend, operation: AssistGenerationRequest.Operation,
                                selectedSource: String, instruction: String)
        let jobs = Mutex<[Invocation]>([])
        let sheets = AsyncStream<Void>.makeStream()
        defer { sheets.continuation.finish() }
        let generation = AssistGenerationCoordinator(backends: .init(system: { job in
            #expect(job.backend == .systemDefault)
            jobs.withLock { $0.append((.systemDefault, job.operation, job.selectedSource, job.instruction)) }
            return .init(requestID: job.requestID, result: .success("新しい文"))
        }, coreAI: { job, _, _ in
            jobs.withLock { $0.append((.coreAI(job.model), job.operation, job.selectedSource, job.instruction)) }
            return .init(requestID: job.requestID, result: .success("新しい文"))
        }))
        let recorder = CheckpointRecorder()
        let recovery = recorder.makeQueue()
        let domain = "test.instructions." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let preferences = try #require(AppearancePreferenceStore(suiteName: domain))
        var options = WritingOptions()
        options.coreAIEnabled = true
        preferences.saveWritingOptions(options)
        let fixture = try Fixture(recovery: recovery, appearanceStore: preferences, assistSystemCoordinator: generation)
        let window = fixture.window
        window.reportsVisible = true
        let controller = WorkspaceAssistController(session: fixture.session)
        defer { controller.abandon(); window.contentView = nil }
        if panel {
            try #require(controller.openPanel())
        } else {
            controller.requestInstruction(backend: backend)
        }
        let sheet = try #require(window.attachedSheet)
        if panel {
            let views = descendants(of: try #require(sheet.contentView))
            let picker = try #require(views.compactMap { $0 as? NSPopUpButton }.first)
            #expect(picker.titleOfSelectedItem == "Gemma 4 E4B")
            picker.selectItem(at: backend == .systemDefault ? 0 : 1)
            #expect(views.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "古い文" })
            let preset = try #require(views.compactMap { $0 as? NSButton }.first { $0.title == "短くする" })
            try sendButtonAction(preset)
            #expect(try instructionControls(in: sheet).text.string == "短くする")
        }
        #expect(!generation.isBusy && !controller.canStop)
        #expect(window.endSheetResponses.isEmpty)
        try #require(sheet.defaultButtonCell == nil)
        let controls = try instructionControls(in: sheet)
        let instruction = "ことばを保つ e\u{0301}\n短くしてください。"
        controls.text.string = instruction
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: controls.text)
        // A selection move is not a new request target.
        fixture.editor.setSelectedRange(NSRange(location: 0, length: 0))
        window.onSimulatedSheetBegin = { sheets.continuation.yield(()) }
        try sendButtonAction(controls.generate)
        try #require(window.endSheetResponses == [.OK] && window.attachedSheet === sheet)
        #expect(!generation.isBusy && !controller.canStop)
        let noJobsBeforeDetachment = jobs.withLock { $0.isEmpty }
        #expect(noJobsBeforeDetachment)
        fixture.endSimulatedSheet()
        for await _ in sheets.stream { break }
        let reviewSheet = try #require(window.attachedSheet)
        #expect(reviewSheet !== sheet)
        let received = jobs.withLock { $0 }
        try #require(received.count == 1)
        let job = try #require(received.first)
        #expect(job.backend == backend && job.operation == .rewrite)
        #expect(job.selectedSource.utf8.elementsEqual("古い文".utf8))
        #expect(job.instruction.utf8.elementsEqual(instruction.utf8))
        fixture.expectUnchanged()
        await recovery.waitForCurrentWorker()
        #expect(await recorder.writes.isEmpty)
    }

    enum InstructionRefusal: CaseIterable, Sendable { case cancel, unapprovedOK, staleTab, stillAttached }

    @Test(.timeLimit(.minutes(1)), arguments: InstructionRefusal.allCases)
    func cancelledOrUnverifiedInstructionsCannotStartGeneration(_ refusal: InstructionRefusal) async throws {
        let generation = AssistGenerationCoordinator(backend: { _ in
            Issue.record("Only an approved and detached, live instruction may generate.")
            return nil
        })
        let recorder = CheckpointRecorder()
        let fixture = try Fixture(recovery: recorder.makeQueue(), assistSystemCoordinator: generation)
        let window = fixture.window
        window.reportsVisible = true
        let controller = WorkspaceAssistController(session: fixture.session)
        defer { controller.abandon(); window.contentView = nil }
        controller.requestInstruction()
        let sheet = try #require(window.attachedSheet)
        let controls = try instructionControls(in: sheet)
        controls.text.string = "口調を保って短く"
        NotificationCenter.default.post(name: NSText.didChangeNotification, object: controls.text)
        switch refusal {
        case .cancel:
            try sendButtonAction(controls.cancel)
        case .unapprovedOK:
            window.endSheet(sheet, returnCode: .OK)
            fixture.endSimulatedSheet()
        case .staleTab:
            fixture.session.tabs.newTab()
            try sendButtonAction(controls.generate)
            fixture.endSimulatedSheet()
        case .stillAttached:
            try sendButtonAction(controls.generate)
            await drainControllerCompletion()
            #expect(window.attachedSheet === sheet)
            #expect(!controls.generate.isEnabled && controls.cancel.isEnabled)
            try sendButtonAction(controls.cancel)
        }
        await drainControllerCompletion()
        #expect(window.attachedSheet == nil && !generation.isBusy && !controller.canStop)
        #expect(fixture.editor.string.utf8.elementsEqual(Fixture.source.utf8))
        #expect(await recorder.writes.isEmpty)
    }

    @Test func instructionInputRejectsUnconfirmedTextAndOverBudgetBytes() throws {
        var responses: [NSApplication.ModalResponse] = []
        let sheet = WorkspaceAssistInstructionSheet(language: .japanese) { responses.append($0) }
        #expect(!sheet.generateButton.isEnabled)
        sheet.textView.string = "   \n"
        #expect(!sheet.generateButton.isEnabled)
        let atLimit = String(repeating: "花", count: 682) + "ab"
        sheet.textView.string = atLimit + "c"
        #expect(!sheet.generateButton.isEnabled)
        #expect(sheet.textView.string.utf8.count == 2_049)
        sheet.textView.string = "短く"
        sheet.textView.setSelectedRange(NSRange(location: 2, length: 0))
        sheet.textView.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                                    replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(sheet.textView.hasMarkedText())
        #expect(!sheet.generateButton.isEnabled)
        try sendButtonAction(sheet.generateButton)
        try sendButtonAction(sheet.cancelButton)
        #expect(responses.isEmpty && sheet.textView.hasMarkedText())
        sheet.textView.unmarkText()
        sheet.textView.string = atLimit
        try #require(sheet.generateButton.isEnabled)
        try sendButtonAction(sheet.generateButton)
        #expect(responses == [.OK] && sheet.submittedInstruction == atLimit)
    }

    private func descendants(of view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants(of:)) }

    private func instructionControls(in sheet: NSWindow) throws -> (text: NSTextView, generate: NSButton, cancel: NSButton) {
        let views = descendants(of: try #require(sheet.contentView))
        let text = try #require(views.compactMap { $0 as? NSTextView }.first)
        let buttons = views.compactMap { $0 as? NSButton }
        let cancel = try #require(buttons.first { $0.keyEquivalent == "\u{1B}" })
        let generate = try #require(buttons.first { $0.accessibilityIdentifier() == "assist-instruction-generate" })
        return (text, generate, cancel)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func workspaceControllerRetainsCloseWhenCompletionLeavesSheetAttached(_ detachesLater: Bool) async throws {
        let checkpoints = CheckpointRecorder()
        let recovery = checkpoints.makeQueue()
        let fixture = try Fixture(recovery: recovery, systemCandidate: "新しい文")
        let host = fixture.window
        let controller = WorkspaceAssistController(session: fixture.session)
        defer {
            controller.abandon()
            host.contentView = nil
        }
        let presentations = AsyncStream<Void>.makeStream()
        host.reportsVisible = true
        host.defersCancelDetachment = detachesLater
        host.onSimulatedSheetBegin = { presentations.continuation.yield(()) }
        defer { presentations.continuation.finish() }

        try #require(controller.canRequest)
        controller.request()
        for await _ in presentations.stream { break }
        let sheet = try #require(host.attachedSheet)
        let layout = try #require(sheet.contentView as? NSStackView)
        let buttonRow = try #require(layout.arrangedSubviews.compactMap { $0 as? NSStackView }.first)
        let buttons = buttonRow.arrangedSubviews.compactMap { $0 as? NSButton }
        let close = try #require(buttons.first { $0.keyEquivalent == "\u{1B}" })
        let approve = try #require(buttons.first { $0 !== close })
        try #require(approve.isEnabled && !approve.isHidden)

        #expect(!controller.canPresentAppliedReview)
        try sendButtonAction(approve)
        #expect(!controller.canPresentAppliedReview)
        await drainControllerCompletion()
        #expect(host.endSheetResponses == [.OK])
        try #require(host.attachedSheet === sheet)
        #expect(controller.canRequest == false)
        #expect(approve.isHidden && !approve.isEnabled)
        try #require(close.isEnabled && !close.isHidden)
        fixture.expectUnchanged()

        try sendButtonAction(close)
        await drainControllerCompletion()
        #expect(host.endSheetResponses == [.OK, .cancel])
        if detachesLater {
            try #require(host.attachedSheet === sheet)
            #expect(!controller.canRequest)
            fixture.endSimulatedSheet() // No second callback; AppKit now reports the sheet detached.
        }
        #expect(host.attachedSheet == nil)
        #expect(controller.canRequest)
        if controller.canRequest {
            controller.request()
            #expect(controller.canStop)
            controller.stop()
        }
        fixture.expectUnchanged()
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func workspaceMenuDefersRecordedReviewUntilApprovalCompletes(useCoreAI: Bool) async throws {
        let backends = AssistGenerationBackends(system: { job in
            #expect(!useCoreAI)
            return .init(requestID: job.requestID, result: .success("新しい文"))
        }, coreAI: { job, _, _ in
            #expect(useCoreAI)
            return .init(requestID: job.requestID, result: .success("新しい文"))
        })
        let domain = "test.gemma.menu." + UUID().uuidString
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        let preferences = try #require(AppearancePreferenceStore(suiteName: domain))
        var options = WritingOptions()
        options.coreAIEnabled = useCoreAI
        preferences.saveWritingOptions(options)
        let delegate = ScratchApplicationDelegate(source: Fixture.source, recovery: CheckpointRecorder().makeQueue(),
                                                  appearanceStore: preferences, assistSystemCoordinator: AssistGenerationCoordinator(backends: backends))
        let fixture = try Fixture(delegate: delegate)
        let host = fixture.window
        let presentations = AsyncStream<Void>.makeStream()
        defer {
            presentations.continuation.finish()
            host.onSimulatedSheetBegin = nil
            host.contentView = nil
        }
        host.reportsVisible = true
        host.onSimulatedSheetBegin = { presentations.continuation.yield(()) }
        let edit = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
        let title = useCoreAI ? "選択範囲を Core AI で整える（Gemma 4 E4B v2）" : "選択範囲を System で整える"
        let request = try #require(edit.item(withTitle: title))
        let action = try #require(request.action)
        let appliedDiff = try #require(edit.item(withTitle: "直近の採用差分…"))
        try #require(delegate.validateMenuItem(request))
        fixture.editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(!delegate.validateMenuItem(request))
        _ = delegate.perform(action, with: request)
        #expect(fixture.session.assistSystemNotice == nil)
        fixture.editor.setSelectedRange(Fixture.selection)
        host.reportsKey = false
        #expect(!delegate.validateMenuItem(request))
        _ = delegate.perform(action, with: request)
        #expect(fixture.session.assistSystemNotice == nil)
        host.reportsKey = true
        try #require(delegate.validateMenuItem(request))
        _ = delegate.perform(action, with: request)
        for await _ in presentations.stream { break }
        let sheet = try #require(host.attachedSheet)
        let layout = try #require(sheet.contentView as? NSStackView)
        let buttons = layout.arrangedSubviews.compactMap { $0 as? NSStackView }.flatMap(\.arrangedSubviews)
        let approve = try #require(buttons.compactMap { $0 as? NSButton }.first { $0.title == "選択範囲に反映" })
        try sendButtonAction(approve)
        fixture.endSimulatedSheet()
        try #require(host.attachedSheet == nil)
        #expect(!delegate.validateMenuItem(appliedDiff))
        fixture.expectUnchanged()

        await drainControllerCompletion()
        #expect(delegate.validateMenuItem(appliedDiff))
        #expect(fixture.session.canShowAppliedAssistReview)
        #expect(fixture.session.tabs.selectedTab?.document.revision == 1)
    }

    private func sendButtonAction(_ button: NSButton) throws {
        let action = try #require(button.action)
        let target = try #require(button.target as? NSObject)
        _ = target.perform(action, with: button)
    }

    private func drainControllerCompletion() async {
        // The controller defers its native completion to the main queue; enqueue behind it.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    enum MissingWorkspaceRequirement: CaseIterable, Sendable {
        case recovery, availableRecovery, systemCoordinator
    }

    @Test(arguments: MissingWorkspaceRequirement.allCases)
    func workspaceBeginRequiresAvailableRecoveryAndInjectedSystemCoordinator(
        _ missing: MissingWorkspaceRequirement
    ) throws {
        let checkpoints = CheckpointRecorder()
        let fixture = try Fixture(
            recovery: missing == .recovery ? nil : checkpoints.makeQueue(),
            recoveryUnavailable: missing == .availableRecovery,
            assistSystemCoordinator: missing == .systemCoordinator ? nil : AssistGenerationCoordinator(backend: { _ in
                Issue.record("Workspace begin must not invoke generation.")
                return nil
            })
        )
        defer { fixture.window.contentView = nil }

        #expect(throws: AssistReviewHandoff.HandoffError.editorUnavailable) {
            _ = try AssistReviewHandoff.beginWorkspace(in: fixture.session)
        }
        fixture.expectUnchanged()
    }

    @Test(.timeLimit(.minutes(1)))
    func demoHandoffCannotPrepareSystemReview() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        #expect(throws: AssistReviewHandoff.HandoffError.editorUnavailable) {
            _ = try AssistReviewHandoff.beginWorkspace(in: fixture.session)
        }
        let demo = try AssistReviewHandoff.begin(in: fixture.session)

        await #expect(throws: AssistReviewHandoff.HandoffError.inactive) {
            _ = try await demo.prepareWorkspaceReview(instruction: "短く整えて",
                                                  deadline: ContinuousClock().now.advanced(by: .seconds(120)))
        }
        fixture.expectUnchanged()
    }

    @Test(.timeLimit(.minutes(1)))
    func workspaceTargetInvalidationStopsWaitingAndIgnoresLateSystemResponse() async throws {
        let backend = GatedBackend()
        defer { backend.close() }
        let generation = AssistGenerationCoordinator(backend: { await backend.generate($0) })
        let checkpoints = CheckpointRecorder()
        let recovery = checkpoints.makeQueue()
        let fixture = try Fixture(recovery: recovery, assistSystemCoordinator: generation)
        defer { fixture.window.contentView = nil }
        fixture.session.newTab()
        let otherID = try #require(fixture.session.tabs.selectedID)
        try #require(otherID != fixture.documentID)
        fixture.session.selectTab(fixture.documentID)

        let handoff = try AssistReviewHandoff.beginWorkspace(in: fixture.session)
        let deadline = ContinuousClock().now.advanced(by: .seconds(120))
        let pending = launchPreparation {
            try await handoff.prepareWorkspaceReview(instruction: "短く整えて", deadline: deadline)
        }
        defer { pending.task.cancel() }
        let requestID = try await next(from: backend.started.stream)
        #expect(generation.isBusy)

        fixture.session.selectTab(otherID)
        try #require(fixture.session.tabs.selectedID == otherID)
        fixture.session.selectTab(fixture.documentID)
        try #require(fixture.session.tabs.selectedID == fixture.documentID)
        try #require(fixture.window.firstResponder === fixture.editor)
        let stopped = try await next(from: pending.result)
        #expect(throws: AssistReviewHandoff.HandoffError.inactive) { try stopped.get() }
        let cancelledID = try await next(from: backend.cancelled.stream)
        #expect(cancelledID == requestID)
        #expect(generation.isBusy)
        fixture.expectUnchanged()

        backend.release()
        await generation.waitForCurrentExecutionToEnd()
        #expect(generation.isBusy == false)
        await #expect(throws: AssistReviewHandoff.HandoffError.inactive) {
            _ = try await handoff.prepareWorkspaceReview(instruction: "別案に整えて", deadline: deadline)
        }
        #expect(backend.received == [requestID])
        fixture.expectUnchanged()
        await recovery.waitForCurrentWorker()
        #expect(await checkpoints.writes.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func workspaceRechecksFocusOnTheTurnThatStartsGeneration() async throws {
        let generation = AssistGenerationCoordinator(backend: { _ in
            Issue.record("The request reached the backend after focus was lost.")
            return nil
        })
        let recovery = CheckpointRecorder().makeQueue()
        let fixture = try Fixture(recovery: recovery, assistSystemCoordinator: generation)
        defer { fixture.window.contentView = nil }
        let handoff = try AssistReviewHandoff.beginWorkspace(in: fixture.session)
        let deadline = ContinuousClock().now.advanced(by: .seconds(120))
        // Run through the outer prepare until it hands off to its scheduled worker.
        let pending = Task.immediate { @MainActor in
            try await handoff.prepareWorkspaceReview(instruction: "", deadline: deadline)
        }
        defer { pending.cancel() }
        try #require(fixture.window.makeFirstResponder(nil))

        await #expect(throws: AssistReviewHandoff.HandoffError.editorUnavailable) {
            _ = try await pending.value
        }
        #expect(!generation.isBusy)
        fixture.expectUnchanged()
    }

    enum StopReason: Sendable { case tabRoundTrip, windowRoundTrip, callerCancellation }

    @Test(.timeLimit(.minutes(1)), arguments: [StopReason.tabRoundTrip, .windowRoundTrip, .callerCancellation])
    func stoppingTheReviewDoesNotReleaseRunningBackend(_ reason: StopReason) async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        fixture.session.newTab()
        let otherID = try #require(fixture.session.tabs.selectedID)
        try #require(otherID != fixture.documentID)
        fixture.session.selectTab(fixture.documentID)
        try #require(fixture.session.tabs.selectedID == fixture.documentID)

        let backend = GatedBackend()
        let coordinator = AssistGenerationCoordinator(backend: { await backend.generate($0) })
        // The watchdog must fire before the generation deadline if stop signaling regresses.
        let deadline = ContinuousClock().now.advanced(by: .seconds(120))
        let handoff = try AssistReviewHandoff.begin(in: fixture.session)
        let pending = launchPreparation { try await handoff.prepare(using: coordinator, deadline: deadline) }
        defer {
            pending.task.cancel()
            backend.close()
        }

        let firstID = try await next(from: backend.started.stream)
        #expect(coordinator.isBusy)
        await #expect(throws: AssistReviewHandoff.HandoffError.inactive) {
            _ = try await handoff.prepare(using: coordinator, deadline: deadline)
        }
        switch reason {
        case .tabRoundTrip:
            fixture.session.selectTab(otherID)
            try #require(fixture.session.tabs.selectedID == otherID)
            fixture.session.selectTab(fixture.documentID)
        case .windowRoundTrip:
            fixture.session.window = nil
            fixture.session.window = fixture.window
        case .callerCancellation:
            pending.task.cancel()
        }
        try #require(fixture.session.tabs.selectedID == fixture.documentID)
        try #require(fixture.window.firstResponder === fixture.editor)
        try #require(fixture.editor.window === fixture.window)

        // Both events must occur before releasing the worker.
        let stopped = try await next(from: pending.result)
        switch reason {
        case .tabRoundTrip, .windowRoundTrip:
            #expect(throws: AssistReviewHandoff.HandoffError.inactive) { try stopped.get() }
        case .callerCancellation:
            #expect(throws: CancellationError.self) { try stopped.get() }
        }
        let cancelledID = try await next(from: backend.cancelled.stream)
        #expect(cancelledID == firstID)
        #expect(coordinator.isBusy)
        fixture.expectUnchanged()

        let drained = AsyncStream<Void>.makeStream()
        let observer = Task {
            await coordinator.waitForCurrentExecutionToEnd()
            drained.continuation.yield(())
            drained.continuation.finish()
        }
        defer { observer.cancel() }
        backend.release()
        _ = try await next(from: drained.stream)
        #expect(coordinator.isBusy == false)
        fixture.expectUnchanged()

        let retry = try AssistReviewHandoff.begin(in: fixture.session)
        let restarted = launchPreparation { try await retry.prepare(using: coordinator, deadline: deadline) }
        defer { restarted.task.cancel() }
        let prepared = try await next(from: restarted.result).get()
        #expect(prepared.before == "古い文")
        #expect(prepared.after == "再試行の候補")
        #expect(backend.received.count == 2)
        #expect(backend.received.last != firstID)
        await #expect(throws: AssistReviewHandoff.HandoffError.inactive) {
            _ = try await retry.prepare(using: coordinator, deadline: deadline)
        }
        #expect(backend.received.count == 2)
        try retry.present(prepared)
        fixture.expectUnchanged()
    }

    @Test func explicitApprovalAppliesOnlyAfterTheSameSheetEnds() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openReview()
        #expect(review.before.utf8.elementsEqual("古い文".utf8))
        #expect(handoff.approve(reviewID: review.id, in: sheet))
        #expect(fixture.editor.string == Fixture.source)
        #expect(fixture.session.tabs.recoveryDrafts.isEmpty)

        #expect(fixture.window.firstResponder !== fixture.editor)
        fixture.endSimulatedSheet()
        try #require(fixture.window.firstResponder === fixture.editor)
        fixture.editor.setSelectedRange(NSRange(location: 0, length: 0))
        let undo = try #require(fixture.editor.undoManager)
        let applied = try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK)
        let receipt = try #require(applied)
        #expect(receipt.reviewID == review.id)
        #expect(receipt.selection == Fixture.selection)
        #expect(receipt.documentID == fixture.documentID)
        #expect(fixture.editor.string.utf8.elementsEqual("前\r\n新しい文\n後ろ".utf8))
        #expect(fixture.session.tabs.selectedTab?.document.revision == 1)
        #expect(fixture.session.tabs.selectedTab?.document.source.utf8.elementsEqual(fixture.editor.string.utf8) == true)
        #expect(fixture.editor.undoManager === undo)
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        undo.undo()
        #expect(fixture.editor.string.utf8.elementsEqual(Fixture.source.utf8))
        #expect(!undo.canUndo)
    }

    @Test(arguments: [false, true])
    func positiveDismissalIsNotConsentAndCancellationOverridesConsent(approved: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openReview()
        if approved { #expect(handoff.approve(reviewID: review.id, in: sheet)) }
        fixture.endSimulatedSheet()
        let response: NSApplication.ModalResponse = approved ? .cancel : .OK
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: response) == nil)
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        #expect(!handoff.approve(reviewID: review.id, in: sheet))
        fixture.expectUnchanged()
    }

    @Test func aDifferentSheetOrReviewCannotAuthorizeOrConsumeThePendingDecision() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openReview()
        let wrongSheet = fixture.makeSheet()
        let wrongID = UUID()
        #expect(!handoff.approve(reviewID: wrongID, in: sheet))
        #expect(!handoff.approve(reviewID: review.id, in: wrongSheet))
        #expect(handoff.approve(reviewID: review.id, in: sheet))
        #expect(!handoff.approve(reviewID: review.id, in: sheet))
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: wrongSheet, response: .OK) == nil)
        #expect(try handoff.sheetDidEnd(reviewID: wrongID, sheet: sheet, response: .OK) == nil)
        fixture.expectUnchanged()
        fixture.endSimulatedSheet()
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) != nil)
    }

    @Test func earlyResponsesCannotConsumeOrApplyAnAttachedReview() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openReview()
        #expect(handoff.approve(reviewID: review.id, in: sheet))
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .cancel) == nil)
        fixture.expectUnchanged()
        fixture.endSimulatedSheet()
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) != nil)
    }

    @Test func explicitCancellationWhileAttachedRevokesTheApproval() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openReview()
        #expect(handoff.approve(reviewID: review.id, in: sheet))
        handoff.cancel()
        #expect(!handoff.approve(reviewID: review.id, in: sheet))
        fixture.endSimulatedSheet()
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        fixture.expectUnchanged()
    }

    @Test func preparedReviewCannotPublishAfterSwitchingTabsAndBack() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        fixture.session.newTab()
        let otherID = try #require(fixture.session.tabs.selectedID)
        try #require(otherID != fixture.documentID)
        fixture.session.selectTab(fixture.documentID)
        try #require(fixture.session.tabs.selectedID == fixture.documentID)

        let handoff = try AssistReviewHandoff.begin(in: fixture.session)
        let review = try await Fixture.prepare(handoff, candidate: "新しい文")
        fixture.session.selectTab(otherID)
        try #require(fixture.session.tabs.selectedID == otherID)
        fixture.session.selectTab(fixture.documentID)
        try #require(fixture.session.tabs.selectedID == fixture.documentID)
        try #require(fixture.window.firstResponder === fixture.editor)
        try #require(fixture.editor.window === fixture.window)
        #expect(throws: AssistReviewHandoff.HandoffError.inactive) { try handoff.present(review) }
        fixture.expectUnchanged()
    }

    @Test func preparedReviewCannotPublishAfterDetachingAndReattachingItsWindow() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let handoff = try AssistReviewHandoff.begin(in: fixture.session)
        let review = try await Fixture.prepare(handoff, candidate: "新しい文")
        fixture.session.window = nil
        fixture.session.window = fixture.window
        try #require(fixture.window.firstResponder === fixture.editor)
        try #require(fixture.editor.window === fixture.window)
        #expect(throws: AssistReviewHandoff.HandoffError.inactive) { try handoff.present(review) }
        fixture.expectUnchanged()
    }

    @Test func successfulNewBeginSupersedesTheOldReviewAndSurvivesItsCancellation() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let oldHandoff = try AssistReviewHandoff.begin(in: fixture.session)
        let oldReview = try await Fixture.prepare(oldHandoff, candidate: "古い候補")
        let newHandoff = try AssistReviewHandoff.begin(in: fixture.session)

        #expect(throws: AssistReviewHandoff.HandoffError.inactive) { try oldHandoff.present(oldReview) }
        oldHandoff.cancel()
        let newReview = try await Fixture.prepare(newHandoff, candidate: "新しい候補")
        try newHandoff.present(newReview)

        // The old cancellation must not unregister the new review from target observation.
        fixture.session.window = nil
        fixture.session.window = fixture.window
        let sheet = fixture.makeSheet()
        fixture.window.simulatedSheet = sheet
        defer { fixture.window.simulatedSheet = nil }
        #expect(!newHandoff.bindSheet(sheet, reviewID: newReview.id))
        fixture.expectUnchanged()
    }

    @Test func compositionWhileTheSheetIsAttachedRevokesApprovalEvenAfterItEnds() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openReview()
        try #require(handoff.approve(reviewID: review.id, in: sheet))

        fixture.session.tabs.setComposing(true, in: fixture.documentID)
        try #require(fixture.session.tabs.isComposing)
        fixture.session.tabs.setComposing(false, in: fixture.documentID)
        try #require(fixture.session.tabs.isComposing == false)
        try #require(fixture.window.attachedSheet === sheet)
        fixture.endSimulatedSheet()
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        fixture.expectUnchanged()
    }

    @Test(arguments: ["noKey", "noFocus", "busy", "composition", "otherWindow", "staleVersion", "sameIDNewEditor"])
    func approvalFailsClosedWhenTheEditorIsNotIntactAtDismissal(change: String) async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let (handoff, review, sheet) = try await fixture.openReview()
        #expect(handoff.approve(reviewID: review.id, in: sheet))
        fixture.endSimulatedSheet()
        let otherWindow = DismissalWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        switch change {
        case "noKey": fixture.window.reportsKey = false
        case "noFocus": try #require(fixture.window.makeFirstResponder(nil))
        case "busy": fixture.session.requestOpen()
        case "composition": fixture.session.tabs.setComposing(true, in: fixture.documentID)
        case "otherWindow": fixture.session.window = otherWindow
        case "staleVersion":
            fixture.session.applyCommittedSource("異なる版", to: fixture.documentID)
            fixture.session.applyCommittedSource(Fixture.source, to: fixture.documentID)
        default:
            let replacement = TextKitEditor.makeScrollView(initialText: Fixture.source, documentID: fixture.documentID,
                                                           coordinator: nil)
            let replacementEditor = try #require(replacement.documentView as? NSTextView)
            fixture.window.contentView = replacement
            try #require(fixture.window.makeFirstResponder(replacementEditor))
            #expect(TextKitEditor.captureReviewedEdit(in: fixture.window, documentID: fixture.documentID) == Fixture.source)
        }
        switch change {
        case "composition", "otherWindow", "staleVersion":
            #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
        default:
            #expect(throws: AssistReviewHandoff.HandoffError.editorUnavailable) {
                _ = try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK)
            }
        }
        #expect(fixture.editor.string.utf8.elementsEqual(Fixture.source.utf8))
        #expect(try handoff.sheetDidEnd(reviewID: review.id, sheet: sheet, response: .OK) == nil)
    }

    @Test func cancelledPresentationReleasesThePendingReview() async throws {
        let fixture = try Fixture()
        defer { fixture.window.contentView = nil }
        let handoff = try AssistReviewHandoff.begin(in: fixture.session)
        let review = try await Fixture.prepare(handoff, candidate: "新しい文")
        let presentation = Task { @MainActor in try handoff.present(review) }
        presentation.cancel()
        await #expect(throws: CancellationError.self) { try await presentation.value }
        await #expect(throws: AssistReviewHandoff.HandoffError.inactive) {
            _ = try await Fixture.prepare(handoff, candidate: "別の案")
        }
        fixture.expectUnchanged()
    }

    // Stream waits observe the watchdog even if a production task fails to finish.
    private func next<Value: Sendable>(from stream: AsyncStream<Value>) async throws -> Value {
        var iterator = stream.makeAsyncIterator()
        let value = await iterator.next()
        return try #require(value)
    }

    private func launchPreparation(
        _ prepare: @escaping @MainActor () async throws -> AssistProposalFlow.Review
    ) -> (task: Task<Void, Never>, result: AsyncStream<Result<AssistProposalFlow.Review, any Error>>) {
        let result = AsyncStream<Result<AssistProposalFlow.Review, any Error>>.makeStream()
        let task = Task {
            defer { result.continuation.finish() }
            do {
                let review = try await prepare()
                result.continuation.yield(.success(review))
            } catch {
                result.continuation.yield(.failure(error))
            }
        }
        return (task, result.stream)
    }

    @MainActor
    private final class GatedBackend {
        let started = AsyncStream<UUID>.makeStream()
        let cancelled = AsyncStream<UUID>.makeStream()
        private(set) var received: [UUID] = []
        private var waiter: CheckedContinuation<Void, Never>?
        private var released = false

        func generate(_ request: AssistGenerationRequest) async -> AssistGenerationResponse? {
            let id = request.requestID
            received.append(id)
            if received.count == 1 {
                let cancellation = cancelled.continuation
                // A cancellation signal does not resume the gate; this worker returns late success.
                await withTaskCancellationHandler {
                    await withCheckedContinuation { continuation in
                        if released {
                            continuation.resume()
                        } else {
                            waiter = continuation
                            started.continuation.yield(id)
                        }
                    }
                } onCancel: {
                    cancellation.yield(id)
                }
                return .init(requestID: id, result: .success("失効した候補"))
            }
            return .init(requestID: id, result: .success("再試行の候補"))
        }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }

        func close() {
            release()
            started.continuation.finish()
            cancelled.continuation.finish()
        }
    }

    private actor CheckpointRecorder {
        private(set) var writes: [RecoveryDraft] = []

        @MainActor func makeQueue() -> RecoveryCheckpointQueue {
            RecoveryCheckpointQueue(backend: .init(
                checkpoint: { await self.record($0) }, candidates: { [] }, discardConfirmed: { _ in }
            ))
        }

        private func record(_ draft: RecoveryDraft) { writes.append(draft) }
    }

    @MainActor
    private struct Fixture {
        static let source = "前\r\n古い文\n後ろ"
        static let selection = NSRange(location: "前\r\n".utf16.count, length: "古い文".utf16.count)
        let session: WorkspaceSession
        let window: DismissalWindow
        let documentID: UUID
        let editor: NSTextView
        private let coordinator: TextKitEditor.Coordinator

        init(recovery: RecoveryCheckpointQueue? = nil, recoveryUnavailable: Bool = false,
             appearanceStore: AppearancePreferenceStore? = nil, assistSystemCoordinator: AssistGenerationCoordinator? = nil,
             delegate: ScratchApplicationDelegate? = nil) throws {
            let window = DismissalWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                                         styleMask: [.titled], backing: .buffered, defer: true)
            let session: WorkspaceSession
            if let delegate {
                _ = delegate.prepareWindow(makeWindow: { window })
                session = try #require(delegate.session)
                window.contentViewController = nil
            } else {
                session = WorkspaceSession(source: Self.source, recovery: recovery, recoveryUnavailable: recoveryUnavailable,
                                           appearanceStore: appearanceStore, assistSystemCoordinator: assistSystemCoordinator)
                session.window = window
            }
            let id = try #require(session.tabs.selectedID)
            let coordinator = TextKitEditor(initialText: Self.source, documentID: id,
                                            canEdit: { session.canEditSource },
                                            onCompositionChange: { session.tabs.setComposing($0, in: id) }) { source in
                session.applyCommittedSource(source, to: id)
            }.makeCoordinator()
            let scroll = TextKitEditor.makeScrollView(initialText: Self.source, documentID: id, coordinator: coordinator)
            let editor = try #require(scroll.documentView as? NSTextView)
            window.contentView = scroll
            try #require(window.makeFirstResponder(editor))
            editor.setSelectedRange(Self.selection)
            self.session = session
            self.window = window
            documentID = id
            self.editor = editor
            self.coordinator = coordinator
        }

        init(recovery: RecoveryCheckpointQueue, systemCandidate: String) throws {
            let coordinator = AssistGenerationCoordinator(backend: {
                .init(requestID: $0.requestID, result: .success(systemCandidate))
            })
            try self.init(recovery: recovery, assistSystemCoordinator: coordinator)
        }

        func makeSheet() -> NSWindow {
            NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        }

        static func prepare(_ handoff: AssistReviewHandoff, candidate: String) async throws -> AssistProposalFlow.Review {
            // These tests exercise the sheet and target lifecycle, not the generation deadline.
            // Keep the clock still even if a busy runner delays the synthetic response.
            let now = ContinuousClock().now
            let timer = AsyncStream<Void>.makeStream()
            defer { timer.continuation.finish() }
            let coordinator = AssistGenerationCoordinator(
                backend: { .init(requestID: $0.requestID, result: .success(candidate)) },
                now: { now },
                sleepUntil: { _ in
                    var iterator = timer.stream.makeAsyncIterator()
                    _ = await iterator.next()
                    throw CancellationError()
                }
            )
            return try await handoff.prepare(using: coordinator, deadline: now.advanced(by: .seconds(1)))
        }

        func openReview() async throws -> (AssistReviewHandoff, AssistProposalFlow.Review, NSWindow) {
            let handoff = try AssistReviewHandoff.begin(in: session)
            let review = try await Self.prepare(handoff, candidate: "新しい文")
            let sheet = try attachSimulatedSheet(for: handoff, review: review)
            return (handoff, review, sheet)
        }

        func openSystemReview() async throws -> (AssistReviewHandoff, AssistProposalFlow.Review, NSWindow) {
            let handoff = try AssistReviewHandoff.beginWorkspace(in: session)
            let review = try await handoff.prepareWorkspaceReview(
                instruction: "短く整えて", deadline: ContinuousClock().now.advanced(by: .seconds(120))
            )
            let sheet = try attachSimulatedSheet(for: handoff, review: review)
            return (handoff, review, sheet)
        }

        func attachSimulatedSheet(for handoff: AssistReviewHandoff, review: AssistProposalFlow.Review) throws -> NSWindow {
            try handoff.present(review)
            let sheet = makeSheet()
            window.simulatedSheet = sheet
            window.reportsKey = false
            try #require(window.makeFirstResponder(nil))
            try #require(handoff.bindSheet(sheet, reviewID: review.id))
            return sheet
        }

        func endSimulatedSheet() {
            window.simulatedSheet = nil
            window.reportsKey = true
            #expect(window.makeFirstResponder(editor))
        }

        func expectUnchanged(sourceLocation: SourceLocation = #_sourceLocation) {
            #expect(editor.string.utf8.elementsEqual(Self.source.utf8), sourceLocation: sourceLocation)
            #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(Self.source.utf8) == true,
                    sourceLocation: sourceLocation)
            #expect(session.tabs.selectedTab?.document.revision == 0, sourceLocation: sourceLocation)
            #expect(session.tabs.recoveryDrafts.isEmpty, sourceLocation: sourceLocation)
            #expect(editor.undoManager?.canUndo == false, sourceLocation: sourceLocation)
        }
    }

    private final class DismissalWindow: NSWindow {
        var reportsKey = true
        var reportsVisible = false
        var simulatedSheet: NSWindow?
        var onSimulatedSheetBegin: (() -> Void)?
        var defersCancelDetachment = false
        private(set) var endSheetResponses: [NSApplication.ModalResponse] = []
        private var simulatedCompletion: ((NSApplication.ModalResponse) -> Void)?
        override var isKeyWindow: Bool { reportsKey }
        override var isVisible: Bool { reportsVisible }
        override var attachedSheet: NSWindow? { simulatedSheet }

        override func beginSheet(_ sheetWindow: NSWindow, completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil) {
            simulatedSheet = sheetWindow
            simulatedCompletion = handler
            onSimulatedSheetBegin?()
        }

        override func endSheet(_ sheetWindow: NSWindow, returnCode: NSApplication.ModalResponse) {
            guard simulatedSheet === sheetWindow else { return }
            endSheetResponses.append(returnCode)
            // First .OK fires the callback but leaves the exact sheet attached. The later
            // .cancel successfully detaches it without a second native callback.
            if returnCode == .cancel, !defersCancelDetachment { simulatedSheet = nil }
            let completion = simulatedCompletion
            simulatedCompletion = nil
            completion?(returnCode)
        }
    }
}
