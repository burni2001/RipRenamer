import Foundation
import Observation

/// Tells whether the auto-rip script is running (it runs in Terminal, so it is found by name)
/// and stops it. Polling runs only while a view that calls `poll()` is on screen.
@MainActor @Observable
final class RipMonitor {
    static let shared = RipMonitor()

    private(set) var isRunning = false
    private(set) var isStopping = false
    /// The PIDs of the running script (the main process and its helpers) and for how long one has been running.
    private(set) var pids: Set<Int32> = []
    private(set) var runningFor: TimeInterval = 0
    private var runningSince: Date?

    func refresh() async {
        let found = await Self.scriptPIDs()
        let running = !found.isEmpty
        if pids != found { pids = found }
        if running { runningSince = runningSince ?? Date() } else { runningSince = nil }
        runningFor = runningSince.map { Date().timeIntervalSince($0) } ?? 0
        if isRunning != running { isRunning = running }
        if !running { isStopping = false }
    }

    /// Checks every 2 seconds until the calling task is cancelled (view disappears).
    func poll() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Sends Ctrl+C to the script (its trap stops makemkvcon), TERM after 5 seconds if it is still there.
    func stop() {
        guard isRunning, !isStopping else { return }
        isStopping = true
        Task {
            _ = await Self.run("/usr/bin/pkill", ["-INT", "-f", "autorip.sh"])
            for _ in 0..<5 {
                try? await Task.sleep(for: .seconds(1))
                await refresh()
                if !isRunning { return }
            }
            _ = await Self.run("/usr/bin/pkill", ["-TERM", "-f", "autorip.sh"])
            await refresh()
            isStopping = false
        }
    }

    private nonisolated static func scriptPIDs() async -> Set<Int32> {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            process.arguments = ["-f", "autorip.sh"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return [] }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Set(String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) })
        }.value
    }

    private nonisolated static func run(_ path: String, _ args: [String]) async -> Int32 {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return -1 }
            process.waitUntilExit()
            return process.terminationStatus
        }.value
    }
}
