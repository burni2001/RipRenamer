import SwiftUI

/// Toolbar button: starts ripping when MakeMKV is installed, turns into Stop while the script runs.
struct RipToolbarItem: View {
    @Environment(AppSettings.self) private var settings
    @AppStorage("makemkvconPath") private var makemkvconPath = ""
    @State private var monitor = RipMonitor.shared
    @State private var confirmStop = false

    var body: some View {
        Group {
            if RipLauncher.locate(override: makemkvconPath) != nil {
                Button {
                    if monitor.isRunning { confirmStop = true } else {
                        RipLauncher.start(inbox: settings.inboxFolder)
                        Task { try? await Task.sleep(for: .seconds(1)); await monitor.refresh() }
                    }
                } label: {
                    Label(monitor.isRunning ? "Stop MakeMKV in Terminal" : "Start MakeMKV in Terminal",
                          systemImage: monitor.isRunning ? "stop.circle.fill" : "opticaldisc")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(monitor.isRunning ? Color.red : Color.primary)
                }
                .tint(monitor.isRunning ? .red : nil)
                .disabled(monitor.isStopping)
                .help(monitor.isStopping ? "Stopping…" : monitor.isRunning ? "Stop MakeMKV in Terminal" : "Start MakeMKV in Terminal")
                .confirmationDialog("Stop MakeMKV?", isPresented: $confirmStop) {
                    Button("Stop MakeMKV in Terminal", role: .destructive) { monitor.stop() }
                } message: {
                    Text("The disc currently being ripped is abandoned. Finished titles are kept.")
                }
            } else {
                // Always render the item: an empty view drops "rip" from the toolbar's default
                // items, and macOS then resets the user's toolbar customization.
                Button {} label: {
                    Label("Start MakeMKV in Terminal", systemImage: "opticaldisc").labelStyle(.iconOnly)
                }
                .disabled(true)
                .help("MakeMKV not found. Install it or set its path in Settings.")
            }
        }
        .task { await monitor.poll() }
    }
}
