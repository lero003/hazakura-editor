import CryptoKit
import Darwin
import Foundation
import System
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedStagingTests {
    @Test func stagesExactBytesAsAReadOnlyLeafAndBorrowsDescriptors() throws {
        let bytes = multiChunkBytes
        let pin = makePin("tables/model.v2-weights_1.bin", bytes: bytes)
        try withFixture(bytes: bytes) { fixture in
            let sourceBefore = try metadata(fixture.source)
            let directoryBefore = try metadata(fixture.directory)

            let staged = try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)

            try #require(staged)
            let sourceAfter = try metadata(fixture.source)
            let directoryAfter = try metadata(fixture.directory)
            #expect(sourceAfter.st_dev == sourceBefore.st_dev && sourceAfter.st_ino == sourceBefore.st_ino)
            #expect(directoryAfter.st_dev == directoryBefore.st_dev && directoryAfter.st_ino == directoryBefore.st_ino)
            let leaves = try fixture.leaves()
            let output = fixture.staging.appending(component: "model.v2-weights_1.bin")
            let stagedBytes = try Data(contentsOf: output)
            let mode = try permissions(of: output)
            #expect(leaves == ["model.v2-weights_1.bin"])
            #expect(stagedBytes == bytes)
            #expect(mode == 0o400)
        }
    }

    @Test func sameSizeHashMismatchLeavesNoFile() throws {
        let bytes = multiChunkBytes
        var changed = bytes
        let last = changed.index(before: changed.endIndex)
        changed[last] ^= 0xFF
        let pin = makePin("tables/weights.bin", bytes: bytes)
        try withFixture(bytes: changed) { fixture in
            let staged = try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)

            let leaves = try fixture.leaves()
            #expect(staged == false)
            #expect(leaves.isEmpty)
        }
    }

    @Test func existingRegularFileIsNotReplacedOrModified() throws {
        let bytes = Data([0x00, 0xFF])
        let pin = makePin("tables/weights.bin", bytes: bytes)
        try withFixture(bytes: bytes) { fixture in
            let existing = fixture.staging.appending(component: "weights.bin")
            let original = Data([0x31, 0x32])
            try original.write(to: existing, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: existing.path)

            // The collision contract does not prescribe an error type.
            #expect(throws: (any Error).self) {
                try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)
            }

            let leaves = try fixture.leaves()
            let existingBytes = try Data(contentsOf: existing)
            let existingMode = try permissions(of: existing)
            #expect(leaves == ["weights.bin"])
            #expect(existingBytes == original)
            #expect(existingMode == 0o600)
        }
    }

    @Test func existingSymlinkAndItsTargetAreNotModified() throws {
        let bytes = Data([0x00, 0xFF])
        let pin = makePin("tables/weights.bin", bytes: bytes)
        try withFixture(bytes: bytes) { fixture in
            let fm = FileManager.default
            let link = fixture.staging.appending(component: "weights.bin")
            let target = fixture.staging.deletingLastPathComponent().appending(component: "outside.bin")
            let original = Data([0x31, 0x32])
            try original.write(to: target, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: target.path)

            #expect(throws: (any Error).self) {
                try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)
            }

            let leaves = try fixture.leaves()
            let linkDestination = try fm.destinationOfSymbolicLink(atPath: link.path)
            let targetBytes = try Data(contentsOf: target)
            let targetMode = try permissions(of: target)
            #expect(leaves == ["weights.bin"])
            #expect(linkDestination == target.path)
            #expect(targetBytes == original)
            #expect(targetMode == 0o600)
        }
    }

    @Test(arguments: [0o750, 0o770])
    func rejectsStagingDirectoryWithGroupPermissions(_ mode: Int) throws {
        let bytes = Data([0x42])
        let pin = makePin("weights.bin", bytes: bytes)
        try withFixture(bytes: bytes) { fixture in
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: fixture.staging.path)
            let directoryMode = try permissions(of: fixture.staging)
            try #require(directoryMode == mode)

            #expect(throws: (any Error).self) {
                try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)
            }

            let leaves = try fixture.leaves()
            #expect(leaves.isEmpty)
        }
    }

    @Test(arguments: ["tables/", "tables/.", "tables/..", "tables/bad\0name"])
    func rejectsUnsafeStagingLeaf(_ path: String) throws {
        let bytes = Data([0x42])
        let pin = makePin(path, bytes: bytes)
        try withFixture(bytes: bytes) { fixture in
            #expect(throws: (any Error).self) {
                try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)
            }

            let leaves = try fixture.leaves()
            #expect(leaves.isEmpty)
        }
    }

    @Test func sourceReadFailureDoesNotLeaveAnOutput() throws {
        let bytes = Data([0x42])
        let pin = makePin("weights.bin", bytes: bytes)
        try withFixture(bytes: bytes, sourceAccess: .writeOnly) { fixture in
            #expect(throws: SelectedTextFile.ReadError.accessDenied) {
                try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)
            }
            let leaves = try fixture.leaves()
            #expect(leaves.isEmpty)
        }
    }

    @Test func cancelledBeforeStagingLeavesNoFile() async throws {
        let bytes = Data([0x42])
        let pin = makePin("weights.bin", bytes: bytes)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try withFixture(bytes: bytes) { fixture in
                    withUnsafeCurrentTask { $0?.cancel() }
                    #expect(throws: CancellationError.self) {
                        try AssistCoreAIManagedPayload.stageFile(pin, from: fixture.source, in: fixture.directory)
                    }
                    let leaves = try fixture.leaves()
                    #expect(leaves.isEmpty)
                }
            }
            try await group.waitForAll()
        }
    }

    private struct Fixture {
        let staging: URL
        let source: FileDescriptor
        let directory: FileDescriptor

        func leaves() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: staging.path)
        }
    }

    private var multiChunkBytes: Data {
        Data((0..<(2 * 32_768 + 13)).map { UInt8(truncatingIfNeeded: $0 ^ ($0 >> 8) ^ ($0 >> 16)) })
    }

    private func withFixture(
        bytes: Data, sourceAccess: FileDescriptor.AccessMode = .readOnly, _ body: (Fixture) throws -> Void
    ) throws {
        let fm = FileManager.default
        let root = URL.temporaryDirectory.appending(component: "hazakura-staging-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let staging = root.appending(component: "staging", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staging.path)
        let input = root.appending(component: "input.bin")
        try bytes.write(to: input, options: .withoutOverwriting)
        try withDescriptor(for: input, access: sourceAccess) { source in
            try withDescriptor(for: staging) { directory in
                try body(Fixture(staging: staging, source: source, directory: directory))
            }
        }
    }

    private func withDescriptor(
        for url: URL, access: FileDescriptor.AccessMode = .readOnly, _ body: (FileDescriptor) throws -> Void
    ) throws {
        let fd = try FileDescriptor.open(FilePath(url.path), access)
        let original = try metadata(fd)
        defer {
            // If a regression closes a borrowed descriptor, do not close a number reused by a parallel test.
            if let current = try? metadata(fd), current.st_dev == original.st_dev, current.st_ino == original.st_ino {
                try? fd.close()
            }
        }
        try body(fd)
    }

    private func metadata(_ fd: FileDescriptor) throws -> stat {
        var value = stat()
        guard Darwin.fstat(fd.rawValue, &value) == 0 else { throw Errno(rawValue: errno) }
        return value
    }

    private func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? NSNumber).intValue
    }

    private func makePin(_ path: String, bytes: Data) -> AssistCoreAIManagedPayload.FilePin {
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return .init(path: path, byteCount: bytes.count, sha256: digest)
    }
}
