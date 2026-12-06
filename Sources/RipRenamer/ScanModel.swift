import Foundation
import Observation
import RipRenamerCore

@MainActor
@Observable
final class ScanModel {
    var items: [ScanItem] = []
    var isScanning = false
    var progress: (done: Int, total: Int) = (0, 0)
    var errorMessage: String?
    var lastScannedFolder: String?

    func scan(settings: AppSettings, folder: String? = nil) async {
        guard !isScanning else { return }
        let path = folder ?? settings.inboxFolder
        errorMessage = nil

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            errorMessage = "Folder not found: \(path). Is the volume mounted?"
            return
        }
        guard let probe = FFProbe.locate(override: settings.ffprobePath) else {
            errorMessage = FFProbeError.toolNotFound.localizedDescription
            return
        }

        isScanning = true
        progress = (0, 0)
        defer { isScanning = false }

        let result = await Scanner.scan(folder: URL(fileURLWithPath: path), probe: probe) { done, total in
            Task { @MainActor [weak self] in self?.progress = (done, total) }
        }
        items = result
        lastScannedFolder = path
        if result.isEmpty { errorMessage = "No MKV files in \(path)." }
    }
}
