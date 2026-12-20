import SwiftUI
import AppKit
import RipRenamerCore

/// Asks which series is meant when several on TheTVDB share the name (e.g. Doctor Who 1963, 2005, 2023).
struct SeriesChoiceSheet: View {
    @Environment(ScanModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let groupKey: String
    @State private var selection: Int?
    @State private var searchText = ""
    @State private var searching = false
    @State private var searchMessage: String?
    @State private var searchFailed = false

    var body: some View {
        let group = model.seriesGroups[groupKey]
        VStack(alignment: .leading, spacing: 12) {
            Text("Which series is \"\(group?.query ?? "")\"?")
                .font(.title2.bold())
            Text(subtitle(group))
                .foregroundStyle(.secondary)
            searchBar
            List(sorted(group), selection: $selection) { candidate in
                CandidateRow(candidate: candidate, inLibrary: group?.inLibrary.contains(candidate.id) ?? false)
                    .tag(candidate.id)
            }
            .listStyle(.bordered)
            .frame(minHeight: 320)
            HStack {
                if let selection {
                    Link("Open on TheTVDB",
                         destination: URL(string: "https://thetvdb.com/dereferrer/series/\(selection)")!)
                }
                Spacer()
                Button("Skip") { model.pendingSeriesChoices.removeAll { $0 == groupKey } }
                    .keyboardShortcut(.cancelAction)
                Button("Use This Series") {
                    guard let selection else { return }
                    Task { await model.selectSeries(selection, groupKey: groupKey, settings: settings) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection == nil)
            }
        }
        .padding(20)
        .frame(width: 620, height: 570)
        .onAppear {
            selection = sorted(group).first?.id
            if searchText.isEmpty { searchText = group?.query ?? "" }
        }
    }

    /// Search TheTVDB again: by name, by TheTVDB ID or by a link to the series.
    private var searchBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Search TheTVDB: name, ID or link", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { search() }
                if searching { ProgressView().controlSize(.small) }
            }
            if let searchMessage {
                Text(searchMessage).font(.caption).foregroundStyle(searchFailed ? Color.red : Color.secondary)
            }
        }
    }

    private func search() {
        guard !searching, !searchText.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        searching = true
        searchMessage = nil
        Task {
            defer { searching = false }
            do {
                if try await model.searchSeries(searchText, groupKey: groupKey, settings: settings) {
                    selection = sorted(model.seriesGroups[groupKey]).first?.id
                } else {
                    searchFailed = false
                    searchMessage = "No series found"
                }
            } catch {
                searchFailed = true
                searchMessage = error.localizedDescription
            }
        }
    }

    private func subtitle(_ group: SeriesGroup?) -> String {
        guard let group else { return "" }
        if group.candidates.isEmpty { return "TheTVDB found no series for this name. Search for it below." }
        var text = "Several series on TheTVDB fit Season \(group.season). Your choice is remembered for this name."
        if !group.inLibrary.isEmpty { text += " Series you already have are listed first." }
        return text
    }

    private func sorted(_ group: SeriesGroup?) -> [SeriesCandidate] {
        guard let group else { return [] }
        return group.candidates.enumerated().sorted {
            let a = group.inLibrary.contains($0.element.id) ? 0 : 1
            let b = group.inLibrary.contains($1.element.id) ? 0 : 1
            return (a, $0.offset) < (b, $1.offset)
        }.map(\.element)
    }
}

struct CandidateRow: View {
    let candidate: SeriesCandidate
    let inLibrary: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: candidate.imageURL) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } placeholder: {
                Image(systemName: "tv").font(.largeTitle).foregroundStyle(.tertiary)
            }
            .frame(width: 60, height: 88)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(candidate.name).font(.headline)
                    if let year = candidate.year { Text("(\(String(year)))").foregroundStyle(.secondary) }
                    if inLibrary {
                        Text("In your library")
                            .font(.caption.bold())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.green.opacity(0.2), in: Capsule())
                    }
                }
                let facts = [candidate.network, candidate.country?.uppercased()].compactMap { $0 }
                if !facts.isEmpty {
                    Text(facts.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                }
                if let overview = candidate.overview, !overview.isEmpty {
                    Text(overview).font(.caption).lineLimit(3)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// TheTVDB's still of the chosen episode next to the frame of the file that looks most like it.
struct FrameComparisonView: View {
    @Environment(ScanModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let item: ScanItem
    let episode: EpisodeInfo?
    let evidence: ImageEvidence.FileEvidence?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let episode {
                Text("TheTVDB still of \(episode.code)").font(.caption).foregroundStyle(.secondary)
                if episode.imageURL != nil {
                    LocalOrRemoteImage(local: model.stillCache.localURL(for: episode), remote: episode.imageURL)
                        .frame(maxWidth: .infinity, maxHeight: 150)
                } else {
                    Text("TheTVDB has no still for this episode").font(.caption).foregroundStyle(.tertiary)
                }
                Text("Closest frame in the file").font(.caption).foregroundStyle(.secondary)
                if let match = model.bestFrames[item.url]?[episode.id] {
                    LocalOrRemoteImage(local: match.frame, remote: nil)
                        .frame(maxWidth: .infinity, maxHeight: 150)
                    if let similarity = evidence?.similarity[episode.id] {
                        Text("Similarity \(Int(similarity * 100)) % compared with the other episodes")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text(!settings.compareStills
                         ? "Frame check is off in Settings."
                         : (evidence?.strength ?? 0) >= 0.6 && (evidence?.tied.isEmpty ?? true)
                           ? "Skipped: the credits already identified the episode."
                           : "Not compared yet. Frames are compared during Match.")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            } else {
                Text("Pick an episode to compare.").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

private struct LocalOrRemoteImage: View {
    let local: URL?
    let remote: URL?

    var body: some View {
        if let local, let image = NSImage(contentsOf: local) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
        } else if let remote {
            AsyncImage(url: remote) { image in
                image.resizable().aspectRatio(contentMode: .fit)
            } placeholder: {
                ProgressView().controlSize(.small)
            }
        } else {
            Color.secondary.opacity(0.1)
        }
    }
}
