import Foundation

enum ProcessRunner {
    /// Runs a command line tool and returns its standard output.
    /// Output is read while the process runs, so large outputs cannot block the pipe.
    /// Cancelling the calling task terminates the process and throws `CancellationError`.
    static func run(_ executable: URL, arguments: [String]) async throws -> Data {
        let handle = ProcessHandle()
        let data: Data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                switch handle.start(process) {
                case .started: break
                case .cancelled:
                    continuation.resume(throwing: CancellationError())
                    return
                case .failed:
                    continuation.resume(throwing: FFProbeError.toolNotFound)
                    return
                }
                let errorData = DataBox()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errorData.data = stderr.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let output = stdout.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                group.wait()
                if handle.wasCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if process.terminationStatus == 0 {
                    continuation.resume(returning: output)
                } else {
                    let message = String(decoding: errorData.data, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: FFProbeError.failed(
                        status: process.terminationStatus, message: message))
                }
            }
            }
        } onCancel: {
            handle.cancel()
        }
        try Task.checkCancellation()
        return data
    }
}

/// Lets a cancelled task stop its process, also when the cancel comes before the process has started.
private final class ProcessHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private(set) var cancelled = false

    var wasCancelled: Bool { lock.withLock { cancelled } }

    enum Start { case started, cancelled, failed }

    /// Starts the process unless the task was cancelled already.
    func start(_ process: Process) -> Start {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return .cancelled }
        do { try process.run() } catch { return .failed }
        self.process = process
        return .started
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        if running?.isRunning == true { running?.terminate() }
    }
}

/// Holds stderr output written by a background reader; access is ordered by a DispatchGroup.
private final class DataBox: @unchecked Sendable {
    var data = Data()
}
