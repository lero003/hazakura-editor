import Foundation
import MachO
import Security

// Reads the bundles and their signatures; does not launch or re-sign them.
enum BundleSigning {
    case adHoc
    case signedProbe
}

struct DevelopmentBundle {
    let name: String
    let id: String
    let entitlementKeys: Set<String>
    var executable = "HazakuraNext"
    var packageType = "APPL"
    var hasProbeService = false
    var expectedDisplayName: String? = nil
    var hasTextDocumentTypes = false

    @discardableResult
    func verify(at url: URL, editorResources: Bool = false, includesCoreAIService: Bool = false,
                signing: BundleSigning = .adHoc) throws -> (plist: [String: Any], team: String?) {
        guard let bundle = Bundle(url: url), bundle.bundleIdentifier == id else {
            throw Failure(reason: "\(name): missing bundle or unexpected Info.plist identifier")
        }
        // SwiftPM builds one local architecture; the signed metadata below is slice-specific.
        guard bundle.executableArchitectures?.count == 1 else {
            throw Failure(reason: "\(name): expected a single-architecture development executable")
        }
        let info = try verifySignature(at: url, name: name, id: id, signing: signing)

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

        try verifySignedEntitlements(info, name: name, keys: entitlementKeys)
        try verifyDocumentTypes(in: signedPlist)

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

        // Only the explicitly requested XPC hosts may contain services.
        var expectedContents: Set<String> = ["Info.plist", "MacOS", "_CodeSignature"]
        if hasProbeService || includesCoreAIService { expectedContents.insert("XPCServices") }
        let contents = url.appending(path: "Contents", directoryHint: .isDirectory)
        let files = FileManager.default
        if editorResources {
            expectedContents.insert("Resources")
            let resources = contents.appending(path: "Resources")
            var expected: Set<String> = ["OKF.js", "ja.lproj", "en.lproj"]
            if hasTextDocumentTypes {
                expected.formUnion(["HazakuraEditor.icns", "Assets.car", "LICENSE", "THIRD_PARTY_NOTICES.md"])
                guard signedPlist["CFBundleIconName"] as? String == "HazakuraEditor" else {
                    throw Failure(reason: "\(name): missing signed application icon name")
                }
            }
            let entries: [(URL, Set<String>)] = [
                (resources, expected),
                (resources.appending(path: "en.lproj"), ["InfoPlist.strings", "Localizable.strings"]),
                (resources.appending(path: "ja.lproj"), ["InfoPlist.strings", "Kana.strings"]),
            ]
            for (directory, names) in entries {
                guard try Set(files.contentsOfDirectory(atPath: directory.path)) == names else {
                    throw Failure(reason: "\(name): unexpected files in \(directory.lastPathComponent)")
                }
            }
            guard signedPlist["CFBundleLocalizations"] as? [String] == ["ja", "en"] else {
                throw Failure(reason: "\(name): unexpected declared localizations")
            }
        }
        let bundleNames = try files.contentsOfDirectory(atPath: url.path)
        let contentsNames = try files.contentsOfDirectory(atPath: contents.path)
        let executableNames = try files.contentsOfDirectory(atPath: contents.appending(path: "MacOS").path)
        guard bundleNames == ["Contents"], Set(contentsNames) == expectedContents,
              executableNames == [executable], bundle.executableURL?.lastPathComponent == executable else {
            throw Failure(reason: "\(name): unexpected development bundle contents")
        }
        if signing == .adHoc { print("Verified \(id)") }
        return (signedPlist, info[kSecCodeInfoTeamIdentifier as String] as? String)
    }

    private func verifyDocumentTypes(in plist: [String: Any]) throws {
        for key in ["UTImportedTypeDeclarations", "UTExportedTypeDeclarations"] where plist[key] != nil {
            throw Failure(reason: "\(name): unexpected \(key) in the signed Info.plist")
        }
        let key = "CFBundleDocumentTypes"
        guard hasTextDocumentTypes else {
            guard plist[key] == nil else {
                throw Failure(reason: "\(name): unexpected \(key) in the signed Info.plist")
            }
            return
        }
        var expectedTypes = [("Markdown", "net.daringfireball.markdown"), ("Plain Text", "public.plain-text")]
            .map { typeName, contentType -> [String: Any] in
                ["CFBundleTypeName": typeName, "CFBundleTypeRole": "Editor",
                 "LSHandlerRank": "Alternate", "LSItemContentTypes": [contentType]]
            }
        expectedTypes.append(["CFBundleTypeName": "Image", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
                              "LSItemContentTypes": ["public.png", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"]])
        expectedTypes.append(["CFBundleTypeName": "Text and Source Files", "CFBundleTypeRole": "Editor",
                              "LSHandlerRank": "Alternate",
                              "LSItemContentTypes": ["public.text", "public.source-code", "public.data"]])
        guard let types = plist[key] as? NSArray, types.isEqual(to: expectedTypes) else {
            throw Failure(reason: "\(name): unexpected document type registrations in the signed Info.plist")
        }
    }
}

struct Failure: Error {
    let reason: String
}

func verifySignature(at url: URL, name: String, id: String, signing: BundleSigning = .adHoc) throws -> [String: Any] {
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
          let flags = info[kSecCodeInfoFlags as String] as? NSNumber else {
        throw Failure(reason: "\(name): cannot read signing information")
    }
    let isAdHoc = SecCodeSignatureFlags(rawValue: flags.uint32Value).contains(.adhoc)
    switch signing {
    case .adHoc:
        guard isAdHoc, info[kSecCodeInfoIdentifier as String] as? String == id else {
            throw Failure(reason: "\(name): expected the matching ad-hoc signature")
        }
    case .signedProbe:
        guard !isAdHoc, let team = info[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty else {
            throw Failure(reason: "\(name): expected a non-ad-hoc signature with a Team")
        }
        guard info[kSecCodeInfoIdentifier as String] as? String == id else {
            throw Failure(reason: "\(name): unexpected signing identifier")
        }
        var requirement: SecRequirement?
        let createRequirement = SecRequirementCreateWithString("anchor apple generic" as CFString, [], &requirement)
        guard createRequirement == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode),
                                         requirement) == errSecSuccess else {
            throw Failure(reason: "\(name): expected intact Apple-anchored signed code")
        }
    }
    return info
}

func verifySignedEntitlements(_ info: [String: Any], name: String, keys: Set<String>) throws {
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
    guard Set(entitlements.keys) == keys, entitlements.values.allSatisfy({ value in
        guard let boolean = value as? NSNumber, CFGetTypeID(boolean) == CFBooleanGetTypeID() else { return false }
        return boolean.boolValue
    }) else {
        throw Failure(reason: "\(name): unexpected signed entitlements")
    }
}

func stop(_ message: String, status: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(status)
}

func verifyProbe(at app: URL, signing: BundleSigning = .adHoc) throws {
    let sandboxOnly: Set<String> = ["com.apple.security.app-sandbox"]
    let host = DevelopmentBundle(name: "Core AI probe host", id: "dev.hazakura.editor.next.core-ai-probe.dev",
                                 entitlementKeys: sandboxOnly, executable: "HazakuraNextCoreAIProbeHost", hasProbeService: true)
    let service = DevelopmentBundle(name: "Core AI probe service", id: "dev.hazakura.editor.next.core-ai-probe.service.dev",
                                    entitlementKeys: sandboxOnly, executable: "HazakuraNextCoreAIProbeService", packageType: "XPC!")
    let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
    let services = contents.appending(path: "XPCServices", directoryHint: .isDirectory)
    let serviceName = service.id + ".xpc"
    let serviceURL = services.appending(path: serviceName, directoryHint: .isDirectory)
    let files = FileManager.default
    if signing == .signedProbe {
        // Check each component before Security recursively inspects the bundle.
        let directories = [(app, "app"), (contents, "Contents"), (services, "XPCServices"),
                           (serviceURL, "embedded service")]
        for (directory, name) in directories {
            guard let attributes = try? files.attributesOfItem(atPath: directory.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw Failure(reason: "Core AI probe: expected a non-symlink \(name) directory")
            }
        }
    }
    let hostSignature = try host.verify(at: app, signing: signing)
    guard try files.contentsOfDirectory(atPath: services.path) == [serviceName] else {
        throw Failure(reason: "Core AI probe: expected exactly one embedded service")
    }
    let serviceSignature = try service.verify(at: serviceURL, signing: signing)
    guard let hostArch = Bundle(url: app)?.executableArchitectures,
          hostArch == Bundle(url: serviceURL)?.executableArchitectures else {
        throw Failure(reason: "Core AI probe: host and service architectures differ")
    }
    if signing == .signedProbe {
        guard let hostTeam = hostSignature.team, let serviceTeam = serviceSignature.team,
              hostTeam.utf8.elementsEqual(serviceTeam.utf8) else {
            throw Failure(reason: "Core AI probe: host and service Teams differ")
        }
        print("Verified signed Core AI probe structure (not launched)")
    }
}

func verifyCoreAIMachO(at url: URL, minimumOS: UInt32 = 0x001B0200) throws {
    let name = url.lastPathComponent
    guard let file = try? FileHandle(forReadingFrom: url) else {
        throw Failure(reason: "\(name): cannot open Mach-O file")
    }
    defer { try? file.close() }

    func read(_ count: Int) throws -> Data {
        guard let bytes = try? file.read(upToCount: count), bytes.count == count else {
            throw Failure(reason: "\(name): cannot read complete Mach-O header and load commands")
        }
        return bytes
    }
    func word(_ bytes: Data, _ offset: Int) -> UInt32 {
        bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    let header = try read(MemoryLayout<mach_header_64>.size)
    guard word(header, 0) == MH_MAGIC_64, word(header, 4) == UInt32(CPU_TYPE_ARM64),
          word(header, 8) == UInt32(CPU_SUBTYPE_ARM64_ALL), word(header, 12) == UInt32(MH_EXECUTE) else {
        throw Failure(reason: "\(name): expected a thin arm64 Mach-O executable")
    }
    let count = Int(word(header, 16))
    let byteCount = Int(word(header, 20))
    // Inspect only the bounded load-command table, not the executable body.
    guard (8...1_048_576).contains(byteCount), count > 0, count <= byteCount / 8 else {
        throw Failure(reason: "\(name): invalid or oversized Mach-O load command table")
    }
    let commands = try read(byteCount)
    var offset = 0
    var foundBuildVersion = false
    for _ in 0..<count {
        guard byteCount - offset >= 8 else {
            throw Failure(reason: "\(name): truncated Mach-O load command")
        }
        let command = word(commands, offset)
        let size = Int(word(commands, offset + 4))
        guard size >= 8, size % 8 == 0, size <= byteCount - offset else {
            throw Failure(reason: "\(name): invalid Mach-O load command size")
        }
        func commandPath(_ label: String, minimumSize: Int) throws -> String {
            guard size > minimumSize else { throw Failure(reason: "\(name): malformed \(label) path") }
            let start = Int(word(commands, offset + 8))
            guard start >= minimumSize, start < size,
                  let end = commands[(offset + start)..<(offset + size)].firstIndex(of: 0),
                  end > offset + start,
                  let path = String(bytes: commands[(offset + start)..<end], encoding: .utf8) else {
                throw Failure(reason: "\(name): malformed \(label) path")
            }
            return path
        }
        switch command {
        case UInt32(LC_BUILD_VERSION):
            guard !foundBuildVersion, size >= 24, Int(word(commands, offset + 20)) * 8 == size - 24 else {
                throw Failure(reason: "\(name): malformed or duplicate LC_BUILD_VERSION")
            }
            let platform = word(commands, offset + 8)
            let minOS = word(commands, offset + 12)
            guard platform == PLATFORM_MACOS, minOS == minimumOS else {
                let version = "\(minOS >> 16).\((minOS >> 8) & 0xff).\(minOS & 0xff)"
                let expected = "\(minimumOS >> 16).\((minimumOS >> 8) & 0xff)"
                throw Failure(reason: "\(name): expected macOS \(expected) LC_BUILD_VERSION (found platform \(platform), minos \(version))")
            }
            foundBuildVersion = true
        case UInt32(LC_VERSION_MIN_MACOSX), UInt32(LC_VERSION_MIN_IPHONEOS),
             UInt32(LC_VERSION_MIN_TVOS), UInt32(LC_VERSION_MIN_WATCHOS):
            throw Failure(reason: "\(name): legacy version load command is not allowed")
        case UInt32(LC_RPATH):
            let path = try commandPath("LC_RPATH", minimumSize: 12)
            guard path == "@loader_path" || path == "@executable_path" else {
                throw Failure(reason: "\(name): unexpected LC_RPATH \(path.debugDescription)")
            }
        case UInt32(LC_LOAD_DYLIB), UInt32(LC_LOAD_WEAK_DYLIB), UInt32(LC_REEXPORT_DYLIB),
             UInt32(LC_LOAD_UPWARD_DYLIB), UInt32(LC_LAZY_LOAD_DYLIB):
            let path = try commandPath("dylib", minimumSize: 24)
            let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
            guard path.hasPrefix("/usr/lib/") || path.hasPrefix("/System/Library/"),
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
                throw Failure(reason: "\(name): non-system dylib \(path.debugDescription)")
            }
        case UInt32(LC_LOAD_DYLINKER):
            let path = try commandPath("LC_LOAD_DYLINKER", minimumSize: 12)
            guard path == "/usr/lib/dyld" else {
                throw Failure(reason: "\(name): unexpected dynamic linker \(path.debugDescription)")
            }
        case UInt32(LC_DYLD_ENVIRONMENT), UInt32(LC_PREBOUND_DYLIB), UInt32(LC_LOADFVMLIB), UInt32(LC_FVMFILE),
             0x3a: // LC_LAZY_LOAD_DYLIB_INFO is not declared by older SDKs.
            throw Failure(reason: "\(name): unexpected loader configuration command 0x\(String(command, radix: 16))")
        default:
            break
        }
        offset += size
    }
    guard offset == byteCount else { throw Failure(reason: "\(name): unparsed Mach-O load command bytes") }
    guard foundBuildVersion else { throw Failure(reason: "\(name): missing LC_BUILD_VERSION") }
}

func verifyCoreAIService(at bundle: URL) throws {
    let serviceID = "dev.hazakura.editor.next.core-ai.service.dev"
    let workerID = "dev.hazakura.editor.next.core-ai.worker.dev"
    let service = "HazakuraNextCoreAIService"
    let worker = "HazakuraNextCoreAIWorker"
    let label = "Core AI service"
    let files = FileManager.default

    func requireType(_ path: URL, _ type: FileAttributeType, relative: String) throws {
        guard let attributes = try? files.attributesOfItem(atPath: path.path),
              attributes[.type] as? FileAttributeType == type else {
            throw Failure(reason: "\(label): missing or wrong file type at \(relative)")
        }
    }
    func requireEntries(_ relative: String, _ expected: Set<String>) throws {
        let directory = relative == "." ? bundle : bundle.appending(path: relative)
        try requireType(directory, .typeDirectory, relative: relative)
        guard let entries = try? files.contentsOfDirectory(atPath: directory.path) else {
            throw Failure(reason: "\(label): cannot list entries in \(relative)")
        }
        let names = Set(entries)
        let unexpected = names.subtracting(expected).sorted()
        guard unexpected.isEmpty else {
            throw Failure(reason: "\(label): unexpected entries in \(relative): \(unexpected.joined(separator: ", "))")
        }
        let missing = expected.subtracting(names).sorted()
        guard missing.isEmpty else {
            throw Failure(reason: "\(label): missing entries in \(relative): \(missing.joined(separator: ", "))")
        }
    }

    guard bundle.lastPathComponent == serviceID + ".xpc" else {
        throw Failure(reason: "\(label): expected the \(serviceID).xpc bundle")
    }
    try requireEntries(".", ["Contents"])
    try requireEntries("Contents", ["Info.plist", "MacOS", "_CodeSignature"])
    try requireEntries("Contents/MacOS", [service, worker])
    try requireEntries("Contents/_CodeSignature", ["CodeResources"])
    for relative in ["Contents/Info.plist", "Contents/_CodeSignature/CodeResources",
                     "Contents/MacOS/\(service)", "Contents/MacOS/\(worker)"] {
        try requireType(bundle.appending(path: relative), .typeRegular, relative: relative)
    }

    let binaries = bundle.appending(path: "Contents/MacOS", directoryHint: .isDirectory)
    for binary in [service, worker] {
        let url = binaries.appending(path: binary)
        guard files.isExecutableFile(atPath: url.path) else {
            throw Failure(reason: "\(binary): expected an executable file")
        }
        try verifyCoreAIMachO(at: url)
    }

    let sandbox = "com.apple.security.app-sandbox"
    let serviceInfo = try verifySignature(at: bundle, name: label, id: serviceID)
    guard let plist = serviceInfo[kSecCodeInfoPList as String] as? [String: Any],
          plist["CFBundleIdentifier"] as? String == serviceID,
          plist["CFBundleExecutable"] as? String == service,
          plist["CFBundlePackageType"] as? String == "XPC!",
          plist["LSMinimumSystemVersion"] as? String == "27.2" else {
        throw Failure(reason: "\(label): expected the dedicated XPC! identity, executable and macOS 27.2 in the signed Info.plist")
    }
    guard plist["XPCService"] as? [String: String] == ["ServiceType": "Application"] else {
        throw Failure(reason: "\(label): expected only Application scope in the signed XPCService configuration")
    }
    let keys: Set<String> = ["CFBundleIdentifier", "CFBundleExecutable", "CFBundlePackageType",
                             "LSMinimumSystemVersion", "XPCService"]
    let unexpectedKeys = Set(plist.keys).subtracting(keys).sorted()
    guard unexpectedKeys.isEmpty else {
        throw Failure(reason: "\(label): unexpected signed Info.plist keys: \(unexpectedKeys.joined(separator: ", "))")
    }
    try verifySignedEntitlements(serviceInfo, name: label, keys: [sandbox])
    let workerInfo = try verifySignature(at: binaries.appending(path: worker), name: "Core AI worker", id: workerID)
    try verifySignedEntitlements(workerInfo, name: "Core AI worker", keys: [sandbox, "com.apple.security.inherit"])
    print("Verified \(serviceID) and \(workerID)")
}

func verifyCoreAIHost(at app: URL) throws {
    let label = "Core AI assembly host"
    let host = DevelopmentBundle(name: label, id: "dev.hazakura.editor.next.dev", entitlementKeys: [])
    let files = FileManager.default
    guard try files.attributesOfItem(atPath: app.path)[.type] as? FileAttributeType == .typeDirectory else {
        throw Failure(reason: "\(label): expected a non-symlink app directory")
    }
    let directories = ["Contents", "Contents/MacOS", "Contents/_CodeSignature", "Contents/XPCServices"]
    let regularFiles = ["Contents/Info.plist", "Contents/MacOS/HazakuraNext", "Contents/_CodeSignature/CodeResources"]
    for (paths, type) in [(directories, FileAttributeType.typeDirectory), (regularFiles, .typeRegular)] {
        for path in paths {
            let attributes = try? files.attributesOfItem(atPath: app.appending(path: path).path)
            guard attributes?[.type] as? FileAttributeType == type else {
                throw Failure(reason: "\(label): missing or wrong file type at \(path)")
            }
        }
    }
    let plist = try host.verify(at: app, includesCoreAIService: true).plist
    let expectedKeys: Set<String> = ["CFBundleIdentifier", "CFBundleExecutable", "CFBundlePackageType",
                                     "CFBundleName", "CFBundleDisplayName", "LSMinimumSystemVersion",
                                     "LSMultipleInstancesProhibited"]
    guard Set(plist.keys) == expectedKeys, plist["LSMinimumSystemVersion"] as? String == "26.0",
          plist["CFBundleName"] as? String == "Hazakura Editor Next",
          plist["CFBundleDisplayName"] as? String == "Hazakura Editor Next (Core AI Assembly)",
          let singleInstance = plist["LSMultipleInstancesProhibited"] as? NSNumber,
          CFGetTypeID(singleInstance) == CFBooleanGetTypeID(), singleInstance.boolValue else {
        throw Failure(reason: "\(label): expected the unconfigured macOS 26 host Info.plist")
    }
    let serviceName = "dev.hazakura.editor.next.core-ai.service.dev.xpc"
    let services = app.appending(path: "Contents/XPCServices", directoryHint: .isDirectory)
    guard try files.contentsOfDirectory(atPath: services.path) == [serviceName] else {
        throw Failure(reason: "\(label): expected exactly one embedded Core AI service")
    }
    let executable = app.appending(path: "Contents/MacOS/HazakuraNext")
    guard files.isExecutableFile(atPath: executable.path) else {
        throw Failure(reason: "\(label): expected an executable host")
    }
    try verifyCoreAIMachO(at: executable, minimumOS: 0x001A0000)
    try verifyCoreAIService(at: services.appending(path: serviceName, directoryHint: .isDirectory))
}

let args = Array(CommandLine.arguments.dropFirst())
let sandboxPreviewEntitlements: Set<String> = [
    "com.apple.security.app-sandbox",
    "com.apple.security.files.user-selected.read-write",
]
let sandboxSavePreviewName = "Hazakura Editor Next Sandbox Save Preview"
let expected = [
    DevelopmentBundle(name: "Hazakura Editor Next", id: "dev.hazakura.editor.next.dev", entitlementKeys: [],
                      hasTextDocumentTypes: true),
    DevelopmentBundle(name: "Hazakura Editor Next Assist Demo", id: "dev.hazakura.editor.next.assist-demo.dev", entitlementKeys: []),
    DevelopmentBundle(name: "Hazakura Editor Next Sandbox Preview", id: "dev.hazakura.editor.next.sandbox-preview.dev",
                      entitlementKeys: sandboxPreviewEntitlements),
    DevelopmentBundle(name: sandboxSavePreviewName, id: "dev.hazakura.editor.next.sandbox-save-preview.dev",
                      entitlementKeys: sandboxPreviewEntitlements, expectedDisplayName: sandboxSavePreviewName),
]
do {
    if args.count == 2, args[0] == "--device-qa", !args[1].isEmpty {
        let name = "Hazakura Editor 5 Device QA"
        try DevelopmentBundle(name: name, id: "dev.hazakura.editor.next.device-qa.dev",
                              entitlementKeys: sandboxPreviewEntitlements.union(["com.apple.security.network.client", "com.apple.security.files.bookmarks.app-scope"]),
                              expectedDisplayName: name, hasTextDocumentTypes: true)
            .verify(at: URL(fileURLWithPath: args[1], isDirectory: true), editorResources: true)
    } else if args.count == 2, args[0] == "--core-ai-xpc-probe", !args[1].isEmpty {
        try verifyProbe(at: URL(fileURLWithPath: args[1], isDirectory: true))
    } else if args.count == 2, args[0] == "--signed-core-ai-xpc-probe", !args[1].isEmpty {
        try verifyProbe(at: URL(fileURLWithPath: args[1], isDirectory: true), signing: .signedProbe)
    } else if args.count == 2, args[0] == "--core-ai-xpc-service", !args[1].isEmpty {
        try verifyCoreAIService(at: URL(fileURLWithPath: args[1], isDirectory: true))
    } else if args.count == 2, args[0] == "--core-ai-xpc-host", !args[1].isEmpty {
        try verifyCoreAIHost(at: URL(fileURLWithPath: args[1], isDirectory: true))
    } else if args.count == 1, !args[0].isEmpty, !args[0].hasPrefix("--") {
        let products = URL(fileURLWithPath: args[0], isDirectory: true)
        for bundle in expected {
            try bundle.verify(at: products.appending(path: bundle.name + ".app", directoryHint: .isDirectory),
                              editorResources: true)
        }
    } else {
        stop("Usage: swift next/scripts/verify-dev-bundles.swift <SwiftPM bin path> | --device-qa <QA app path> | --core-ai-xpc-probe <probe app path> | --signed-core-ai-xpc-probe <signed probe app path> | --core-ai-xpc-service <service .xpc path> | --core-ai-xpc-host <app path>", status: 2)
    }
} catch let failure as Failure {
    stop(failure.reason, status: 1)
} catch {
    stop("Cannot inspect the development bundle contents.", status: 1)
}
