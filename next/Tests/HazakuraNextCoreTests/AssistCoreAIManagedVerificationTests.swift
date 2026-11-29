import BackgroundAssets
import CryptoKit
import Darwin
import Foundation
import System
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedVerificationTests {
    private static let packID = "hazakura-coreai-gemma4-e4b-v2"

    @Test func bracketsTheFixedPackReadWithLocalStatusAndVersionChecks() async throws {
        var events: [String] = []
        let outcome = try await AssistCoreAIManagedPack.verifyLocalPayload(
            isSupported: true, expectedVersion: 19,
            readStatus: { events.append("status:\($0)"); return .downloaded },
            readLocalVersion: { events.append("version:\($0)"); return 19 },
            verifyFiles: { events.append("verify:\($0)"); return true }
        )
        let id = Self.packID
        #expect(events == ["status:\(id)", "version:\(id)", "verify:\(id)", "status:\(id)", "version:\(id)"])
        #expect(outcome == .observedPinnedPayload(version: 19))
    }

    @Test(arguments: [18, 20])
    func rejectsVersionChangesAfterVerification(_ changedVersion: Int) async {
        var version = 19
        await #expect(throws: AssistCoreAIManagedPack.VerificationError.versionMismatch) {
            try await AssistCoreAIManagedPack.verifyLocalPayload(
                isSupported: true, expectedVersion: 19, readStatus: { _ in .downloaded },
                readLocalVersion: { _ in version }, verifyFiles: { _ in version = changedVersion; return true }
            )
        }
    }

    @Test(arguments: [nil, 0, -1] as [Int?])
    func requiresTrustedVersionBeforeConsultingTheManager(_ version: Int?) async {
        await #expect(throws: AssistCoreAIManagedPack.VerificationError.unconfiguredVersion) {
            try await AssistCoreAIManagedPack.verifyLocalPayload(
                isSupported: true, expectedVersion: version,
                readStatus: { _ in Issue.record("Unexpected status read"); return .downloaded },
                readLocalVersion: { _ in Issue.record("Unexpected revision read"); return 19 },
                verifyFiles: { _ in Issue.record("Unexpected file lookup"); return true }
            )
        }
    }

    @Test func rejectsWrongVersionBeforeOpeningFiles() async {
        await #expect(throws: AssistCoreAIManagedPack.VerificationError.versionMismatch) {
            try await AssistCoreAIManagedPack.verifyLocalPayload(
                isSupported: true, expectedVersion: 19, readStatus: { _ in .downloaded },
                readLocalVersion: { _ in 20 }, verifyFiles: { _ in Issue.record("Unexpected file lookup"); return true }
            )
        }
    }

    @Test func rejectsStaleStatusBeforeOpeningFiles() async {
        await #expect(throws: AssistCoreAIManagedPack.VerificationError.notDownloaded) {
            try await AssistCoreAIManagedPack.verifyLocalPayload(
                isSupported: true, expectedVersion: 19, readStatus: { _ in [.downloaded, .obsolete] },
                readLocalVersion: { _ in Issue.record("Unexpected revision read"); return 19 },
                verifyFiles: { _ in Issue.record("Unexpected file lookup"); return true }
            )
        }
    }

    @Test func cancellationDoesNotReturnVerifiedState() async {
        let task = Task {
            try await AssistCoreAIManagedPack.verifyLocalPayload(
                isSupported: true, expectedVersion: 19, readStatus: { _ in .downloaded },
                readLocalVersion: { _ in 19 }, verifyFiles: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                }
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func theProductionFileSetStartsWithThePinnedDescriptorAndStopsOnMismatch() throws {
        var requested: [String] = []
        let matched = try AssistCoreAIManagedPayload.verifyManagedFiles { path in
            requested.append(path)
            return try FileDescriptor.open("/dev/null", .readOnly)
        }
        #expect(!matched)
        #expect(requested == ["CoreAIModels/gemma-4-e4b-it-int4-provider-v2/hazakura-model.json"])
    }

    @Test func aMatchingDescriptorDoesNotTreatMissingWeightsAsVerified() throws {
        let fixture = try #require(Bundle.module.url(forResource: "Gemma4E4BV2Descriptor", withExtension: "json"))
        var requested: [String] = []
        #expect(throws: Errno.noSuchFileOrDirectory) {
            try AssistCoreAIManagedPayload.verifyManagedFiles { path in
                requested.append(path)
                guard requested.count == 1 else { throw Errno.noSuchFileOrDirectory }
                return try FileDescriptor.open(FilePath(fixture.path), .readOnly)
            }
        }
        let directory = "CoreAIModels/gemma-4-e4b-it-int4-provider-v2/"
        #expect(requested == [directory + "hazakura-model.json",
                              directory + "decoder/gemma4_e4b_qat_decode_int4linsym.aimodel/main.hash"])
    }

    @Test(arguments: ["match", "different", "oversized"])
    func verifiesOpenedRegularFilesWithoutUsingTheirPaths(_ variant: String) throws {
        let expected = Data("synthetic".utf8)
        let pin = AssistCoreAIManagedPayload.FilePin(
            path: "fixed.bin", byteCount: expected.count, sha256: SHA256.hash(data: expected).map {
                String(format: "%02x", $0)
            }.joined()
        )
        let file = URL.temporaryDirectory.appending(component: UUID().uuidString)
        let bytes = Data((variant == "match" ? "synthetic" : variant == "different" ? "different" : "synthetics").utf8)
        try bytes.write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        var opened: FileDescriptor?
        var original = stat()
        let matches = try AssistCoreAIManagedPayload.verifyManagedFiles([pin]) { name in
            #expect(name == "fixed.bin")
            let fd = try FileDescriptor.open(FilePath(file.path), .readOnly)
            opened = fd
            #expect(fstat(fd.rawValue, &original) == 0)
            return fd
        }
        #expect(matches == (variant == "match"))
        let fd = try #require(opened)
        var after = stat()
        let status = fstat(fd.rawValue, &after)
        // The number may have been reused by a parallel test. Do not read or seek it.
        #expect(status != 0 || after.st_dev != original.st_dev || after.st_ino != original.st_ino)
    }
}
