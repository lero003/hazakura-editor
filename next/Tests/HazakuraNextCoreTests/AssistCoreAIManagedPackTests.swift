import BackgroundAssets
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedPackTests {
    @Test func doesNotQueryOnAnUnsupportedHost() async throws {
        let state = try await AssistCoreAIManagedPack.inspectLocalStatus(isSupported: false) { _ in
            Issue.record("Unsupported hosts must not query Background Assets")
            return .downloaded
        }
        #expect(state == .unsupported)
    }

    @Test func queriesOnlyTheFixedPackAndDoesNotReportReady() async throws {
        try await confirmation { queried in
            let state = try await AssistCoreAIManagedPack.inspectLocalStatus(isSupported: true) { id in
                #expect(id == "hazakura-coreai-gemma4-e4b-v2")
                queried()
                return .downloaded
            }
            #expect(state == .reportedDownloaded)
        }
    }

    @Test func emptyOfflineStatusDoesNotClaimThePackExists() async throws {
        let state = try await AssistCoreAIManagedPack.inspectLocalStatus(isSupported: true) { _ in [] }
        #expect(state == .notLocallyReported)
    }

    @Test(arguments: [AssetPack.Status.outOfDate, .obsolete])
    func staleLocalStateTakesPrecedenceOverDownloaded(_ flag: AssetPack.Status) async throws {
        let state = try await AssistCoreAIManagedPack.inspectLocalStatus(isSupported: true) { _ in [.downloaded, flag] }
        #expect(state == .staleOrObsolete)
    }

    @Test(arguments: [AssetPack.Status(rawValue: 1 << 29), .downloading])
    func unexpectedFlagCannotBeReportedAsLocallyDownloaded(_ flag: AssetPack.Status) async throws {
        let state = try await AssistCoreAIManagedPack.inspectLocalStatus(isSupported: true) { _ in [.downloaded, flag] }
        #expect(state == .indeterminate)
    }

    @Test func explicitAcquisitionOnlyRequestsTheApprovedPackAndChecksStatusBeforeAndAfter() async throws {
        let approved = "hazakura-coreai-gemma4-e4b-v2"
        var events: [String] = []
        var requested = false
        let state = try await AssistCoreAIManagedPack.acquireExplicitly(
            isSupported: true, expectedVersion: 19,
            lookup: { id in events.append("lookup:\(id)"); return approved },
            identity: { pack in events.append("identity:\(pack)"); return (pack, 19) },
            ensureAvailable: { pack in events.append("ensure:\(pack)"); requested = true },
            readStatus: { id in events.append("status:\(id)"); return requested ? .downloaded : [] },
            readLocalVersion: { id in events.append("version:\(id)"); return 19 }
        )
        #expect(events == [
            "lookup:\(approved)", "identity:\(approved)", "status:\(approved)",
            "ensure:\(approved)", "status:\(approved)", "version:\(approved)"
        ])
        #expect(state == .observedLocalVersion(19))
    }

    @Test(arguments: [
        AssetPack.Status.downloaded, .outOfDate, .obsolete, [.downloaded, .outOfDate], [.downloaded, .obsolete],
        .downloading, AssetPack.Status(rawValue: 1 << 29)
    ])
    func aFreshLocalReportPreventsRequestingAcquisition(_ status: AssetPack.Status) async {
        await confirmation { checkedStatus in
            await #expect(throws: AssistCoreAIManagedPack.AcquisitionError.notConfirmed) {
                try await AssistCoreAIManagedPack.acquireExplicitly(
                    isSupported: true, expectedVersion: 19, lookup: { $0 }, identity: { ($0, 19) },
                    ensureAvailable: { _ in Issue.record("Only an empty local status may start acquisition") },
                    readStatus: { id in
                        #expect(id == "hazakura-coreai-gemma4-e4b-v2")
                        checkedStatus()
                        return status
                    },
                    readLocalVersion: { _ in Issue.record("Must not check a version for a rejected acquisition"); return 19 }
                )
            }
        }
    }

    @Test func explicitAcquisitionDoesNotCallTheManagerOnAnUnsupportedHost() async throws {
        let state = try await AssistCoreAIManagedPack.acquireExplicitly(
            isSupported: false, expectedVersion: 19,
            lookup: { _ in Issue.record("Unexpected lookup"); return "other" },
            identity: { ($0, 19) },
            ensureAvailable: { _ in Issue.record("Unexpected acquisition") },
            readStatus: { _ in Issue.record("Unexpected status check"); return .downloaded },
            readLocalVersion: { _ in Issue.record("Unexpected version check"); return 19 }
        )
        #expect(state == .unsupported)
    }

    @Test func explicitAcquisitionRejectsAnUnexpectedPackBeforeRequestingIt() async {
        await #expect(throws: AssistCoreAIManagedPack.AcquisitionError.unexpectedPack) {
            try await AssistCoreAIManagedPack.acquireExplicitly(
                isSupported: true, expectedVersion: 19,
                lookup: { _ in "hazakura-coreai-gemma4-12b-v1" }, identity: { ($0, 19) },
                ensureAvailable: { _ in Issue.record("Unexpected acquisition") },
                readStatus: { _ in Issue.record("Unexpected status check"); return .downloaded },
                readLocalVersion: { _ in Issue.record("Unexpected version check"); return 19 }
            )
        }
    }

    @Test(arguments: [nil, 0] as [Int?])
    func acquisitionWithoutAPinnedVersionDoesNotCallTheManager(_ version: Int?) async {
        await #expect(throws: AssistCoreAIManagedPack.AcquisitionError.unconfiguredVersion) {
            try await AssistCoreAIManagedPack.acquireExplicitly(
                isSupported: true, expectedVersion: version,
                lookup: { id in Issue.record("Unexpected lookup"); return id }, identity: { ($0, 19) },
                ensureAvailable: { _ in Issue.record("Unexpected acquisition") },
                readStatus: { _ in Issue.record("Unexpected status check"); return .downloaded },
                readLocalVersion: { _ in Issue.record("Unexpected version check"); return 19 }
            )
        }
    }

    @Test func anUnexpectedManifestVersionDoesNotStartARequest() async {
        await #expect(throws: AssistCoreAIManagedPack.AcquisitionError.versionMismatch) {
            try await AssistCoreAIManagedPack.acquireExplicitly(
                isSupported: true, expectedVersion: 19, lookup: { $0 }, identity: { ($0, 20) },
                ensureAvailable: { _ in Issue.record("Unexpected acquisition") },
                readStatus: { _ in Issue.record("Unexpected status check"); return .downloaded },
                readLocalVersion: { _ in Issue.record("Unexpected version check"); return 19 }
            )
        }
    }

    @Test(arguments: [AssetPack.Status(), [.downloaded, .outOfDate], .downloading])
    func sdkCompletionWithoutAnUnambiguousDownloadReportIsNotSuccess(_ status: AssetPack.Status) async {
        await confirmation { requested in
            var didRequest = false
            await #expect(throws: AssistCoreAIManagedPack.AcquisitionError.notConfirmed) {
                try await AssistCoreAIManagedPack.acquireExplicitly(
                    isSupported: true, expectedVersion: 19, lookup: { $0 }, identity: { ($0, 19) },
                    ensureAvailable: { _ in didRequest = true; requested() },
                    readStatus: { _ in didRequest ? status : [] },
                    readLocalVersion: { _ in Issue.record("Unexpected version check"); return 19 }
                )
            }
        }
    }

    @Test func aDownloadedButOlderLocalVersionIsNotSuccess() async {
        var requested = false
        await #expect(throws: AssistCoreAIManagedPack.AcquisitionError.versionMismatch) {
            try await AssistCoreAIManagedPack.acquireExplicitly(
                isSupported: true, expectedVersion: 19, lookup: { $0 }, identity: { ($0, 19) },
                ensureAvailable: { _ in requested = true },
                readStatus: { _ in requested ? .downloaded : [] }, readLocalVersion: { _ in 18 }
            )
        }
    }

    private enum CancellationPhase: CaseIterable { case beforeStart, lookup, beforeRequestStatus, acquisition, afterRequestStatus, version }

    @Test(arguments: CancellationPhase.allCases)
    private func cancellationCannotStartLaterStagesOrPublishASuccess(_ phase: CancellationPhase) async {
        let task = Task {
            var requested = false
            if phase == .beforeStart { withUnsafeCurrentTask { $0?.cancel() } }
            return try await AssistCoreAIManagedPack.acquireExplicitly(
                isSupported: true, expectedVersion: 19,
                lookup: { id in
                    #expect(phase != .beforeStart)
                    if phase == .lookup { withUnsafeCurrentTask { $0?.cancel() } }
                    return id
                },
                identity: { ($0, 19) },
                ensureAvailable: { _ in
                    #expect(phase == .acquisition || phase == .afterRequestStatus || phase == .version)
                    requested = true
                    if phase == .acquisition { withUnsafeCurrentTask { $0?.cancel() } }
                },
                readStatus: { _ in
                    if requested {
                        #expect(phase == .afterRequestStatus || phase == .version)
                        if phase == .afterRequestStatus { withUnsafeCurrentTask { $0?.cancel() } }
                        return .downloaded
                    }
                    #expect(phase != .beforeStart && phase != .lookup)
                    if phase == .beforeRequestStatus { withUnsafeCurrentTask { $0?.cancel() } }
                    return []
                },
                readLocalVersion: { _ in
                    #expect(phase == .version)
                    if phase == .version { withUnsafeCurrentTask { $0?.cancel() } }
                    return 19
                }
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func explicitRemovalOnlyTargetsTheFixedPackAndRechecksItsLocalStatus() async {
        let approved = "hazakura-coreai-gemma4-e4b-v2"
        var events: [String] = []
        let outcome = await AssistCoreAIManagedPack.removeExplicitly(
            isSupported: true, expectedVersion: 19,
            readStatus: { id in events.append("status:\(id)"); return events.count == 1 ? .downloaded : [] },
            readLocalVersion: { id in events.append("version:\(id)"); return 19 },
            remove: { id in events.append("remove:\(id)") }
        )
        #expect(events == ["status:\(approved)", "version:\(approved)", "remove:\(approved)", "status:\(approved)"])
        #expect(outcome == .noLongerReported)
    }

    @Test(arguments: [AssetPack.Status(), .downloading, .outOfDate, [.downloaded, .obsolete], .downloaded])
    func explicitRemovalDoesNotDeleteAnUnconfirmedVersion(_ status: AssetPack.Status) async {
        let outcome = await AssistCoreAIManagedPack.removeExplicitly(
            isSupported: true, expectedVersion: 19,
            readStatus: { _ in status }, readLocalVersion: { _ in 20 },
            remove: { _ in Issue.record("Must not remove an unconfirmed pack") }
        )
        #expect(outcome == (status == .downloaded ? .versionMismatch : .notLocallyConfirmed))
    }

    @Test(arguments: [AssetPack.Status.downloaded, .outOfDate, .downloading])
    func sdkRemovalReturnDoesNotProveThatThePackIsGone(_ remaining: AssetPack.Status) async {
        var sentRemoval = false
        let outcome = await AssistCoreAIManagedPack.removeExplicitly(
            isSupported: true, expectedVersion: 19,
            readStatus: { _ in sentRemoval ? remaining : .downloaded }, readLocalVersion: { _ in 19 },
            remove: { _ in sentRemoval = true }
        )
        #expect(sentRemoval)
        #expect(outcome == .outcomeUnconfirmed)
    }

    @Test func cancellationBeforeRemovalDoesNotCallTheSDKMutation() async {
        let task = Task {
            await AssistCoreAIManagedPack.removeExplicitly(
                isSupported: true, expectedVersion: 19,
                readStatus: { _ in .downloaded }, readLocalVersion: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 19
                }, remove: { _ in Issue.record("Must not remove after cancellation") }
            )
        }
        #expect(await task.value == .cancelledBeforeRemoval)
    }

    @Test func cancellationAtRemovalDoesNotClaimThatThePackWasPreserved() async {
        let task = Task {
            await AssistCoreAIManagedPack.removeExplicitly(
                isSupported: true, expectedVersion: 19, readStatus: { _ in .downloaded },
                readLocalVersion: { _ in 19 }, remove: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw CancellationError()
                }
            )
        }
        #expect(await task.value == .outcomeUnconfirmed)
    }

    @Test func cancellationDiscardsEvenADownloadedReply() async {
        let child = Task {
            try await AssistCoreAIManagedPack.inspectLocalStatus(isSupported: true) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .downloaded
            }
        }
        await #expect(throws: CancellationError.self) { try await child.value }
    }
}
