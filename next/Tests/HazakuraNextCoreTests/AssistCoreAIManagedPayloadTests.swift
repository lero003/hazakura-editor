import CryptoKit
import Darwin
import Foundation
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedPayloadTests {
    @Test func pinnedDescriptorAloneIsNotAPinnedPayload() async throws {
        try await withRoot { root in
            let fixture = try #require(Bundle.module.url(forResource: "Gemma4E4BV2Descriptor", withExtension: "json"))
            try FileManager.default.copyItem(at: fixture, to: root.appending(component: "hazakura-model.json"))
            try #require(try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: root))
            await #expect(throws: SelectedTextFile.ReadError.accessDenied) {
                try await AssistCoreAIManagedPayload.verifyMaterializedFiles(in: root)
            }
        }
    }

    @Test func verifiesEveryExpectedFileWithoutReadingUnlistedFiles() async throws {
        try await withRoot { root in
            let header = Data("header".utf8)
            let body = Data(repeating: 42, count: 65_549)
            try header.write(to: root.appending(component: "header.json"))
            let tables = root.appending(component: "tables", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: tables, withIntermediateDirectories: false)
            let file = tables.appending(component: "body.bin")
            try body.write(to: file)
            // A dangling, unlisted link is not part of the fixed read list.
            try FileManager.default.createSymbolicLink(at: root.appending(component: "unlisted"),
                                                       withDestinationURL: root.appending(component: "missing"))
            let files = [pin("header.json", header), pin("tables/body.bin", body)]
            #expect(try AssistCoreAIManagedPayload.verify(files, in: root))

            var changed = body
            changed[changed.startIndex] = 43
            try changed.write(to: file)
            #expect(try AssistCoreAIManagedPayload.verify(files, in: root) == false)
            try body.dropLast().write(to: file)
            #expect(try AssistCoreAIManagedPayload.verify(files, in: root) == false)
            try (body + Data([42])).write(to: file)
            #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try AssistCoreAIManagedPayload.verify(files, in: root)
            }
        }
    }

    @Test func refusesLinkInAnExpectedNestedPath() async throws {
        try await withRoot { root in
            let target = root.appending(component: "actual", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            let data = Data([42])
            try data.write(to: target.appending(component: "body.bin"))
            try FileManager.default.createSymbolicLink(at: root.appending(component: "tables"), withDestinationURL: target)
            #expect(throws: SelectedTextFile.ReadError.accessDenied) {
                try AssistCoreAIManagedPayload.verify([pin("tables/body.bin", data)], in: root)
            }
        }
    }

    @Test(arguments: ["../file", "/file", "tables/../file", "tables//file", "tables/%2E%2E/file"])
    func rejectsInvalidRelativePaths(_ path: String) async throws {
        try await withRoot { root in
            #expect(throws: SelectedTextFile.ReadError.invalidLocation) {
                try AssistCoreAIManagedPayload.verify([pin(path, Data([42]))], in: root)
            }
        }
    }

    @Test(arguments: [".", ".."])
    func rejectsDotComponentsBeforeACombiningMark(_ dot: String) async throws {
        let root = try #require(URL(string: "file:///pack/\(dot)/%CC%81folder"))
        await #expect(throws: SelectedTextFile.ReadError.invalidLocation) {
            try await AssistCoreAIManagedPayload.verifyMaterializedFiles(in: root)
        }
    }

    @Test func rejectsAnUndecodableFileURLHost() async throws {
        let root = try #require(URL(string: "file://%FF/pack"))
        await #expect(throws: SelectedTextFile.ReadError.invalidLocation) {
            try await AssistCoreAIManagedPayload.verifyMaterializedFiles(in: root)
        }
    }

    private func pin(_ path: String, _ data: Data) -> AssistCoreAIManagedPayload.FilePin {
        .init(path: path, byteCount: data.count, sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    private func withRoot(_ body: (URL) async throws -> Void) async throws {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(component: "hazakura-payload-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }
}
