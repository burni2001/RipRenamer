import Foundation
import Observation

/// Tells whether the auto-rip script is running (it runs in Terminal, so it is found by name)
/// and stops it. Polling runs only while a view that calls `poll()` is on screen.
@MainActor @Observable
final class RipMonitor {
    static let shared = RipMonitor()

    private(set) var isRunning = false
    private(set) var isStopping = false

    func refresh() async {
        let running = await Self.scriptIsRunning()
        let wasRunning = isRunning
        if isRunning != running { isRunning = running }
        if !running { isStopping = false; if wasRunning { RipLauncher.removeJob() } }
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

    private nonisolated static func scriptIsRunning() async -> Bool {
        await run("/usr/bin/pgrep", ["-f", "autorip.sh"]) == 0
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
