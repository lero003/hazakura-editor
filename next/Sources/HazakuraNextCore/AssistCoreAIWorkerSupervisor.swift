import Darwin
import Dispatch
import Foundation
import Synchronization

/// Used by the dedicated service, not by the editor or its handshake probe.
/// It is the sole reaper of the worker it spawns. Only the return from this
/// call permits the service to leave its private staging scope.
package enum AssistCoreAIWorkerSupervisor {
    package static func run(
        _ job: AssistCoreAIJob, inVerifiedPrivateRoot root: URL
    ) async -> Result<String, AssistGenerationResponse.Failure> {
        let worker = Bundle.main.bundleURL.appending(path: "Contents/MacOS/HazakuraNextCoreAIWorker")
        return await run(job, executable: worker, inVerifiedPrivateRoot: root)
    }

    // The executable override is only for synthetic tests inside this module's test target.
    static func run(
        _ job: AssistCoreAIJob, executable: URL, inVerifiedPrivateRoot root: URL,
        timeLimit: Duration = .seconds(120)
    ) async -> Result<String, AssistGenerationResponse.Failure> {
        guard !Task.isCancelled else { return .failure(.cancelled) }
        guard let request = AssistCoreAIWorkerFrame.encodeRequest(job) else { return .failure(.interrupted) }
        let deadline = ContinuousClock.now.advanced(by: timeLimit)
        let stopped = Mutex(false)
        let result: Result<String, AssistGenerationResponse.Failure> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Pipe I/O and child reaping must not occupy a Swift cooperative executor thread.
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: supervise(request, id: job.requestID,
                                                              executable: executable, root: root,
                                                              stopped: stopped, deadline: deadline))
                }
            }
        } onCancel: {
            stopped.withLock { $0 = true }
        }
        return Task.isCancelled ? .failure(.cancelled) : result
    }

    private static func supervise(
        _ request: Data, id: UUID, executable: URL, root: URL, stopped: borrowing Mutex<Bool>,
        deadline: ContinuousClock.Instant
    ) -> Result<String, AssistGenerationResponse.Failure> {
        guard keepsChildrenWaitable(), let input = makePipe() else { return .failure(.unavailable) }
        var writer = input.write
        defer { if writer >= 0 { close(writer) } }
        guard let output = makePipe() else {
            close(input.read)
            return .failure(.unavailable)
        }
        defer { close(output.read) }
        let pid = { () -> pid_t? in
            defer { close(input.read); close(output.write) }
            guard !stopped.withLock({ $0 }), ContinuousClock.now < deadline,
                  fcntl(writer, F_SETFL, O_NONBLOCK) == 0,
                  fcntl(writer, F_SETNOSIGPIPE, 1) == 0,
                  fcntl(output.read, F_SETFL, O_NONBLOCK) == 0 else { return nil }
            return spawn(executable, in: root, input: input.read, output: output.write)
        }()
        guard let pid else {
            if stopped.withLock({ $0 }) { return .failure(.cancelled) }
            return .failure(ContinuousClock.now >= deadline ? .timedOut : .unavailable)
        }

        var sent = 0
        var reply = Data()
        var eof = false
        var failed = false
        let limit = AssistCoreAIWorkerFrame.maximumResponseBytes
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while true {
            var exit = siginfo_t()
            // WEXITED excludes stop/continue notifications, including debugger stops.
            let waited = waitid(P_PID, id_t(pid), &exit, WEXITED | WNOHANG)
            if waited < 0 {
                if errno == EINTR { continue }
                holdWithoutExitEvidence()
            }
            let reaped = exit.si_pid == pid
            let cancelled = stopped.withLock { $0 }
            let expired = ContinuousClock.now >= deadline
            if cancelled || expired || failed {
                if !reaped {
                    // Only this supervisor reaps its child. With no automatic
                    // reaping the PID remains reserved until we observe exit.
                    guard keepsChildrenWaitable() else { holdWithoutExitEvidence() }
                    _ = Darwin.kill(pid, SIGKILL)
                    var final: Int32
                    repeat { final = waitid(P_PID, id_t(pid), &exit, WEXITED) } while final < 0 && errno == EINTR
                    if final != 0 || exit.si_pid != pid { holdWithoutExitEvidence() }
                }
                return .failure(cancelled ? .cancelled : expired ? .timedOut : .interrupted)
            }

            if writer >= 0 && !reaped {
                let count = request.withUnsafeBytes { bytes in
                    Darwin.write(writer, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                }
                if count > 0 { sent += count }
                if sent == request.count {
                    close(writer)
                    writer = -1 // EOF delimits the request.
                } else if count < 0 && errno != EAGAIN && errno != EINTR {
                    failed = true
                    continue
                }
            }
            // Drain only available bytes. Even after exit we require EOF, but
            // never wait for some other process that might hold the write end.
            while !eof {
                let size = min(buffer.count, limit + 1 - reply.count)
                let count = buffer.withUnsafeMutableBytes { Darwin.read(output.read, $0.baseAddress!, size) }
                if count > 0 {
                    reply.append(contentsOf: buffer.prefix(count))
                    if reply.count <= limit { continue }
                    failed = true
                } else if count == 0 { eof = true }
                else if errno == EINTR { continue }
                else if errno != EAGAIN { failed = true }
                break
            }
            if reaped {
                guard exit.si_code == CLD_EXITED, exit.si_status == 0,
                      sent == request.count, eof,
                      let decoded = AssistCoreAIWorkerFrame.decodeResponse(reply, expectedRequestID: id) else {
                    return .failure(.interrupted)
                }
                return ContinuousClock.now >= deadline ? .failure(.timedOut) : decoded.result
            }
            if failed { continue }
            var events = [pollfd(fd: writer, events: Int16(POLLOUT), revents: 0),
                          pollfd(fd: eof ? -1 : output.read, events: Int16(POLLIN), revents: 0)]
            if poll(&events, nfds_t(events.count), 25) < 0 && errno != EINTR { failed = true }
        }
    }

    private static func keepsChildrenWaitable() -> Bool {
        // The dedicated service owns SIGCHLD and must leave it at SIG_DFL
        // (not SIG_IGN), with no SA_NOCLDWAIT and no other waiters.
        var disposition = Darwin.sigaction()
        return sigaction(SIGCHLD, nil, &disposition) == 0
            && disposition.sa_flags & (SA_NOCLDWAIT | SA_SIGINFO) == 0
            && disposition.__sigaction_u.__sa_handler == nil
    }

    private static func holdWithoutExitEvidence() -> Never {
        // The dedicated service must not install a competing reaper. If that
        // invariant fails, do not signal the PID or let the caller clean up the
        // stage and advertise a completed job. No further jobs are admitted.
        let hold = DispatchSemaphore(value: 0)
        while true { hold.wait() }
    }

    private static func makePipe() -> (read: Int32, write: Int32)? {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return nil }
        defer { close(ends[0]); close(ends[1]) }
        // Keep all remap sources above the standard streams, even if the parent
        // entered with one of those streams closed.
        let readEnd = fcntl(ends[0], F_DUPFD_CLOEXEC, 3)
        guard readEnd >= 0 else { return nil }
        let writeEnd = fcntl(ends[1], F_DUPFD_CLOEXEC, 3)
        guard writeEnd >= 0 else { close(readEnd); return nil }
        return (readEnd, writeEnd)
    }

    private static func spawn(_ executable: URL, in root: URL, input: Int32, output: Int32) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard let executablePath = executable.withUnsafeFileSystemRepresentation({ $0.flatMap { strdup($0) } }) else { return nil }
        defer { free(executablePath) }
        return root.withUnsafeFileSystemRepresentation { rootPath in
            // XPC itself may still retain incoming descriptors, and a peer's
            // duplication and CLOEXEC setup are not atomic. Inherit only the
            // standard streams explicitly set below, even during another receive.
            guard let rootPath, executablePath[0] == 47, rootPath[0] == 47,
                  posix_spawn_file_actions_addchdir(&actions, rootPath) == 0,
                  posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0,
                  posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
                  posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
                  posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else { return nil }
            var pid: pid_t = 0
            var arguments: [UnsafeMutablePointer<CChar>?] = [executablePath, nil]
            // The sandbox is inherited, but a freshly launched Foundation process
            // also needs the service's container home to locate its Core AI cache.
            let serviceHome = NSHomeDirectory()
            guard serviceHome.hasPrefix("/"), let home = strdup("HOME=" + serviceHome) else { return nil }
            defer { free(home) }
            guard let foundationHome = strdup("CFFIXED_USER_HOME=" + serviceHome) else { return nil }
            defer { free(foundationHome) }
            let environment: [UnsafeMutablePointer<CChar>?] = [home, foundationHome, nil]
            return posix_spawn(&pid, executablePath, &actions, &attributes, &arguments, environment) == 0 ? pid : nil
        }
    }
}
