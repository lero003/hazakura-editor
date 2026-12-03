import CryptoKit
import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct SelectedFileBytesTests {
    @Test(arguments: [IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT, IOPOL_MATERIALIZE_DATALESS_FILES_ON])
    func suppressesMaterializationThroughSuccessfulReadAndRevalidation(priorPolicy: Int32) throws {
        try withTestFile { url in
            let expectedBytes = Data("原稿\r\n".utf8)
            try expectedBytes.write(to: url)
            let expectedVersion = try observedVersion(at: url)

            try withThreadMaterializationPolicy(priorPolicy) {
                let bytes = try SelectedFileBytes.withNonMaterializingSelectedDescriptor(from: url, beforeOpen: {
                    #expect(threadMaterializationPolicy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                }) { fd, before, revalidate in
                    #expect(threadMaterializationPolicy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                    let (bytes, version) = try SelectedFileBytes.readPinned(
                        fd, before: before, byteLimit: expectedBytes.count
                    )
                    #expect(version == expectedVersion)
                    #expect(threadMaterializationPolicy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                    try revalidate(version)
                    #expect(threadMaterializationPolicy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                    return bytes
                }
                #expect(threadMaterializationPolicy() == priorPolicy)
                #expect(bytes == expectedBytes)
            }
        }
    }

    @Test func restoresThreadPolicyWhenReadThrows() throws {
        try withTestFile { url in
            try Data([1, 2]).write(to: url)
            let priorPolicy = IOPOL_MATERIALIZE_DATALESS_FILES_ON

            try withThreadMaterializationPolicy(priorPolicy) {
                #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                    try SelectedFileBytes.withNonMaterializingSelectedDescriptor(from: url) { fd, before, _ in
                        #expect(threadMaterializationPolicy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                        _ = try SelectedFileBytes.readPinned(fd, before: before, byteLimit: 1)
                    }
                }
                #expect(threadMaterializationPolicy() == priorPolicy)
            }
        }
    }

    @Test func restoresThreadPolicyWhenCancelledBeforeOpen() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Cancel only the child doing the read; its policy checks and cleanup stay synchronous.
            group.addTask {
                try withTestFile { url in
                    try Data([1]).write(to: url)
                    let priorPolicy = IOPOL_MATERIALIZE_DATALESS_FILES_ON

                    try withThreadMaterializationPolicy(priorPolicy) {
                        #expect(throws: CancellationError.self) {
                            try SelectedFileBytes.withNonMaterializingSelectedDescriptor(from: url, beforeOpen: {
                                #expect(threadMaterializationPolicy() == IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                                withUnsafeCurrentTask { $0?.cancel() }
                            }) { _, _, _ in
                                Issue.record("Cancellation before open must not enter the read body.")
                            }
                        }
                        #expect(threadMaterializationPolicy() == priorPolicy)
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func rejectsSamePathReplacementBeforeEnteringReadBody() throws {
        try withTestFile { url in
            let replacement = url.deletingLastPathComponent().appending(path: "replacement.bin")
            let bytes = Data([1, 2, 3])
            try bytes.write(to: url)
            try bytes.write(to: replacement)
            let selectedVersion = try observedVersion(at: url)
            let replacementVersion = try observedVersion(at: replacement)
            try #require(selectedVersion.identifiesSameObject(as: replacementVersion) == false)

            #expect(throws: SelectedTextFile.ReadError.changedWhileReading) {
                try SelectedFileBytes.withSelectedDescriptor(from: url, beforeOpen: {
                    // Both names already exist on the same volume, backed by separate inodes.
                    let result = Darwin.rename(replacement.path, url.path)
                    try #require(result == 0)
                }) { _, _, _ in
                    Issue.record("A replacement inode must not reach the read body, even with identical bytes.")
                }
            }
            let publishedVersion = try observedVersion(at: url)
            #expect(publishedVersion.identifiesSameObject(as: replacementVersion))
        }
    }

    @Test func readsFreshVersionWhenSameObjectChangesBeforeOpen() throws {
        try withTestFile { url in
            try Data([1]).write(to: url)
            let selectedVersion = try observedVersion(at: url)
            let updatedBytes = Data([2])
            let (bytes, version) = try SelectedFileBytes.withSelectedDescriptor(from: url, beforeOpen: {
                let writer = try FileHandle(forWritingTo: url)
                defer { try? writer.close() }
                try writer.write(contentsOf: updatedBytes)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_147_000_000)],
                                                      ofItemAtPath: url.path)
            }) { fd, before, revalidate in
                let (bytes, version) = try SelectedFileBytes.readPinned(fd, before: before, byteLimit: 1)
                try revalidate(version)
                return (bytes, version)
            }
            #expect(bytes == updatedBytes)
            #expect(version.identifiesSameObject(as: selectedVersion))
            #expect(version != selectedVersion)
            #expect(try observedVersion(at: url) == version)
        }
    }

    @Test func rejectsSameObjectVersionChangeAfterReading() throws {
        try withTestFile { url in
            try Data([1]).write(to: url)
            try SelectedFileBytes.withSelectedDescriptor(from: url) { fd, before, revalidate in
                let (_, version) = try SelectedFileBytes.readPinned(fd, before: before, byteLimit: 1)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_147_000_000)],
                                                      ofItemAtPath: url.path)
                let updatedVersion = try observedVersion(at: url)
                try #require(updatedVersion != version)
                try #require(updatedVersion.identifiesSameObject(as: version))
                #expect(throws: SelectedTextFile.ReadError.changedWhileReading) { try revalidate(version) }
            }
        }
    }

    @Test(arguments: [false, true])
    func rejectsGrowthAfterTheDescriptorWasInspected(pastLimit: Bool) throws {
        try withTestFile { url in
            try checkGrowth(of: url, pastLimit: pastLimit)
        }
    }

    @Test(arguments: [0, 13, 32_768, 65_549])
    func hashesLocalFileInChunks(count: Int) throws {
        let limit = count == 13 ? 32_768 : count
        try withTestFile { url in
            let bytes = Data((0..<count).map { UInt8(truncatingIfNeeded: $0 / 127 + $0) })
            try bytes.write(to: url)
            let result = try SelectedFileBytes.hashLocalFile(from: url, byteLimit: limit)
            #expect(result.byteCount == count)
            #expect(result.digest == SHA256.hash(data: bytes))
        }
    }

    @Test func rejectsOversizeFileInsteadOfReturningPrefixDigest() throws {
        try withTestFile { url in
            try Data(repeating: 7, count: 32 * 1024 + 1).write(to: url)
            #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try SelectedFileBytes.hashLocalFile(from: url, byteLimit: 32 * 1024)
            }
        }
    }

    private func checkGrowth(of url: URL, pastLimit: Bool) throws {
        try Data([1]).write(to: url)
        let limit = 32 * 1024
        let expected: SelectedTextFile.ReadError = pastLimit ? .tooLarge : .changedWhileReading
        try SelectedFileBytes.withSelectedDescriptor(from: url) { fd, before, _ in
            try #require(before.st_size == 1)
            let writer = try FileHandle(forWritingTo: url)
            defer { try? writer.close() }
            try writer.seekToEnd()
            // With the same inode still open, grow it only after the initial stat.
            try writer.write(contentsOf: Data(repeating: 2, count: pastLimit ? limit : limit - 1))
            #expect(throws: expected) { try SelectedFileBytes.readPinned(fd, before: before, byteLimit: limit) }
        }
    }

    private func threadMaterializationPolicy() -> Int32 {
        Darwin.getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
    }

    // Keep the policy setup, exercise, and cleanup on the same thread, without suspension.
    private func withThreadMaterializationPolicy(_ policy: Int32, _ body: () throws -> Void) throws {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let scope = IOPOL_SCOPE_THREAD
        let initial = threadMaterializationPolicy()
        try #require(initial >= 0)
        defer {
            #expect(Darwin.setiopolicy_np(type, scope, initial) == 0)
            #expect(threadMaterializationPolicy() == initial)
        }
        try #require(Darwin.setiopolicy_np(type, scope, policy) == 0)
        try #require(threadMaterializationPolicy() == policy)
        try body()
    }

    private func observedVersion(at url: URL) throws -> SelectedTextFile.Version {
        var info = stat()
        let result = url.withUnsafeFileSystemRepresentation { pathname in
            guard let pathname else { return -1 as Int32 }
            return fstatat(AT_FDCWD, pathname, &info, AT_SYMLINK_NOFOLLOW_ANY)
        }
        try #require(result == 0)
        return SelectedTextFile.Version(info)
    }

    private func withTestFile(_ body: (URL) throws -> Void) throws {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-file-bytes-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "sample.bin"))
    }
}
