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
            let accepted = try await AssistCoreAIManagedPayload.verifyMaterializedFiles(in: root)
            #expect(accepted == false)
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

    @Test func assetSetAcceptsExactInventoryWithoutManifest() async throws {
        try await withAssetSet { root, files in
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted)
        }
    }

    @Test func checksTheInventoryRootBeforeReadingThePinnedPayload() async throws {
        try await withAssetSet { root, files in
            var info = stat()
            let status = root.withUnsafeFileSystemRepresentation { pathname in
                pathname.map { fstatat(AT_FDCWD, $0, &info, AT_SYMLINK_NOFOLLOW_ANY) } ?? -1
            }
            try #require(status == 0)
            // If the check runs after hashing, this oversized file would throw .tooLarge instead.
            try Data([42, 42]).write(to: root.appending(path: "tables/body.bin"))
            #expect(throws: AssistCoreAIExternalRegistration.Failure.selectionChanged) {
                try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root) { observedRoot in
                    #expect(observedRoot == SelectedTextFile.Version(info))
                    throw AssistCoreAIExternalRegistration.Failure.selectionChanged
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func rejectsVersionChangeWithoutChangingAssetNames(replaceFile: Bool) async throws {
        try await withAssetSet { root, files in
            let inventory = try AssistCoreAIAssetInventory(paths: files.map { try $0.pathComponents() })
            let body = root.appending(path: "tables/body.bin")
            let accepted = try inventory.verifyingUnchanged(in: root) { observed in
                let hash = try SelectedFileBytes.hashLocalFile(from: body, byteLimit: 1)
                try #require(observed["/tables/body.bin"] == hash.version)
                if replaceFile {
                    // The replacement has the same bytes, but it is not the same file.
                    try Data([42]).write(to: body, options: .atomic)
                } else {
                    // No entry changes; only the version of the nested file changes.
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)],
                                                          ofItemAtPath: body.path)
                }
                return true
            }
            #expect(!accepted)
            // Both the names and the expected contents still match in a fresh verification.
            let fresh = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(fresh)
        }
    }

    @Test func assetSetRejectsMissingPinnedFile() async throws {
        try await withAssetSet { root, files in
            try FileManager.default.removeItem(at: root.appending(path: "tables/body.bin"))
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test(arguments: ["extra.bin", ".hidden", "tables/extra.bin", "tables/hazakura-resource-manifest.json"])
    func assetSetRejectsUnexpectedFile(_ path: String) async throws {
        try await withAssetSet { root, files in
            try Data("{}".utf8).write(to: root.appending(path: path))
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test(arguments: ["empty", "tables/empty"])
    func assetSetRejectsUnexpectedEmptyDirectory(_ path: String) async throws {
        try await withAssetSet { root, files in
            try FileManager.default.createDirectory(at: root.appending(path: path, directoryHint: .isDirectory),
                                                    withIntermediateDirectories: false)
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test(arguments: ["Tables/body.bin", "tables/Body.bin"])
    func assetSetRejectsCaseOnlyMismatch(_ onDiskBodyPath: String) async throws {
        try await withAssetSet(onDiskBodyPath: onDiskBodyPath) { root, files in
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test(arguments: ["tables", "tables/body.bin"])
    func assetSetRejectsSymlinkAtExpectedPath(_ path: String) async throws {
        try await withAssetSet { root, files in
            let entry = root.appending(path: path)
            // Keep the original target inside the temporary fixture but outside the inventory.
            let target = root.deletingLastPathComponent().appending(path: "link-target")
            try FileManager.default.moveItem(at: entry, to: target)
            try FileManager.default.createSymbolicLink(at: entry, withDestinationURL: target)
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test func assetSetAcceptsManifestAtSizeLimitWithoutReadingIt() async throws {
        try await withAssetSet { root, files in
            let manifest = root.appending(path: "hazakura-resource-manifest.json")
            // Deliberately not JSON and unreadable by a non-root process. Metadata still works.
            try Data(repeating: 0xFF, count: 512 * 1024).write(to: manifest)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: manifest.path)
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted)
        }
    }

    @Test func assetSetRejectsOversizedManifest() async throws {
        try await withAssetSet { root, files in
            let manifest = root.appending(path: "hazakura-resource-manifest.json")
            let json = Data("{}".utf8)
            let size = 512 * 1024 + 1
            try (json + Data(repeating: 0x20, count: size - json.count)).write(to: manifest)
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test func assetSetRejectsManifestSymlink() async throws {
        try await withAssetSet { root, files in
            let manifest = root.appending(path: "hazakura-resource-manifest.json")
            try FileManager.default.createSymbolicLink(at: manifest, withDestinationURL: root.appending(path: "header.json"))
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test func assetSetRejectsDirectoryNamedAsManifest() async throws {
        try await withAssetSet { root, files in
            let manifest = root.appending(path: "hazakura-resource-manifest.json", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: manifest, withIntermediateDirectories: false)
            let accepted = try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            #expect(accepted == false)
        }
    }

    @Test(.enabled(if: Darwin.geteuid() != 0, "Root can list directories without read permission."))
    func assetSetThrowsWhenExpectedDirectoryCannotBeListed() async throws {
        try await withAssetSet { root, files in
            let tables = root.appending(path: "tables", directoryHint: .isDirectory)
            let fm = FileManager.default
            try fm.setAttributes([.posixPermissions: 0o300], ofItemAtPath: tables.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tables.path) }
            try #require(fm.isReadableFile(atPath: tables.path) == false)
            // The error representation is not part of the inventory API contract.
            #expect(throws: (any Error).self) {
                try AssistCoreAIManagedPayload.verifyAssetSet(files, in: root)
            }
        }
    }

    private func withAssetSet(
        onDiskBodyPath: String = "tables/body.bin",
        _ body: (URL, [AssistCoreAIManagedPayload.FilePin]) throws -> Void
    ) async throws {
        try await withRoot { fixture in
            let root = fixture.appending(path: "assets", directoryHint: .isDirectory)
            let bodyFile = root.appending(path: onDiskBodyPath)
            try FileManager.default.createDirectory(at: bodyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let header = Data("{}".utf8)
            let bytes = Data([42])
            try header.write(to: root.appending(path: "header.json"))
            try bytes.write(to: bodyFile)
            try body(root, [pin("header.json", header), pin("tables/body.bin", bytes)])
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
