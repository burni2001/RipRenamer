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

    /// True when the two orders give a season's episodes different numbers.
    public static func numberingDiffers(aired: [EpisodeInfo], dvd: [EpisodeInfo], season: Int) -> Bool {
        let a = Dictionary(uniqueKeysWithValues: aired.filter { $0.season == season }.map { ($0.id, $0.number) })
        let d = Dictionary(uniqueKeysWithValues: dvd.filter { $0.season == season }.map { ($0.id, $0.number) })
        return a != d
    }
}
