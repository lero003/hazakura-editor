import CryptoKit
import Foundation

/// Verifies only the descriptor bytes of the pinned E4B v2 managed candidate.
/// A match confers no provenance, filesystem access, or permission to load.
package enum AssistCoreAIManagedDescriptor {
    // The hazakura-model.json entry of gemma4-e4b-resource-manifest.json,
    // catalog version 2026.09.22.1. Verify before parsing any declarations.
    private static let byteCount = 2_089
    private static let sha256 = "012c690a1ebb79514d6b7ddc7a896ed241e1ffb13e57f5ce4e9e128328248db0"

    package static func matchesPinnedBytes(_ bytes: Data) -> Bool {
        guard bytes.count == byteCount else { return false }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() == sha256
    }
}
