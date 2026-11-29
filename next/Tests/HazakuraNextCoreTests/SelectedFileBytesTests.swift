import CryptoKit
import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct SelectedFileBytesTests {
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
