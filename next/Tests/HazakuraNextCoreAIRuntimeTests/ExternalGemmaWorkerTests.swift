import Darwin
import Foundation
import Synchronization
import Testing
@testable import HazakuraNextCore

private final class ExternalGemmaProbeBundleMarker: NSObject {}

struct ExternalGemmaWorkerTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_EXTERNAL_STAGE"] == "1"),
          .timeLimit(.minutes(5)))
    func runsRealWorkerFromExternalPrivateStage() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["HAZAKURA_NEXT_CORE_AI_PROBE_ROOT"])
        let source = URL(filePath: path, directoryHint: .isDirectory).resolvingSymlinksInPath()
        let testBundle = Bundle(for: ExternalGemmaProbeBundleMarker.self).bundleURL.resolvingSymlinksInPath()
        let isTestBundle = testBundle.pathExtension == "xctest"
        try #require(isTestBundle, "Expected the isolated SwiftPM test bundle.")
        let products = testBundle.deletingLastPathComponent()
        let executable = products.appending(component: "HazakuraNextCoreAIWorker", directoryHint: .notDirectory)
        let hasWorker = executable.resolvingSymlinksInPath().path == executable.path &&
            FileManager.default.isExecutableFile(atPath: executable.path)
        try #require(hasWorker, "Expected the fixed sibling of the isolated test bundle.")
        var template = products.appending(component: "external-stage.XXXXXX").path.utf8CString
        let scratchPath = template.withUnsafeMutableBufferPointer { buffer in
            buffer.baseAddress.flatMap { mkdtemp($0) }.flatMap { String(validatingCString: $0) }
        }
        let privatePath = try #require(scratchPath, "Could not allocate a private probe directory.")
        let scratch = URL(filePath: privatePath, directoryHint: .isDirectory)
        let parent = scratch.appending(component: "stage", directoryHint: .isDirectory)
        let storePath = scratch.appending(component: "registration", directoryHint: .isDirectory)
        // rmdir never removes a remaining stage or any unknown entries.
        defer { _ = rmdir(storePath.path); _ = rmdir(parent.path); _ = rmdir(scratch.path) }
        try #require(mkdir(parent.path, 0o700) == 0, "Could not create the private staging parent.")
        let store = AssistCoreAIExternalRegistrationStore(directory: storePath)
        let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: "照合番号は七です。", instruction: "漢数字「七」を半角数字に変えてください。")
        // The test substitutes only access admission. The fixed pins, file IO,
        // registration identity checks and directly supervised worker are real.
        let registration = try AssistCoreAIExternalRegistration(bookmark: Data([1]))
        let record = try await store.save(registration)
        let sourceOpen = Mutex(false)
        let response = await confirmation { endSourceAccess in
            let owner = AssistCoreAIServiceExecution.makeOwner(
                withStagedPayload: { _ in
                    Issue.record("An external request must not call the managed staging path.")
                    return .failure(.unavailable)
                }, withExternalStagedPayload: { id, use in
                    try await store.withStagedPayload(for: id, stage: { registration, consume in
                        let access = AssistCoreAIExternalRegistration.Access(makeBookmark: { _ in
                            throw AssistCoreAIExternalRegistration.Failure.invalidBookmark
                        }, resolveBookmark: { _ in (source, false) }, startAccess: { _ in
                            sourceOpen.withLock { $0 = true }
                            return true
                        }, stopAccess: { _ in
                            sourceOpen.withLock { $0 = false }
                            endSourceAccess()
                        }, verifyPayload: { _, _ in false })
                        return try await registration.withStagedPayload(
                            in: parent, using: access, pins: AssistCoreAIManagedPayload.pinnedFiles, use: consume
                        )
                    }, use: use)
                }, runWorker: { request, root in
                    guard !sourceOpen.withLock({ $0 }), root.deletingLastPathComponent().path == parent.path,
                          root.path != source.path else {
                        Issue.record("The worker must use only a private stage after source access closes.")
                        return .failure(.interrupted)
                    }
                    return await AssistCoreAIWorkerSupervisor.run(request, executable: executable, inVerifiedPrivateRoot: root)
                }
            )
            let result = await owner.run(job, sessionNonce: UUID(), source: .external(registrationID: record.id))
            #expect(await owner.isBusy == false)
            return result
        }
        #expect(response?.requestID == job.requestID)
        if case .success(let candidate)? = response?.result {
            let matchesFixture = candidate.utf8.elementsEqual("照合番号は7です。".utf8)
            #expect(matchesFixture)
        } else if case .failure(let failure)? = response?.result {
            Issue.record("The supervised model did not return a candidate: \(failure).")
        } else {
            Issue.record("No response for the external request.")
        }
        let stagingWasRemoved = (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true
        #expect(stagingWasRemoved)
        // At this point the owner has returned; on missing child-exit evidence
        // the supervisor never returns here. Cleanup must not inherit cancellation.
        let cleanup = await Task.detached {
            let registrationWasKept = (try? await store.load()?.id) == record.id
            let unregistered = (try? await store.unregister(expected: record.id)) != nil
            return (registrationWasKept, unregistered)
        }.value
        #expect(cleanup.0, "Execution must not consume the registration.")
        #expect(cleanup.1, "The probe must remove its own registration record.")
    }
}
