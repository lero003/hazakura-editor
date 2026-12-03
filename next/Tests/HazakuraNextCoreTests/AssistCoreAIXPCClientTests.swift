import Foundation
import Synchronization
import Testing
import XPC
@testable import HazakuraNextCore

struct AssistCoreAIXPCClientTests {
    private enum Reply: CaseIterable, Sendable {
        case matching, differentNonce, echo, disconnect
    }

    @Test(.timeLimit(.minutes(1)), arguments: Reply.allCases)
    private func lendsOnlyTheSessionThatReceivedAValidReply(_ reply: Reply) async throws {
        // Record the exact client end, and retain the accepted server end until teardown.
        let opened = Mutex<[XPCSession]>([])
        let accepted = Mutex<XPCSession?>(nil)
        let confirmations = Mutex<[UUID]>([])
        let uses = Mutex(0)
        let listener = XPCListener { incoming in
            incoming.accept { peer in
                accepted.withLock { $0 = peer }
                return Server { [weak peer] input in
                    input.withUnsafeUnderlyingDictionary { dictionary in
                        guard let nonce = AssistCoreAIXPCMessage.confirmationProbeNonce(dictionary) else { return }
                        confirmations.withLock { $0.append(nonce) }
                        switch reply {
                        case .matching:
                            if let message = AssistCoreAIXPCMessage.replyToConfirmationProbe(dictionary) {
                                try? peer?.send(message: XPCDictionary(message))
                            }
                        case .differentNonce:
                            let otherProbe = AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: UUID())
                            if let message = AssistCoreAIXPCMessage.replyToConfirmationProbe(otherProbe) {
                                try? peer?.send(message: XPCDictionary(message))
                            }
                        case .echo: try? peer?.send(message: input)
                        case .disconnect: peer?.cancel(reason: "Synthetic peer disconnected")
                        }
                    }
                }
            }
        }
        defer { listener.cancel() }
        let connect: (@escaping AssistCoreAIXPCClient.Receiver, @escaping AssistCoreAIXPCClient.Disconnected) throws -> XPCSession = {
            receive, disconnected in
            let session = try XPCSession(endpoint: listener.endpoint,
                                         incomingMessageHandler: receive, cancellationHandler: disconnected)
            opened.withLock { $0.append(session) }
            return session
        }
        let use: @Sendable (XPCSession, UUID) async throws -> UUID = { confirmed, nonce in
            uses.withLock { $0 += 1 }
            #expect(confirmed === opened.withLock { $0.first })
            #expect(confirmations.withLock { $0 } == [nonce])
            return nonce
        }
        if reply == .matching {
            let usedNonce = try await AssistCoreAIXPCClient.withConfirmation(deadline: .now + .seconds(5), connect: connect, use: use)
            #expect(confirmations.withLock { $0 } == [usedNonce])
            #expect(uses.withLock { $0 } == 1)
        } else {
            let error: AssistCoreAIXPCProbe.Failure = reply == .disconnect ? .unavailable : .invalidReply
            await #expect(throws: error) {
                try await AssistCoreAIXPCClient.withConfirmation(deadline: .now + .seconds(5), connect: connect, use: use)
            }
            #expect(uses.withLock { $0 } == 0)
            #expect(confirmations.withLock { $0 }.count == 1)
        }
        #expect(opened.withLock { $0.count } == 1)
    }

    @Test
    func anExpiredDeadlineDoesNotOpenOrLendASession() async throws {
        await #expect(throws: AssistCoreAIXPCProbe.Failure.deadlineElapsed) {
            try await AssistCoreAIXPCClient.withConfirmation(deadline: .now, connect: { _, _ in
                Issue.record("An expired confirmation cannot open a session")
                throw AssistCoreAIXPCProbe.Failure.unavailable
            }) { _, _ in
                Issue.record("An expired confirmation cannot lend a session")
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aSessionClosedBeforeTheFirstSendDoesNotLendTheSession() async throws {
        let listener = XPCListener { incoming in incoming.accept { _ in Server { _ in } } }
        defer { listener.cancel() }
        await #expect(throws: AssistCoreAIXPCProbe.Failure.unavailable) {
            try await AssistCoreAIXPCClient.withConfirmation(deadline: .now + .seconds(5), connect: { receive, disconnected in
                let session = try XPCSession(endpoint: listener.endpoint,
                                             incomingMessageHandler: receive, cancellationHandler: disconnected)
                session.cancel(reason: "Synthetic connection closed before the first send")
                return session
            }) { _, _ in
                Issue.record("A closed connection cannot lend a session")
            }
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func generationSendsTheJobOnlyAfterMatchingConfirmation(_ matching: Bool) async throws {
        let job = Self.syntheticJob()
        let fixture = GenerationFixture(job: job)
        let worker = fixture.start(job)
        defer { fixture.stop(worker) }
        var events = fixture.events.stream.makeAsyncIterator()
        guard case let .probe(nonce, peer)? = await events.next() else {
            Issue.record("Expected a body-free confirmation probe before the job")
            return
        }

        if !matching {
            try fixture.confirm(nonce: UUID(), to: peer)
            guard case let .returned(result)? = await events.next() else {
                Issue.record("An invalid confirmation must end the attempt without sending the job")
                return
            }
            #expect(throws: AssistCoreAIXPCProbe.Failure.invalidReply) { try result.get() }
            #expect(fixture.opened.withLock { $0 } == 1)
            return
        }

        let candidate = AssistGenerationResponse(requestID: job.requestID, result: .success("照合済みの合成候補"))
        var sentCompletion = false
        defer { if !sentCompletion { try? fixture.complete(candidate, nonce: nonce, to: peer) } }
        try fixture.confirm(nonce: nonce, to: peer)
        guard case let .job(request, submittingPeer)? = await events.next() else {
            Issue.record("Expected one generation request after confirmation")
            return
        }
        #expect(submittingPeer === peer)
        #expect(request.requestID == job.requestID)
        #expect(request.model == job.model)
        #expect(request.operation == job.operation)
        #expect(request.selectedSource == job.selectedSource)
        #expect(request.instruction == job.instruction)

        let wrongNonce = AssistGenerationResponse(requestID: job.requestID, result: .success("別接続の候補"))
        try fixture.complete(wrongNonce, nonce: UUID(), to: peer)
        let wrongID = AssistGenerationResponse(requestID: UUID(), result: .success("別依頼の候補"))
        try fixture.complete(wrongID, nonce: nonce, to: peer)
        let legacy = try #require(AssistCoreAIXPCMessage.encodeCompletion(
            .init(requestID: job.requestID, result: .success("旧形式の候補")), sessionNonce: nonce))
        // The legacy response has a matching request ID and candidate, but no execution or session attestation.
        xpc_dictionary_set_value(legacy, "execution", nil)
        xpc_dictionary_set_value(legacy, "session", nil)
        try peer.send(message: XPCDictionary(legacy))
        try fixture.sendBarrier(to: peer)
        guard case .receivedBarrier? = await events.next() else {
            Issue.record("A mismatched or legacy response must not finish generation")
            return
        }

        try fixture.complete(candidate, nonce: nonce, to: peer)
        sentCompletion = true
        guard case let .returned(result)? = await events.next() else {
            Issue.record("Expected generation to finish only with the correlated terminal receipt")
            return
        }
        let value = try result.get()
        let response = try #require(value)
        #expect(response.requestID == job.requestID)
        #expect(response.result == candidate.result)
        #expect(fixture.opened.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingSendsACorrelatedStopButWaitsForActualCompletion() async throws {
        let job = Self.syntheticJob()
        let fixture = GenerationFixture(job: job)
        let worker = fixture.start(job)
        defer { fixture.stop(worker) }
        var events = fixture.events.stream.makeAsyncIterator()
        guard case let .probe(nonce, peer)? = await events.next() else {
            Issue.record("Expected a confirmation probe")
            return
        }
        let lateCandidate = AssistGenerationResponse(requestID: job.requestID, result: .success("取消後の合成候補"))
        var sentCompletion = false
        defer { if !sentCompletion { try? fixture.complete(lateCandidate, nonce: nonce, to: peer) } }
        try fixture.confirm(nonce: nonce, to: peer)
        guard case let .job(request, submittingPeer)? = await events.next() else {
            Issue.record("Expected a generation request before cancelling")
            return
        }
        #expect(request.requestID == job.requestID)
        #expect(submittingPeer === peer)

        worker.cancel()
        guard case let .stop(matches, cancellingPeer)? = await events.next() else {
            Issue.record("Task cancellation must send a stop request, not finish generation")
            return
        }
        #expect(matches, "Stop must carry the same request ID and confirmation nonce")
        #expect(cancellingPeer === peer)
        let stopEcho = AssistCoreAIXPCMessage.encodeCancellation(requestID: job.requestID, sessionNonce: nonce)
        try peer.send(message: XPCDictionary(stopEcho))
        try fixture.sendBarrier(to: peer)
        guard case .receivedBarrier? = await events.next() else {
            Issue.record("Echoing a correlated stop must not finish generation")
            return
        }
        guard await fixture.observesNoReturn(&events) else {
            Issue.record("The cancelled worker returned before the server sent completion")
            return
        }

        try fixture.complete(lateCandidate, nonce: nonce, to: peer)
        sentCompletion = true
        guard case let .returned(result)? = await events.next() else {
            Issue.record("The matching completion must end the cancelled worker's wait")
            return
        }
        let response = try result.get()
        #expect(response == nil, "Discard any candidate after cancellation")
        #expect(fixture.opened.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func losingTheTransportAfterSubmissionReportsLossButWaitsForCompletion() async throws {
        let job = Self.syntheticJob()
        let fixture = GenerationFixture(job: job)
        let worker = fixture.start(job)
        defer { fixture.stop(worker) }
        var events = fixture.events.stream.makeAsyncIterator()
        guard case let .probe(nonce, peer)? = await events.next() else {
            Issue.record("Expected a confirmation probe")
            return
        }
        let lateCandidate = AssistGenerationResponse(requestID: job.requestID, result: .success("切断後の合成候補"))
        var injectedCompletion = false
        defer { if !injectedCompletion { try? fixture.deliverQueuedCompletion(lateCandidate, nonce: nonce) } }
        try fixture.confirm(nonce: nonce, to: peer)
        guard case let .job(request, submittingPeer)? = await events.next() else {
            Issue.record("Expected a generation request before disconnecting")
            return
        }
        #expect(request.requestID == job.requestID)
        #expect(submittingPeer === peer)

        peer.cancel(reason: "Synthetic peer disconnected after receiving the job")
        guard case .transportLost? = await events.next() else {
            Issue.record("Post-submission disconnect must report loss, not finish generation")
            return
        }
        guard await fixture.observesNoReturn(&events) else {
            Issue.record("The worker returned without execution evidence after transport loss")
            return
        }
        // Inject a previously queued receipt at the captured receiver. This does not assert
        // that the OS transports new messages over a disconnected session.
        try fixture.deliverQueuedCompletion(lateCandidate, nonce: nonce)
        injectedCompletion = true
        guard case let .returned(result)? = await events.next() else {
            Issue.record("A matching receipt must release the wait even after transport loss")
            return
        }
        let response = try result.get()
        #expect(response == nil, "Discard any candidate after transport loss")
        #expect(fixture.opened.withLock { $0 } == 1)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func completionAndDisconnectDuringEnqueueKeepTheirObservedOrder(_ completionFirst: Bool) async throws {
        let id = UUID()
        let nonce = UUID()
        let reports = Mutex(0)
        let submission = AssistCoreAIXPCClient.Submission(requestID: id, nonce: nonce) {
            reports.withLock { $0 += 1 }
        }
        let candidate = AssistGenerationResponse(requestID: id, result: .success("合成候補"))
        let receipt = try #require(AssistCoreAIXPCMessage.encodeCompletion(candidate, sessionNonce: nonce))
        submission.enqueue {
            if !completionFirst { submission.transportLost() }
            submission.receive(XPCDictionary(receipt))
            if completionFirst { submission.transportLost() }
        }
        let outcome = AsyncStream<AssistGenerationResponse?>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let waiter = Task { _ = outcome.continuation.yield(await submission.execution.waitForCompletion()) }
        let watchdog = Task {
            do {
                try await Task.sleep(for: .seconds(5))
                outcome.continuation.finish()
            } catch { }
        }
        defer {
            watchdog.cancel()
            waiter.cancel()
            outcome.continuation.finish()
        }
        var outcomes = outcome.stream.makeAsyncIterator()
        guard let response = await outcomes.next() else {
            Issue.record("The matching completion did not release the wait")
            return
        }
        if completionFirst {
            #expect(response?.result == candidate.result)
            #expect(reports.withLock { $0 } == 0)
        } else {
            #expect(response == nil)
            #expect(reports.withLock { $0 } == 1, "Loss must be reported before releasing the wait")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aFailedEnqueueDoesNotReportTheBufferedDisconnect() async throws {
        let id = UUID()
        let nonce = UUID()
        let reports = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let submission = AssistCoreAIXPCClient.Submission(requestID: id, nonce: nonce) {
            reports.continuation.yield(true)
        }
        let candidate = AssistGenerationResponse(requestID: id, result: .success("合成候補"))
        let receipt = try #require(AssistCoreAIXPCMessage.encodeCompletion(candidate, sessionNonce: nonce))
        #expect(throws: AssistCoreAIXPCProbe.Failure.unavailable) {
            try submission.enqueue {
                submission.transportLost()
                submission.receive(XPCDictionary(receipt))
                throw AssistCoreAIXPCProbe.Failure.unavailable
            }
        }
        // Observe for a bounded interval: the failed send must not launch the
        // asynchronous post-submission loss reporter, even with buffered events.
        let watchdog = Task {
            do {
                try await Task.sleep(for: .milliseconds(100))
                reports.continuation.yield(false)
            } catch { }
        }
        defer {
            watchdog.cancel()
            reports.continuation.finish()
        }
        var events = reports.stream.makeAsyncIterator()
        let reported = await events.next()
        #expect(reported == false)
    }

    private static func syntheticJob() -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: "合成原稿の選択部分", instruction: "読みやすく")
    }

    private enum GenerationEvent: Sendable {
        case probe(UUID, XPCSession)
        case job(AssistCoreAIJob, XPCSession)
        case stop(Bool, XPCSession)
        case receivedBarrier
        case transportLost
        case noReturnObserved
        case returned(Result<AssistGenerationResponse?, any Error>)
    }

    // Anonymous in-process transport only: this fixture does not exercise signing requirements.
    private final class GenerationFixture: Sendable {
        let events = AsyncStream<GenerationEvent>.makeStream()
        let opened = Mutex(0)
        private final class State: Sendable {
            let accepted = Mutex<[XPCSession]>([])
            let probeNonce = Mutex<UUID?>(nil)
            let confirmationDelivered = Mutex(false)
            let receiver = Mutex<AssistCoreAIXPCClient.Receiver?>(nil)
        }

        private let state = State()
        private let listener: XPCListener

        init(job: AssistCoreAIJob) {
            let events = self.events.continuation
            let state = self.state
            listener = XPCListener { [state] incoming in
                incoming.accept { peer in
                    state.accepted.withLock { $0.append(peer) }
                    return Server { [weak state, weak peer] input in
                        guard let state, let peer else { return }
                        input.withUnsafeUnderlyingDictionary { dictionary in
                            if let nonce = AssistCoreAIXPCMessage.confirmationProbeNonce(dictionary) {
                                state.probeNonce.withLock { $0 = nonce }
                                events.yield(.probe(nonce, peer))
                            } else if let request = AssistCoreAIXPCMessage.decodeRequest(dictionary) {
                                #expect(state.confirmationDelivered.withLock { $0 }, "Job arrived before valid confirmation")
                                events.yield(.job(request, peer))
                            } else {
                                let nonce = state.probeNonce.withLock { $0 }
                                let matches = nonce.map {
                                    AssistCoreAIXPCMessage.matchesCancellation(dictionary, expectedID: job.requestID, sessionNonce: $0)
                                } ?? false
                                events.yield(.stop(matches, peer))
                            }
                        }
                    }
                }
            }
        }

        func start(_ job: AssistCoreAIJob) -> Task<Void, Never> {
            let deadline = ContinuousClock.now + .seconds(5)
            let events = self.events.continuation
            // The API can intentionally retain a post-submission wait despite cancellation. Bound
            // the test's observation separately so a missing message cannot hang the test runner.
            let watchdog = Task {
                do {
                    try await ContinuousClock().sleep(until: deadline + .seconds(3))
                    events.finish()
                } catch { }
            }
            return Task {
                defer { watchdog.cancel() }
                let result: Result<AssistGenerationResponse?, any Error>
                do {
                    result = .success(try await AssistCoreAIXPCClient.generate(
                        job, deadline: deadline, connect: connect, reportTransportLoss: { events.yield(.transportLost) }))
                } catch {
                    result = .failure(error)
                }
                events.yield(.returned(result))
                events.finish()
            }
        }

        func observesNoReturn(_ iterator: inout AsyncStream<GenerationEvent>.Iterator) async -> Bool {
            // Start this negative observation only after the expected XPC event, not as
            // a substitute for waiting for delivery. An early return is an event too.
            let events = self.events.continuation
            let observation = Task {
                do {
                    try await Task.sleep(for: .milliseconds(100))
                    events.yield(.noReturnObserved)
                } catch { }
            }
            defer { observation.cancel() }
            if case .noReturnObserved? = await iterator.next() { return true }
            return false
        }

        func stop(_ worker: Task<Void, Never>) {
            worker.cancel()
            listener.cancel()
            events.continuation.finish()
        }

        func confirm(nonce: UUID, to peer: XPCSession) throws {
            let probe = AssistCoreAIXPCMessage.makeConfirmationProbe(nonce: nonce)
            let reply = try #require(AssistCoreAIXPCMessage.replyToConfirmationProbe(probe))
            try peer.send(message: XPCDictionary(reply))
        }

        func complete(_ response: AssistGenerationResponse, nonce: UUID, to peer: XPCSession) throws {
            let completion = try #require(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce))
            try peer.send(message: XPCDictionary(completion))
        }

        func deliverQueuedCompletion(_ response: AssistGenerationResponse, nonce: UUID) throws {
            let receive = try #require(state.receiver.withLock { $0 })
            let completion = try #require(AssistCoreAIXPCMessage.encodeCompletion(response, sessionNonce: nonce))
            _ = receive(XPCDictionary(completion))
        }

        func sendBarrier(to peer: XPCSession) throws {
            try peer.send(message: XPCDictionary(xpc_dictionary_create(nil, nil, 0)))
        }

        private func connect(
            _ receive: @escaping AssistCoreAIXPCClient.Receiver,
            _ disconnected: @escaping AssistCoreAIXPCClient.Disconnected
        ) throws -> XPCSession {
            opened.withLock { $0 += 1 }
            let state = self.state
            let events = self.events.continuation
            state.receiver.withLock { $0 = receive }
            return try XPCSession(endpoint: listener.endpoint, incomingMessageHandler: { (input: XPCDictionary) -> XPCDictionary? in
                let isBarrier = input.withUnsafeUnderlyingDictionary { dictionary in
                    if let nonce = state.probeNonce.withLock({ $0 }),
                       AssistCoreAIXPCMessage.matchesConfirmationReply(dictionary, nonce: nonce) {
                        state.confirmationDelivered.withLock { $0 = true }
                    }
                    return xpc_dictionary_get_count(dictionary) == 0
                }
                let reply = receive(input)
                if isBarrier { events.yield(.receivedBarrier) }
                return reply
            }, cancellationHandler: disconnected)
        }
    }

    private struct Server: XPCPeerHandler {
        let onMessage: @Sendable (XPCDictionary) -> Void

        func handleIncomingRequest(_ input: XPCDictionary) -> XPCDictionary? {
            onMessage(input)
            return nil
        }
    }
}
