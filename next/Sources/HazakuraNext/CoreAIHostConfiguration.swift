import Foundation
import HazakuraNextCore
import Security

/// The configured distribution seals the expected Apple pack version in both
/// components. No build in the ordinary development lane supplies that key.
enum CoreAIHostConfiguration {
    static let versionKey = "HazakuraCoreAIManagedPackVersion"

    static func endpointForRunningHost() -> AssistGenerationBackends.CoreAI? {
        #if arch(arm64)
        let bundle = Bundle.main
        guard #available(macOS 27.2, *), bundle.bundleIdentifier == AssistCoreAIXPCServiceListener.hostID,
              packVersion(bundle.object(forInfoDictionaryKey: versionKey)) != nil else { return nil }

        let contents = bundle.bundleURL.appending(path: "Contents", directoryHint: .isDirectory)
        let services = contents.appending(path: "XPCServices", directoryHint: .isDirectory)
        let serviceID = AssistCoreAIXPCServiceListener.serviceID
        let serviceURL = services.appending(path: serviceID + ".xpc", directoryHint: .isDirectory)
        for url in [bundle.bundleURL, contents, services, serviceURL] {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
        }

        var runningHost: SecCode?
        var host: SecStaticCode?
        var service: SecStaticCode?
        let hostID = AssistCoreAIXPCServiceListener.hostID
        guard let hostRequirement = requirement(for: hostID), let serviceRequirement = requirement(for: serviceID),
              SecCodeCopySelf([], &runningHost) == errSecSuccess, let runningHost,
              SecCodeCheckValidity(runningHost, [], hostRequirement) == errSecSuccess,
              SecCodeCopyStaticCode(runningHost, [], &host) == errSecSuccess, let host,
              SecStaticCodeCreateWithPath(serviceURL as CFURL, [], &service) == errSecSuccess, let service,
              let hostInfo = verifiedInfo(of: host, requiring: hostRequirement),
              let serviceInfo = verifiedInfo(of: service, requiring: serviceRequirement),
              accepts(host: hostInfo, service: serviceInfo) else { return nil }

        // No XPC connection or asset lookup occurs until an explicit editor request.
        return { job, deadline, reportLoss in
            try await AssistCoreAIXPCClient.generate(job, deadline: deadline, reportTransportLoss: reportLoss)
        }
        #else
        return nil
        #endif
    }

    struct SignedInfo {
        let team: String
        let plist: [String: Any]
    }

    static func accepts(host: SignedInfo, service: SignedInfo) -> Bool {
        !host.team.isEmpty && host.team == service.team
            && host.plist["CFBundleIdentifier"] as? String == AssistCoreAIXPCServiceListener.hostID
            && service.plist["CFBundleIdentifier"] as? String == AssistCoreAIXPCServiceListener.serviceID
            && service.plist["CFBundlePackageType"] as? String == "XPC!"
            && service.plist["XPCService"] as? [String: String] == ["ServiceType": "Application"]
            && service.plist["MachServices"] == nil
            && packVersion(host.plist[versionKey]).map { $0 == packVersion(service.plist[versionKey]) } == true
    }

    private static func packVersion(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFNumberGetTypeID(),
              "cCsSiIlLqQ".contains(String(cString: value.objCType)),
              let version = Int(value.stringValue), version > 0 else { return nil }
        return version
    }

    private static func requirement(for id: String) -> SecRequirement? {
        var requirement: SecRequirement?
        // The only callers pass the compiled-in signing identifiers.
        guard SecRequirementCreateWithString("anchor apple generic and identifier \"\(id)\"" as CFString,
                                             [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    private static func verifiedInfo(of code: SecStaticCode, requiring requirement: SecRequirement) -> SignedInfo? {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        var information: CFDictionary?
        guard SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any],
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber,
              !SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc),
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              let plist = info[kSecCodeInfoPList as String] as? [String: Any] else { return nil }
        return SignedInfo(team: team, plist: plist)
    }
}
