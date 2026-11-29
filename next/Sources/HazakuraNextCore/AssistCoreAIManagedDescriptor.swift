import CryptoKit
import Foundation

/// Verifies only the descriptor bytes of the pinned E4B v2 managed candidate.
/// A match confers no provenance, filesystem access, or permission to load.
package enum AssistCoreAIManagedDescriptor {
    // The hazakura-model.json entry of gemma4-e4b-resource-manifest.json,
    // catalog version 2026.09.22.1. Verify before parsing any declarations.
    private static let byteCount = 2_089
    private static let sha256 = "012c690a1ebb79514d6b7ddc7a896ed241e1ffb13e57f5ce4e9e128328248db0"

    /// Checks the fixed leaf in a caller-supplied materialized directory. The caller
    /// must establish the directory's provenance separately; no path or handle escapes.
    @concurrent
    package static func verifyMaterializedDescriptor(in root: URL) async throws -> Bool {
        try Task.checkCancellation()
        let host = root.host(percentEncoded: false) ?? ""
        let path = root.path(percentEncoded: false)
        guard SelectedFileURL.hasNoExtraComponents(root), host.isEmpty || host == "localhost",
              path.hasPrefix("/"), !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw SelectedTextFile.ReadError.invalidLocation
        }
        let descriptor = root.appending(path: "hazakura-model.json", directoryHint: .notDirectory)
        let result = try SelectedFileBytes.hashLocalFile(from: descriptor, byteLimit: byteCount)
        let matches = result.byteCount == byteCount && matchesPinnedDigest(result.digest)
        try Task.checkCancellation()
        return matches
    }

    package static func matchesPinnedBytes(_ bytes: Data) -> Bool {
        guard bytes.count == byteCount else { return false }
        return matchesPinnedDigest(SHA256.hash(data: bytes))
    }

    private static func matchesPinnedDigest(_ digest: SHA256.Digest) -> Bool {
        digest.map { String(format: "%02x", $0) }.joined() == sha256
    }
}
