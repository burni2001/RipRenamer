// Developer tool: compares key frames of rips with a folder of episode stills and prints the ranking.
// Usage: ripmatch <stills-folder> <file.mkv>...
// Stills are named <episode-id>.jpg, as in ~/Library/Caches/RipRenamer/Stills. Read-only: renames nothing.
import Foundation
import RipRenamerCore

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.count >= 2 else {
    print("Usage: ripmatch <stills-folder> <file.mkv>...  |  ripmatch --credits <file.mkv>...")
    exit(1)
}

// --credits: print the text read in the opening and end credits of each file.
if arguments[0] == "--credits" {
    guard let probe = FFProbe.locate(), let ffmpeg = FrameExtractor.locate(nextTo: probe) else {
        print("ffprobe/ffmpeg not found")
        exit(1)
    }
    let extractor = FrameExtractor(ffmpeg: ffmpeg)
    for path in arguments.dropFirst() {
        let file = URL(fileURLWithPath: path)
        let duration = (try? await probe.probe(file))?.duration ?? 0
        let start = Date()
        let frames = await extractor.openingCreditFrames(for: file, duration: duration)
            + (await extractor.endCreditFrames(for: file, duration: duration))
        let extracted = Date()
        #if canImport(Vision)
        let lines = await CreditReader.lines(in: frames)
        print("== \(file.lastPathComponent): \(frames.count) frames, extract \(Int(extracted.timeIntervalSince(start)))s, "
              + "OCR \(Int(Date().timeIntervalSince(extracted)))s, \(lines.count) lines")
        for line in lines { print("   \(line)") }
        #endif
    }
    exit(0)
}
let stillsFolder = URL(fileURLWithPath: arguments[0])
var stills: [Int: [URL]] = [:]
for name in (try? FileManager.default.contentsOfDirectory(atPath: stillsFolder.path)) ?? [] where name.hasSuffix(".jpg") {
    if let id = Int(name.dropLast(4)) { stills[id] = [stillsFolder.appendingPathComponent(name)] }
}
guard let probe = FFProbe.locate(), let ffmpeg = FrameExtractor.locate(nextTo: probe) else {
    print("ffprobe/ffmpeg not found")
    exit(1)
}
print("\(stills.count) stills")
let extractor = FrameExtractor(ffmpeg: ffmpeg)
var distances: [String: [Int: Double]] = [:]
for path in arguments.dropFirst() {
    let file = URL(fileURLWithPath: path)
    let duration = (try? await probe.probe(file))?.duration ?? 0
    let start = Date()
    let frames = await extractor.keyframes(for: file, duration: duration)
    let extracted = Date()
    #if canImport(Vision)
    let matches = await VisualMatcher.bestMatches(frames: frames, stills: stills)
    distances[file.lastPathComponent] = matches.mapValues(\.distance)
    let ranking = matches.sorted { $0.value.distance < $1.value.distance }.prefix(3)
        .map { "\($0.key)=\(String(format: "%.3f", $0.value.distance)) (\($0.value.frame.lastPathComponent))" }
    print("\(file.lastPathComponent): \(frames.count) frames, extract \(Int(extracted.timeIntervalSince(start)))s, "
          + "compare \(Int(Date().timeIntervalSince(extracted)))s → \(ranking.joined(separator: ", "))")
    #endif
}
for (file, evidence) in ImageEvidence.evaluate(distances).sorted(by: { $0.key < $1.key }) {
    let best = evidence.similarity.max { $0.value < $1.value }?.key
    print("\(file): best \(best.map(String.init) ?? "-"), strength \(String(format: "%.2f", evidence.strength))")
}
