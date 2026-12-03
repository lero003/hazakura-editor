import HazakuraNextCore

/// The configured distribution seals the expected Apple pack version in both
/// components. No build in the ordinary development lane supplies that key.
enum CoreAIHostConfiguration {
    typealias SignedInfo = AssistCoreAISignedConfiguration.SignedInfo
    static let versionKey = AssistCoreAISignedConfiguration.versionKey

    static func verifiedPackVersionForRunningHost() -> Int? {
        AssistCoreAISignedConfiguration.verifiedPackVersionForRunningProcess(.host)
    }

    static func endpointForRunningHost() -> AssistGenerationBackends.CoreAI? {
        // The isolated service now accepts only a verified staged transfer.
        // Do not offer the old text-only endpoint or initialize an unprovisioned
        // asset manager. The configured host must supply its own manager first.
        nil
    }

    static func accepts(host: SignedInfo, service: SignedInfo) -> Bool {
        AssistCoreAISignedConfiguration.matchingPackVersion(host: host, service: service) != nil
    }
}
