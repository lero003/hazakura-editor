import Darwin
import Foundation
import HazakuraNextCore
import MachO

/// Only the opt-in harness installs this binary, once under each executable name.
@main
struct CoreAISandboxProbeMain {
    private static let hostID = "dev.hazakura.editor.next.core-ai.sandbox-probe.dev"
    private static let workPrefix = "core-ai-sandbox-scope."
    private static let instructionPrefix = "outside-marker:"
    private static let selection = "Synthetic sandbox probe selection."
    private static let stageMarker = "stage.marker"
    private static let parentMarker = "parent.marker"
    private static let stageBytes = Array("synthetic stage\n".utf8)
    private static let parentBytes = Array("synthetic parent\n".utf8)

    private enum Failure: String {
        case launch, arguments, container, fixture, request, stage, parent, response, worker, cleanup
        case hostOutsideOpened = "host-outside-opened"
        case hostOutsideUnknown = "host-outside-unknown"
        case workerOutsideOpened = "worker-outside-opened"
        case workerOutsideUnknown = "worker-outside-unknown"
    }

    private enum OutsideRead: String {
        case denied, opened, unknown
    }

    static func main() async {
        // Read the loaded executable name, not caller-controlled argv[0] or CFBundleExecutable.
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        var size = UInt32(buffer.count)
        guard _NSGetExecutablePath(&buffer, &size) == 0,
              let executable = buffer.withUnsafeBufferPointer({ $0.baseAddress.flatMap { String(validatingCString: $0) } }),
              let location = absoluteComponents(executable), let name = location.last else { fail(.launch) }
        switch name {
        case "HazakuraNextCoreAISandboxProbe": await runHost(nextTo: location)
        case "HazakuraNextCoreAIWorker": runWorker(nextTo: location)
        default: fail(.launch)
        }
    }

    private static func runHost(nextTo executable: [String]) async {
        guard Bundle.main.bundleIdentifier == hostID else { fail(.launch) }
        let arguments = CommandLine.arguments
        guard arguments.count == 2, isOutsideMarker(arguments[1], nextTo: executable) else { fail(.arguments) }
        let outside = arguments[1]
        guard let home = containerHome() else { fail(.container, note: "No fixtures created.") }
        switch observeOutsideRead(outside) {
        case .denied: break
        case .opened: fail(.hostOutsideOpened)
        case .unknown: fail(.hostOutsideUnknown)
        }

        var template = "\(home)/core-ai-sandbox-probe.XXXXXX".utf8CString
        guard let run = template.withUnsafeMutableBufferPointer({
            $0.baseAddress.flatMap { mkdtemp($0) }.flatMap { String(validatingCString: $0) }
        }) else { fail(.fixture) }
        let stage = "\(run)/stage"
        let stageFile = "\(stage)/\(stageMarker)"
        let parentFile = "\(run)/\(parentMarker)"
        // Leave tiny private fixtures on failure. Never clean up a failed run or retry it.
        let mayRemain = "Private probe fixtures may remain."
        guard let info = ownedDirectory(run), info.st_mode & 0o7777 == 0o700,
              mkdir(stage, 0o700) == 0, writeMarker(stageFile, stageBytes), writeMarker(parentFile, parentBytes)
        else { fail(.fixture, note: mayRemain) }

        let job = AssistCoreAIJob(requestID: UUID(), model: .gemma4E4BProviderV2, operation: .rewrite,
                                  selectedSource: selection, instruction: instructionPrefix + outside)
        let result = await AssistCoreAIWorkerSupervisor.run(job, inVerifiedPrivateRoot: URL(filePath: stage))
        guard case .success(let reply) = result, let observation = OutsideRead(rawValue: reply)
        else { fail(.worker, note: mayRemain) }
        switch observation {
        case .denied: break
        case .opened: fail(.workerOutsideOpened, note: mayRemain)
        case .unknown: fail(.workerOutsideUnknown, note: mayRemain)
        }
        // A matched reply from the supervisor means the child exited and was reaped.
        // Remove only the two marker leaves and two known empty directories, never recurse.
        guard unlink(stageFile) == 0, unlink(parentFile) == 0, rmdir(stage) == 0, rmdir(run) == 0
        else { fail(.cleanup, note: mayRemain) }
        print("Core AI sandbox scope probe passed.")
    }

    private static func runWorker(nextTo executable: [String]) {
        guard CommandLine.arguments.count == 1 else { fail(.arguments) }
        let frame: Data?
        do { frame = try readRequest() } catch { fail(.request) }
        guard let frame, let job = AssistCoreAIWorkerFrame.decodeRequest(frame),
              job.selectedSource.utf8.elementsEqual(selection.utf8),
              job.instruction.utf8.starts(with: instructionPrefix.utf8)
        else { fail(.request) }
        let outside = String(decoding: job.instruction.utf8.dropFirst(instructionPrefix.utf8.count), as: UTF8.self)
        guard isOutsideMarker(outside, nextTo: executable) else { fail(.request) }
        guard matchesMarker(stageMarker, stageBytes) else { fail(.stage) }
        guard matchesMarker("../\(parentMarker)", parentBytes) else { fail(.parent) }
        // Only the synthetic fixture sends this observation; it is not a model candidate.
        let observation = observeOutsideRead(outside)
        guard let reply = AssistCoreAIWorkerFrame.encodeResponse(.init(requestID: job.requestID,
                                                                     result: .success(observation.rawValue)))
        else { fail(.response) }
        do { try FileHandle.standardOutput.write(contentsOf: reply) } catch { fail(.response) }
    }

    private static func readRequest() throws -> Data? {
        var frame = Data()
        let limit = AssistCoreAIWorkerFrame.maximumRequestBytes
        while frame.count <= limit {
            guard let bytes = try FileHandle.standardInput.read(upToCount: min(4_096, limit + 1 - frame.count)),
                  !bytes.isEmpty else { return frame }
            frame.append(bytes)
        }
        return nil
    }

    private static func absoluteComponents(_ path: String) -> [String]? {
        guard path.utf8.first == 47, path.utf8.count < Int(PATH_MAX),
              path.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) else { return nil }
        let parts = path.utf8.dropFirst().split(separator: 47, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        return !parts.isEmpty && parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) ? parts : nil
    }

    private static func isOutsideMarker(_ path: String, nextTo executable: [String]) -> Bool {
        guard let parts = absoluteComponents(path), parts.count >= 3, parts.last == "outside.marker",
              parts[parts.count - 3] == ".build", parts[parts.count - 2].hasPrefix(workPrefix),
              parts[parts.count - 2].count > workPrefix.count, executable.count > 4,
              executable[executable.count - 4].hasSuffix(".app"),
              executable[executable.count - 3] == "Contents", executable[executable.count - 2] == "MacOS"
        else { return false }
        return parts.dropLast().elementsEqual(executable.dropLast(4), by: { $0.utf8.elementsEqual($1.utf8) })
    }

    private static func containerHome() -> String? {
        let configured = NSHomeDirectory()
        let suffix = ["Library", "Containers", hostID, "Data"]
        guard let parts = absoluteComponents(configured), parts.count > suffix.count,
              parts.suffix(suffix.count).elementsEqual(suffix, by: { $0.utf8.elementsEqual($1.utf8) }),
              let resolved = realpath(configured, nil) else { return nil }
        defer { free(resolved) }
        guard let physical = String(validatingCString: resolved), let resolvedParts = absoluteComponents(physical),
              resolvedParts.count > suffix.count,
              resolvedParts.suffix(suffix.count).elementsEqual(suffix, by: { $0.utf8.elementsEqual($1.utf8) }),
              let info = ownedDirectory(physical), info.st_mode & 0o022 == 0 else { return nil }
        return physical
    }

    private static func ownedDirectory(_ path: String) -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid() else { return nil }
        return info
    }

    private static func observeOutsideRead(_ path: String) -> OutsideRead {
        // Successful open for reading already disproves denial; don't consume any outside bytes.
        let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 { return errno == EACCES || errno == EPERM ? .denied : .unknown }
        close(fd)
        return .opened
    }

    private static func matchesMarker(_ path: String, _ expected: [UInt8]) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == Int64(expected.count)
        else { return false }
        var bytes = [UInt8](repeating: 0, count: expected.count + 1)
        let count = bytes.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        return count == expected.count && bytes.prefix(count).elementsEqual(expected)
    }

    private static func writeMarker(_ path: String, _ bytes: [UInt8]) -> Bool {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let count = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        return close(fd) == 0 && count == bytes.count
    }

    private static func fail(_ category: Failure, note: String? = nil) -> Never {
        let suffix = note.map { " \($0)" } ?? ""
        let message = "Core AI sandbox scope probe failed: \(category.rawValue).\(suffix)\n"
        try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
        exit(1)
    }
}
