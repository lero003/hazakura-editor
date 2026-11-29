import Foundation

/// Checks the claimed identity of the pinned Apple-hosted candidate. This is not
/// content verification and never issues a file location or permission to load.
package enum AssistCoreAIManagedDescriptor {
    private static let byteLimit = 16 * 1024

    package static func matchesLockedIdentity(_ bytes: Data) -> Bool {
        // A literal zero is not valid in UTF-8 JSON. Reject it before the decoder
        // can interpret the same bytes as a UTF-16/32 payload.
        guard (1...byteLimit).contains(bytes.count), !bytes.contains(0),
              String(data: bytes, encoding: .utf8) != nil,
              let fields = try? JSONDecoder().decode(Fields.self, from: bytes) else { return false }
        return fields.schemaVersion == 1
            && fields.modelId == AssistCoreAIJob.Model.gemma4E4BProviderV2.rawValue
            && fields.catalogVersion == "2026.09.22.1"
            && fields.runtimeKind == "coreai-kit-gemma4-ple-provider"
            && fields.contextTokens == 4096
            && fields.layout == ["decoder": "decoder", "tables": "tables"]
    }

    private struct Fields: Decodable {
        let schemaVersion: Int
        let modelId: String
        let catalogVersion: String
        let runtimeKind: String
        let contextTokens: Int
        let layout: [String: String]
    }
}
