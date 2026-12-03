import Darwin
import Foundation
import Testing
@testable import HazakuraNextCore

struct AssistCoreAIManagedDescriptorTests {
    @Test func pinnedDescriptorMatches() throws {
        #expect(AssistCoreAIManagedDescriptor.matchesPinnedBytes(try fixture()))
    }

    @Test func reformattedButEquivalentJSONDoesNotMatch() throws {
        let pinned = try fixture()
        let equivalent = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: pinned))
        try #require(pinned != equivalent)
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(equivalent))
    }

    @Test func conflictingModelDeclarationDoesNotMatch() throws {
        let pinned = try fixture()
        let duplicate = Data(#"{"modelId":"other-model","#.utf8) + pinned.dropFirst()
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(duplicate))
    }

    @Test func sameLengthChangeDoesNotMatch() throws {
        var pinned = try fixture()
        let field = try #require(pinned.range(of: Data("manual-review-required".utf8)))
        pinned[field.lowerBound] = 77
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(pinned))
    }

    @Test func shortenedOrExtendedDescriptorDoesNotMatch() throws {
        let pinned = try fixture()
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(pinned.dropLast()))
        #expect(!AssistCoreAIManagedDescriptor.matchesPinnedBytes(pinned + Data([10])))
    }

    @Test func checksOnlyTheFixedDescriptorInTheMaterializedFolder() async throws {
        try await withTestFolder { root in
            let bytes = try fixture()
            try bytes.write(to: root.appending(path: "other.json"))
            await #expect(throws: SelectedTextFile.ReadError.accessDenied) {
                try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: root)
            }
            let descriptor = root.appending(path: "hazakura-model.json")
            try bytes.write(to: descriptor)
            #expect(try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: root))
            var modified = bytes
            modified[modified.startIndex] = 32
            try modified.write(to: descriptor)
            #expect(try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: root) == false)
        }
    }

    @Test func rejectsOversizeDescriptor() async throws {
        try await withTestFolder { root in
            let oversized = try fixture() + Data([10])
            try oversized.write(to: root.appending(path: "hazakura-model.json"))
            await #expect(throws: SelectedTextFile.ReadError.tooLarge) {
                try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: root)
            }
        }
    }

    @Test func rejectsLinkedDescriptorAndLinkedFolder() async throws {
        try await withTestFolder { root in
            let real = root.appending(path: "real", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: false)
            let descriptor = real.appending(path: "hazakura-model.json")
            try fixture().write(to: descriptor)
            let alias = root.appending(path: "alias")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
            try FileManager.default.createSymbolicLink(at: root.appending(path: "hazakura-model.json"),
                                                       withDestinationURL: descriptor)
            for folder in [root, alias] {
                await #expect(throws: SelectedTextFile.ReadError.accessDenied) {
                    try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: folder)
                }
            }
        }
    }

    @Test func rejectsDirectoryInPlaceOfDescriptor() async throws {
        try await withTestFolder { root in
            let directory = root.appending(path: "hazakura-model.json", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            await #expect(throws: SelectedTextFile.ReadError.notRegularFile) {
                try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: root)
            }
        }
    }

    @Test func cancelledReadDoesNotReturnAMatchOrLocationError() async throws {
        try await withTestFolder { root in
            try fixture().write(to: root.appending(path: "hazakura-model.json"))
            let invalidRoot = try #require(URL(string: "https://example.invalid/pack"))
            for url in [root, invalidRoot] {
                let check = Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: url)
                }
                await #expect(throws: CancellationError.self) { try await check.value }
            }
        }
    }

    @Test(arguments: ["https://example.invalid/pack", "file://example.invalid/pack",
                      "file:///pack?query=1", "file:///pack#fragment", "file:///pack/%2E%2E/other"])
    func rejectsUnsupportedRootURLForms(value: String) async throws {
        let url = try #require(URL(string: value))
        await #expect(throws: SelectedTextFile.ReadError.invalidLocation) {
            try await AssistCoreAIManagedDescriptor.verifyMaterializedDescriptor(in: url)
        }
    }

    private func withTestFolder(_ body: (URL) async throws -> Void) async throws {
        let resolved = FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation { path in
            path.flatMap { Darwin.realpath($0, nil) }
        }
        let canonical = try #require(resolved)
        defer { free(canonical) }
        let folder = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appending(path: "hazakura-managed-descriptor-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    private func fixture() throws -> Data {
        let url = try #require(Bundle.module.url(forResource: "Gemma4E4BV2Descriptor", withExtension: "json"))
        return try Data(contentsOf: url)
    }
}
