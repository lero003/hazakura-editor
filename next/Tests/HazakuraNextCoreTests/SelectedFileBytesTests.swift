import Darwin
import Foundation
@testable import HazakuraNextCore
import Testing

struct SelectedFileBytesTests {
    @Test(arguments: [false, true])
    func rejectsGrowthAfterTheDescriptorWasInspected(pastLimit: Bool) throws {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-read-growth-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "sample.bin")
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
}
