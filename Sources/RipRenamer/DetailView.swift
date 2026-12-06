import SwiftUI
import RipRenamerCore

struct DetailView: View {
    let item: ScanItem?

    var body: some View {
        if let item {
            Form {
                Section("File") {
                    LabeledContent("Name", value: item.url.lastPathComponent)
                    LabeledContent("Folder", value: item.url.deletingLastPathComponent().path)
                    if let info = item.info {
                        LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file))
                        LabeledContent("Length", value: Format.duration(info.duration))
                        if let title = info.containerTitle {
                            LabeledContent("Disc name", value: title)
                        }
                    }
                }
                Section("Recognized") {
                    LabeledContent("Title", value: item.label.title.isEmpty ? "–" : item.label.title)
                    LabeledContent("Year", value: item.label.year.map(String.init) ?? "–")
                    LabeledContent("Season", value: item.label.season.map(String.init) ?? "–")
                    LabeledContent("Disc", value: item.label.disc.map(String.init) ?? "–")
                    LabeledContent("Title index", value: item.label.titleIndex.map(String.init) ?? "–")
                    if let classification = item.classification {
                        LabeledContent("Type", value: "\(classification.kind.rawValue) (\(Int(classification.confidence * 100)) %)")
                        ForEach(classification.reasons, id: \.self) { reason in
                            Text(reason).foregroundStyle(.secondary)
                        }
                    }
                }
                if let quality = item.quality {
                    Section("Scene Tokens") {
                        Text(Format.sceneTokens(quality))
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if let info = item.info {
                    Section("Video") {
                        ForEach(Array(info.video.enumerated()), id: \.offset) { _, track in
                            Text(Format.video(track))
                        }
                    }
                    Section("Audio") {
                        ForEach(Array(info.audio.enumerated()), id: \.offset) { _, track in
                            Text(Format.audio(track))
                        }
                    }
                    if !info.subtitles.isEmpty {
                        Section("Subtitles") {
                            Text(info.subtitles.map { $0.language ?? "und" }.joined(separator: ", "))
                        }
                    }
                    if !info.chapters.isEmpty {
                        Section("Chapters") {
                            ForEach(Array(info.chapters.enumerated()), id: \.offset) { index, chapter in
                                LabeledContent("\(index + 1). \(chapter.title ?? "Chapter")",
                                               value: Format.duration(chapter.duration))
                            }
                        }
                    }
                }
                if let error = item.error {
                    Section("Error") { Text(error).foregroundStyle(.red) }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView("No Selection", systemImage: "film",
                                   description: Text("Select a file to see its tracks and chapters."))
        }
    }
}
