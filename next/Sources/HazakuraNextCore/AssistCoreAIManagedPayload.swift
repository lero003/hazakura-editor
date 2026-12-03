import CryptoKit
import Foundation
import System

/// Checks the listed bytes of the fixed E4B v2 candidate. Verification does not
/// authorize loading. Staging lends a private URL to a cooperating consumer for
/// one call; the caller establishes asset provenance.
package enum AssistCoreAIManagedPayload {
    struct FilePin: Sendable {
        let path: String
        let byteCount: Int
        let sha256: String

        func matches(byteCount: Int, digest: SHA256.Digest) -> Bool {
            byteCount == self.byteCount
                && digest.map { String(format: "%02x", $0) }.joined() == sha256
        }

        func pathComponents() throws -> [Substring] {
            let components = path.split(separator: "/", omittingEmptySubsequences: false)
            guard !components.isEmpty, components.allSatisfy({ component in
                !component.isEmpty && component != "." && component != ".."
                    && component.utf8.allSatisfy {
                        switch $0 {
                        case 45, 46, 48...57, 65...90, 95, 97...122: true // [-.0-9A-Z_a-z]
                        default: false
                        }
                    }
            }) else { throw SelectedTextFile.ReadError.invalidLocation }
            return components
        }
    }

    // Fixed entries from gemma4-e4b-resource-manifest.json (2026.09.22.1).
    // Check the small descriptor first. The on-disk pack cannot supply its own pins.
    static let descriptor = FilePin(path: "hazakura-model.json", byteCount: 2_089,
                                    sha256: "012c690a1ebb79514d6b7ddc7a896ed241e1ffb13e57f5ce4e9e128328248db0")
    static let pinnedFiles: [FilePin] = [
        descriptor,
        .init(path: "decoder/gemma4_e4b_qat_decode_int4linsym.aimodel/main.hash", byteCount: 32,
              sha256: "acaa33bbaa209650625b9c0909f12ffea1544457eeb5b8ca049083400e11f892"),
        .init(path: "decoder/gemma4_e4b_qat_decode_int4linsym.aimodel/main.mlirb", byteCount: 3_957_013_772,
              sha256: "e43dd56383eb2b21088e0a166330b656384a5f0380cea714aafedd2edafa9def"),
        .init(path: "decoder/gemma4_e4b_qat_decode_int4linsym.aimodel/metadata.json", byteCount: 105,
              sha256: "828b689f54264e4f44064f44a89643194de03a943bffa07bf72fecb358d262f4"),
        .init(path: "decoder/metadata.json", byteCount: 638,
              sha256: "929218de84239c9f4c48092cf2e166504ca4d828da43a81d3a2408d3472b60b7"),
        .init(path: "decoder/tokenizer/chat_template.jinja", byteCount: 18_569,
              sha256: "0a2c8073c878ab1da004bee933a998606537bbb62016310352c7285c3f01c5b5"),
        .init(path: "decoder/tokenizer/generation_config.json", byteCount: 203,
              sha256: "b69207f9be617e982d13cc273cce6fd88c98dda99a4bdc5e2d52ffe0a0d9f0a9"),
        .init(path: "decoder/tokenizer/tokenizer_config.json", byteCount: 3_729,
              sha256: "3ab5c7b94dc97d65ca7064496fa69b88ff875378e1cb7ee3e43070c3a8170999"),
        .init(path: "decoder/tokenizer/tokenizer.json", byteCount: 32_169_626,
              sha256: "cc8d3a0ce36466ccc1278bf987df5f71db1719b9ca6b4118264f45cb627bfe0f"),
        .init(path: "LICENSE-APACHE-2.0.txt", byteCount: 11_357,
              sha256: "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4"),
        .init(path: "tables/embed_per_layer.i8", byteCount: 2_818_572_288,
              sha256: "891f77177b4ab317e5562b6684c5f7825cd5795a9c4b26f97af121ebf4bb7ccb"),
        .init(path: "tables/embed_per_layer.scale.f32", byteCount: 1_048_576,
              sha256: "512d9d0a2b089ae37594ce80e848a08e1b5a6b3f40014a32333e6d191a9b6131"),
        .init(path: "tables/meta.json", byteCount: 390,
              sha256: "c35f5a2974d24ec75ffcf17fa35a458c88d72712f65e0a0457e6ff706537deb5"),
        .init(path: "THIRD_PARTY_MODEL_NOTICE.md", byteCount: 1_209,
              sha256: "d8295b4cfa2c0304d71e061954857de1c2a827b6b937aaad6968f4ad0d9ee7c2"),
    ]

    // Match the archive's directoryDestination, not the SDK's merged URL namespace.
    private static let managedDirectory = "CoreAIModels/gemma-4-e4b-it-int4-provider-v2/"

    /// Verifies the listed payload through independently opened pack-scoped
    /// descriptors. This cannot enumerate the pack or bind the files to a snapshot.
    static func verifyManagedFiles(_ openFile: (String) throws -> FileDescriptor) throws -> Bool {
        try verifyManagedFiles(pinnedFiles) { try openFile(managedDirectory + $0) }
    }

    /// Call off the main actor. The caller supplies a trusted private directory
    /// and opens only the authorized managed pack. The verified stage and its
    /// file versions are borrowed only for `use`.
    static func withManagedTransferStage<Result>(
        in parent: URL,
        openFile: (String) throws -> FileDescriptor,
        use: (TransferStage) async throws -> Result
    ) async throws -> Result {
        try await withTransferStage(pinnedFiles, in: parent, openFile: { try openFile(managedDirectory + $0) }, use: use)
    }

    static func verifyManagedFiles(
        _ files: [FilePin], openFile: (String) throws -> FileDescriptor
    ) throws -> Bool {
        guard !files.isEmpty else { return false }
        return try AssistCoreAIAssetInventory.withoutMaterialization {
            for file in files {
                try Task.checkCancellation()
                _ = try file.pathComponents()
                let descriptor = try openFile(file.path)
                defer { try? descriptor.close() }
                guard let digest = try SelectedFileBytes.hashManagedFile(descriptor.rawValue, exactSize: file.byteCount),
                      file.matches(byteCount: file.byteCount, digest: digest) else { return false }
            }
            try Task.checkCancellation()
            return true
        }
    }

    /// Checks the fixed inventory and individual files, not an atomic directory snapshot.
    @concurrent
    package static func verifyMaterializedFiles(in root: URL) async throws -> Bool {
        try verifyFixedAssetSet(in: root)
    }

    static func verifyFixedAssetSet(
        in root: URL, checkObservedRoot: (SelectedTextFile.Version) throws -> Void = { _ in }
    ) throws -> Bool {
        try verifyAssetSet(pinnedFiles, in: root, checkObservedRoot: checkObservedRoot)
    }

    static func verifyAssetSet(
        _ files: [FilePin], in root: URL,
        checkObservedRoot: (SelectedTextFile.Version) throws -> Void = { _ in }
    ) throws -> Bool {
        try validateRoot(root)
        guard !files.isEmpty else { return false }
        let inventory = try AssistCoreAIAssetInventory(paths: files.map { try $0.pathComponents() })
        return try inventory.verifyingUnchanged(in: root) { versions in
            guard let observedRoot = versions[""] else { return false }
            try checkObservedRoot(observedRoot)
            return try verifyFiles(files, in: root, expectedVersions: versions)
        }
    }

    static func verify(_ files: [FilePin], in root: URL) throws -> Bool {
        try validateRoot(root)
        return try verifyFiles(files, in: root)
    }

    static func validateRoot(_ root: URL) throws {
        try Task.checkCancellation()
        // A failed decode is not the same as an absent authority.
        let host = root.host(percentEncoded: false) ?? root.host(percentEncoded: true) ?? ""
        let path = root.path(percentEncoded: false)
        guard SelectedFileURL.hasNoExtraComponents(root), host.isEmpty || host == "localhost",
              path.hasPrefix("/"), !path.utf8.contains(0),
              !path.utf8.split(separator: 0x2F).contains(where: {
                  $0.elementsEqual(".".utf8) || $0.elementsEqual("..".utf8)
              }) else {
            throw SelectedTextFile.ReadError.invalidLocation
        }
    }

    private static func verifyFiles(
        _ files: [FilePin], in root: URL, expectedVersions: AssistCoreAIAssetInventory.Versions? = nil
    ) throws -> Bool {
        guard !files.isEmpty else { return false }
        for file in files {
            let url = try file.pathComponents().reduce(root) {
                $0.appending(component: String($1), directoryHint: .notDirectory)
            }
            let result = try SelectedFileBytes.hashLocalFile(from: url, byteLimit: file.byteCount)
            try Task.checkCancellation()
            guard expectedVersions == nil || expectedVersions?["/" + file.path] == result.version,
                  file.matches(byteCount: result.byteCount, digest: result.digest) else { return false }
        }
        return true
    }
}
