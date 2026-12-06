import Foundation

enum ProcessRunner {
    /// Runs a command line tool and returns its standard output.
    /// Output is read while the process runs, so large outputs cannot block the pipe.
    static func run(_ executable: URL, arguments: [String]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                do {
                    try process.run()
                } catch {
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
                if process.terminationStatus == 0 {
                    continuation.resume(returning: output)
                } else {
                    let message = String(decoding: errorData.data, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: FFProbeError.failed(
                        status: process.terminationStatus, message: message))
                }
            }
        }
    }
}

/// Holds stderr output written by a background reader; access is ordered by a DispatchGroup.
private final class DataBox: @unchecked Sendable {
    var data = Data()
}
