import Foundation
import Security

// Reads the generated bundles and their signatures; does not open or re-sign them.
struct DevelopmentBundle {
    let name: String
    let id: String
    let entitlementKeys: Set<String>
    var executable = "HazakuraNext"
    var packageType = "APPL"
    var hasProbeService = false
    var expectedDisplayName: String? = nil

    func verify(at url: URL) throws {
        guard let bundle = Bundle(url: url), bundle.bundleIdentifier == id else {
            throw Failure(reason: "\(name): missing bundle or unexpected Info.plist identifier")
        }
        // SwiftPM builds one local architecture; the signed metadata below is slice-specific.
        guard bundle.executableArchitectures?.count == 1 else {
            throw Failure(reason: "\(name): expected a single-architecture development executable")
        }
        var code: SecStaticCode?
        let create = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
        guard create == errSecSuccess, let code else {
            throw Failure(reason: "\(name): cannot read code signature (\(create))")
        }
        let validation = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), nil)
        guard validation == errSecSuccess else {
            throw Failure(reason: "\(name): invalid code signature (\(validation))")
        }
        var information: CFDictionary?
        let read = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        guard read == errSecSuccess, let info = information as? [String: Any],
              let flags = info[kSecCodeInfoFlags as String] as? NSNumber,
              SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc),
              info[kSecCodeInfoIdentifier as String] as? String == id else {
            throw Failure(reason: "\(name): expected the matching ad-hoc signature")
        }

        guard let signedPlist = info[kSecCodeInfoPList as String] as? [String: Any],
              signedPlist["CFBundleIdentifier"] as? String == id,
              signedPlist["CFBundleExecutable"] as? String == executable,
              signedPlist["CFBundlePackageType"] as? String == packageType else {
            throw Failure(reason: "\(name): unexpected secured Info.plist")
        }
        if let expectedDisplayName {
            guard signedPlist["CFBundleDisplayName"] as? String == expectedDisplayName,
                  signedPlist["CFBundleName"] as? String == name else {
                throw Failure(reason: "\(name): unexpected secured bundle names")
            }
        }

        let entitlements: [String: Any]
        if let field = info[kSecCodeInfoEntitlementsDict as String] {
            guard let dictionary = field as? [String: Any] else {
                throw Failure(reason: "\(name): invalid signed entitlement dictionary")
            }
            entitlements = dictionary
        } else {
            // Security also omits the dictionary when it cannot interpret an embedded blob.
            guard info[kSecCodeInfoEntitlements as String] == nil else {
                throw Failure(reason: "\(name): unrecognized signed entitlement format")
            }
            entitlements = [:]
        }
        guard Set(entitlements.keys) == entitlementKeys, entitlements.values.allSatisfy({ value in
            guard let boolean = value as? NSNumber, CFGetTypeID(boolean) == CFBooleanGetTypeID() else { return false }
            return boolean.boolValue
        }) else {
            throw Failure(reason: "\(name): unexpected signed entitlements")
        }

        if hasProbeService {
            guard let backgroundOnly = signedPlist["LSBackgroundOnly"] as? NSNumber,
                  CFGetTypeID(backgroundOnly) == CFBooleanGetTypeID(), backgroundOnly.boolValue,
                  signedPlist["LSMinimumSystemVersion"] as? String == "26.0" else {
                throw Failure(reason: "\(name): expected a background-only macOS 26 probe host")
            }
        }
        if packageType == "XPC!" {
            guard let config = signedPlist["XPCService"] as? [String: String],
                  config == ["ServiceType": "Application"], signedPlist["MachServices"] == nil else {
                throw Failure(reason: "\(name): expected an application-scoped XPC service")
            }
        }

        // Each bundle contains a single executable. Only the probe host contains a service.
        var expectedContents: Set<String> = ["Info.plist", "MacOS", "_CodeSignature"]
        if hasProbeService { expectedContents.insert("XPCServices") }
        let contents = url.appending(path: "Contents", directoryHint: .isDirectory)
        let files = FileManager.default
        let bundleNames = try files.contentsOfDirectory(atPath: url.path)
        let contentsNames = try files.contentsOfDirectory(atPath: contents.path)
        let executableNames = try files.contentsOfDirectory(atPath: contents.appending(path: "MacOS").path)
        guard bundleNames == ["Contents"], Set(contentsNames) == expectedContents,
              executableNames == [executable], bundle.executableURL?.lastPathComponent == executable else {
            throw Failure(reason: "\(name): unexpected development bundle contents")
        }
        print("Verified \(id)")
    }
}

struct Failure: Error {
    let reason: String
}

func stop(_ message: String, status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

func verifyProbe(at app: URL) throws {
    let sandboxOnly: Set<String> = ["com.apple.security.app-sandbox"]
    let host = DevelopmentBundle(name: "Core AI probe host", id: "dev.hazakura.editor.next.core-ai-probe.dev",
                                 entitlementKeys: sandboxOnly, executable: "HazakuraNextCoreAIProbeHost", hasProbeService: true)
    let service = DevelopmentBundle(name: "Core AI probe service", id: "dev.hazakura.editor.next.core-ai-probe.service.dev",
                                    entitlementKeys: sandboxOnly, executable: "HazakuraNextCoreAIProbeService", packageType: "XPC!")
    try host.verify(at: app)
    let services = app.appending(path: "Contents/XPCServices", directoryHint: .isDirectory)
    let serviceName = service.id + ".xpc"
    guard try FileManager.default.contentsOfDirectory(atPath: services.path) == [serviceName] else {
        throw Failure(reason: "Core AI probe: expected exactly one embedded service")
    }
    let serviceURL = services.appending(path: serviceName, directoryHint: .isDirectory)
    try service.verify(at: serviceURL)
    guard let hostArch = Bundle(url: app)?.executableArchitectures,
          hostArch == Bundle(url: serviceURL)?.executableArchitectures else {
        throw Failure(reason: "Core AI probe: host and service architectures differ")
    }
}

let args = Array(CommandLine.arguments.dropFirst())
let sandboxPreviewEntitlements: Set<String> = [
    "com.apple.security.app-sandbox",
    "com.apple.security.files.user-selected.read-write",
]
let sandboxSavePreviewName = "Hazakura Editor Next Sandbox Save Preview"
let expected = [
    DevelopmentBundle(name: "Hazakura Editor Next", id: "dev.hazakura.editor.next.dev", entitlementKeys: []),
    DevelopmentBundle(name: "Hazakura Editor Next Assist Demo", id: "dev.hazakura.editor.next.assist-demo.dev", entitlementKeys: []),
    DevelopmentBundle(name: "Hazakura Editor Next Sandbox Preview", id: "dev.hazakura.editor.next.sandbox-preview.dev",
                      entitlementKeys: sandboxPreviewEntitlements),
    DevelopmentBundle(name: sandboxSavePreviewName, id: "dev.hazakura.editor.next.sandbox-save-preview.dev",
                      entitlementKeys: sandboxPreviewEntitlements, expectedDisplayName: sandboxSavePreviewName),
]
do {
    if args.count == 2, args[0] == "--core-ai-xpc-probe", !args[1].isEmpty {
        try verifyProbe(at: URL(fileURLWithPath: args[1], isDirectory: true))
    } else if args.count == 1, !args[0].isEmpty, !args[0].hasPrefix("--") {
        let products = URL(fileURLWithPath: args[0], isDirectory: true)
        for bundle in expected {
            try bundle.verify(at: products.appending(path: bundle.name + ".app", directoryHint: .isDirectory))
        }
    } else {
        stop("Usage: swift next/scripts/verify-dev-bundles.swift <SwiftPM bin path> | --core-ai-xpc-probe <probe app path>", status: 2)
    }
} catch let failure as Failure {
    stop(failure.reason, status: 1)
} catch {
    stop("Cannot inspect the development bundle contents.", status: 1)
}
