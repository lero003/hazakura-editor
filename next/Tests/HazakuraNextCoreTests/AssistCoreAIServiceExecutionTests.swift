import CryptoKit
import Darwin
import Foundation
import System
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIServiceExecutionTests {
    @Test
    func externalSelectionWithoutItsOwnStageNeverUsesManagedAssets() async {
        let job = makeJob()
        await confirmation(expectedCount: 0) { managedStage in
            await confirmation(expectedCount: 0) { worker in
                let owner = AssistCoreAIServiceExecution.makeOwner(
                    withStagedPayload: { _ in
                        managedStage()
                        return .success("配布モデルへの代替")
                    }, runWorker: { _, _ in
                        worker()
                        return .success("予期しない候補")
                    }
                )
                let reply = await owner.run(job, sessionNonce: UUID(), source: .external(registrationID: UUID()))
                #expect(reply?.requestID == job.requestID)
                #expect(reply?.result == .failure(.unavailable))
                #expect(await owner.isBusy == false)
            }
        }
    }

    @Test
    func externalSelectionKeepsOriginalRegistrationAndDiscardsItsCandidateWhenRegistrationChanges() async {
        let job = makeJob()
        let selectedID = UUID()
        let stage = URL(filePath: "/synthetic-stage", directoryHint: .isDirectory)
        await confirmation(expectedCount: 0) { managedStage in
            await confirmation { externalStage in
                await confirmation { worker in
                    let owner = AssistCoreAIServiceExecution.makeOwner(
                        withStagedPayload: { _ in
                            managedStage()
                            return .success("配布モデルへの代替")
                        }, withExternalStagedPayload: { id, use in
                            externalStage()
                            #expect(id == selectedID)
                            let result = await use(stage)
                            #expect(result == .success("旧登録の候補"))
                            throw AssistCoreAIExternalRegistrationStore.Failure.changed
                        }, runWorker: { received, root in
                            worker()
                            #expect(received.requestID == job.requestID)
                            #expect(root == stage)
                            return .success("旧登録の候補")
                        }
                    )
                    let reply = await owner.run(job, sessionNonce: UUID(), source: .external(registrationID: selectedID))
                    #expect(reply?.requestID == job.requestID)
                    #expect(reply?.result == .failure(.unavailable))
                    #expect(await owner.isBusy == false)
                }
            }
        }
    }

    @Test(arguments: [AssistCoreAIManagedPack.VerificationError.unsupported, .unconfiguredVersion,
                      .notDownloaded, .versionMismatch, .invalidPayload, .unavailable])
    func verificationFailureDoesNotEnterWorker(_ error: AssistCoreAIManagedPack.VerificationError) async {
        let job = makeJob()
        let response = await confirmation(expectedCount: 0) { workerCalled in
            let owner = AssistCoreAIServiceExecution.makeOwner(
                withStagedPayload: { _ in throw error },
                runWorker: { _, _ in
                    workerCalled()
                    return .success("予期しない候補")
                }
            )
            let response = await owner.run(job, sessionNonce: UUID())
            #expect(await owner.isBusy == false)
            return response
        }
        #expect(response?.requestID == job.requestID)
        #expect(response?.result == .failure(.unavailable))
    }

    enum Cancellation: CaseIterable, Sendable { case thrown, taskFlag }

    @Test(arguments: Cancellation.allCases)
    func stageCancellationDoesNotEnterWorker(_ cancellation: Cancellation) async {
        let job = makeJob()
        let response = await confirmation(expectedCount: 0) { workerCalled in
            let owner = AssistCoreAIServiceExecution.makeOwner(
                withStagedPayload: { _ in
                    switch cancellation {
                    case .thrown:
                        throw CancellationError()
                    case .taskFlag:
                        // Cancel the owner’s execution task, not the caller. The
                        // thrown error alone would map to unavailable.
                        withUnsafeCurrentTask { $0?.cancel() }
                        throw AssistCoreAIManagedPack.VerificationError.versionMismatch
                    }
                },
                runWorker: { _, _ in
                    workerCalled()
                    return .success("予期しない候補")
                }
            )
            return await owner.run(job, sessionNonce: UUID())
        }
        #expect(response?.requestID == job.requestID)
        #expect(response?.result == .failure(.cancelled))
    }

    @Test(.timeLimit(.minutes(1)))
    func cleanupFailureDiscardsSuccessfulSupervisedWorkerResponse() async throws {
        let job = makeJob()
        let candidate = "合成候補"
        let frame = try #require(AssistCoreAIWorkerFrame.encodeResponse(
            .init(requestID: job.requestID, result: .success(candidate))
        ))
        try await withFixture(bytes: frame) { fixture in
            // The synthetic child reads the pinned response from its staged cwd.
            let worker = fixture.parent.deletingLastPathComponent().appending(component: "worker")
            try Data("""
                #!/bin/sh
                /bin/cat >/dev/null || exit 91
                exec /bin/cat ./payload.bin
                """.utf8).write(to: worker, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: worker.path)

            let extra = Data([42])
            let owner = AssistCoreAIServiceExecution.makeOwner(
                withStagedPayload: { use in
                    try await fixture.withStage { tree in
                        let result = await use(tree)
                        #expect(result == .success(candidate))
                        // Cleanup may not delete entries it did not create.
                        try extra.write(to: tree.appending(component: "extra"), options: .withoutOverwriting)
                        return result
                    }
                },
                runWorker: { job, tree in
                    await AssistCoreAIWorkerSupervisor.run(job, executable: worker, inVerifiedPrivateRoot: tree)
                }
            )
            let response = await owner.run(job, sessionNonce: UUID())
            #expect(response?.requestID == job.requestID)
            #expect(response?.result == .failure(.interrupted))
            #expect(await owner.isBusy == false)
            let roots = try fixture.remainingTrees()
            #expect(roots.count == 1)
            let root = fixture.parent.appending(component: try #require(roots.first), directoryHint: .isDirectory)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["extra"])
            #expect(try Data(contentsOf: root.appending(component: "extra")) == extra)
        }
    }

    @Test
    func missingExternalRegistrationDoesNotStartAWorkerOrCreateAStage() async throws {
        let job = makeJob()
        try await withFixture(bytes: Data([1])) { fixture in
            await confirmation(expectedCount: 0) { worker in
                let store = AssistCoreAIExternalRegistrationStore(directory: fixture.parent.appending(component: "absent"))
                let owner = AssistCoreAIServiceExecution.makeOwner(
                    withStagedPayload: { _ in .success("配布モデルへの代替") },
                    withExternalStagedPayload: AssistCoreAIServiceExecution.externalStaging(using: store, in: fixture.parent),
                    runWorker: { _, _ in
                        worker()
                        return .success("予期しない候補")
                    }
                )
                let reply = await owner.run(job, sessionNonce: UUID(), source: .external(registrationID: UUID()))
                #expect(reply?.result == .failure(.unavailable))
            }
            let trees = try fixture.remainingTrees()
            #expect(trees.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func slotRemainsOccupiedUntilWorkerAndStageScopeBothFinish(useExternal: Bool) async throws {
        let payload = Data("synthetic pinned bytes".utf8)
        try await withFixture(bytes: payload) { fixture in
            let job = makeJob()
            let retry = makeJob()
            let nonce = UUID()
            let retryNonce = UUID()
            let workerEntered = AsyncStream<URL>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let cleanupEntered = AsyncStream<URL>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let releaseWorker = AsyncStream<Void>.makeStream()
            let releaseCleanup = AsyncStream<Void>.makeStream()
            let candidate = "最初の候補"
            let retryCandidate = "次の候補"

            let registrationID = UUID()
            let source: AssistCoreAIXPCExecutionOwner.Source = useExternal ? .external(registrationID: registrationID) : .managed
            let other: AssistCoreAIXPCExecutionOwner.Source = useExternal ? .managed : .external(registrationID: registrationID)
            let stage: AssistCoreAIServiceExecution.WithStage = { use in
                try await fixture.withStage { tree in
                    let result = await use(tree)
                    if result == .success(candidate) {
                        cleanupEntered.continuation.yield(tree)
                        var release = releaseCleanup.stream.makeAsyncIterator()
                        _ = await release.next()
                    }
                    return result
                }
            }
            let owner = AssistCoreAIServiceExecution.makeOwner(
                withStagedPayload: stage,
                withExternalStagedPayload: { selectedID, use in
                    #expect(selectedID == registrationID)
                    return try await stage(use)
                }, runWorker: { jobIn, tree in
                    guard jobIn.requestID == job.requestID else { return .success(retryCandidate) }
                    workerEntered.continuation.yield(tree)
                    var release = releaseWorker.stream.makeAsyncIterator()
                    _ = await release.next()
                    return .success(candidate)
                }, inspectManagedPack: { .expectedVersionReported }
            )

            try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: AssistGenerationResponse?.self) { group in
                    group.addTask {
                        defer {
                            workerEntered.continuation.finish()
                            cleanupEntered.continuation.finish()
                        }
                        return await owner.run(job, sessionNonce: nonce, source: source)
                    }
                    defer {
                        releaseWorker.continuation.finish()
                        releaseCleanup.continuation.finish()
                    }

                    var workers = workerEntered.stream.makeAsyncIterator()
                    let tree = try #require(await workers.next())
                    #expect(await owner.isBusy)
                    #expect(await owner.run(retry, sessionNonce: retryNonce, source: other) == nil)
                    #expect(await owner.inspectManagedPackExplicitly() == .busy)
                    #expect(try Data(contentsOf: tree.appending(component: fixture.pin.path)) == payload)
                    releaseWorker.continuation.finish()

                    // The worker has returned but the real staged-tree scope has not cleaned up.
                    var cleanups = cleanupEntered.stream.makeAsyncIterator()
                    let treeBeforeCleanup = try #require(await cleanups.next())
                    #expect(treeBeforeCleanup == tree)
                    #expect(await owner.isBusy)
                    #expect(await owner.run(retry, sessionNonce: retryNonce, source: other) == nil)
                    #expect(await owner.inspectManagedPackExplicitly() == .busy)
                    #expect(try Data(contentsOf: treeBeforeCleanup.appending(component: fixture.pin.path)) == payload)
                    releaseCleanup.continuation.finish()

                    let response = try await group.next() ?? nil
                    #expect(response?.requestID == job.requestID)
                    #expect(response?.result == .success(candidate))
                    #expect(try fixture.remainingTrees().isEmpty)
                    #expect(await owner.isBusy == false)

                    #expect(await owner.inspectManagedPackExplicitly() == .expectedVersionReported)
                    let fresh = await owner.run(retry, sessionNonce: retryNonce, source: other)
                    #expect(fresh?.requestID == retry.requestID)
                    #expect(fresh?.result == .success(retryCandidate))
                    #expect(try fixture.remainingTrees().isEmpty)
                }
            } onCancel: {
                releaseWorker.continuation.finish()
                releaseCleanup.continuation.finish()
            }
        }
    }

    private func makeJob() -> AssistCoreAIJob {
        .init(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
              selectedSource: "合成原稿", instruction: "短くする")
    }

    private struct StageFixture: Sendable {
        let pin: AssistCoreAIManagedPayload.FilePin
        let parent: URL
        let source: URL

        func withStage<Result>(use: (URL) async throws -> Result) async throws -> Result {
            try await AssistCoreAIManagedPayload.withStagedTree([pin], in: parent, openFile: { _ in
                try FileDescriptor.open(FilePath(source.path), .readOnly)
            }, use: use)
        }

        func remainingTrees() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: parent.path)
        }
    }

    private func withFixture(bytes: Data, _ use: (StageFixture) async throws -> Void) async throws {
        let resolved = try #require(URL.temporaryDirectory.withUnsafeFileSystemRepresentation {
            $0.flatMap { Darwin.realpath($0, nil) }
        })
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        Darwin.free(resolved)
        let root = base.appending(component: "hazakura-service-execution-\(UUID())", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let parent = root.appending(component: "stage", directoryHint: .isDirectory)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        let source = root.appending(component: "input")
        try bytes.write(to: source, options: .withoutOverwriting)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let pin = AssistCoreAIManagedPayload.FilePin(path: "payload.bin", byteCount: bytes.count, sha256: digest)
        try await use(StageFixture(pin: pin, parent: parent, source: source))
    }
}
