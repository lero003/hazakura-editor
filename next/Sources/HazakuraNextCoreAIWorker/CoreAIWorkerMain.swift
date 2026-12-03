import Darwin
import Foundation
import HazakuraNextCore
import HazakuraNextCoreAIRuntime

/// One fixed job per process. The future service sets the working directory to
/// its verified, exclusively owned stage and holds it until OS-observed exit.
@main
struct CoreAIWorkerMain {
    static func main() async {
        guard CommandLine.arguments.count == 1 else { exit(2) }
        do {
            guard let frame = try readRequest(), let job = AssistCoreAIWorkerFrame.decodeRequest(frame),
                  let output = reserveReplyPipe() else { exit(2) }
            defer { try? output.close() }
            let root = URL(filePath: FileManager.default.currentDirectoryPath, directoryHint: .isDirectory)
            let result = await LocalGemmaRewriteJob.generate(job, inVerifiedPrivateRoot: root)
            guard let reply = AssistCoreAIWorkerFrame.encodeResponse(.init(requestID: job.requestID, result: result))
            else { exit(3) }
            try output.write(contentsOf: reply)
        } catch {
            // Keep lower-layer errors, file paths and manuscript text out of diagnostics.
            exit(3)
        }
    }

    private static func readRequest() throws -> Data? {
        var request = Data()
        let limit = AssistCoreAIWorkerFrame.maximumRequestBytes
        while request.count <= limit {
            let length = min(4_096, limit + 1 - request.count)
            guard let bytes = try FileHandle.standardInput.read(upToCount: length), !bytes.isEmpty else {
                return request
            }
            request.append(bytes)
        }
        return nil
    }

    /// The protocol uses the original stdout. Lower layers get neither output
    /// stream, so their diagnostics cannot become frames or echo the selection.
    private static func reserveReplyPipe() -> FileHandle? {
        let replyFD = fcntl(STDOUT_FILENO, F_DUPFD_CLOEXEC, 3)
        guard replyFD >= 0 else { return nil }
        let nullFD = open("/dev/null", O_WRONLY | O_CLOEXEC)
        guard nullFD >= 0 else {
            close(replyFD)
            return nil
        }
        defer { if nullFD != STDOUT_FILENO && nullFD != STDERR_FILENO { close(nullFD) } }
        guard dup2(nullFD, STDOUT_FILENO) >= 0, dup2(STDOUT_FILENO, STDERR_FILENO) >= 0 else {
            close(replyFD)
            return nil
        }
        return FileHandle(fileDescriptor: replyFD, closeOnDealloc: true)
    }
}
