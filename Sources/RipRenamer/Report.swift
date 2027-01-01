import AppKit
import RipRenamerCore

/// A plain-text report of what the app made of the files, for pasting into a chat when something
/// wasn't recognized. It contains file names and metadata only, never API keys.
extension ScanModel {
    enum ReportScope { case needsAttention, everything, only(Set<URL>) }

    /// Files the app isn't sure about: not recognized, no match, a low-confidence match, or errors.
    func needsAttention(_ item: ScanItem) -> Bool {
        if item.error != nil { return true }
        if let verdict = verdict(for: item) { return verdict != .correct || !isIncluded(item) }
        guard let kind = kind(of: item) else { return true }
        switch kind {
        case .unknown:
            return true
        case .extra, .duplicate, .playAll:
            return kindOverrides[item.url] == nil && (item.classification?.needsReview ?? false)
        case .movie, .episode:
            if (item.classification?.needsReview ?? false) && kindOverrides[item.url] == nil { return true }
            guard hasProposal(item) else { return false }
            if episodeProposals[item.url]?.likelyExtra == true { return true }
            if newName(for: item) == nil { return true }
            return (confidence(for: item) ?? 0) < Classifier.askThreshold
        }
    }

    func makeReport(scope: ReportScope, settings: AppSettings) -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        let chosen = items.filter { item in
            switch scope {
            case .everything: return true
            case .needsAttention: return needsAttention(item)
            case let .only(urls): return urls.contains(item.url)
            }
        }
        var out: [String] = []
        out.append("RipRenamer \(version) report (\(scopeTitle(scope)))")
        if isScanning || isMatching { out.append("!! Match still running, results incomplete: copy the report again when it has finished.") }
        out.append("Folder: \(lastScannedFolder ?? settings.inboxFolder)")
        out.append("Files scanned: \(items.count), in this report: \(chosen.count)")
        out.append("Episode order: \(settings.episodeOrder.rawValue), frame/credit check: \(settings.compareStills ? "on" : "off"), "
                   + "TMDB key: \(settings.tmdbKey.isEmpty ? "missing" : "set"), TheTVDB key: \(settings.tvdbKey.isEmpty ? "missing" : "set")")
        if let message = errorMessage { out.append("Last error: \(message)") }
        out.append(contentsOf: timingLines())
        let bench = benchmarkLines()
        if !bench.isEmpty { out.append(""); out.append(contentsOf: bench) }
        out.append("")
        if chosen.isEmpty { out.append("Nothing needs attention.") }

        // One line per episode file, the sure ones too: a wrong number often comes from a file that looks fine.
        let episodeFiles = items.filter { episodeProposals[$0.url] != nil }
        if case .needsAttention = scope, benchmark == nil, !episodeFiles.isEmpty {
            out.append("## All episode files")
            for item in episodeFiles {
                guard let proposal = episodeProposals[item.url] else { continue }
                let second = proposal.secondEpisodeID.flatMap { id in
                    seriesGroups[proposal.groupKey]?.episodes.first { $0.id == id }?.code }
                let code = episode(for: item).map { $0.code + (second.map { "+" + $0 } ?? "") } ?? "none"
                out.append("  \(item.url.lastPathComponent): \(item.info.map { Format.duration($0.duration) } ?? "?"), \(code)"
                           + " (\(Int(proposal.confidence * 100)) %)" + (proposal.edition.isEmpty ? "" : ", \(proposal.edition)"))
            }
            out.append("")
        }

        var groupKeys: [String] = []
        for item in chosen {
            out.append(contentsOf: lines(for: item))
            out.append("")
            if let key = episodeProposals[item.url]?.groupKey, !groupKeys.contains(key) { groupKeys.append(key) }
        }
        for key in groupKeys {
            if let group = seriesGroups[key] { out.append(contentsOf: lines(for: group)); out.append("") }
        }
        return out.joined(separator: "\n")
    }

    /// Where the time went in the last scan and match run. Extraction is near zero when frames were cached.
    private func timingLines() -> [String] {
        guard !timings.isEmpty else { return [] }
        func format(_ seconds: Double) -> String {
            seconds < 10 ? String(format: "%.1f s", seconds) : Format.duration(seconds)
        }
        var out = ["", "Timings (last scan and match; frame extraction is ~0 s when cached):"]
        for entry in timings {
            out.append("  \(format(entry.seconds).padding(toLength: 8, withPad: " ", startingAt: 0)) \(entry.label)"
                       + (entry.detail.isEmpty ? "" : " – \(entry.detail)"))
        }
        // Totals per kind of step, to see at a glance what dominates.
        var totals: [String: Double] = [:]
        for entry in timings where entry.label != "Match total" && entry.label != "Credits and frames" {
            totals[entry.label, default: 0] += entry.seconds
        }
        out.append("  By step: " + totals.sorted { $0.value > $1.value }.map { "\($0.key) \(format($0.value))" }.joined(separator: "; "))
        return out
    }

    private func scopeTitle(_ scope: ReportScope) -> String {
        switch scope {
        case .everything: return "all files"
        case .needsAttention: return "files needing attention"
        case .only: return "selected files"
        }
    }

    func copyReport(of urls: Set<URL>, settings: AppSettings) {
        copyReport(scope: .only(urls), settings: settings)
    }

    private func lines(for item: ScanItem) -> [String] {
        var out = ["## \(benchmark == nil ? item.url.lastPathComponent : "library file (name hidden from the test): " + item.url.lastPathComponent)"]
        if let truth = benchmark?.truth[item.url] {
            out.append("answer key: " + String(format: "S%02dE%02d", truth.season, truth.episode)
                       + " -> " + (verdict(for: item)?.rawValue ?? "not matched"))
        }
        if let info = item.info {
            out.append("length \(Format.duration(info.duration)), \(ByteCountFormatter.string(fromByteCount: info.fileSize, countStyle: .file))"
                       + (info.containerTitle.map { ", disc name \"\($0)\"" } ?? ""))
        }
        out.append("label: \(Format.label(item.label))  (title \"\(item.label.title)\", year \(item.label.year.map(String.init) ?? "-"), "
                   + "season \(item.label.season.map(String.init) ?? "-"), disc \(item.label.disc.map(String.init) ?? "-"), "
                   + "title index \(item.label.titleIndex.map(String.init) ?? "-"))")
        if let quality = item.quality { out.append("quality: \(Format.sceneTokens(quality, tag: nameBuilder.tag))") }
        if let info = item.info {
            out.append("video: " + info.video.map(Format.video).joined(separator: " | "))
            out.append("audio: " + info.audio.map(Format.audio).joined(separator: " | "))
            out.append("subtitles: " + (info.subtitles.isEmpty ? "none" : info.subtitles.map { $0.language ?? "und" }.joined(separator: ", "))
                       + ", chapters: \(info.chapters.count)")
        }
        if episodeProposals[item.url]?.likelyExtra == true, kindOverrides[item.url] == nil {
            out.append("type: Extra (likely), no episode proposed (the disc classifier said "
                       + (item.classification.map { "\($0.kind.rawValue) \(Int($0.confidence * 100)) %" } ?? "nothing") + ")")
        } else if let classification = item.classification {
            out.append("classified as \(classification.kind.rawValue) (\(Int(classification.confidence * 100)) %): "
                       + classification.reasons.joined(separator: "; "))
        } else {
            out.append("not classified")
        }
        if let override = kindOverrides[item.url] { out.append("type set by user: \(override.rawValue)") }
        if let error = item.error { out.append("ERROR: \(error)") }

        if let proposal = episodeProposals[item.url] {
            let group = seriesGroups[proposal.groupKey]
            if proposal.likelyExtra && !proposal.chosenByHand {
                out.append("episode match: none (likely extra)")
            } else {
                out.append("episode match: " + (episode(for: item).map { Format.episode($0) } ?? "none")
                           + " (confidence \(Int(proposal.confidence * 100)) %\(proposal.chosenByHand ? ", chosen by hand" : ""))")
            }
            for line in proposal.ranking { out.append("  rank: \(line)") }
            for note in proposal.notes { out.append("  note: \(note)") }
            if let evidence = group?.evidence[item.url.path] {
                let top = evidence.similarity.sorted { $0.value > $1.value }.prefix(3).map { id, value -> String in
                    let code = group?.episodes.first { $0.id == id }?.code ?? String(id)
                    return "\(code)=\(Int(value * 100))%"
                }
                out.append("  evidence (strength \(Int(evidence.strength * 100)) %): " + top.joined(separator: ", "))
            }
            if let names = group?.creditNames[item.url.path], !names.isEmpty {
                out.append("  credits read in the video: " + names.joined(separator: ", "))
            } else if group?.credits[item.url.path] == nil {
                out.append("  credits: not read or no TMDB credits available")
            }
        } else if let proposal = proposals[item.url] {
            out.append("movie match: " + (proposal.selected.map { Format.candidate($0) } ?? "none")
                       + (proposal.edition.isEmpty ? "" : ", edition \(proposal.edition)"))
            if let error = proposal.error { out.append("  \(error)") }
            for candidate in proposal.candidates.prefix(4) { out.append("  candidate: \(Format.candidate(candidate))") }
        } else if [MediaKind.movie, .episode].contains(kind(of: item)) {
            out.append("not matched yet (press Match)")
        }
        if let name = newName(for: item) { out.append("new name: \(name)") }
        return out
    }

    private func lines(for group: SeriesGroup) -> [String] {
        var out = ["## Series lookup: \"\(group.query)\" season \(group.season)"
                   + (group.year.map { ", year \($0)" } ?? "") + ", language \(group.language)"]
        out.append("selected: " + (group.selected.map { "\($0.name) (\($0.year.map(String.init) ?? "?")) [tvdbid-\($0.id)]" } ?? "none")
                   + ", series confidence \(Int(group.seriesConfidence * 100)) %")
        if let error = group.error { out.append("ERROR: \(error)") }
        for candidate in group.candidates.prefix(8) {
            out.append("  candidate: \(candidate.name) (\(candidate.year.map(String.init) ?? "?")) [tvdbid-\(candidate.id)]"
                       + (group.inLibrary.contains(candidate.id) ? " in library" : ""))
        }
        let pickable = group.pickable
        out.append("episodes loaded: \(group.episodes.count), season \(group.season): "
                   + "\(pickable.filter { $0.season == group.season }.count), specials: \(pickable.filter { $0.season == 0 }.count)")
        out.append("library: " + LibraryEpisodes.summary(group.knownEpisodes, season: group.season))
        out.append("episode order used: \(group.order == .dvd ? "DVD" : "aired")" + (group.orderNote.map { " – \($0)" } ?? ""))
        for episode in pickable.filter({ $0.season == group.season }).prefix(30) {
            out.append("  \(Format.episode(episode))" + (episode.aired.map { " · aired \($0)" } ?? ""))
        }
        return out
    }

    func copyReport(scope: ReportScope, settings: AppSettings) {
        let text = makeReport(scope: scope, settings: settings)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        switch scope {
        case .everything: infoMessage = "Report for all \(items.count) files copied. Paste it into the chat."
        case .needsAttention:
            infoMessage = "Report copied (\(items.filter(needsAttention).count) files needing attention). Paste it into the chat."
        case let .only(urls): infoMessage = "Report for \(urls.count) selected files copied. Paste it into the chat."
        }
    }
}
