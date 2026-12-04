import Darwin
import Foundation
import Security

/// Read-only bootstrap check for the fixed host, its embedded service and worker.
/// Signed metadata does not authorize asset delivery or replace XPC peer checks.
package enum AssistCoreAISignedConfiguration {
    package static let versionKey = "HazakuraCoreAIManagedPackVersion"

    package enum Role: Sendable, Equatable { case host, service }

    package struct SignedInfo {
        let team: String
        let plist: [String: Any]

        package init(team: String, plist: [String: Any]) {
            self.team = team
            self.plist = plist
        }
    }

    enum Lane {
        case development, store

        static let running: Self = {
            let id = Bundle.main.bundleIdentifier
            return id == Lane.store.host || id == Lane.store.service ? .store : .development
        }()
        var host: String { self == .store ? "dev.hazakura.editor" : "dev.hazakura.editor.next.dev" }
        var service: String { self == .store ? "dev.hazakura.editor.core-ai.service" : "dev.hazakura.editor.next.core-ai.service.dev" }
        var worker: String { self == .store ? "dev.hazakura.editor.core-ai.worker" : "dev.hazakura.editor.next.core-ai.worker.dev" }
        var downloader: String { self == .store ? "dev.hazakura.editor.background-downloader" : "dev.hazakura.editor.next.core-ai.downloader.dev" }
        var group: String { self == .store ? "group.dev.hazakura.editor" : "group.dev.hazakura.editor.next.core-ai" }
    }
    private static let appGroups = "com.apple.security.application-groups"
    private static let sandbox = "com.apple.security.app-sandbox"
    private static let inherit = "com.apple.security.inherit"

    package static func matchingPackVersion(host: SignedInfo, service: SignedInfo) -> Int? {
        let lane: Lane = host.plist["CFBundleIdentifier"] as? String == Lane.store.host ? .store : .development
        guard !host.team.isEmpty, host.team.utf8.elementsEqual(service.team.utf8),
              host.plist["CFBundleIdentifier"] as? String == lane.host,
              service.plist["CFBundleIdentifier"] as? String == lane.service,
              service.plist["CFBundlePackageType"] as? String == "XPC!",
              service.plist["XPCService"] as? [String: String] == ["ServiceType": "Application"],
              service.plist["MachServices"] == nil,
              let version = packVersion(host.plist[versionKey]),
              version == packVersion(service.plist[versionKey]) else { return nil }
        return version
    }

    /// Necessary signed structure only; it does not prove registration or authorize SDK initialization.
    package static func acceptsManagedDownloader(
        host: SignedInfo, downloader: SignedInfo,
        hostEntitlements: [String: Any], downloaderEntitlements: [String: Any]
    ) -> Bool {
        let lane: Lane = host.plist["CFBundleIdentifier"] as? String == Lane.store.host ? .store : .development
        guard !host.team.isEmpty, host.team.utf8.elementsEqual(downloader.team.utf8),
              host.plist["CFBundleIdentifier"] as? String == lane.host,
              host.plist["BAAppGroupID"] as? String == lane.group,
              isTrueBoolean(host.plist["BAHasManagedAssetPacks"]),
              isTrueBoolean(host.plist["BAUsesAppleHosting"]),
              let version = packVersion(host.plist[versionKey]),
              packVersion(downloader.plist[versionKey]) == version,
              downloader.plist["CFBundleIdentifier"] as? String == lane.downloader,
              downloader.plist["CFBundlePackageType"] as? String == "XPC!",
              let attributes = downloader.plist["EXAppExtensionAttributes"] as? [String: Any],
              attributes["EXExtensionPointIdentifier"] as? String == "com.apple.background-asset-downloader-extension"
        else { return false }
        return [hostEntitlements, downloaderEntitlements].allSatisfy {
            isTrueBoolean($0[sandbox]) && $0[appGroups] as? [String] == [lane.group]
        }
    }

    package static func verifiedPackVersionForRunningProcess(_ role: Role) -> Int? {
        #if arch(arm64)
        let isHost = role == .host
        // Fast rejection only. Trust the secured plists, not this Foundation view.
        guard #available(macOS 27.2, *), Bundle.main.bundleIdentifier == (isHost ? Lane.running.host : Lane.running.service),
              packVersion(Bundle.main.infoDictionary?[versionKey]) != nil,
              let hostRequirement = requirement(for: Lane.running.host),
              let serviceRequirement = requirement(for: Lane.running.service),
              let running = runningStaticCode(requiring: isHost ? hostRequirement : serviceRequirement),
              let runningPath = codePath(running), exactLocalCodePath(runningPath) != nil else { return nil }

        // SecCode supplies the location of the executing bundle. Do not search
        // ancestors or accept an app supplied by the caller or by Info.plist.
        let app = isHost ? runningPath : runningPath.deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let contents = app.appending(component: "Contents", directoryHint: .isDirectory)
        let services = contents.appending(component: "XPCServices", directoryHint: .isDirectory)
        let service = services.appending(component: Lane.running.service + ".xpc", directoryHint: .isDirectory)
        let serviceContents = service.appending(component: "Contents", directoryHint: .isDirectory)
        let hostMacOS = contents.appending(component: "MacOS", directoryHint: .isDirectory)
        let serviceMacOS = serviceContents.appending(component: "MacOS", directoryHint: .isDirectory)
        let hostExecutable = hostMacOS.appending(component: "HazakuraNext", directoryHint: .notDirectory)
        let serviceExecutable = serviceMacOS.appending(component: "HazakuraNextCoreAIService", directoryHint: .notDirectory)
        let worker = serviceMacOS.appending(component: "HazakuraNextCoreAIWorker", directoryHint: .notDirectory)

        // The no-follow opens also require real directories along the full path.
        guard app.pathExtension == "app", samePath(runningPath, isHost ? app : service),
              hasFileType(hostMacOS, directory: true), hasFileType(serviceMacOS, directory: true),
              hasFileType(contents.appending(component: "Info.plist")),
              hasFileType(serviceContents.appending(component: "Info.plist")),
              isRegularExecutable(hostExecutable), isRegularExecutable(serviceExecutable), isRegularExecutable(worker),
              let hostCode = isHost ? running : staticCode(at: app),
              let serviceCode = isHost ? staticCode(at: service) : running,
              let hostInfo = verifiedInfo(of: hostCode, at: app, executable: hostExecutable, requiring: hostRequirement),
              let serviceInfo = verifiedInfo(of: serviceCode, at: service, executable: serviceExecutable,
                                             requiring: serviceRequirement),
              let hostMetadata = signedMetadata(hostInfo), hostMetadata.plist["CFBundlePackageType"] as? String == "APPL",
              let serviceMetadata = signedMetadata(serviceInfo),
              let version = matchingPackVersion(host: hostMetadata, service: serviceMetadata),
              acceptsProcessEntitlements(serviceInfo[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
                                         permissions: [sandbox], id: Lane.running.service, team: hostMetadata.team),
              let workerRequirement = requirement(for: Lane.running.worker), let workerCode = staticCode(at: worker),
              let workerInfo = verifiedInfo(of: workerCode, at: worker, executable: worker, requiring: workerRequirement),
              let workerTeam = workerInfo[kSecCodeInfoTeamIdentifier as String] as? String,
              workerTeam.utf8.elementsEqual(hostMetadata.team.utf8),
              acceptsProcessEntitlements(workerInfo[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
                                         permissions: [sandbox, inherit], id: Lane.running.worker, team: hostMetadata.team) else { return nil }
        if isHost, !verifiedManagedDownloader(in: contents, hostInfo: hostInfo, hostMetadata: hostMetadata) {
            return nil
        }
        return version
        #else
        return nil
        #endif
    }

    private static func verifiedManagedDownloader(in contents: URL, hostInfo: [String: Any],
                                                  hostMetadata: SignedInfo) -> Bool {
        let extensions = contents.appending(component: "Extensions", directoryHint: .isDirectory)
        let downloader = extensions.appending(component: "HazakuraNextBackgroundDownloader.appex", directoryHint: .isDirectory)
        let nestedContents = downloader.appending(component: "Contents", directoryHint: .isDirectory)
        let executable = nestedContents.appending(component: "MacOS", directoryHint: .isDirectory)
            .appending(component: "HazakuraNextBackgroundDownloader", directoryHint: .notDirectory)
        guard hasFileType(nestedContents.appending(component: "Info.plist")), isRegularExecutable(executable),
              let downloaderRequirement = requirement(for: Lane.running.downloader), let code = staticCode(at: downloader),
              let downloaderInfo = verifiedInfo(of: code, at: downloader, executable: executable, requiring: downloaderRequirement),
              let downloaderMetadata = signedMetadata(downloaderInfo),
              let hostEntitlements = hostInfo[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let downloaderEntitlements = downloaderInfo[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        else { return false }
        return acceptsManagedDownloader(host: hostMetadata, downloader: downloaderMetadata,
                                        hostEntitlements: hostEntitlements, downloaderEntitlements: downloaderEntitlements)
    }

    private static func packVersion(_ value: Any?) -> Int? {
        guard let value = value as? NSNumber, CFGetTypeID(value) == CFNumberGetTypeID(),
              "cCsSiIlLqQ".contains(String(cString: value.objCType)),
              let version = Int(value.stringValue), version > 0 else { return nil }
        return version
    }

    private static func requirement(for id: String) -> SecRequirement? {
        var requirement: SecRequirement?
        // Only compiled-in signing identifiers are passed here.
        guard SecRequirementCreateWithString("anchor apple generic and identifier \"\(id)\"" as CFString,
                                             [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }

    private static func runningStaticCode(requiring requirement: SecRequirement) -> SecStaticCode? {
        var running: SecCode?
        var code: SecStaticCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCheckValidity(running, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(running, [], &code) == errSecSuccess else { return nil }
        return code
    }

    private static func staticCode(at url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    private static func codePath(_ code: SecStaticCode) -> URL? {
        var path: CFURL?
        guard SecCodeCopyPath(code, [], &path) == errSecSuccess, let path else { return nil }
        return path as URL
    }

    private static func verifiedInfo(
        of code: SecStaticCode, at path: URL, executable: URL, requiring requirement: SecRequirement
    ) -> [String: Any]? {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode)
        var information: CFDictionary?
        guard let located = codePath(code), samePath(located, path),
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let info = information as? [String: Any],
              let signatureFlags = info[kSecCodeInfoFlags as String] as? NSNumber,
              !SecCodeSignatureFlags(rawValue: signatureFlags.uint32Value).contains(.adhoc),
              let mainExecutable = info[kSecCodeInfoMainExecutable as String] as? URL,
              samePath(mainExecutable, executable) else { return nil }
        return info
    }

    private static func signedMetadata(_ info: [String: Any]) -> SignedInfo? {
        guard let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              let plist = info[kSecCodeInfoPList as String] as? [String: Any] else { return nil }
        return SignedInfo(team: team, plist: plist)
    }

    /// TestFlight can add distribution identity and beta reporting when Apple re-signs code.
    /// The worker and service must still have exactly their own sandbox permissions.
    package static func acceptsProcessEntitlements(_ signed: [String: Any]?, permissions: Set<String>,
                                                   id: String, team: String) -> Bool {
        guard var values = signed, !team.isEmpty else { return false }
        if let beta = values.removeValue(forKey: "beta-reports-active"), !isTrueBoolean(beta) { return false }
        for (key, expected) in [("com.apple.application-identifier", team + "." + id),
                                ("com.apple.developer.team-identifier", team)] {
            if let value = values.removeValue(forKey: key), value as? String != expected { return false }
        }
        return Set(values.keys) == permissions && values.values.allSatisfy(isTrueBoolean)
    }

    private static func isTrueBoolean(_ value: Any?) -> Bool {
        guard let boolean = value as? NSNumber, CFGetTypeID(boolean) == CFBooleanGetTypeID() else { return false }
        return boolean.boolValue
    }

    package static func exactLocalCodePath(_ url: URL) -> String? {
        let encodedPath = url.path(percentEncoded: true)
        guard SelectedFileURL.isLocalAbsolute(url), encodedPath.range(of: "%2f", options: .caseInsensitive) == nil
        else { return nil }
        var bytes = url.path(percentEncoded: false).utf8[...]
        if url.hasDirectoryPath, encodedPath.utf8.last == 0x2F, bytes.last == 0x2F {
            // Strip only Foundation's literal directory marker, never a path boundary encoded as %2F.
            bytes = bytes.dropLast()
        }
        guard bytes.first == 0x2F, bytes.count > 1,
              bytes.dropFirst().split(separator: 0x2F, omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && !$0.elementsEqual(".".utf8) && !$0.elementsEqual("..".utf8)
              }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func samePath(_ a: URL, _ b: URL) -> Bool {
        guard let left = exactLocalCodePath(a), let right = exactLocalCodePath(b) else { return false }
        return left.utf8.elementsEqual(right.utf8)
    }

    private static func hasFileType(_ url: URL, directory: Bool = false) -> Bool {
        let flags = O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK | O_NOCTTY
        let fd = url.withUnsafeFileSystemRepresentation { path in
            path.map { Darwin.open($0, flags | (directory ? O_DIRECTORY : 0)) } ?? -1
        }
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG)
    }

    private static func isRegularExecutable(_ url: URL) -> Bool {
        hasFileType(url) && FileManager.default.isExecutableFile(atPath: url.path)
    }
}
