import Foundation

/// Works out which numbering a library follows. Some series (Futurama, Firefly, …) have a DVD order that
/// differs from the aired order. Existing library files whose names carry "S02E02" show it: the content of
/// such a file (credits and frames) says which episode it is, and the numbering that gives that episode
/// the number from the file name is the one in use.
public enum OrderDetector {
    public struct Probe: Sendable {
        public var season: Int
        public var episode: Int
        public var evidence: ImageEvidence.FileEvidence?

        public init(season: Int, episode: Int, evidence: ImageEvidence.FileEvidence?) {
            self.season = season
            self.episode = episode
            self.evidence = evidence
        }
    }

    /// `.aired` or `.dvd` when at least two files point clearly the same way, otherwise nil.
    public static func detect(probes: [Probe], aired: [EpisodeInfo], dvd: [EpisodeInfo]) -> EpisodeOrder? {
        var votesAired = 0
        var votesDVD = 0
        for probe in probes {
            guard let evidence = probe.evidence, evidence.strength >= 0.5,
                  let top = evidence.similarity.max(by: { $0.value < $1.value }), top.value >= 0.99 else { continue }
            let airedNumber = aired.first { $0.id == top.key }
            let dvdNumber = dvd.first { $0.id == top.key }
            let fitsAired = airedNumber.map { $0.season == probe.season && $0.number == probe.episode } ?? false
            let fitsDVD = dvdNumber.map { $0.season == probe.season && $0.number == probe.episode } ?? false
            if fitsAired && !fitsDVD { votesAired += 1 }
            if fitsDVD && !fitsAired { votesDVD += 1 }
        }
        let total = votesAired + votesDVD
        guard total >= 2 else { return nil }
        if votesDVD * 3 >= total * 2 { return .dvd }
        if votesAired * 3 >= total * 2 { return .aired }
        return nil
    }

    /// The TheTVDB season (aired numbering) that a library season really holds, when the library counts seasons
    /// differently (Futurama: library season 5 = TheTVDB season 6, same episode numbers). Needs two files that
    /// point clearly to the same other season with their own episode number, and no clear file against it.
    public static func seasonShift(probes: [Probe], aired: [EpisodeInfo]) -> Int? {
        var votes: [Int: Int] = [:]
        var informative = 0
        for probe in probes {
            guard let evidence = probe.evidence, evidence.strength >= 0.5,
                  let top = evidence.similarity.max(by: { $0.value < $1.value }), top.value >= 0.99,
                  let episode = aired.first(where: { $0.id == top.key }) else { continue }
            informative += 1
            if episode.season != probe.season, episode.season > 0, episode.number == probe.episode {
                votes[episode.season, default: 0] += 1
            }
        }
        guard let best = votes.max(by: { $0.value < $1.value }), best.value >= 2, best.value * 3 >= informative * 2 else { return nil }
        return best.key
    }

    /// The aired list with `source` season's episodes numbered as season `target` (and the old `target` episodes left out).
    public static func shifted(_ aired: [EpisodeInfo], source: Int, target: Int) -> [EpisodeInfo] {
        aired.compactMap { episode in
            if episode.season == target { return nil }
            guard episode.season == source else { return episode }
            var copy = episode
            copy.season = target
            return copy
        }
    }

    /// True when the two orders give a season's episodes different numbers.
    /// What the other numbering calls the episode, when that isn't its code in this one ("none" when the other
    /// numbering lacks it); nil when both call it the same.
    public static func differingCode(of episode: EpisodeInfo, in other: [EpisodeInfo]) -> String? {
        guard !other.isEmpty else { return episode.code }
        guard let match = other.first(where: { $0.id == episode.id }) else { return "none" }
        return match.season == episode.season && match.number == episode.number ? nil : match.code
    }

    public static func numberingDiffers(aired: [EpisodeInfo], dvd: [EpisodeInfo], season: Int) -> Bool {
        // Episodes only the DVD order has in this season (later specials appended at the end) don't change
        // what the aired episodes are called: the numbering differs when an aired episode is called otherwise.
        let a = aired.filter { $0.season == season }
        guard !a.isEmpty else { return false }
        let d = Dictionary(dvd.map { ($0.id, ($0.season, $0.number)) }, uniquingKeysWith: { first, _ in first })
        return a.contains { episode in
            guard let other = d[episode.id] else { return true }
            return other.0 != episode.season || other.1 != episode.number
        }
    }
}
