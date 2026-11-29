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
