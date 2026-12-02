import Darwin
import Foundation

/// Runs one child process for `AntigravityClient` with `posix_spawn`:
/// - the child disclaims responsibility, so macOS privacy checks (TCC) treat it as its own
///   "responsible process" instead of attributing its file access to GeminiUsageBar (which may
///   hold Full Disk Access for Safari cookies);
/// - it starts in its own process group with default signal handlers and an empty signal mask
///   (an ignored or blocked SIGTERM in the app is not inherited), and inherits no descriptors
///   besides stdin (`/dev/null`) and the stdout/stderr pipes;
/// - stdout and stderr are drained concurrently through non-blocking dispatch read sources, so a
///   chatty child can never block on a full pipe buffer;
/// - the result is delivered when the process exits (not when the pipes reach EOF, which a
///   grandchild holding the pipe open could postpone forever);
/// - after `timeout` the child's process group gets SIGTERM, then SIGKILL `killGracePeriod`
///   seconds later; the child is always reaped.
///
/// All mutable state is confined to `queue`. Output is kept in memory only and never logged.
final class AntigravityProcessRunner: @unchecked Sendable {
    struct Output: Sendable {
        /// Exit status, or the signal number when `terminatedBySignal`.
        var exitCode: Int32
        var terminatedBySignal: Bool
        var stdout: Data
        var stderr: Data
        var timedOut: Bool
    }

    struct LaunchError: Error {
        var message: String
    }

    static let killGracePeriod: TimeInterval = 2
    /// Upper bound kept per stream; anything beyond is read and discarded.
    static let maxCapturedBytes = 8 * 1024 * 1024

    private final class Capture {
        let source: DispatchSourceRead
        var data = Data()
        var closed = false

        init(source: DispatchSourceRead) {
            self.source = source
        }
    }

    private let queue = DispatchQueue(label: "GeminiUsageCore.AntigravityProcessRunner")
    private let executable: URL
    private let arguments: [String]
    private let environment: [String: String]
    private let currentDirectory: URL
    private let timeout: TimeInterval

    // Confined to `queue`.
    private var captures: [Int32: Capture] = [:]
    private var stdoutFD: Int32 = -1
    private var stderrFD: Int32 = -1
    private var readBuffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var continuation: CheckedContinuation<Output, Error>?
    private var finished = false
    private var cancelled = false
    private var timedOut = false
    /// The child (also its process group id); 0 until launched.
    private var pid: pid_t = 0
    private var exitSource: DispatchSourceProcess?
    private var exited = false
    private var reaped = false
    /// SIGTERM sent (timeout or cancellation); SIGKILL follows after the grace period.
    private var terminating = false
    private var killSent = false

    private init(executable: URL, arguments: [String], environment: [String: String], currentDirectory: URL, timeout: TimeInterval) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.currentDirectory = currentDirectory
        self.timeout = timeout
    }

    /// Launches the process and waits (without blocking a thread) until it exits or is killed.
    /// Throws `LaunchError` when it cannot be started and `CancellationError` when the task is cancelled.
    static func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectory: URL,
        timeout: TimeInterval
    ) async throws -> Output {
        let runner = AntigravityProcessRunner(
            executable: executable,
            arguments: arguments,
            environment: environment,
            currentDirectory: currentDirectory,
            timeout: timeout
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                runner.start(continuation)
            }
        } onCancel: {
            runner.cancel()
        }
    }

    // MARK: - Lifecycle (all on `queue`)

    private func start(_ continuation: CheckedContinuation<Output, Error>) {
        queue.async { [self] in
            if finished || cancelled {
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            do {
                try launch()
            } catch {
                finish(.failure(error))
                return
            }
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.handleTimeout()
            }
        }
    }

    /// Spawns the child with both pipes attached, then watches its output and its exit.
    private func launch() throws {
        let stdoutPipe = try Self.makePipe()
        let stderrPipe: (read: Int32, write: Int32)
        do {
            stderrPipe = try Self.makePipe()
        } catch {
            close(stdoutPipe.read)
            close(stdoutPipe.write)
            throw error
        }
        let spawned = Self.spawn(
            executable: executable.path,
            arguments: arguments,
            environment: environment,
            directory: currentDirectory.path,
            stdout: stdoutPipe.write,
            stderr: stderrPipe.write
        )
        // The child has its own copies of the write ends; ours must go or EOF never arrives.
        close(stdoutPipe.write)
        close(stderrPipe.write)
        switch spawned {
        case .success(let child):
            pid = child
        case .failure(let error):
            close(stdoutPipe.read)
            close(stderrPipe.read)
            throw error
        }
        stdoutFD = capture(stdoutPipe.read)
        stderrFD = capture(stderrPipe.read)
        watchExit()
    }

    private func cancel() {
        queue.async { [self] in
            cancelled = true
            guard !finished else { return }
            terminate()
            finish(.failure(CancellationError()))
        }
    }

    private func handleTimeout() {
        guard !finished else { return }
        timedOut = true
        terminate()
        // Hard deadline in case the exit is never observed (e.g. the child is stuck in the kernel).
        queue.asyncAfter(deadline: .now() + Self.killGracePeriod + 2) { [weak self] in
            guard let self, !self.finished else { return }
            self.finish(.success(self.output(exitCode: -1, terminatedBySignal: false)))
        }
    }

    /// SIGTERM to the child's process group now, SIGKILL after the grace period if anything is left.
    private func terminate() {
        guard pid > 0, !exited, !terminating else { return }
        terminating = true
        signalProcessGroup(SIGTERM)
        // Strong capture: the escalation (and the reaping) must happen even after the caller has
        // its result.
        queue.asyncAfter(deadline: .now() + Self.killGracePeriod) { [self] in
            guard !reaped else { return }
            killSent = true
            signalProcessGroup(SIGKILL)
            if exited {
                reap()
            }
        }
    }

    /// Signals the child's process group (helpers it started too), and the child itself if it
    /// left the group. Only used while the child is unreaped: its pid, and with it the group id,
    /// can't belong to another process yet.
    private func signalProcessGroup(_ signal: Int32) {
        guard pid > 0, !reaped else { return }
        if kill(-pid, signal) != 0 || getpgid(pid) != pid {
            kill(pid, signal)
        }
    }

    private func watchExit() {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        // Strong capture on purpose: the runner lives until its child has exited and been reaped.
        // The cycle ends when the source is cancelled in `processDidExit`.
        source.setEventHandler { [self] in
            processDidExit()
        }
        exitSource = source
        source.resume()
    }

    private func processDidExit() {
        guard !exited else { return }
        exited = true
        exitSource?.cancel()
        exitSource = nil
        let status = Self.exitStatus(of: pid)
        // While a SIGKILL for the group is still pending, keep the zombie: it reserves the group
        // id, so that SIGKILL can't reach an unrelated process group. Without a status there is
        // no zombie to keep (already collected, e.g. SIGCHLD ignored): never signal that pid again.
        if status == nil || !terminating || killSent {
            reap()
        }
        guard !finished else { return }
        // Collect whatever the child wrote before exiting (non-blocking, so a grandchild that keeps
        // the pipe open cannot stall us).
        for fd in Array(captures.keys) {
            drain(fd)
        }
        finish(.success(output(exitCode: status?.code ?? -1, terminatedBySignal: status?.bySignal ?? false)))
    }

    private func reap() {
        guard !reaped else { return }
        reaped = true
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
    }

    private func output(exitCode: Int32, terminatedBySignal: Bool) -> Output {
        Output(
            exitCode: exitCode,
            terminatedBySignal: terminatedBySignal,
            stdout: captures[stdoutFD]?.data ?? Data(),
            stderr: captures[stderrFD]?.data ?? Data(),
            timedOut: timedOut
        )
    }

    private func finish(_ result: Result<Output, Error>) {
        guard !finished else { return }
        finished = true
        for capture in captures.values {
            stopCapture(capture)
        }
        let continuation = self.continuation
        self.continuation = nil
        continuation?.resume(with: result)
    }

    // MARK: - Pipes (all on `queue`)

    private func capture(_ fd: Int32) -> Int32 {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        captures[fd] = Capture(source: source)
        source.setEventHandler { [weak self] in
            self?.drain(fd)
        }
        // The descriptor may only be closed once the source is cancelled.
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        return fd
    }

    /// Reads what `fd` has buffered, keeping at most `maxCapturedBytes`: a chunk that crosses the
    /// cap is cut at it, and everything after is read and dropped so the child never blocks on a
    /// full pipe.
    private func drain(_ fd: Int32) {
        guard let capture = captures[fd], !capture.closed else { return }
        while true {
            let count = readBuffer.withUnsafeMutableBytes { buffer in
                read(fd, buffer.baseAddress, buffer.count)
            }
            if count > 0 {
                let room = Self.maxCapturedBytes - capture.data.count
                if room > 0 {
                    capture.data.append(contentsOf: readBuffer[0..<min(count, room)])
                }
                continue
            }
            if count == 0 {
                stopCapture(capture) // EOF
                return
            }
            let error = errno
            if error == EINTR { continue }
            if error != EAGAIN && error != EWOULDBLOCK {
                stopCapture(capture)
            }
            return
        }
    }

    private func stopCapture(_ capture: Capture) {
        guard !capture.closed else { return }
        capture.closed = true
        capture.source.cancel()
    }

    // MARK: - Spawning

    /// A close-on-exec pipe whose ends sit above stdio, so the child's dup2 targets (0–2) never
    /// alias one of them.
    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else {
            throw LaunchError(message: errorText(errno))
        }
        let read = closeOnExecAboveStdio(fds[0])
        let write = closeOnExecAboveStdio(fds[1])
        if read >= 0, write >= 0 {
            return (read, write)
        }
        let code = errno
        if read >= 0 { close(read) }
        if write >= 0 { close(write) }
        throw LaunchError(message: errorText(code))
    }

    /// `fd` marked close-on-exec, first moved above stderr if needed. On failure closes `fd`
    /// and returns -1 (errno set).
    private static func closeOnExecAboveStdio(_ fd: Int32) -> Int32 {
        if fd > STDERR_FILENO {
            if fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 { return fd }
            let code = errno
            close(fd)
            errno = code
            return -1
        }
        let moved = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1)
        let code = errno
        close(fd)
        errno = code
        return moved
    }

    /// `posix_spawn` with: own process group, empty signal mask, default signal handlers, only
    /// stdin (`/dev/null`), stdout and stderr inherited, `directory` as the working directory, and
    /// responsibility disclaimed when the system supports it.
    private static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        directory: String,
        stdout: Int32,
        stderr: Int32
    ) -> Result<pid_t, LaunchError> {
        var attributes: posix_spawnattr_t?
        var code = posix_spawnattr_init(&attributes)
        guard code == 0 else { return .failure(LaunchError(message: errorText(code))) }
        defer { posix_spawnattr_destroy(&attributes) }

        var actions: posix_spawn_file_actions_t?
        code = posix_spawn_file_actions_init(&actions)
        guard code == 0 else { return .failure(LaunchError(message: errorText(code))) }
        defer { posix_spawn_file_actions_destroy(&actions) }

        var noSignals = sigset_t()
        var allSignals = sigset_t()
        sigemptyset(&noSignals)
        sigfillset(&allSignals)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT
        code = posix_spawnattr_setflags(&attributes, Int16(flags))
        if code == 0 { code = posix_spawnattr_setpgroup(&attributes, 0) } // pgid = the child's pid
        if code == 0 { code = posix_spawnattr_setsigmask(&attributes, &noSignals) }
        if code == 0 { code = posix_spawnattr_setsigdefault(&attributes, &allSignals) }
        // With POSIX_SPAWN_CLOEXEC_DEFAULT only the descriptors named here reach the child.
        if code == 0 { code = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) }
        if code == 0 { code = posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO) }
        if code == 0 { code = posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO) }
        if code == 0 { code = posix_spawn_file_actions_addchdir_np(&actions, directory) }
        guard code == 0 else { return .failure(LaunchError(message: errorText(code))) }

        // Best effort: without the call the child stays GeminiUsageBar's responsibility (as with
        // Foundation's Process), which is no reason to skip the refresh.
        if let disclaim = responsibilityDisclaim {
            _ = disclaim(&attributes, 1)
        }

        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) }
        argv.append(nil)
        var envp: [UnsafeMutablePointer<CChar>?] = []
        for (key, value) in environment where !key.isEmpty && !key.contains("=") && !key.contains("\0") && !value.contains("\0") {
            envp.append(strdup("\(key)=\(value)"))
        }
        envp.append(nil)
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var child: pid_t = 0
        code = posix_spawn(&child, executable, &actions, &attributes, argv, envp)
        guard code == 0 else { return .failure(LaunchError(message: errorText(code))) }
        return .success(child)
    }

    /// The exit status of `pid` once it has exited, without reaping it (`WNOWAIT`); nil when it
    /// can't be waited for (already reaped elsewhere).
    private static func exitStatus(of pid: pid_t) -> (code: Int32, bySignal: Bool)? {
        var info = siginfo_t()
        // Blocks only for the instant between the exit notification and the child becoming waitable.
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0 {
            guard errno == EINTR else { return nil }
        }
        switch info.si_code {
        case CLD_EXITED: return (info.si_status, false)
        case CLD_KILLED, CLD_DUMPED: return (info.si_status, true)
        default: return nil
        }
    }

    private static func errorText(_ code: Int32) -> String {
        String(cString: strerror(code))
    }

    // MARK: - Responsibility (TCC)

    private typealias DisclaimFunction = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    /// `responsibility_spawnattrs_setdisclaim` (libSystem, macOS 10.14+; Chromium uses it too).
    /// A disclaimed child is its own responsible process for TCC: it can't use permissions granted
    /// to GeminiUsageBar and gets its own prompts instead. Resolved at runtime, so a system
    /// without it only means spawning without it.
    private static let responsibilityDisclaim: DisclaimFunction? = {
        // RTLD_DEFAULT is `((void *)-2)`, a macro Swift doesn't import.
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else {
            return nil
        }
        return unsafeBitCast(symbol, to: DisclaimFunction.self)
    }()
}

extension AntigravityClient {
    /// Test seam: the most the runner keeps of each output stream.
    @_spi(Testing)
    public static let capturedOutputLimit = AntigravityProcessRunner.maxCapturedBytes

    /// Test seam: runs `executable` (no arguments, empty environment, its own folder as working
    /// directory) through the runner `fetchUsage` uses and returns the output exactly as kept;
    /// `fetchUsage` only exposes what it parses from it.
    @_spi(Testing)
    public static func runCapturingOutput(executable: URL, timeout: TimeInterval) async throws -> (stdout: Data, stderr: Data, timedOut: Bool) {
        let output = try await AntigravityProcessRunner.run(
            executable: executable,
            arguments: [],
            environment: [:],
            currentDirectory: executable.deletingLastPathComponent(),
            timeout: timeout
        )
        return (output.stdout, output.stderr, output.timedOut)
    }
}
