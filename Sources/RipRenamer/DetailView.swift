import SwiftUI
import RipRenamerCore

struct DetailView: View {
    @Environment(ScanModel.self) private var model
    let item: ScanItem?

    var body: some View {
        if let item {
            Form {
                if model.episodeProposals[item.url] != nil {
                    EpisodeMatchSection(item: item)
                } else if model.proposals[item.url] != nil {
                    MovieMatchSection(item: item)
                }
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
                        ForEach(Array(classification.reasons.enumerated()), id: \.offset) { _, reason in
                            Text(reason).foregroundStyle(.secondary)
                        }
                    }
                }
                if let quality = item.quality {
                    Section("Scene Tokens") {
                        Text(Format.sceneTokens(quality, tag: model.nameBuilder.tag))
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

private struct MovieMatchSection: View {
    @Environment(ScanModel.self) private var model
    let item: ScanItem

    var body: some View {
        Section("TMDB Match") {
            if let error = model.proposals[item.url]?.error {
                Text(error).foregroundStyle(.orange)
            }
            let candidates = model.proposals[item.url]?.candidates ?? []
            if !candidates.isEmpty {
                Picker("Movie", selection: Binding(
                    get: { model.proposals[item.url]?.selectedID },
                    set: { model.proposals[item.url]?.selectedID = $0 })) {
                    ForEach(candidates) { candidate in
                        Text(Format.candidate(candidate)).tag(Optional(candidate.id))
                    }
                }
                if let selected = model.proposals[item.url]?.selected {
                    Link("Open on TMDB", destination: URL(string: "https://www.themoviedb.org/movie/\(selected.id)")!)
                }
            }
            TextField("Edition", text: Binding(
                get: { model.proposals[item.url]?.edition ?? "" },
                set: { model.proposals[item.url]?.edition = $0 }),
                prompt: Text("e.g. Extended, Directors.Cut"))
            Toggle("Rename on Apply", isOn: Binding(
                get: { model.proposals[item.url]?.include ?? false },
                set: { model.proposals[item.url]?.include = $0 }))
            if let name = model.newName(for: item) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("New name").font(.caption).foregroundStyle(.secondary)
                    ForEach(model.operations(for: item)) { operation in
                        Text(operation.destination.deletingLastPathComponent().lastPathComponent + "/\n"
                             + operation.destination.lastPathComponent)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                .help(name)
            }
        }
    }
}

private struct EpisodeMatchSection: View {
    @Environment(ScanModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let item: ScanItem

    var body: some View {
        let proposal = model.episodeProposals[item.url]
        let group = proposal.flatMap { model.seriesGroups[$0.groupKey] }
        Section("TheTVDB Match") {
            if let error = group?.error {
                Text(error).foregroundStyle(.orange)
            }
            if let group, !group.candidates.isEmpty {
                Picker("Series", selection: Binding(
                    get: { group.selectedID },
                    set: { id in
                        guard let id else { return }
                        Task { await model.selectSeries(id, groupKey: group.key, settings: settings) }
                    })) {
                    ForEach(group.candidates) { candidate in
                        Text(candidate.year.map { "\(candidate.name) (\($0))" } ?? candidate.name)
                            .tag(Optional(candidate.id))
                    }
                }
                .help("Applies to all files of this series and season. The choice is remembered.")
                if let series = group.selected {
                    Link("Open on TheTVDB", destination: URL(string: "https://thetvdb.com/dereferrer/series/\(series.id)")!)
                }
            }
            if let group, !group.episodes.isEmpty {
                Picker("Episode", selection: Binding(
                    get: { model.episodeProposals[item.url]?.episodeID },
                    set: { model.selectEpisode($0, for: item) })) {
                    Text("None").tag(Optional<Int>.none)
                    ForEach(group.pickable) { episode in
                        Text(Format.episode(episode)).tag(Optional(episode.id))
                    }
                }
            }
            ForEach(Array((proposal?.notes ?? []).enumerated()), id: \.offset) { _, note in
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
            if let names = group?.creditNames[item.url.path], !names.isEmpty {
                Text("Credits read in the video: " + names.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if group != nil {
                DisclosureGroup("Compare with TheTVDB still") {
                    FrameComparisonView(item: item,
                                        episode: group?.episodes.first { $0.id == proposal?.episodeID },
                                        evidence: group?.images[item.url.path])
                }
            }
            if proposal != nil {
                TextField("Edition", text: Binding(
                    get: { model.episodeProposals[item.url]?.edition ?? "" },
                    set: {
                        guard $0 != model.episodeProposals[item.url]?.edition else { return }
                        model.episodeProposals[item.url]?.edition = $0
                        model.episodeProposals[item.url]?.editionByHand = true
                    }),
                    prompt: Text("e.g. Extended"))
            }
            Toggle("Rename on Apply", isOn: Binding(
                get: { model.isIncluded(item) },
                set: { model.setIncluded($0, for: item) }))
            if let name = model.newName(for: item) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("New name").font(.caption).foregroundStyle(.secondary)
                    Text(name)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
    }
}
