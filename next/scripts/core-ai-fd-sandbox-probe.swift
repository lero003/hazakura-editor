// Opt-in OS probe. Not part of SwiftPM, a product XPC service, or a model loader.
import Darwin
import Dispatch
import Foundation
import Synchronization
import XPC

@main
struct CoreAIFDSandboxProbe {
    private static let hostID = "dev.hazakura.editor.next.fd-sandbox-probe.dev"
    private static let serviceID = "dev.hazakura.editor.next.fd-sandbox-probe.service.dev"
    private static let marker = "asset.marker"
    private static let control = "control.marker"
    private static let bytes = Array("synthetic model asset\n".utf8)
    private static let controlBytes = Array("synthetic unsent sibling\n".utf8)
    // This is a declaration check for the fixture only, not signing identity.
    private static let sandbox = XPCPeerRequirement.entitlement("com.apple.security.app-sandbox", matches: true)

    private struct Identity: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) { (device, inode) = (info.st_dev, info.st_ino) }
    }

    static func main() {
        guard CommandLine.arguments.count == 1 else { fail("arguments") }
        switch Bundle.main.bundleIdentifier {
        case hostID: runHost()
        case serviceID: runService()
        default: fail("bundle")
        }
    }

    private static func runHost() -> Never {
        guard let home = containerHome(for: hostID) else { fail("host-container") }
        let nonce = UUID().uuidString
        let directory = fixtureDirectory(home, nonce: nonce)
        let markerPath = "\(directory)/\(marker)"
        let controlPath = "\(directory)/\(control)"
        guard mkdir(directory, 0o700) == 0,
              let directoryID = identity(at: directory, type: S_IFDIR),
              let markerID = writeFixture(markerPath, bytes),
              let controlID = writeFixture(controlPath, controlBytes)
        else { fail("fixture-creation") }
        let message = xpc_dictionary_create(nil, nil, 0)
        do {
            let fd = openReadOnly(markerPath)
            guard fd >= 0 else { fail("host-marker-open") }
            defer { _ = close(fd) }
            guard matchesFixture(fd, markerID, bytes) else { fail("host-marker-changed") }
            guard let boxed = xpc_fd_create(fd) else { fail("fd-create") }
            xpc_dictionary_set_value(message, "asset", boxed)
            xpc_dictionary_set_string(message, "nonce", nonce)
        }
        guard let session = try? XPCSession(xpcService: serviceID, requirement: sandbox) else { fail("connect") }
        session.send(message: XPCDictionary(message)) { result in
            guard case .success(let response) = result else { fail("receive") }
            let proof = response.withUnsafeUnderlyingDictionary { reply in
                guard xpc_dictionary_get_count(reply) == 3, string(reply, "nonce") == nonce,
                      let pid = xpc_dictionary_get_value(reply, "pid"), xpc_get_type(pid) == XPC_TYPE_INT64,
                      xpc_int64_get_value(pid) > 0, xpc_int64_get_value(pid) != Int64(getpid())
                else { return nil as String? }
                return string(reply, "observation")
            }
            guard proof == "fd-readonly-paths-denied" else { fail("receiver-observation") }
            guard matchesFile(markerPath, markerID, bytes), matchesFile(controlPath, controlID, controlBytes)
            else { fail("host-bytes") }
            guard identity(at: directory, type: S_IFDIR) == directoryID,
                  identity(at: markerPath, type: S_IFREG) == markerID,
                  identity(at: controlPath, type: S_IFREG) == controlID,
                  unlink(markerPath) == 0, unlink(controlPath) == 0, rmdir(directory) == 0
            else { fail("cleanup") }
            print("Core AI cross-process sandbox FD probe passed.")
            exit(0)
        }
        withExtendedLifetime(session) { dispatchMain() }
    }

    private static func runService() -> Never {
        guard let home = containerHome(for: serviceID) else { fail("service-container") }
        // Only the ephemeral test nonce crosses XPC, never a path. Derive both
        // negative controls from the dedicated test IDs and the service's own home.
        let sibling = home.deletingLastPathComponent().deletingLastPathComponent()
        let hostHome = sibling.appending(path: hostID).appending(path: "Data")
        guard let listener = try? XPCListener(service: serviceID, requirement: sandbox, incomingSessionHandler: { request in
            request.accept { inactiveSession in
                inactiveSession.setPeerRequirement(sandbox)
                return Receiver(hostHome: hostHome)
            }
        }) else { fail("listen") }
        withExtendedLifetime(listener) { dispatchMain() }
    }

    private final class Receiver: XPCPeerHandler {
        let hostHome: URL
        // This fixture never retains a message or a descriptor after reply.
        let consumed = Mutex(false)

        init(hostHome: URL) { self.hostHome = hostHome }

        func handleIncomingRequest(_ input: XPCDictionary) -> XPCDictionary? {
            input.withUnsafeUnderlyingDictionary { request in
                guard xpc_dictionary_get_count(request) == 2, let nonce = string(request, "nonce"),
                      UUID(uuidString: nonce)?.uuidString == nonce,
                      let boxed = xpc_dictionary_get_value(request, "asset"), xpc_get_type(boxed) == XPC_TYPE_FD,
                      consumed.withLock({ used in if used { return false }; used = true; return true })
                else { return XPCDictionary(xpc_dictionary_create(nil, nil, 0)) }
                let fd = xpc_fd_dup(boxed)
                let directory = fixtureDirectory(hostHome, nonce: nonce)
                let observation = observe(fd, directory: directory)
                let reply = xpc_dictionary_create(nil, nil, 0)
                xpc_dictionary_set_string(reply, "nonce", nonce)
                xpc_dictionary_set_int64(reply, "pid", Int64(getpid()))
                xpc_dictionary_set_string(reply, "observation", observation)
                return XPCDictionary(reply)
            }
        }
    }

    private static func observe(_ fd: Int32, directory: String) -> String {
        guard fd >= 0 else { return "fd-dup" }
        defer { _ = close(fd) }
        let flags = fcntl(fd, F_GETFL)
        var info = stat()
        guard flags >= 0, flags & O_ACCMODE == O_RDONLY, flags & (O_EVTONLY | O_EXEC) == 0,
              fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == bytes.count,
              matchesBytes(fd, bytes) else { return "fd-read" }
        var byte: UInt8 = 0
        guard write(fd, &byte, 1) == -1, errno == EBADF else { return "fd-write" }
        guard deniedByOS("\(directory)/\(marker)"), deniedByOS("\(directory)/\(control)")
        else { return "path-not-denied" }
        return "fd-readonly-paths-denied"
    }

    private static func containerHome(for id: String) -> URL? {
        guard let resolved = realpath(NSHomeDirectory(), nil) else { return nil }
        defer { free(resolved) }
        guard let path = String(validatingCString: resolved), path.hasSuffix("/Library/Containers/\(id)/Data")
        else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(),
              info.st_mode & 0o022 == 0 else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    private static func fixtureDirectory(_ home: URL, nonce: String) -> String {
        home.appending(path: "core-ai-fd-fixture.\(nonce)").path
    }

    private static func openReadOnly(_ path: String) -> Int32 {
        open(path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    }

    private static func deniedByOS(_ path: String) -> Bool {
        let fd = openReadOnly(path)
        if fd < 0 { return errno == EPERM || errno == EACCES }
        _ = close(fd)
        return false // Never read bytes from a path that unexpectedly opens.
    }

    private static func identity(at path: String, type: mode_t) -> Identity? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == type, info.st_uid == geteuid()
        else { return nil }
        return Identity(info)
    }

    private static func matchesFile(_ path: String, _ expectedIdentity: Identity, _ expected: [UInt8]) -> Bool {
        let fd = openReadOnly(path)
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }
        return matchesFixture(fd, expectedIdentity, expected)
    }

    private static func matchesFixture(_ fd: Int32, _ expectedIdentity: Identity, _ expected: [UInt8]) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              Identity(info) == expectedIdentity, info.st_size == expected.count else { return false }
        // Verify the same descriptor that will cross XPC, without advancing its shared offset.
        var buffer = [UInt8](repeating: 0, count: expected.count + 1)
        let length = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
        return length == expected.count && buffer.prefix(length).elementsEqual(expected)
    }

    private static func matchesBytes(_ fd: Int32, _ expected: [UInt8]) -> Bool {
        var buffer = [UInt8](repeating: 0, count: expected.count + 1)
        let length = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        return length == expected.count && buffer.prefix(length).elementsEqual(expected)
    }

    private static func writeFixture(_ path: String, _ contents: [UInt8]) -> Identity? {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { _ = close(fd) }
        let length = contents.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        var info = stat()
        guard length == contents.count, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG
        else { return nil }
        return Identity(info)
    }

    private static func string(_ dictionary: xpc_object_t, _ key: String) -> String? {
        guard let value = xpc_dictionary_get_value(dictionary, key), xpc_get_type(value) == XPC_TYPE_STRING,
              xpc_string_get_length(value) <= 64, let pointer = xpc_string_get_string_ptr(value) else { return nil }
        return withExtendedLifetime(value) { String(validatingCString: pointer) }
    }

    private static func fail(_ category: String) -> Never {
        FileHandle.standardError.write(Data("Core AI cross-process FD probe failed: \(category). Synthetic fixtures may remain.\n".utf8))
        exit(1)
    }
}
