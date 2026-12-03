import BackgroundAssets
import CryptoKit
import Darwin
import Foundation
import System
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedPackStagingTests {
    private static let packID = "hazakura-coreai-gemma4-e4b-v2"
    private static let version = 19
    private typealias VerificationError = AssistCoreAIManagedPack.VerificationError

    @Test func checksTheFixedPackBeforeStagingAndAgainBeforeUse() async throws {
        var events: [String] = []
        let staged = URL.temporaryDirectory.appending(component: "synthetic-tree", directoryHint: .isDirectory)
        let readStatus: (String) async -> AssetPack.Status = { id in
            events.append("status:\(id)")
            return .downloaded
        }
        let readVersion: (String) throws -> Int = { id in
            events.append("version:\(id)")
            return Self.version
        }
        let stage: (String, (URL) async throws -> Int) async throws -> Int = { id, consume in
            events.append("stage:\(id)")
            defer { events.append("stage-ended") }
            return try await consume(staged)
        }
        let use: (URL) async throws -> Int = { tree in
            events.append("use")
            #expect(tree == staged)
            return 42
        }
        let result = try await AssistCoreAIManagedPack.withStagedLocalPayload(
            isSupported: true, expectedVersion: Self.version,
            readStatus: readStatus, readLocalVersion: readVersion, stageFiles: stage, use: use
        )

        let id = Self.packID
        #expect(events == ["status:\(id)", "version:\(id)", "stage:\(id)", "status:\(id)", "version:\(id)",
                           "use", "stage-ended"])
        #expect(result == 42)
    }

    @Test func versionChangeDuringStagingPreventsUseAndRemovesTheTree() async throws {
        let fm = FileManager.default
        let resolved = try #require(URL.temporaryDirectory.withUnsafeFileSystemRepresentation {
            $0.flatMap { Darwin.realpath($0, nil) }
        })
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        let root = base.appending(component: "hazakura-pack-stage-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let parent = root.appending(component: "staging", directoryHint: .isDirectory)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        let source = root.appending(component: "input.bin")
        let bytes = Data([0x17, 0x23, 0xFF])
        try bytes.write(to: source, options: .withoutOverwriting)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let pin = AssistCoreAIManagedPayload.FilePin(path: "decoder/weights.bin", byteCount: bytes.count, sha256: digest)
        var localVersion = Self.version
        var stagedFile: URL?

        await #expect(throws: VerificationError.versionMismatch) {
            try await AssistCoreAIManagedPack.withStagedLocalPayload(
                isSupported: true, expectedVersion: Self.version,
                readStatus: { _ in .downloaded },
                readLocalVersion: { _ in localVersion },
                stageFiles: { _, consume in
                    try await AssistCoreAIManagedPayload.withStagedTree([pin], in: parent, openFile: { path in
                        try #require(path == pin.path)
                        return try FileDescriptor.open(FilePath(source.path), .readOnly)
                    }) { tree in
                        let file = tree.appending(path: pin.path, directoryHint: .notDirectory)
                        let stagedBytes = try Data(contentsOf: file)
                        try #require(stagedBytes == bytes)
                        stagedFile = file
                        localVersion += 1
                        return try await consume(tree)
                    }
                },
                use: { _ -> Void in Issue.record("Use entered after the pack version changed") }
            )
        }

        let file = try #require(stagedFile)
        #expect(fm.fileExists(atPath: file.path) == false)
        let remaining = try fm.contentsOfDirectory(atPath: parent.path)
        #expect(remaining.isEmpty)
    }

    @Test(arguments: [false, true])
    func transfersOnlyTheReadOnlyPinnedFileIfThePackVersionStaysCurrent(versionChanges: Bool) async throws {
        let fm = FileManager.default
        let resolved = try #require(URL.temporaryDirectory.withUnsafeFileSystemRepresentation {
            $0.flatMap { Darwin.realpath($0, nil) }
        })
        let base = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        let root = base.appending(component: "hazakura-pack-transfer-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let parent = root.appending(component: "staging", directoryHint: .isDirectory)
        try fm.createDirectory(at: parent, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let source = root.appending(component: "input.bin")
        let bytes = Data([0x17, 0x23, 0xFF])
        try bytes.write(to: source, options: .withoutOverwriting)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let pin = AssistCoreAIManagedPayload.FilePin(path: "decoder/weights.bin", byteCount: bytes.count, sha256: digest)
        var localVersion = Self.version
        var stagedRoot: URL?
        var useCount = 0

        let result: Result<Data, any Error>
        do {
            result = .success(try await AssistCoreAIManagedPack.withVerifiedLocalStage(
                isSupported: true, expectedVersion: Self.version,
                readStatus: { _ in .downloaded },
                readLocalVersion: { _ in localVersion },
                stageFiles: { id, consume in
                    #expect(id == Self.packID)
                    return try await AssistCoreAIManagedPayload.withTransferStage([pin], in: parent, openFile: { path in
                        try #require(path == pin.path)
                        return try FileDescriptor.open(FilePath(source.path), .readOnly)
                    }) { stage in
                        stagedRoot = stage.root
                        if versionChanges { localVersion += 1 }
                        return try await consume(stage)
                    }
                },
                use: { (stage: AssistCoreAIManagedPayload.TransferStage) -> Data in
                    useCount += 1
                    let descriptor = try stage.open(pin)
                    defer { try? descriptor.close() }
                    let flags = fcntl(descriptor.rawValue, F_GETFL)
                    #expect(flags >= 0 && (flags & O_ACCMODE) == O_RDONLY)
                    var received = [UInt8](repeating: 0, count: bytes.count + 1)
                    let count = received.withUnsafeMutableBytes { Darwin.read(descriptor.rawValue, $0.baseAddress, $0.count) }
                    try #require(count == bytes.count)
                    return Data(received.prefix(count))
                }
            ))
        } catch {
            result = .failure(error)
        }

        let stage = try #require(stagedRoot)
        #expect(fm.fileExists(atPath: stage.path) == false)
        #expect(try fm.contentsOfDirectory(atPath: parent.path).isEmpty)
        #expect(useCount == (versionChanges ? 0 : 1))
        if versionChanges {
            #expect(throws: VerificationError.versionMismatch) { try result.get() }
        } else {
            #expect(try result.get() == bytes)
        }
    }

    private enum Rejection: CaseIterable {
        case unsupported, missingVersion, nonpositiveVersion, mismatchedVersion
    }

    @Test(arguments: Rejection.allCases)
    private func rejectsAnIneligiblePackBeforeStaging(_ rejection: Rejection) async {
        let id = Self.packID
        let (supported, expectedVersion, error, expectedEvents): (Bool, Int?, VerificationError, [String]) =
            switch rejection {
            case .unsupported: (false, Self.version, .unsupported, [])
            case .missingVersion: (true, nil, .unconfiguredVersion, [])
            case .nonpositiveVersion: (true, 0, .unconfiguredVersion, [])
            case .mismatchedVersion: (true, Self.version, .versionMismatch, ["status:\(id)", "version:\(id)"])
            }
        var events: [String] = []

        await #expect(throws: error) {
            try await AssistCoreAIManagedPack.withStagedLocalPayload(
                isSupported: supported, expectedVersion: expectedVersion,
                readStatus: { id in
                    events.append("status:\(id)")
                    return .downloaded
                },
                readLocalVersion: { id in
                    events.append("version:\(id)")
                    return Self.version - 1
                },
                stageFiles: { id, _ in events.append("stage:\(id)") },
                use: { _ in events.append("use") }
            )
        }

        #expect(events == expectedEvents)
    }

    private enum UseError: Error, Equatable {
        case deliberateFailure(code: Int)
    }

    @Test func passesTheUseErrorThroughUnchanged() async {
        let staged = URL.temporaryDirectory.appending(component: "synthetic-tree", directoryHint: .isDirectory)
        let failure = UseError.deliberateFailure(code: 42)

        await #expect(throws: failure) {
            try await AssistCoreAIManagedPack.withStagedLocalPayload(
                isSupported: true, expectedVersion: Self.version,
                readStatus: { _ in .downloaded },
                readLocalVersion: { _ in Self.version },
                stageFiles: { _, consume in try await consume(staged) },
                use: { tree -> Void in
                    #expect(tree == staged)
                    throw failure
                }
            )
        }
    }

    private enum CancellationPoint: CaseIterable, Sendable {
        case beforeStagedCallback, postStageVersionRead
    }

    @Test(arguments: CancellationPoint.allCases)
    private func cancellationPreventsUseOfTheStagedTree(_ point: CancellationPoint) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                let staged = URL.temporaryDirectory.appending(component: "synthetic-tree", directoryHint: .isDirectory)
                var didStage = false
                var cancellationTriggered = false

                await #expect(throws: CancellationError.self) {
                    try await AssistCoreAIManagedPack.withStagedLocalPayload(
                        isSupported: true, expectedVersion: Self.version,
                        readStatus: { _ in .downloaded },
                        readLocalVersion: { _ in
                            if didStage && point == .postStageVersionRead {
                                cancellationTriggered = true
                                withUnsafeCurrentTask { $0?.cancel() }
                            }
                            return Self.version
                        },
                        stageFiles: { _, consume in
                            didStage = true
                            if point == .beforeStagedCallback {
                                cancellationTriggered = true
                                withUnsafeCurrentTask { $0?.cancel() }
                            }
                            try await consume(staged)
                        },
                        use: { _ -> Void in Issue.record("Use entered after cancellation") }
                    )
                }

                #expect(cancellationTriggered)
            }
        }
    }
}
