import CryptoKit
import Foundation

/// A verified heading's exact source span, represented without retaining its text.
/// Block and line numbers are valid only within one projection; the digest does not encode either.
package struct MarkdownReadingAnchor: Sendable, Equatable {
    private let digest: SHA256.Digest
    let level: Int

    init(sourceBytes: ArraySlice<UInt8>, level: Int) {
        self.level = level
        digest = SHA256.hash(data: Data(sourceBytes))
    }
}
