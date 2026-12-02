import Foundation

/// Runs one child process for `AntigravityClient`:
/// - stdin is `/dev/null`;
/// - stdout and stderr are drained concurrently through non-blocking dispatch read sources, so a
///   chatty child can never block on a full pipe buffer;
/// - the result is delivered when the process exits (not when the pipes reach EOF, which a
///   grandchild holding the pipe open could postpone forever);
/// - after `timeout` the child gets SIGTERM, then SIGKILL `killGracePeriod` seconds later.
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
        let handle: FileHandle
        let source: DispatchSourceRead
        var data = Data()
        var closed = false

        init(handle: FileHandle, source: DispatchSourceRead) {
            self.handle = handle
            self.source = source
        }
    }

    private let queue = DispatchQueue(label: "GeminiUsageCore.AntigravityProcessRunner")
    private let process = Process()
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

    private init(executable: URL, arguments: [String], environment: [String: String], currentDirectory: URL, timeout: TimeInterval) {
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = currentDirectory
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

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.terminationHandler = { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.processDidExit() }
            }
            stdoutFD = capture(stdoutPipe.fileHandleForReading)
            stderrFD = capture(stderrPipe.fileHandleForReading)

            do {
                try process.run()
            } catch {
                finish(.failure(LaunchError(message: error.localizedDescription)))
                return
            }
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.handleTimeout()
            }
        }
    }

    private func cancel() {
        queue.async { [self] in
            cancelled = true
            guard !finished else { return }
            terminateProcess()
            finish(.failure(CancellationError()))
        }
    }

    private func handleTimeout() {
        guard !finished else { return }
        timedOut = true
        terminateProcess()
        // Hard deadline in case the exit is never observed (e.g. the child is stuck in the kernel).
        queue.asyncAfter(deadline: .now() + Self.killGracePeriod + 2) { [weak self] in
            guard let self, !self.finished else { return }
            self.finish(.success(self.output(exitCode: -1, terminatedBySignal: false)))
        }
    }

    /// SIGTERM now, SIGKILL after the grace period if the child is still alive.
    private func terminateProcess() {
        guard process.isRunning else { return }
        process.terminate()
        queue.asyncAfter(deadline: .now() + Self.killGracePeriod) { [self] in
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }

    private func processDidExit() {
        guard !finished else { return }
        // Collect whatever the child wrote before exiting (non-blocking, so a grandchild that keeps
        // the pipe open cannot stall us).
        for fd in Array(captures.keys) {
            drain(fd)
        }
        let bySignal = process.terminationReason == .uncaughtSignal
        finish(.success(output(exitCode: process.terminationStatus, terminatedBySignal: bySignal)))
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

    private func capture(_ handle: FileHandle) -> Int32 {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        captures[fd] = Capture(handle: handle, source: source)
        source.setEventHandler { [weak self] in
            self?.drain(fd)
        }
        // The descriptor may only be closed once the source is cancelled.
        source.setCancelHandler {
            try? handle.close()
        }
        source.resume()
        return fd
    }

    private func drain(_ fd: Int32) {
        guard let capture = captures[fd], !capture.closed else { return }
        while true {
            let count = readBuffer.withUnsafeMutableBytes { buffer in
                read(fd, buffer.baseAddress, buffer.count)
            }
            if count > 0 {
                if capture.data.count < Self.maxCapturedBytes {
                    capture.data.append(contentsOf: readBuffer[0..<count])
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
}
