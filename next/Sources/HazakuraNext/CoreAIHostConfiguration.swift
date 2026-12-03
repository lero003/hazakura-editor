import BackgroundAssets
import HazakuraNextCore

/// The configured distribution seals the expected Apple pack version in both
/// components. No build in the ordinary development lane supplies that key.
enum CoreAIHostConfiguration {
    typealias SignedInfo = AssistCoreAISignedConfiguration.SignedInfo
    static let versionKey = AssistCoreAISignedConfiguration.versionKey

    static func verifiedPackVersionForRunningHost() -> Int? {
        AssistCoreAISignedConfiguration.verifiedPackVersionForRunningProcess(.host)
    }

    struct Integration {
        let generate: AssistGenerationBackends.CoreAI
        let management: CoreAIModelManagement.Access
    }

    /// A future provisioned assembly supplies the SDK manager. Checking sealed
    /// bundle metadata alone does not establish Background Assets provisioning.
    @MainActor static func integrationForRunningHost(
        configuredManager: () -> AssetPackManager? = { nil }
    ) -> Integration? {
        #if arch(arm64) && compiler(>=6.4.2)
        guard #available(macOS 27.2, *), let expectedVersion = verifiedPackVersionForRunningHost(),
              let manager = configuredManager() else { return nil }
        let operations = AssistCoreAIHostOperations(using: manager, expectedVersion: expectedVersion)
        return Integration(generate: { job, deadline, reportLoss in
            try await operations.generate(job, deadline: deadline, reportTransportLoss: reportLoss)
        }, management: .init(inspect: { try await operations.inspect(deadline: $0) },
                             mutate: { try await operations.mutate($0, deadline: $1) }))
        #else
        return nil
        #endif
    }

    static func accepts(host: SignedInfo, service: SignedInfo) -> Bool {
        AssistCoreAISignedConfiguration.matchingPackVersion(host: host, service: service) != nil
    }
}
