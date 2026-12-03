import CryptoKit
import Foundation

/// Verifies only the descriptor bytes of the pinned E4B v2 managed candidate.
/// A match confers no provenance, filesystem access, or permission to load.
package enum AssistCoreAIManagedDescriptor {
    private static let pin = AssistCoreAIManagedPayload.descriptor

    /// Checks the fixed leaf in a caller-supplied materialized directory. The caller
    /// must establish the directory's provenance separately; no path or handle escapes.
    @concurrent
    package static func verifyMaterializedDescriptor(in root: URL) async throws -> Bool {
        try AssistCoreAIManagedPayload.verify([pin], in: root)
    }

    package static func matchesPinnedBytes(_ bytes: Data) -> Bool {
        guard bytes.count == pin.byteCount else { return false }
        return pin.matches(byteCount: bytes.count, digest: SHA256.hash(data: bytes))
    }
}
