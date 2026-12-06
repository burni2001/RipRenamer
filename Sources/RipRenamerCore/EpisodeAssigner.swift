import Foundation

/// One episode file of a disc, as the assigner sees it.
public struct EpisodeFile: Sendable, Equatable {
    public var id: String
    public var disc: Int?
    public var titleIndex: Int?
    public var duration: TimeInterval

    public init(id: String, disc: Int?, titleIndex: Int?, duration: TimeInterval) {
        self.id = id
        self.disc = disc
        self.titleIndex = titleIndex
        self.duration = duration
    }
}

public struct EpisodeAssignment: Sendable, Equatable {
    public var episode: EpisodeInfo?
    public var confidence: Double
    public var notes: [String]

    public init(episode: EpisodeInfo?, confidence: Double, notes: [String] = []) {
        self.episode = episode
        self.confidence = confidence
        self.notes = notes
    }
}

/// Assigns episode numbers to the files of one season in disc order:
/// disc 1 starts with episode 1, every later disc continues where the previous one ended.
public enum EpisodeAssigner {
    /// Allowed difference between file length and TheTVDB runtime.
    public static let runtimeTolerance: Double = 8

    public static func assign(files: [EpisodeFile], season: Int, episodes: [EpisodeInfo]) -> [String: EpisodeAssignment] {
        var result: [String: EpisodeAssignment] = [:]
        let seasonEpisodes = episodes.filter { $0.season == season }.sorted { $0.number < $1.number }

        if season == 0 {
            // Specials are not in disc order on TheTVDB: let the user pick.
            for file in files {
                result[file.id] = EpisodeAssignment(episode: nil, confidence: 0,
                                                    notes: ["Specials disc: pick the special by hand"])
            }
            return result
        }
        guard !seasonEpisodes.isEmpty else {
            for file in files {
                result[file.id] = EpisodeAssignment(episode: nil, confidence: 0,
                                                    notes: ["TheTVDB lists no episodes for season \(season)"])
            }
            return result
        }

        let byDisc = Dictionary(grouping: files) { $0.disc ?? 1 }
        let discs = byDisc.keys.sorted()
        let filesPerDisc = Double(files.count) / Double(max(discs.count, 1))

        var nextIndex = 0
        var previousDisc: Int?
        var guessed = false
        for disc in discs {
            let missingBefore = disc - ((previousDisc ?? 0) + 1)
            if missingBefore > 0 {
                // Discs before this one are not in the folder: estimate where it starts.
                nextIndex += Int((Double(missingBefore) * filesPerDisc).rounded())
                guessed = true
            }
            let discFiles = byDisc[disc]!.sorted {
                ($0.titleIndex ?? 0, $0.id) < ($1.titleIndex ?? 0, $1.id)
            }
            for file in discFiles {
                guard nextIndex < seasonEpisodes.count else {
                    result[file.id] = EpisodeAssignment(episode: nil, confidence: 0,
                                                        notes: ["More files than episodes in season \(season)"])
                    continue
                }
                let episode = seasonEpisodes[nextIndex]
                nextIndex += 1

                var confidence = 0.9
                var notes = ["Disc \(disc), title \(file.titleIndex.map(String.init) ?? "?") → \(episode.code)"]
                if guessed {
                    confidence = min(confidence, 0.5)
                    notes.append("Earlier discs are missing, so the start is a guess")
                }
                if let runtime = episode.runtime, runtime > 0 {
                    let minutes = file.duration / 60
                    if abs(minutes - Double(runtime)) > runtimeTolerance {
                        confidence = min(confidence, 0.4)
                        notes.append("Length \(Int(minutes.rounded())) min, TheTVDB says \(runtime) min")
                    }
                } else {
                    confidence = min(confidence, 0.8)
                }
                result[file.id] = EpisodeAssignment(episode: episode, confidence: confidence, notes: notes)
            }
            previousDisc = disc
        }
        return result
    }
}
