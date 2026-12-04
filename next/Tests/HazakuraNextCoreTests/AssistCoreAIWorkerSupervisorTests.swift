import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct AssistCoreAIWorkerSupervisorTests {
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func sendsRequestThroughStdinAndReturnsMatchingCandidateFromStage(_ atLimit: Bool) async throws {
        try await withPrivateStage { stage in
            let job = atLimit ? AssistCoreAIJob(
                requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                selectedSource: String(repeating: "a", count: AssistProposalTarget.selectionAndCandidateByteLimit),
                instruction: String(repeating: "b", count: AssistCoreAIXPCMessage.instructionLimit)
            ) : makeJob()
            let candidate = "か\u{3099}くにん\t\r\n候補"
            let request = try #require(AssistCoreAIWorkerFrame.encodeRequest(job))
            try request.write(to: stage.appending(path: "request.frame"), options: .withoutOverwriting)
            try Data(NSHomeDirectory().utf8).write(to: stage.appending(path: "service-home"))
            let response = try responseFrame(for: job.requestID, candidate: candidate)
            let worker = try makeWorker(in: stage, response: response, script: """
                [ "$#" -eq 0 ] || exit 90
                printf '%s' "$HOME" | /usr/bin/cmp -s ./service-home - || exit 93
                printf '%s' "$CFFIXED_USER_HOME" | /usr/bin/cmp -s ./service-home - || exit 94
                /usr/bin/cmp -s ./request.frame - || exit 91
                printf '%s\\n' 'synthetic diagnostic' >&2
                exec /bin/cat ./response.frame
                """)

            let result = await AssistCoreAIWorkerSupervisor.run(job, executable: worker, inVerifiedPrivateRoot: stage)

            let text = try result.get()
            #expect(Data(text.utf8) == Data(candidate.utf8))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func directChildDoesNotInheritAnUnlistedParentDescriptor() async throws {
        try await withPrivateStage { stage in
            let marker = stage.appending(path: "unlisted.bytes")
            try Data("synthetic".utf8).write(to: marker, options: .withoutOverwriting)
            let opened = Darwin.open(marker.path, O_RDONLY | O_CLOEXEC)
            let input = try #require(opened >= 0 ? opened : nil)
            defer { Darwin.close(input) }
            // Model an FD in the window between duplication and setting CLOEXEC.
            let duplicate = fcntl(input, F_DUPFD, 64)
            let unlisted = try #require(duplicate >= 64 ? duplicate : nil)
            defer { Darwin.close(unlisted) }
            #expect(fcntl(unlisted, F_GETFD) == 0)
            let job = makeJob()
            let response = try responseFrame(for: job.requestID)
            let worker = try makeWorker(in: stage, response: response, script: """
                [ ! /dev/fd/\(unlisted) -ef ./unlisted.bytes ] || exit 91
                /bin/cat >/dev/null || exit 92
                exec /bin/cat ./response.frame
                """)

            let result = await AssistCoreAIWorkerSupervisor.run(job, executable: worker, inVerifiedPrivateRoot: stage)

            #expect(result == .success("合成候補"))
            #expect(fcntl(unlisted, F_GETFD) == 0, "The parent descriptor must stay open during launch")
        }
    }

    @Test func missingExecutableIsUnavailable() async throws {
        try await withPrivateStage { stage in
            let missing = stage.appending(path: "missing-worker")
            let result = await AssistCoreAIWorkerSupervisor.run(makeJob(), executable: missing,
                                                                 inVerifiedPrivateRoot: stage)
            #expect(result == .failure(.unavailable))
        }
    }

    enum RejectedReply: CaseIterable {
        case nonzeroExitWithMatchingFrame, mismatchedRequestID, oversizedFrame
    }

    @Test(.timeLimit(.minutes(1)), arguments: RejectedReply.allCases)
    func rejectsInvalidWorkerOutcome(_ rejection: RejectedReply) async throws {
        try await withPrivateStage { stage in
            let job = makeJob()
            var response: Data
            let script: String
            switch rejection {
            case .nonzeroExitWithMatchingFrame:
                response = try responseFrame(for: job.requestID)
                script = """
                    /bin/cat ./response.frame || exit 91
                    exit 7
                    """
            case .mismatchedRequestID:
                response = try responseFrame(for: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))
                script = "exec /bin/cat ./response.frame"
            case .oversizedFrame:
                let candidate = String(repeating: "a", count: AssistProposalTarget.selectionAndCandidateByteLimit)
                response = try responseFrame(for: job.requestID, candidate: candidate)
                try #require(response.count == AssistCoreAIWorkerFrame.maximumResponseBytes)
                // Truncating at the limit would turn the oversized stream into a valid reply.
                response.append(contentsOf: Data(repeating: 0x61, count: 256 * 1024))
                script = "exec /bin/cat ./response.frame"
            }
            let worker = try makeWorker(in: stage, response: response, script: script)

            let result = await AssistCoreAIWorkerSupervisor.run(job, executable: worker, inVerifiedPrivateRoot: stage)

            #expect(result == .failure(.interrupted))
        }
    }

    enum Stop: CaseIterable { case cancellation, deadline }

    @Test(.timeLimit(.minutes(1)), arguments: Stop.allCases)
    func stoppingAfterReplyEOFReapsWorkerBeforeReturning(_ stop: Stop) async throws {
        try await withPrivateStage { stage in
            let job = makeJob()
            let response = try responseFrame(for: job.requestID)
            let worker = try makeWorker(in: stage, response: response, script: """
                /bin/cat ./response.frame || exit 91
                exec 1>&-
                printf '%s\\n' "$$" > ./worker.pid || exit 92
                exec /bin/sleep 20
                """)
            // The marker is only written after output and EOF. Sleep has a finite
            // lifetime even if supervision regresses, and exec preserves the PID.
            let execution = Task {
                await AssistCoreAIWorkerSupervisor.run(job, executable: worker, inVerifiedPrivateRoot: stage,
                                                        timeLimit: stop == .deadline ? .seconds(3) : .seconds(30))
            }
            let observedPID = await waitForWorkerPID(in: stage)
            let clock = ContinuousClock()
            let observedAt = clock.now
            if stop == .cancellation || observedPID == nil { execution.cancel() }
            let result = await execution.value
            let stopDuration = observedAt.duration(to: clock.now)

            let pid = try #require(observedPID, "Worker never reached its post-reply wait")
            let probe = Darwin.kill(pid, 0)
            let probeError = errno
            #expect(result == .failure(stop == .deadline ? .timedOut : .cancelled))
            #expect(probe == -1 && probeError == ESRCH, "Supervisor returned before the direct child was reaped")
            #expect(stopDuration < .seconds(10), "Worker must stop rather than finish its 20-second wait")
        }
    }

    private func makeJob() -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: "合成テキスト", instruction: "短くする")
    }

    private func responseFrame(for requestID: UUID, candidate: String = "合成候補") throws -> Data {
        try #require(AssistCoreAIWorkerFrame.encodeResponse(.init(requestID: requestID, result: .success(candidate))))
    }

    private func makeWorker(in stage: URL, response: Data, script: String) throws -> URL {
        try response.write(to: stage.appending(path: "response.frame"), options: .withoutOverwriting)
        let worker = stage.appending(path: "worker")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: worker, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)
        return worker
    }

    private func waitForWorkerPID(in stage: URL) async -> pid_t? {
        let marker = stage.appending(path: "worker.pid")
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            if let line = try? String(contentsOf: marker, encoding: .utf8), line.hasSuffix("\n"),
               let pid = pid_t(line.dropLast()), pid > 0 {
                return pid
            }
            do { try await Task.sleep(for: .milliseconds(10)) }
            catch { return nil }
        }
        return nil
    }

    private func withPrivateStage(_ body: (URL) async throws -> Void) async throws {
        let base = try URL.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            let resolved = try #require(path.flatMap { Darwin.realpath($0, nil) })
            defer { Darwin.free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        }
        var template = base.appending(path: "hazakura-worker-supervisor-XXXXXX").path.utf8CString
        let stage = try template.withUnsafeMutableBufferPointer { buffer in
            let path = try #require(buffer.baseAddress.flatMap { Darwin.mkdtemp($0) })
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }
        defer { try? FileManager.default.removeItem(at: stage) }
        try await body(stage)
    }
}
