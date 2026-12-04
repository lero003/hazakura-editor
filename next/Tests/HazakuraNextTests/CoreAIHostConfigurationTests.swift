import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

struct CoreAIHostConfigurationTests {
    @Test func acceptsMatchingSealedMetadata() {
        #expect(CoreAIHostConfiguration.accepts(host: host(version: 42), service: service(version: 42)))
    }

    @Test func distributionMayAddOnlyMatchingIdentityAndBetaMetadataToWorker() {
        let permissions: Set<String> = ["com.apple.security.app-sandbox", "com.apple.security.inherit"]
        var values: [String: Any] = Dictionary(uniqueKeysWithValues: permissions.map { ($0, true) })
        func accepts(_ entitlements: [String: Any]) -> Bool {
            AssistCoreAISignedConfiguration.acceptsProcessEntitlements(entitlements, permissions: permissions,
                                                                       id: "worker", team: "TEAM")
        }
        #expect(accepts(values))
        values["com.apple.application-identifier"] = "TEAM.worker"
        values["com.apple.developer.team-identifier"] = "TEAM"
        values["beta-reports-active"] = true
        #expect(accepts(values))
        values["com.apple.security.network.client"] = true
        #expect(!accepts(values))
        values.removeValue(forKey: "com.apple.security.network.client")
        values["com.apple.application-identifier"] = "TEAM.host"
        #expect(!accepts(values))
    }

    @Test func storeHostRequiresItsOwnService() {
        let key = AssistCoreAISignedConfiguration.versionKey
        let store = CoreAIHostConfiguration.SignedInfo(team: "TESTTEAM", plist: ["CFBundleIdentifier": "dev.hazakura.editor", key: 1])
        #expect(CoreAIHostConfiguration.accepts(host: store, service: service(version: 1, extra: ["CFBundleIdentifier": "dev.hazakura.editor.core-ai.service"])))
        #expect(!CoreAIHostConfiguration.accepts(host: store, service: service(version: 1)))
    }

    @Test func rejectsMissingOrDifferentConfiguration() {
        #expect(!CoreAIHostConfiguration.accepts(host: host(), service: service()))
        #expect(!CoreAIHostConfiguration.accepts(host: host(version: 42), service: service()))
        #expect(!CoreAIHostConfiguration.accepts(host: host(), service: service(version: 42)))
        #expect(!CoreAIHostConfiguration.accepts(host: host(version: 42), service: service(version: 43)))
    }

    @Test func rejectsInvalidVersionsEvenWhenIdentical() {
        for version in [true, "42", 0, -1, 1.25, UInt64.max] as [Any] {
            #expect(!CoreAIHostConfiguration.accepts(host: host(version: version), service: service(version: version)))
        }
    }

    @Test func rejectsAnIntegralRealFromAPropertyList() throws {
        let xml = Data("<plist version=\"1.0\"><dict><key>Version</key><real>42.0</real></dict></plist>".utf8)
        let parsed = try PropertyListSerialization.propertyList(from: xml, options: [], format: nil)
        let version = try #require((parsed as? [String: Any])?["Version"])
        #expect(!CoreAIHostConfiguration.accepts(host: host(version: version), service: service(version: version)))
    }

    @Test func rejectsDifferentTeamAndServiceScope() {
        let host = host(version: 42)
        #expect(!CoreAIHostConfiguration.accepts(host: host, service: service(version: 42, team: "OTHER")))
        #expect(!CoreAIHostConfiguration.accepts(host: host, service: service(version: 42, scope: "System")))
        #expect(!CoreAIHostConfiguration.accepts(host: host, service: service(version: 42, extra: ["MachServices": [:]])))
        #expect(!CoreAIHostConfiguration.accepts(host: host, service: service(version: 42, extra: ["CFBundleIdentifier": "other.service"])))
    }

    enum ManagedDownloaderShape: CaseIterable {
        case valid, numericManagedFlag, stringHostingFlag, falseHostingFlag, wrongDeclaredGroup,
             wrongHostGroup, extraDownloaderGroup, numericSandbox, wrongExtensionPoint, wrongTeam,
             differentDownloaderVersion, missingDownloaderVersion
    }

    @Test(arguments: ManagedDownloaderShape.allCases)
    func managedDownloaderRequiresTheFixedSyntheticMetadata(_ shape: ManagedDownloaderShape) {
        // Synthetic signed metadata only; this does not test Apple registration or provisioning.
        let group = "group.dev.hazakura.editor.next.core-ai"
        let groupsKey = "com.apple.security.application-groups"
        let sandboxKey = "com.apple.security.app-sandbox"
        let extensionKey = "EXAppExtensionAttributes"
        let pointKey = "EXExtensionPointIdentifier"
        let versionKey = AssistCoreAISignedConfiguration.versionKey
        var hostPlist: [String: Any] = [
            "CFBundleIdentifier": AssistCoreAIXPCServiceListener.hostID,
            "CFBundlePackageType": "APPL",
            versionKey: 42,
            "BAAppGroupID": group,
            "BAHasManagedAssetPacks": true,
            "BAUsesAppleHosting": true,
        ]
        var downloaderTeam = "TESTTEAM"
        var downloaderPlist: [String: Any] = [
            "CFBundleIdentifier": "dev.hazakura.editor.next.core-ai.downloader.dev",
            "CFBundlePackageType": "XPC!",
            versionKey: 42,
            extensionKey: [pointKey: "com.apple.background-asset-downloader-extension"],
        ]
        var hostEntitlements: [String: Any] = [sandboxKey: true, groupsKey: [group]]
        var downloaderEntitlements = hostEntitlements
        switch shape {
        case .valid: break
        case .numericManagedFlag: hostPlist["BAHasManagedAssetPacks"] = NSNumber(value: 1)
        case .stringHostingFlag: hostPlist["BAUsesAppleHosting"] = "true"
        case .falseHostingFlag: hostPlist["BAUsesAppleHosting"] = false
        case .wrongDeclaredGroup: hostPlist["BAAppGroupID"] = "group.example.other"
        case .wrongHostGroup: hostEntitlements[groupsKey] = ["group.example.other"]
        case .extraDownloaderGroup: downloaderEntitlements[groupsKey] = [group, "group.example.other"]
        case .numericSandbox: downloaderEntitlements[sandboxKey] = NSNumber(value: 1)
        case .wrongExtensionPoint: downloaderPlist[extensionKey] = [pointKey: "com.example.other-extension"]
        case .wrongTeam: downloaderTeam = "OTHERTEAM"
        case .differentDownloaderVersion: downloaderPlist[versionKey] = 43
        case .missingDownloaderVersion: downloaderPlist[versionKey] = nil
        }
        let host = AssistCoreAISignedConfiguration.SignedInfo(team: "TESTTEAM", plist: hostPlist)
        let downloader = AssistCoreAISignedConfiguration.SignedInfo(team: downloaderTeam, plist: downloaderPlist)
        let accepted = AssistCoreAISignedConfiguration.acceptsManagedDownloader(
            host: host, downloader: downloader, hostEntitlements: hostEntitlements,
            downloaderEntitlements: downloaderEntitlements
        )
        #expect(accepted == (shape == .valid))
    }

    @Test func bundleComparisonIgnoresOnlyTheLiteralDirectoryMarker() throws {
        let root = URL(fileURLWithPath: "/Applications/Example.app", isDirectory: true)
        let service = root.appending(component: "Contents", directoryHint: .isDirectory)
            .appending(component: "XPCServices", directoryHint: .isDirectory)
            .appending(component: AssistCoreAIXPCServiceListener.serviceID + ".xpc", directoryHint: .isDirectory)
        let path = "/Applications/Example.app/Contents/XPCServices/\(AssistCoreAIXPCServiceListener.serviceID).xpc"
        #expect(AssistCoreAISignedConfiguration.exactLocalCodePath(service) == path)
        #expect(AssistCoreAISignedConfiguration.exactLocalCodePath(URL(fileURLWithPath: path)) == path)
        for unsafe in ["file:///Applications//Example.app/", "file:///Applications/%2E%2E/Example.app/",
                       "file:///Applications/Example.app%2F", "file://example.invalid/Applications/Example.app/"] {
            let url = try #require(URL(string: unsafe))
            #expect(AssistCoreAISignedConfiguration.exactLocalCodePath(url) == nil)
        }
    }

    private func host(version: Any? = nil) -> CoreAIHostConfiguration.SignedInfo {
        var plist: [String: Any] = ["CFBundleIdentifier": AssistCoreAIXPCServiceListener.hostID]
        plist[CoreAIHostConfiguration.versionKey] = version
        return .init(team: "TESTTEAM", plist: plist)
    }

    private func service(version: Any? = nil, team: String = "TESTTEAM", scope: String = "Application",
                         extra: [String: Any] = [:]) -> CoreAIHostConfiguration.SignedInfo {
        var plist: [String: Any] = ["CFBundleIdentifier": AssistCoreAIXPCServiceListener.serviceID,
                                    "CFBundlePackageType": "XPC!", "XPCService": ["ServiceType": scope]]
        plist[CoreAIHostConfiguration.versionKey] = version
        plist.merge(extra) { _, replacement in replacement }
        return .init(team: team, plist: plist)
    }
}
