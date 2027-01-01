import Foundation

/// One episode file of a disc, as the assigner sees it.
public struct EpisodeFile: Sendable, Equatable {
    public var id: String
    public var disc: Int?
    public var titleIndex: Int?
    public var duration: TimeInterval
    /// How many audio tracks the file has (0: unknown).
    public var audioTrackCount: Int
    /// The file is a long title nobody classed as an episode: it is only looked at as a double episode.
    public var doubleOnly: Bool
    /// How many episodes of the season the library already holds in front of the first one that is missing
    /// (E01-E04 found: 4). Used when the discs before this one are not in the folder.
    public var precedingEpisodes: Int

    public init(id: String, disc: Int?, titleIndex: Int?, duration: TimeInterval, audioTrackCount: Int = 0,
                doubleOnly: Bool = false, precedingEpisodes: Int = 0) {
        self.precedingEpisodes = precedingEpisodes
        self.doubleOnly = doubleOnly
        self.audioTrackCount = audioTrackCount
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
    /// The file fits no episode of the season: its length is off and no credits or frames point to one.
    /// Typically a bonus feature that was ripped by mistake.
    public var likelyExtra: Bool
    /// The best candidates with their partial scores, for the report: why this episode and not another.
    public var ranking: [String]
    /// The file is one part of a split version of an episode: the ID of the file that holds the whole episode,
    /// or "" when the parts add up to the listed runtime and no file holds it whole.
    public var splitOf: String?
    /// The file is an alternate version of this other file (same disc, same length, fewer audio tracks).
    public var alternateOf: String?
    /// A double episode (a pilot shown as one long title): the episode after `episode`.
    public var secondEpisode: EpisodeInfo?
    /// "Extended" for the longer of two cuts of one episode.
    public var edition: String?

    public init(episode: EpisodeInfo?, confidence: Double, notes: [String] = [], likelyExtra: Bool = false,
                ranking: [String] = [], splitOf: String? = nil, alternateOf: String? = nil,
                secondEpisode: EpisodeInfo? = nil) {
        self.secondEpisode = secondEpisode
        self.alternateOf = alternateOf
        self.splitOf = splitOf
        self.ranking = ranking
        self.episode = episode
        self.confidence = confidence
        self.notes = notes
        self.likelyExtra = likelyExtra
    }
}

/// Assigns episodes to the files of one season by weighing three kinds of evidence:
/// - disc order (disc 1 starts with episode 1, later discs continue), only a hint,
/// - length against TheTVDB's runtime,
/// - optionally, how well frames from the file match TheTVDB's episode stills.
/// The best overall assignment is found at once, so one special on a disc does not shift every later episode.
public enum EpisodeAssigner {
    /// Minutes a file may differ from the listed runtime and still count as a clear fit.
    public static let runtimeTolerance: Double = 3
    /// Specials aired this close to the season are offered as candidates for its discs.
    public static let specialWindowDays: Double = 200

    public static func assign(files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                              images rawImages: [String: ImageEvidence.FileEvidence] = [:],
                              outliers: [String: String] = [:],
                              userEpisodes: Set<String> = [],
                              pinned: [String: Int] = [:]) -> [String: EpisodeAssignment] {
        // A long title that fits one episode of this list (the pilot as a single DVD episode) is a normal file.
        let files = files.map { file -> EpisodeFile in
            var file = file
            if file.doubleOnly, season != 0,
               episodes.contains(where: { $0.season == season && runtimeScore(file: file, episode: $0) >= 1 }) {
                file.doubleOnly = false
            }
            return file
        }
        // One long title and consecutive shorter titles of the same disc that add up to it: the same episode(s) twice
        // (a pilot in one extended file and as its parts, a "play all" title). Only one of the two versions is matched.
        let splits = splitVersions(files, season: season, userEpisodes: userEpisodes, pinned: pinned)
        if !splits.isEmpty {
            var extras: [String: EpisodeAssignment] = [:]
            for split in splits {
                let wholeName = URL(fileURLWithPath: split.whole.id).lastPathComponent
                let wholeFits = episodes.contains { $0.season == season && runtimeScore(file: split.whole, episode: $0) >= 1 }
                if wholeFits {
                    // The list has the long version as one episode (DVD order): the parts are no episodes of their own.
                    for (index, part) in split.parts.enumerated() {
                        extras[part.id] = EpisodeAssignment(
                            episode: nil, confidence: 0,
                            notes: ["Part \(index + 1) of \(wholeName) (same episode, split version). Pick an episode by hand if it is one."],
                            likelyExtra: true)
                    }
                } else {
                    // The list has the parts as episodes of their own (aired order): the long file is the combined version.
                    let names = split.parts.map { URL(fileURLWithPath: $0.id).lastPathComponent }.joined(separator: ", ")
                    extras[split.whole.id] = EpisodeAssignment(
                        episode: nil, confidence: 0,
                        notes: ["Combined version of \(names). Pick an episode by hand if it is one."], likelyExtra: true)
                }
            }
            let rest = files.filter { extras[$0.id] == nil }
            var result = assign(files: rest, season: season, episodes: episodes,
                                images: rawImages.filter { key, _ in rest.contains { $0.id == key } },
                                outliers: outliers.filter { key, _ in rest.contains { $0.id == key } },
                                userEpisodes: userEpisodes, pinned: pinned)
            for (id, extra) in extras { result[id] = extra }
            return result
        }
        // A long file whose length fits no single episode but two consecutive ones: a double episode (a pilot in one
        // title). The two episodes are then taken; the other files are matched without them.
        let doubles = doubleEpisodes(files, season: season, episodes: episodes, images: rawImages, userEpisodes: userEpisodes)
        if !doubles.isEmpty || files.contains(where: \.doubleOnly) {
            let longer = longerEpisodes(files, season: season, episodes: episodes, images: rawImages,
                                        skipping: Set(doubles.keys), userEpisodes: userEpisodes)
            let taken = Set(doubles.values.flatMap { [$0.first.id, $0.second.id] } + longer.values.map(\.episode.id))
            let rest = files.filter { doubles[$0.id] == nil && longer[$0.id] == nil && !$0.doubleOnly }
            var result = assign(files: rest, season: season, episodes: episodes.filter { !taken.contains($0.id) },
                                images: rawImages.filter { key, _ in rest.contains { $0.id == key } },
                                outliers: outliers.filter { key, _ in rest.contains { $0.id == key } }, userEpisodes: userEpisodes,
                                pinned: pinned)
            for (id, found) in longer {
                result[id] = EpisodeAssignment(
                    episode: found.episode, confidence: 0.65,
                    notes: ["Longer than listed (\(Int(found.minutes.rounded())) min vs \(found.listed) min): maybe an extended cut. "
                            + "Its \(found.reason) points to \(found.episode.code). Check it before renaming."])
            }
            for file in files where file.doubleOnly && doubles[file.id] == nil && longer[file.id] == nil {
                result[file.id] = EpisodeAssignment(
                    episode: nil, confidence: 0,
                    notes: ["Long title on a series disc: special, double episode or play-all? Pick the type by hand."])
            }
            for (id, pair) in doubles {
                result[id] = EpisodeAssignment(
                    episode: pair.first, confidence: 0.65,
                    notes: ["Double episode: its length fits \(pair.first.code) and \(pair.second.code) together"
                            + pair.reason + ". Check it before renaming."],
                    secondEpisode: pair.second)
            }
            return result
        }
        // A two-parter listed with the combined runtime on each part (an hour-long finale): one file holds both parts,
        // and a longer one of the disc is another cut of the same two.
        let combined = combinedEpisodes(files, season: season, episodes: episodes, images: rawImages,
                                        userEpisodes: userEpisodes, pinned: pinned)
        if !combined.isEmpty {
            let used = Set(combined.flatMap { [$0.main] + $0.cuts })
            let taken = Set(combined.flatMap { [$0.first.id, $0.second.id] })
            var result = assign(files: files.filter { !used.contains($0.id) }, season: season,
                                episodes: episodes.filter { !taken.contains($0.id) },
                                images: rawImages.filter { !used.contains($0.key) },
                                outliers: outliers.filter { !used.contains($0.key) },
                                userEpisodes: userEpisodes, pinned: pinned)
            for found in combined {
                result[found.main] = EpisodeAssignment(
                    episode: found.first, confidence: 0.65,
                    notes: ["Holds both parts: \(found.first.code) and \(found.second.code) are listed with the length of both together. "
                            + "Check it before renaming."],
                    secondEpisode: found.second)
                let name = URL(fileURLWithPath: found.main).lastPathComponent
                for cut in found.cuts {
                    result[cut] = EpisodeAssignment(
                        episode: found.first, confidence: 0.5,
                        notes: ["Possible duplicate of \(name) (alternate version: same credits, \(minutesText(files, cut)) min instead of "
                                + "\(minutesText(files, found.main)) min). Check it; right-click → Duplicate if it is one."],
                        alternateOf: found.main, secondEpisode: found.second)
                    let longer = minutesText(files, cut) > minutesText(files, found.main) ? cut : found.main
                    result[longer]?.edition = "Extended"
                }
            }
            return result
        }
        // Two files of one disc of (nearly) the same length where one has far fewer audio tracks: the poorer one is an
        // alternate version of the same episode (original cut, audio description) and takes no episode.
        // The same applies to a second cut of an episode (broadcast next to extended): same credits, another length.
        let cuts = otherCuts(files, season: season, episodes: episodes, images: rawImages,
                             userEpisodes: userEpisodes, pinned: pinned)
        let alternates = alternateVersions(files, images: rawImages).merging(cuts) { _, cut in cut }
        if !alternates.isEmpty {
            var result = assign(files: files.filter { alternates[$0.id] == nil }, season: season, episodes: episodes,
                                images: rawImages.filter { alternates[$0.key] == nil }, outliers: outliers.filter { alternates[$0.key] == nil },
                                userEpisodes: userEpisodes, pinned: pinned)
            // Only a guess: the file is matched like the richer one (same episode allowed) and flagged for review.
            for (id, whole) in alternates where !userEpisodes.contains(id) {
                let sister = result[whole]
                let name = URL(fileURLWithPath: whole).lastPathComponent
                let difference = cuts[id] == nil ? "same length, fewer audio tracks"
                    : "same credits, \(minutesText(files, id)) min instead of \(minutesText(files, whole)) min"
                result[id] = EpisodeAssignment(
                    episode: sister?.episode, confidence: min(0.5, sister?.confidence ?? 0.5),
                    notes: ["Possible duplicate of \(name) (alternate version: \(difference)). "
                            + "Check it; right-click → Duplicate if it is one."],
                    alternateOf: whole)
            }
            for (id, main) in cuts {
                let longer = minutesText(files, id) > minutesText(files, main) ? id : main
                result[longer]?.edition = "Extended"
            }
            return result
        }
        // Files that differ clearly from the rest of the batch (other audio languages) are likely extras:
        // they get no episode, so they don't take one from a real episode.
        if !outliers.isEmpty {
            var result = assign(files: files.filter { outliers[$0.id] == nil }, season: season, episodes: episodes,
                                images: rawImages.filter { outliers[$0.key] == nil }, userEpisodes: userEpisodes,
                                pinned: pinned)
            for (id, reason) in outliers where files.contains(where: { $0.id == id }) {
                result[id] = EpisodeAssignment(episode: nil, confidence: 0, notes: [reason], likelyExtra: true)
            }
            return result
        }
        // Files far too short or long for the episode they point to (making-of, split parts) are no votes for a hub.
        let byID = Dictionary(episodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let lengths = Dictionary(files.map { ($0.id, $0.duration) }, uniquingKeysWith: { first, _ in first })
        let voters = Set(rawImages.filter { id, evidence in
            guard let top = evidence.similarity.max(by: { $0.value < $1.value }), let episode = byID[top.key],
                  let duration = lengths[id] else { return true }
            return !lengthFarOff(minutes: duration / 60, episode: episode)
        }.keys)
        let (images, demoted) = demotingLosers(removingHubs(rawImages, voters: voters))
        func run(_ files: [EpisodeFile]) -> [String: EpisodeAssignment] {
            let first = assignPass(files: files, season: season, episodes: episodes, images: images, offset: 0,
                                   userEpisodes: userEpisodes, pinned: pinned, demoted: demoted)
            // Titles missing from the folder (moved away, ripped elsewhere) shift every disc position.
            // Files that credits or frames pinned down show the shift; the others are then judged by it.
            let offset = estimatedOffset(files: files, season: season, episodes: episodes, images: images, assigned: first)
            guard offset != 0 else { return first }
            return assignPass(files: files, season: season, episodes: episodes, images: images, offset: offset,
                              userEpisodes: userEpisodes, pinned: pinned, demoted: demoted)
        }
        let all = run(files)
        // A title far too short or long for every episode of the season (a featurette at the end of the disc) ends up
        // as an extra, but only after it took part in the assignment: its disc position can hold the last episode.
        // The rest is assigned again without it.
        let seasonList = candidates(season: season, episodes: episodes, durations: files.map(\.duration))
        let extras = season == 0 || seasonList.isEmpty ? [] : files.filter { file in
            file.duration > 0 && !userEpisodes.contains(file.id)
                && seasonList.allSatisfy { lengthFarOff(minutes: file.duration / 60, episode: $0) }
                && !((images[file.id]?.strength ?? 0) >= 0.5 && (images[file.id]?.similarity.values.contains { $0 >= 0.75 } ?? false))
        }
        guard !extras.isEmpty, extras.count < files.count else {
            return discCoherence(all, files: files, season: season, episodes: episodes, images: images, userEpisodes: userEpisodes, pinned: pinned)
        }
        let extraIDs = Set(extras.map(\.id))
        var result = run(files.filter { !extraIDs.contains($0.id) })
        for file in extras {
            if var kept = all[file.id], kept.likelyExtra {
                kept.episode = nil
                result[file.id] = kept
            } else {
                result[file.id] = EpisodeAssignment(
                    episode: nil, confidence: 0,
                    notes: ["Looks like an extra (\(Int((file.duration / 60).rounded())) min): far too short or long for any episode of season \(season)."],
                    likelyExtra: true)
            }
        }
        return discCoherence(result, files: files, season: season, episodes: episodes, images: images, userEpisodes: userEpisodes, pinned: pinned)
    }

    /// The episodes of one disc follow each other. A file that lands far outside the run of its disc mates (more
    /// episodes away than the disc has titles) is probably wrong: its confidence is capped and the note says so.
    /// Clear evidence (strength 0.9 or more, well ahead of the second episode) is trusted.
    static func discCoherence(_ result: [String: EpisodeAssignment], files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                              images: [String: ImageEvidence.FileEvidence], userEpisodes: Set<String>,
                              pinned: [String: Int]) -> [String: EpisodeAssignment] {
        guard season != 0 else { return result }
        var result = result
        for (_, group) in Dictionary(grouping: files.filter { $0.disc != nil }, by: { $0.disc! }) {
            let held = group.compactMap { file -> (id: String, number: Int)? in
                guard let found = result[file.id], !found.likelyExtra, found.alternateOf == nil, found.splitOf == nil,
                      found.secondEpisode == nil, let episode = found.episode, episode.season == season else { return nil }
                return (file.id, episode.number)
            }
            guard held.count >= 4 else { continue }
            for mine in held where !userEpisodes.contains(mine.id) && pinned[mine.id] == nil {
                let others = held.filter { $0.id != mine.id }.map(\.number).sorted()
                let low = others.first!, high = others.last!
                let distance = mine.number < low ? low - mine.number : max(0, mine.number - high)
                // The others form a run (not spread over the season themselves) and this file is clearly outside it.
                let span = max(high, mine.number) - min(low, mine.number) + 1
                guard high - low < held.count, distance >= 3, span > held.count + 2 else { continue }
                if let evidence = images[mine.id], evidence.strength >= 0.9 {
                    let ordered = evidence.similarity.values.sorted(by: >)
                    if ordered.count < 2 || ordered[0] - ordered[1] >= 0.5 { continue }
                }
                guard var found = result[mine.id], let episode = found.episode else { continue }
                let gaps = (low...high).filter { !others.contains($0) }
                var note = "\(episode.code) is far from the rest of disc \(group[0].disc!) (E\(String(format: "%02d", low))–E\(String(format: "%02d", high))): check it."
                if gaps.count == 1 {
                    note += " The run of this disc lacks E\(String(format: "%02d", gaps[0]))."
                }
                found.confidence = min(found.confidence, 0.6)
                // The episode that closes the run (the gap, or the one after or before it) with real evidence wins.
                let near = gaps.count == 1 ? gaps : [high + 1, low - 1]
                let taken = Set(others)
                let alternative = near.compactMap { number -> (EpisodeInfo, Double)? in
                    guard !taken.contains(number),
                          let candidate = episodes.first(where: { $0.season == season && $0.number == number }),
                          !lengthFarOff(minutes: (files.first { $0.id == mine.id }?.duration ?? 0) / 60, episode: candidate),
                          let value = images[mine.id]?.similarity[candidate.id], value >= 0.4 else { return nil }
                    return (candidate, value)
                }.max { $0.1 < $1.1 }
                if let (candidate, _) = alternative {
                    found.notes.append("Credits pointed to \(episode.code), but the rest of disc \(group[0].disc!) is E\(String(format: "%02d", low))–E\(String(format: "%02d", high)); \(candidate.code) fits the disc and the evidence partly. Check it.")
                    found.episode = candidate
                    found.confidence = min(found.confidence, 0.7)
                    result[mine.id] = found
                    continue
                }
                found.notes.append(note)
                result[mine.id] = found
            }
            if group[0].disc == 1 {
                result = firstDiscRun(result, files: group, season: season, episodes: episodes, images: images,
                                      userEpisodes: userEpisodes, pinned: pinned)
            }
        }
        return result
    }

    /// The first disc of a season holds its first episodes: with N episode titles, E01 to E0N. A file placed behind
    /// that run takes a free episode inside it, unless credits or frames clearly give it the one it has.
    static func firstDiscRun(_ result: [String: EpisodeAssignment], files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                             images: [String: ImageEvidence.FileEvidence], userEpisodes: Set<String>,
                             pinned: [String: Int]) -> [String: EpisodeAssignment] {
        var result = result
        let held = files.sorted { order($0) < order($1) }.filter { file in
            guard let found = result[file.id], !found.likelyExtra, found.alternateOf == nil, found.splitOf == nil else { return false }
            return found.episode?.season == season
        }
        // A double episode on the disc makes the run longer than the number of titles.
        guard held.count >= 4, !files.contains(where: { result[$0.id]?.secondEpisode != nil }) else { return result }
        result = firstDiscCuts(result, held: held, season: season, images: images, userEpisodes: userEpisodes, pinned: pinned)
        var taken = Set(held.compactMap { result[$0.id]?.episode?.number })
        for file in held where !userEpisodes.contains(file.id) && pinned[file.id] == nil {
            guard var found = result[file.id], let episode = found.episode, episode.number > held.count else { continue }
            if let evidence = images[file.id], evidence.strength >= 0.5, (evidence.similarity[episode.id] ?? 0) >= 0.99 { continue }
            let free = episodes.filter {
                $0.season == season && $0.number <= held.count && !taken.contains($0.number)
                    && !lengthFarOff(minutes: file.duration / 60, episode: $0)
            }
            let value = { (candidate: EpisodeInfo) in images[file.id]?.similarity[candidate.id] ?? 0 }
            guard let pick = free.sorted(by: { $0.number < $1.number }).max(by: { value($0) < value($1) }) else { continue }
            found.notes.append("\(episode.code) is not on the first disc with \(held.count) episodes; \(pick.code) is still free there. Check it.")
            found.episode = pick
            found.confidence = min(found.confidence, 0.6)
            result[file.id] = found
            taken.insert(pick.number)
        }
        return result
    }

    /// The first disc with one title more than episodes, because one of them is there in two cuts: the title left
    /// over behind the run, whose credits or frames (even weak ones) point to an episode that a 10 to 30 % longer
    /// title clearly holds, is the shorter cut of it. The shorter one keeps the episode, the longer one is "Extended".
    static func firstDiscCuts(_ result: [String: EpisodeAssignment], held: [EpisodeFile], season: Int,
                              images: [String: ImageEvidence.FileEvidence], userEpisodes: Set<String>,
                              pinned: [String: Int]) -> [String: EpisodeAssignment] {
        var result = result
        // Only when the run in front is complete: every number up to one less than the titles is held.
        let run = held.count - 1
        let numbers = Set(held.compactMap { result[$0.id]?.episode?.number })
        guard run >= 3, (1...run).allSatisfy(numbers.contains) else { return result }
        for file in held where !userEpisodes.contains(file.id) && pinned[file.id] == nil {
            guard let episode = result[file.id]?.episode, episode.number > run,
                  let evidence = images[file.id], let top = evidence.similarity.max(by: { $0.value < $1.value }),
                  top.value >= 0.99 else { continue }
            guard let long = held.first(where: { other in
                guard other.id != file.id, !userEpisodes.contains(other.id), pinned[other.id] == nil,
                      let found = result[other.id]?.episode, found.id == top.key,
                      (images[other.id]?.strength ?? 0) >= 0.9, other.duration > 0 else { return false }
                let ratio = file.duration / other.duration
                return ratio >= 0.7 && ratio <= 0.9 && runtimeScore(file: file, episode: found) >= 1
            }), let shared = result[long.id]?.episode else { continue }
            let name = URL(fileURLWithPath: file.id).lastPathComponent
            result[file.id] = EpisodeAssignment(
                episode: shared, confidence: 0.6,
                notes: ["Shorter cut of \(shared.code): the disc has one title more than episodes, and \(URL(fileURLWithPath: long.id).lastPathComponent) "
                        + "holds the longer one. Check it before renaming."])
            result[long.id] = EpisodeAssignment(
                episode: shared, confidence: 0.5,
                notes: ["Possible duplicate of \(name) (alternate version: same credits, \(minutesText(held, long.id)) min instead of "
                        + "\(minutesText(held, file.id)) min). Check it; right-click → Duplicate if it is one."],
                alternateOf: file.id)
            result[long.id]?.edition = "Extended"
        }
        return result
    }

    /// A file whose frames point to an episode that another file holds with clearly stronger evidence cannot be
    /// trusted for the rest either: it matched the wrong frames. Its other evidence counts for little, so disc
    /// order and length decide. Returns the episode it lost and the file that holds it.
    static func demotingLosers(_ images: [String: ImageEvidence.FileEvidence])
        -> ([String: ImageEvidence.FileEvidence], [String: (episode: Int, holder: String)]) {
        var result = images
        var demoted: [String: (episode: Int, holder: String)] = [:]
        func top(_ evidence: ImageEvidence.FileEvidence) -> (id: Int, value: Double)? {
            // Parts of a story that credits tie and frames did not settle (values within 0.3) are no basis for a verdict.
            let tiedValues = evidence.tied.compactMap { evidence.similarity[$0] }
            let unsettled = evidence.tied.count >= 2 && (tiedValues.max() ?? 0) - (tiedValues.min() ?? 0) < 0.3
            guard !unsettled, let best = evidence.similarity.max(by: { $0.value < $1.value }),
                  best.value >= 0.99 else { return nil }
            return (best.key, best.value)
        }
        for (id, evidence) in images {
            guard let mine = top(evidence), evidence.strength < 0.9 else { continue }
            let holder = images.filter { other, rival in
                other != id && top(rival)?.id == mine.id && rival.strength >= evidence.strength + 0.2
            }.max { $0.value.strength < $1.value.strength }
            guard let holder else { continue }
            var weakened = evidence
            for (episode, value) in evidence.similarity where episode != mine.id { weakened.similarity[episode] = value * evidence.strength }
            weakened.strength = evidence.strength * 0.5
            result[id] = weakened
            demoted[id] = (mine.id, holder.key)
        }
        return (result, demoted)
    }

    /// A long file on a series disc that is up to 25 % longer than one listed episode (an extended or final cut): it
    /// is that episode when credits or frames point to it, or when it is the first title of the first disc and the
    /// episode is the season's first. Never for a length that only fits the sum of many titles (a play-all).
    static func longerEpisodes(_ files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                               images: [String: ImageEvidence.FileEvidence], skipping: Set<String>,
                               userEpisodes: Set<String>) -> [String: (episode: EpisodeInfo, minutes: Double, listed: Int, reason: String)] {
        guard season != 0 else { return [:] }
        let regular = episodes.filter { $0.season == season }.sorted { $0.number < $1.number }
        guard let firstEpisode = regular.first, let firstFile = files.min(by: { order($0) < order($1) }) else { return [:] }
        var result: [String: (episode: EpisodeInfo, minutes: Double, listed: Int, reason: String)] = [:]
        var used = Set<Int>()
        for file in files where file.doubleOnly && !skipping.contains(file.id) && !userEpisodes.contains(file.id) && file.duration > 0 {
            let minutes = file.duration / 60
            let fitting = regular.filter { episode in
                guard let listed = episode.runtime(near: minutes), listed > 0, !used.contains(episode.id) else { return false }
                return minutes > Double(listed) * 0.9 && minutes <= Double(listed) * 1.25
            }
            guard !fitting.isEmpty else { continue }
            var pick: EpisodeInfo?
            var reason = ""
            if let top = topEpisode(images, file.id), let match = fitting.first(where: { $0.id == top }) {
                pick = match
                reason = "credits or frames"
            } else if file.id == firstFile.id, let match = fitting.first(where: { $0.id == firstEpisode.id }) {
                pick = match
                reason = "place as the first title of the first disc"
            }
            if let pick, let listed = pick.runtime(near: minutes) {
                result[file.id] = (pick, minutes, listed, reason)
                used.insert(pick.id)
            }
        }
        return result
    }

    /// "Children of the Gods (1)" and "(2)": the shared title and the part numbers, when the two names are parts.
    static func partTitle(_ a: EpisodeInfo, _ b: EpisodeInfo) -> String? {
        func split(_ name: String?) -> (String, Int)? {
            guard let name, let range = name.range(of: #"\s*\((\d+)\)\s*$"#, options: .regularExpression),
                  let number = Int(name[range].filter(\.isNumber)) else { return nil }
            return (String(name[..<range.lowerBound]), number)
        }
        guard let first = split(a.name), let second = split(b.name),
              first.0 == second.0, second.1 == first.1 + 1 else { return nil }
        return first.0
    }

    /// File ID → the pair of consecutive episodes a file is the double episode of. Only for files whose length fits
    /// no single episode of the season but two consecutive ones (within 10 %), and only with a reason to pick the
    /// pair: its titles are parts "(1)" and "(2)", or credits or frames point to one of the two.
    static func doubleEpisodes(_ files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                               images: [String: ImageEvidence.FileEvidence],
                               userEpisodes: Set<String>) -> [String: (first: EpisodeInfo, second: EpisodeInfo, reason: String)] {
        let regular = episodes.filter { $0.season == season && season != 0 }.sorted { $0.number < $1.number }
        guard regular.count >= 2 else { return [:] }
        var result: [String: (first: EpisodeInfo, second: EpisodeInfo, reason: String)] = [:]
        var used = Set<Int>()
        for file in files.sorted(by: { ($0.titleIndex ?? 0) < ($1.titleIndex ?? 0) })
        where file.duration > 0 && !userEpisodes.contains(file.id) {
            let minutes = file.duration / 60
            if regular.contains(where: { runtimeScore(file: file, episode: $0) >= 1 }) { continue }
            var best: (pair: (EpisodeInfo, EpisodeInfo), score: Double, reason: String)?
            for index in 0..<(regular.count - 1) {
                let a = regular[index], b = regular[index + 1]
                guard a.number + 1 == b.number, !used.contains(a.id), !used.contains(b.id),
                      let ra = a.runtime(near: minutes), let rb = b.runtime(near: minutes), ra > 0, rb > 0 else { continue }
                let total = Double(ra + rb)
                guard abs(minutes - total) <= total * 0.10 else { continue }
                var score = 0.0
                var reason = ""
                if partTitle(a, b) != nil { score += 2; reason = ", and their titles are parts (1) and (2)" }
                if let top = topEpisode(images, file.id), top == a.id || top == b.id {
                    score += 2
                    reason += reason.isEmpty ? ", and credits or frames point to one of them" : ""
                }
                if score > 0, score > (best?.score ?? 0) { best = ((a, b), score, reason) }
            }
            if let best {
                result[file.id] = (best.pair.0, best.pair.1, best.reason)
                used.insert(best.pair.0.id)
                used.insert(best.pair.1.id)
            }
        }
        return result
    }

    /// The episode credits or frames clearly point to (strength 50 % or more), if any.
    public static func topEpisode(_ images: [String: ImageEvidence.FileEvidence], _ id: String) -> Int? {
        guard let evidence = images[id], evidence.strength >= 0.5 else { return nil }
        return evidence.similarity.max(by: { $0.value < $1.value })?.key
    }

    /// File ID → the ID of the richer file it duplicates: same disc, lengths within 2 %, at most half the audio tracks,
    /// and credits or frames of both point to the same episode. Without that evidence it is not told apart from
    /// two different episodes of similar length (a season with one episode that carries commentary tracks).
    static func alternateVersions(_ files: [EpisodeFile], images: [String: ImageEvidence.FileEvidence]) -> [String: String] {
        var result: [String: String] = [:]
        for file in files where file.audioTrackCount > 0 && file.duration > 0 {
            guard let episode = topEpisode(images, file.id) else { continue }
            let richer = files.filter { other in
                topEpisode(images, other.id) == episode
                    && other.id != file.id && other.disc == file.disc && other.duration > 0
                    && abs(other.duration - file.duration) <= file.duration * 0.02
                    && other.audioTrackCount >= max(2, file.audioTrackCount * 2)
            }.max { $0.audioTrackCount < $1.audioTrackCount }
            if let richer { result[file.id] = richer.id }
        }
        return result
    }

    private static func minutesText(_ files: [EpisodeFile], _ id: String) -> Int {
        Int(((files.first { $0.id == id }?.duration ?? 0) / 60).rounded())
    }

    /// Two-parters whose parts are each listed with the runtime of both ("Moving Up (1)" and "(2)" at 44 min in a
    /// 22 min series), with the file that holds them and its other cuts. The files are those whose credits or frames
    /// single out exactly these two. Two of about the same length are the parts themselves: then nothing is combined.
    static func combinedEpisodes(_ files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                                 images: [String: ImageEvidence.FileEvidence], userEpisodes: Set<String>,
                                 pinned: [String: Int]) -> [(first: EpisodeInfo, second: EpisodeInfo, main: String, cuts: [String])] {
        let regular = episodes.filter { $0.season == season && season != 0 }.sorted { $0.number < $1.number }
        let runtimes = regular.compactMap(\.runtime).filter { $0 > 0 }.sorted()
        guard regular.count >= 3, !runtimes.isEmpty else { return [] }
        let usual = Double(runtimes[runtimes.count / 2])
        var found: [(first: EpisodeInfo, second: EpisodeInfo, main: String, cuts: [String])] = []
        for (a, b) in zip(regular, regular.dropFirst()) {
            guard partTitle(a, b) != nil, let listed = a.runtime, b.runtime == listed, Double(listed) >= usual * 1.7 else { continue }
            let both = files.filter { file in
                guard file.duration > 0, !userEpisodes.contains(file.id), pinned[file.id] == nil,
                      let evidence = images[file.id], evidence.strength >= 0.9 else { return false }
                return (evidence.similarity[a.id] ?? 0) >= 0.99 && (evidence.similarity[b.id] ?? 0) >= 0.99
                    && evidence.similarity.allSatisfy { $0.key == a.id || $0.key == b.id || $0.value <= 0.5 }
            }
            guard let main = both.filter({ runtimeScore(file: $0, episode: a) >= 1 })
                .min(by: { abs($0.duration / 60 - Double(listed)) < abs($1.duration / 60 - Double(listed)) }) else { continue }
            let others = both.filter { $0.id != main.id }
            guard others.allSatisfy({ other in
                let ratio = min(other.duration, main.duration) / max(other.duration, main.duration)
                return other.disc == main.disc && ratio >= 0.7 && ratio <= 0.9
            }) else { continue }
            found.append((a, b, main.id, others.map(\.id)))
        }
        return found
    }

    /// File ID → the ID of the file that holds the same episode in another cut: two titles of one disc whose credits
    /// or frames both clearly single out one episode (strength 90 %, no other episode above half) and whose lengths
    /// differ by 10 to 30 %, more than two episodes of a series do. The one closest to the listed runtime stays the
    /// episode; the other one is its alternate version.
    static func otherCuts(_ files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                          images: [String: ImageEvidence.FileEvidence], userEpisodes: Set<String>,
                          pinned: [String: Int]) -> [String: String] {
        guard season != 0 else { return [:] }
        func singledOut(_ file: EpisodeFile) -> Int? {
            guard file.duration > 0, let evidence = images[file.id], evidence.strength >= 0.9 else { return nil }
            let ranked = evidence.similarity.sorted { $0.value > $1.value }
            guard let top = ranked.first, top.value >= 0.99, ranked.dropFirst().allSatisfy({ $0.value <= 0.5 }) else { return nil }
            return top.key
        }
        var result: [String: String] = [:]
        for episode in episodes where episode.season == season {
            guard let listed = episode.runtime ?? episode.altRuntime, listed > 0 else { continue }
            let same = files.filter { singledOut($0) == episode.id }
            // The main version: its length fits, and it is the closest to the listed runtime (the longer one on a tie).
            guard let main = same.filter({ runtimeScore(file: $0, episode: episode) >= 1 }).min(by: {
                let a = abs($0.duration / 60 - Double(listed)), b = abs($1.duration / 60 - Double(listed))
                return a == b ? $0.duration > $1.duration : a < b
            }) else { continue }
            for other in same where other.id != main.id && other.disc == main.disc
                && !userEpisodes.contains(other.id) && pinned[other.id] == nil {
                let ratio = min(other.duration, main.duration) / max(other.duration, main.duration)
                if ratio >= 0.7, ratio <= 0.9 { result[other.id] = main.id }
            }
        }
        return result
    }

    /// An episode that comes out on top for three or more files (a two-parter with the whole staff in its credits,
    /// a generic still) says nothing about any of them: only one file can be that episode. Such episodes are
    /// dropped from the evidence before the rest is compared again.
    public static func removingHubs(_ images: [String: ImageEvidence.FileEvidence],
                                    voters: Set<String>? = nil) -> [String: ImageEvidence.FileEvidence] {
        var tops: [Int: Int] = [:]
        for (id, evidence) in images where voters?.contains(id) ?? true {
            // Weak evidence (frames of a dark scene, a near tie) lands on the same episode by chance: it makes no hub,
            // and it must not tear down the clear evidence of another file.
            guard evidence.strength >= 0.5 else { continue }
            guard let best = evidence.similarity.max(by: { $0.value < $1.value }), best.value >= 0.99 else { continue }
            tops[best.key, default: 0] += 1
        }
        let hubs = Set(tops.filter { $0.value >= 3 }.keys)
        guard !hubs.isEmpty else { return images }
        return images.mapValues { evidence in
            guard evidence.similarity.keys.contains(where: hubs.contains) else { return evidence }
            var rest = evidence.similarity.filter { !hubs.contains($0.key) }
            guard let top = rest.values.max(), top > 0 else { return ImageEvidence.FileEvidence(similarity: [:], strength: 0, tied: evidence.tied) }
            rest = rest.mapValues { $0 / top }
            let second = rest.values.sorted(by: >).dropFirst().first ?? 0
            let strength = evidence.strength * min(1, (1 - second) / 0.3)
            return ImageEvidence.FileEvidence(similarity: rest, strength: strength, tied: evidence.tied)
        }
    }

    /// How far the folder's disc positions are off, judged from files whose episode is certain.
    /// Needs two such files that agree; otherwise 0.
    static func estimatedOffset(files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                                images: [String: ImageEvidence.FileEvidence],
                                assigned: [String: EpisodeAssignment]) -> Int {
        guard season != 0 else { return 0 }
        let regular = episodes.filter { $0.season == season }.sorted { $0.number < $1.number }
        let (expected, _) = expectedPositions(files: files, season: season, episodes: episodes)
        var samples: [Int] = []
        for file in files {
            guard let episode = assigned[file.id]?.episode, let index = regular.firstIndex(where: { $0.id == episode.id }),
                  let evidence = images[file.id], evidence.strength >= 0.6,
                  (evidence.similarity[episode.id] ?? 0) >= 0.99, let position = expected[file.id] else { continue }
            samples.append(index - position)
        }
        guard samples.count >= 2 else { return 0 }
        let sorted = samples.sorted()
        let median = sorted[sorted.count / 2]
        let agreeing = samples.filter { $0 == median }.count
        return agreeing * 2 > samples.count ? median : 0
    }

    private static func assignPass(files: [EpisodeFile], season: Int, episodes: [EpisodeInfo],
                                   images: [String: ImageEvidence.FileEvidence], offset: Int,
                                   userEpisodes: Set<String> = [],
                                   pinned: [String: Int] = [:],
                                   demoted: [String: (episode: Int, holder: String)] = [:]) -> [String: EpisodeAssignment] {
        var result: [String: EpisodeAssignment] = [:]
        let specialsDisc = season == 0
        let seasonEpisodes = episodes.filter { $0.season == season && season != 0 }.sorted { $0.number < $1.number }
        let candidates = candidates(season: season, episodes: episodes, durations: files.map(\.duration))

        if candidates.isEmpty {
            let note = specialsDisc ? "No special of about this length on TheTVDB"
                                    : "TheTVDB lists no episodes for season \(season)"
            for file in files {
                result[file.id] = EpisodeAssignment(episode: nil, confidence: 0, notes: [note])
            }
            return result
        }

        let (expected, guessed) = expectedPositions(files: files, season: season, episodes: episodes)
        let ordered = files.sorted { order($0) < order($1) }

        // Two or more files with credits or frames for the same episode that each are far too short for it, and
        // whose lengths add up to that episode (or to another file of the disc): the parts of a split version.
        var splitParts: [String: (of: String, episode: EpisodeInfo)] = [:]
        for episode in candidates {
            let pointing = ordered.filter { file in
                guard let evidence = images[file.id], evidence.strength >= 0.5,
                      let top = evidence.similarity.max(by: { $0.value < $1.value }) else { return false }
                return top.key == episode.id && top.value >= 0.8
                    && lengthFarOff(minutes: file.duration / 60, episode: episode) && !userEpisodes.contains(file.id)
            }
            guard pointing.count >= 2 else { continue }
            let total = pointing.reduce(0) { $0 + $1.duration }
            let ids = Set(pointing.map(\.id))
            // The whole file must point to the same episode as its parts.
            if let whole = ordered.first(where: { !ids.contains($0.id) && topEpisode(images, $0.id) == episode.id && $0.duration > 0 && abs(total - $0.duration) <= $0.duration * 0.08 }) {
                for file in pointing { splitParts[file.id] = (whole.id, episode) }
            } else if let listed = episode.runtime(near: total / 60), listed > 0, abs(total / 60 - Double(listed)) <= Double(listed) * 0.05 {
                for file in pointing { splitParts[file.id] = ("", episode) }
            }
        }

        // Files of one disc belong together in time: where other files are sure of an episode (credits or frames),
        // a special that aired years away from those is unlikely for a file nothing singles out.
        var anchors: [(file: String, day: Int)] = []
        for file in ordered {
            guard let evidence = images[file.id], evidence.strength >= 0.5 else { continue }
            for episode in candidates where (evidence.similarity[episode.id] ?? 0) >= 0.99 {
                if let day = episode.aired.flatMap({ TMDBSeries.day($0) }) { anchors.append((file.id, day)) }
            }
        }

        // Score every file against every candidate.
        var scores: [[Double]] = []
        var parts: [[(order: Double, runtime: Double, image: Double?)]] = []
        for file in ordered {
            var row: [Double] = []
            var partRow: [(order: Double, runtime: Double, image: Double?)] = []
            let evidence = images[file.id]
            // Credits or frames that clearly single out one episode outweigh the disc order.
            let decisive = (evidence?.strength ?? 0) >= 0.5 && (evidence?.similarity.values.contains { $0 >= 0.75 } ?? false)
            // The regular episode of the season whose length fits and that credits or frames point to most: a special
            // that they point to less does not get its free disc position over it (see below).
            let position = Double((expected[file.id] ?? 0) + offset)
            let fitsAndPointedTo = seasonEpisodes.enumerated().filter { runtimeScore(file: file, episode: $0.element) >= 1 }
                .compactMap { entry -> (order: Double, similarity: Double)? in
                    guard let value = evidence?.similarity[entry.element.id] else { return nil }
                    return (exp(-abs(Double(entry.offset) - position) / 1.5), value)
                }.max { $0.similarity < $1.similarity }
            for (index, episode) in candidates.enumerated() {
                let orderScore: Double
                if specialsDisc {
                    orderScore = 0.5 // specials have no disc order to go by
                } else if index < seasonEpisodes.count {
                    let position = Double((expected[file.id] ?? 0) + offset)
                    orderScore = exp(-abs(Double(index) - position) / 1.5)
                } else {
                    // A special can sit anywhere on a disc. One that fits the file's length clearly is a real
                    // alternative to a regular episode whose length is off (a Christmas special in a season box).
                    // But no better than the disc position of a regular episode that fits the length as well and that credits
                    // or frames point to more than to this special: then the evidence decides, not a special's free position.
                    var special = runtimeScore(file: file, episode: episode) >= 1 ? 0.5 : 0.2
                    if special == 0.5, let regular = fitsAndPointedTo, regular.similarity >= 0.3,
                       regular.similarity >= (evidence?.similarity[episode.id] ?? 0) + 0.1 {
                        special = min(special, regular.order)
                    }
                    orderScore = special
                }
                var runtime = runtimeScore(file: file, episode: episode)
                // An episode without credits data can't be confirmed; next to clear evidence for others it is unlikely.
                let image = evidence?.similarity[episode.id]
                    ?? ((evidence?.strength ?? 0) >= 0.5 ? 0.2 : nil)
                // Listed runtimes are often off (TheTVDB especially, for specials). Credits or frames that
                // clearly point to one episode outweigh a length mismatch.
                if let image, image >= 0.99, (evidence?.strength ?? 0) >= 0.5, let listed = episode.runtime(near: file.duration / 60), listed > 0,
                   file.duration / 60 / Double(listed) > 0.6, file.duration / 60 / Double(listed) < 1.6 {
                    runtime = max(runtime, 0.6)
                }
                var total = combine(order: orderScore, runtime: runtime, image: image, strength: evidence?.strength ?? 0, decisive: decisive)
                // A file far off the listed length (a making-of with the credits of the episode it belongs to) must not
                // take the episode from a file whose length fits.
                if runtime == 0, let listed = episode.runtime(near: file.duration / 60), listed > 0, file.duration > 0,
                   abs(file.duration / 60 - Double(listed)) > lengthMisfit(Double(listed)) {
                    total *= lengthFarOff(minutes: file.duration / 60, episode: episode) ? 0.4 : 0.7
                }
                if episode.season == 0, let day = episode.aired.flatMap({ TMDBSeries.day($0) }),
                   !((evidence?.strength ?? 0) >= 0.5 && (evidence?.similarity[episode.id] ?? 0) >= 0.99),
                   let nearest = anchors.filter({ $0.file != file.id }).map({ abs($0.day - day) }).min() {
                    total *= 0.6 + 0.4 * exp(-Double(nearest) / 365 / 1.5)
                }
                row.append(total)
                partRow.append((orderScore, runtime, image))
            }
            scores.append(row)
            parts.append(partRow)
        }

        // An episode that credits or frames clearly give to one file is no place for a file without such evidence:
        // otherwise the disc order of an unclear file can push the clear one off its episode.
        let candidateIDs = Set(candidates.map(\.id))
        var claimed = Set<Int>()
        for file in ordered {
            guard let evidence = images[file.id], evidence.strength >= 0.5 else { continue }
            for (id, value) in evidence.similarity where value >= 0.99 && candidateIDs.contains(id) { claimed.insert(id) }
        }
        for (fileIndex, _) in ordered.enumerated() {
            for (index, episode) in candidates.enumerated() where claimed.contains(episode.id) {
                if (parts[fileIndex][index].image ?? 0) < 0.5 { scores[fileIndex][index] *= 0.6 }
            }
        }

        // Files matched in an earlier run keep their episode; it is taken for the others.
        for (fileIndex, file) in ordered.enumerated() {
            guard let episodeID = pinned[file.id] else { continue }
            var row = [Double](repeating: 0, count: candidates.count)
            if let index = candidates.firstIndex(where: { $0.id == episodeID }) { row[index] = 5 }
            scores[fileIndex] = row
        }
        var assignment = Hungarian.maximize(scores)
        // Files of one disc that credits or frames tie on the same episodes (a two-parter) are in disc order:
        // the lower title index gets the lower episode number. Length alone can swap the parts.
        var tiedGroups: [String: [Int]] = [:]
        for (fileIndex, file) in ordered.enumerated() {
            guard let evidence = images[file.id], evidence.strength >= 0.5, assignment[fileIndex] != nil else { continue }
            let top = evidence.tied.count >= 2
                ? evidence.tied.filter { candidateIDs.contains($0) }.sorted()
                : evidence.similarity.filter { $0.value >= 0.99 && candidateIDs.contains($0.key) }.keys.sorted()
            guard top.count >= 2 else { continue }
            tiedGroups["\(file.disc ?? 1):\(top)", default: []].append(fileIndex)
        }
        // Frames may have told the tied parts apart (similarities differ clearly). Then the assignment follows the
        // frames, and agreeing with the disc order makes it trustworthy; a contradiction does not.
        var agreeing = Set<Int>(), conflicting = Set<Int>()
        for members in tiedGroups.values where members.count >= 2 {
            let settled = members.allSatisfy { index in
                guard let evidence = images[ordered[index].id], evidence.tied.count >= 2 else { return false }
                let values = evidence.tied.compactMap { evidence.similarity[$0] }
                return (values.max() ?? 0) - (values.min() ?? 0) >= 0.3
            }
            let slots = members.compactMap { assignment[$0] }
            if settled {
                let ascending = slots == slots.sorted { (candidates[$0].season, candidates[$0].number) < (candidates[$1].season, candidates[$1].number) }
                for member in members { if ascending { agreeing.insert(member) } else { conflicting.insert(member) } }
            } else {
                let sortedSlots = slots.sorted { (candidates[$0].season, candidates[$0].number) < (candidates[$1].season, candidates[$1].number) }
                // ordered is sorted by disc and title index already.
                for (member, slot) in zip(members.sorted(), sortedSlots) { assignment[member] = slot }
            }
        }
        // A file left over after every episode it fits is taken must not end up on some short special of the list.
        var leftOver = Set<Int>()
        for (fileIndex, file) in ordered.enumerated() where !specialsDisc && pinned[file.id] == nil && !userEpisodes.contains(file.id) {
            guard let index = assignment[fileIndex], candidates[index].season == 0,
                  lengthFarOff(minutes: file.duration / 60, episode: candidates[index]),
                  (parts[fileIndex][index].image ?? 0) < 0.99,
                  seasonEpisodes.contains(where: { runtimeScore(file: file, episode: $0) >= 1 }) else { continue }
            assignment[fileIndex] = nil
            leftOver.insert(fileIndex)
        }
        let takenElsewhere = Set(assignment.compactMap { $0 })
        for (fileIndex, file) in ordered.enumerated() {
            if let part = splitParts[file.id] {
                // Only a guess: the part keeps the episode it points to and is flagged for review.
                result[file.id] = EpisodeAssignment(
                    episode: part.episode, confidence: 0.3,
                    notes: ["Possible duplicate (split part of \"\(part.episode.name ?? "")\"): the parts add up to the length of "
                            + (part.of.isEmpty ? "the episode" : URL(fileURLWithPath: part.of).lastPathComponent)
                            + ". Check it; right-click → Duplicate if it is one."],
                    splitOf: part.of)
                continue
            }
            if leftOver.contains(fileIndex) {
                var note = "No episode left that it fits: a second copy or cut, or another file holds the wrong episode. Pick it by hand."
                if let top = topEpisode(images, file.id), let index = candidates.firstIndex(where: { $0.id == top }),
                   let holder = assignment.firstIndex(of: index) {
                    note = "Credits or frames point to \(candidates[index].code), which "
                        + "\(URL(fileURLWithPath: ordered[holder].id).lastPathComponent) has. " + note
                }
                result[file.id] = EpisodeAssignment(episode: nil, confidence: 0, notes: [note])
                continue
            }
            guard let episodeIndex = assignment[fileIndex] else {
                result[file.id] = EpisodeAssignment(
                    episode: nil, confidence: 0,
                    notes: ["More files than episodes in season \(season): probably an extra or a duplicate"],
                    likelyExtra: true)
                continue
            }
            let episode = candidates[episodeIndex]
            let score = scores[fileIndex][episodeIndex]
            // An episode that another file of this batch is assigned to is no rival for this one.
            let runnerUp = scores[fileIndex].enumerated()
                .filter { $0.offset != episodeIndex && !takenElsewhere.contains($0.offset) }.map(\.element).max() ?? 0
            let part = parts[fileIndex][episodeIndex]

            var confidence = min(1, score)
            // The score is low when the folder holds only part of a disc (the disc order is then off),
            // but a clear lead over every other episode still makes the match trustworthy.
            let lead = score - runnerUp
            if lead >= 0.12 { confidence = max(confidence, min(0.85, 0.58 + lead)) }
            // Ties count even when the rival is claimed by another file: the claim itself may be wrong.
            let rivalAny = scores[fileIndex].enumerated().filter { $0.offset != episodeIndex }.map(\.element).max() ?? 0
            var notes = ["Disc \(file.disc.map(String.init) ?? "?"), title \(file.titleIndex.map(String.init) ?? "?") → \(episode.code)"]
            if let lost = demoted[file.id], lost.episode != episode.id,
               let topEpisode = candidates.first(where: { $0.id == lost.episode }) {
                confidence = min(confidence, 0.6)
                let holder = ordered.first { $0.id == lost.holder }?.titleIndex.map { "title \($0)" } ?? "another file"
                notes.append("Frames matched \(topEpisode.code), which \(holder) has with stronger evidence; this pick follows the disc order")
            }
            // The pick is the best fit for the whole disc, not for this file alone: say who holds a better-ranked episode.
            if let best = scores[fileIndex].enumerated().max(by: { $0.element < $1.element }), best.offset != episodeIndex,
               best.element > score {
                let holder = assignment.enumerated().first { $0.element == best.offset }.map { ordered[$0.offset] }
                notes.append("Ranks \(candidates[best.offset].code) higher, but "
                             + (holder.map { "\($0.titleIndex.map { "title \($0)" } ?? $0.id) of this batch has it" }
                                ?? "a later step moved this file away from it"))
            }
            if score - runnerUp < 0.1 {
                confidence = min(confidence, 0.6)
                notes.append("Another episode fits almost as well")
            }
            if score - rivalAny < 0.03 {
                confidence = min(confidence, 0.5)
                notes.append("Tie with another episode")
            }
            if let own = images[file.id], own.strength < 0.3 {
                confidence = min(confidence, 0.55)
                notes.append("Credits and frames don't single out an episode; this rests on disc order and length")
            }
            if let image = part.image, image < 0.5, (images[file.id]?.strength ?? 0) >= 0.3 {
                let better = parts[fileIndex].contains { ($0.image ?? 0) >= 0.99 }
                if better {
                    confidence = min(confidence, 0.5)
                    notes.append("Credits or frames point to a different episode than the disc order does")
                }
            }
            // Moderately clear frames that prefer another episode than the one picked by disc order.
            if let image = part.image, let own = images[file.id], own.strength >= 0.3,
               parts[fileIndex].contains(where: { ($0.image ?? 0) > image + 0.15 }) {
                confidence = min(confidence, 0.5)
                notes.append("Frames and credits prefer another episode")
            }
            if images[file.id] == nil, !images.isEmpty, !specialsDisc {
                confidence = min(confidence, 0.6)
                notes.append("No credits or frames matched; this rests on disc order and length")
            }
            if let image = part.image, let strength = images[file.id]?.strength {
                if image >= 0.99 && strength >= 0.3 {
                    notes.append("Credits or frames point to this episode")
                } else if image < 0.5, strength >= 0.3 {
                    notes.append("Credits and frames point to another episode")
                }
            } else {
                if guessed.contains(file.id), !specialsDisc {
                    confidence = min(confidence, 0.5)
                    notes.append("Earlier discs are missing, so the position is a guess")
                }
            }
            let pointsHere = (part.image ?? 0) >= 0.99 && (images[file.id]?.strength ?? 0) >= 0.5
            if part.runtime < 1, part.runtime > 0, !pointsHere, let runtime = episode.runtime(near: file.duration / 60) {
                confidence = min(confidence, 0.6)
                notes.append("Length \(Int((file.duration / 60).rounded())) min, listed runtime \(runtime) min")
            }
            if part.runtime == 0, let runtime = episode.runtime(near: file.duration / 60) {
                confidence = min(confidence, 0.4)
                notes.append("Length \(Int((file.duration / 60).rounded())) min, listed runtime \(runtime) min")
            }
            // Frames must clearly prefer this episode over the others, not just slightly.
            if let image = part.image, (images[file.id]?.strength ?? 0) >= 0.5 {
                let others = parts[fileIndex].enumerated().filter { $0.offset != episodeIndex }.compactMap(\.element.image).max() ?? 0
                if image - others < 0.2 {
                    confidence = min(confidence, 0.6)
                    notes.append("Credits and frames don't clearly separate this episode from others")
                }
            }
            // Two files that both point to the same episode can't both be right.
            // A rival whose length is clearly off for the episode (a making-of) is no rival.
            let contested = parts.enumerated().contains { index, row in
                index != fileIndex && (row[episodeIndex].image ?? 0) >= 0.99 && row[episodeIndex].runtime > 0
                    && (images[ordered[index].id]?.strength ?? 0) >= 0.5
            }
            if contested, pointsHere {
                confidence = min(confidence, 0.5)
                notes.append("Another file points to this episode as well")
            }
            // Clear evidence for an episode that is not on offer here (another season): the season or numbering is off.
            if let own = images[file.id], own.strength >= 0.5, own.similarity.contains(where: { $0.value >= 0.99 && !candidateIDs.contains($0.key) }),
               (part.image ?? 0) < 0.99 {
                confidence = min(confidence, 0.5)
                notes.append("Credits or frames point to an episode of another season")
            }
            if episode.season == 0 { notes.append("Special") }
            if agreeing.contains(fileIndex) {
                confidence = max(confidence, 0.85)
                notes.append("Frames tell the parts apart, and they agree with the disc order")
            } else if conflicting.contains(fileIndex) {
                confidence = min(confidence, 0.55)
                notes.append("Frames put the parts in the opposite order of the disc: check which part is which")
            }

            // A special that TheTVDB places in this season, whose length fits, with only rivals whose length does not
            // fit: weak credits or frames and the disc order of the rivals don't make it doubtful.
            if episode.season == 0, season != 0, episode.isPlaced(inSeason: season), part.runtime >= 1,
               (images[file.id]?.strength ?? 0) < 0.3 || (part.image ?? 0) >= 0.99 {
                let rivals = scores[fileIndex].enumerated().filter { $0.offset != episodeIndex && $0.element >= score - 0.15 }
                if rivals.allSatisfy({ parts[fileIndex][$0.offset].runtime < 1 }) {
                    confidence = max(confidence, 0.7)
                    notes.append("Special placed in this season by TheTVDB; its length fits")
                }
            }
            // Credits can't make up for a length that is clearly off: the match is only a suggestion then.
            if let runtime = episode.runtime(near: file.duration / 60), runtime > 0, file.duration > 0 {
                let minutes = file.duration / 60
                let diff = abs(minutes - Double(runtime))
                if diff > lengthMisfit(Double(runtime)) {
                    confidence = min(confidence, 0.5)
                    if !notes.contains(where: { $0.hasPrefix("Length ") }) {
                        notes.append("Length differs by \(Int(diff.rounded())) min (file \(Int(minutes.rounded())) min, listed \(runtime) min)")
                    }
                }
            }
            // A file that fits no episode is probably an extra that was ripped by mistake.
            let own = images[file.id]
            let supported = (part.image ?? 0) >= 0.99 && (own?.strength ?? 0) >= 0.3
            let lengthOff = part.runtime == 0 && episode.runtime(near: file.duration / 60) != nil
            let othersHaveEvidence = images.keys.filter { $0 != file.id }.count >= 2
            let unconfirmed = own == nil && othersHaveEvidence && part.runtime < 1
            var likelyExtra = false
            // A file the user declared an episode is never called an extra.
            // A length far off the episode's is an extra even when credits point to the episode (a making-of).
            var farOff = lengthFarOff(minutes: file.duration / 60, episode: episode)
            // Credits that clearly belong to an episode this file is far too short or long for, while another file of the
            // folder has the right length for it: a making-of or trailer of that episode, whatever else fits its length.
            var makingOf = false
            var pointedTo: EpisodeInfo?
            if let own, own.strength >= 0.5,
               let top = own.similarity.filter({ $0.value >= 0.8 }).max(by: { $0.value < $1.value }),
               let target = candidates.first(where: { $0.id == top.key }),
               lengthFarOff(minutes: file.duration / 60, episode: target),
               files.contains(where: { $0.id != file.id && runtimeScore(file: $0, episode: target) >= 1 }) {
                farOff = true
                makingOf = true
                pointedTo = target
            }
            if (farOff || (!supported && (lengthOff || unconfirmed))) && !userEpisodes.contains(file.id) {
                likelyExtra = true
                confidence = min(confidence, 0.3)
                notes.append("Looks like an extra: "
                             + (makingOf ? "its credits belong to an episode it is far too short for"
                                : farOff ? "its length is far off the episode's" : lengthOff ? "its length fits no episode"
                                : "no credits or frames match an episode")
                             + ". Right-click → Ignore if it is one.")
            }
            // Among many specials nothing singles this file out: no guess instead of a random special.
            let fittingCount = candidates.indices.filter { parts[fileIndex][$0].runtime >= 1 }.count
            if specialsDisc, candidates.count >= 6, !likelyExtra, (part.image ?? 0) < 0.35 || (own?.strength ?? 0) < 0.5, fittingCount >= 3,
               !userEpisodes.contains(file.id) {
                result[file.id] = EpisodeAssignment(
                    episode: nil, confidence: 0,
                    notes: ["No special stands out among \(fittingCount) of about this length: check it by hand"])
                continue
            }
            if likelyExtra {
                // One clear statement instead of the scoring notes of an episode the file is not.
                let minutes = Int((file.duration / 60).rounded())
                var text = "Looks like an extra (\(minutes) min): "
                if let target = pointedTo, let name = target.name {
                    let listed = target.runtime(near: file.duration / 60).map { ", \($0) min" } ?? ""
                    text += "its credits or frames belong to \"\(name)\" (\(target.code)\(listed)), which this file is far too short for"
                } else if farOff, let listed = episode.runtime(near: file.duration / 60) {
                    text += "its length is far off the \(listed) min of the closest episode"
                } else {
                    text += lengthOff ? "its length fits no episode" : "no credits or frames match an episode"
                }
                result[file.id] = EpisodeAssignment(
                    episode: episode, confidence: min(confidence, 0.3),
                    notes: [text + ". Pick an episode by hand if it is one."], likelyExtra: true)
                continue
            }
            let ranking = scores[fileIndex].enumerated().sorted { $0.element > $1.element }.prefix(4).map { offset, total in
                let p = parts[fileIndex][offset]
                return String(format: "%@ %.2f (order %.2f, length %.2f, evidence %@)%@", candidates[offset].code, total,
                              p.order, p.runtime, p.image.map { String(format: "%.2f", $0) } ?? "-",
                              offset == episodeIndex ? " <- chosen" : "")
            }
            result[file.id] = EpisodeAssignment(episode: episode, confidence: confidence, notes: notes,
                                                likelyExtra: likelyExtra, ranking: ranking)
        }
        return result
    }

    /// Weights: images count only as much as they clearly point to one episode.
    static func combine(order: Double, runtime: Double, image: Double?, strength: Double, decisive: Bool = false) -> Double {
        guard let image else { return order * 0.6 + runtime * 0.4 }
        let imageWeight = decisive ? 0.8 : 0.6 * strength
        let rest = 1 - imageWeight
        return image * imageWeight + order * rest * 0.6 + runtime * rest * 0.4
    }

    /// A file under 60 % or over 150 % of the closest listed runtime is not that episode, whatever the credits say
    /// (a making-of, a trailer, a double episode's other half).
    static func lengthFarOff(minutes: Double, episode: EpisodeInfo) -> Bool {
        guard minutes > 0, let listed = episode.runtime(near: minutes), listed > 0 else { return false }
        let ratio = minutes / Double(listed)
        return ratio < 0.6 || ratio > 1.5
    }

    /// True when the file's length is far off every candidate: it is an extra, so no frames or credits need reading.
    public static func clearlyOffLength(duration: TimeInterval, candidates: [EpisodeInfo]) -> Bool {
        guard duration > 0, !candidates.isEmpty else { return false }
        return candidates.allSatisfy { lengthFarOff(minutes: duration / 60, episode: $0) }
    }

    static func runtimeScore(file: EpisodeFile, episode: EpisodeInfo) -> Double {
        guard let runtime = episode.runtime(near: file.duration / 60), file.duration > 0 else { return 0.6 }
        let diff = abs(file.duration / 60 - Double(runtime))
        if diff <= runtimeTolerance { return 1 }
        if diff <= runtimeTolerance * 2 { return 0.3 }
        return 0
    }

    /// A long file of a disc and a run of consecutive shorter files of the same disc whose lengths add up to it
    /// (within 5 %, two to five parts). Only when exactly one such run exists for the file.
    static func splitVersions(_ files: [EpisodeFile], season: Int, userEpisodes: Set<String>,
                              pinned: [String: Int]) -> [(whole: EpisodeFile, parts: [EpisodeFile])] {
        guard season != 0 else { return [] }
        func free(_ file: EpisodeFile) -> Bool { file.duration > 0 && !userEpisodes.contains(file.id) && pinned[file.id] == nil }
        var used = Set<String>()
        var found: [(whole: EpisodeFile, parts: [EpisodeFile])] = []
        for whole in files.sorted(by: { $0.duration > $1.duration }) where free(whole) && !used.contains(whole.id) {
            let pool = files.filter {
                $0.id != whole.id && $0.disc == whole.disc && free($0) && !used.contains($0.id) && $0.duration < whole.duration * 0.75
            }.sorted { order($0) < order($1) }
            guard pool.count >= 2 else { continue }
            var runs: [[EpisodeFile]] = []
            for size in 2...min(5, pool.count) {
                for start in 0...(pool.count - size) {
                    let run = Array(pool[start..<start + size])
                    if abs(run.reduce(0) { $0 + $1.duration } - whole.duration) <= whole.duration * 0.05 { runs.append(run) }
                }
            }
            guard runs.count == 1 else { continue }
            found.append((whole, runs[0]))
            used.insert(whole.id)
            runs[0].forEach { used.insert($0.id) }
        }
        return found
    }

    static func order(_ file: EpisodeFile) -> (Int, Int, String) {
        (file.disc ?? 1, file.titleIndex ?? 0, file.id)
    }

    /// Where each file would sit if discs held the episodes in order. Also returns files whose
    /// position is a guess because earlier discs are not in the folder.
    static func expectedPositions(files: [EpisodeFile], season: Int = 0,
                                  episodes: [EpisodeInfo] = []) -> ([String: Int], Set<String>) {
        // Titles with an unusual length (a special, a double episode) don't take a regular slot.
        let lengths = files.map(\.duration).sorted()
        let median = lengths.isEmpty ? 0 : lengths[lengths.count / 2]
        // A title that fits an episode of the list (a 97 min pilot that is one episode in the DVD order) takes its slot.
        let listed = season == 0 ? [] : episodes.filter { $0.season == season }
        func isOutlier(_ file: EpisodeFile) -> Bool {
            guard median > 0, files.count >= 3, file.duration > median * 1.4 || file.duration < median * 0.6 else { return false }
            return !listed.contains { runtimeScore(file: file, episode: $0) >= 1 }
        }
        let byDisc = Dictionary(grouping: files) { $0.disc ?? 1 }
        let discs = byDisc.keys.sorted()
        let regular = files.filter { !isOutlier($0) }.count
        let filesPerDisc = Double(regular) / Double(max(discs.count, 1))
        var positions: [String: Int] = [:]
        var guessed = Set<String>()
        var next = 0
        var previous: Int?
        var guessing = false
        let inLibrary = files.map(\.precedingEpisodes).max() ?? 0
        for disc in discs {
            let missing = disc - ((previous ?? 0) + 1)
            if missing > 0 {
                if previous == nil, inLibrary > 0 {
                    // The earlier discs are in the library: this disc starts after the episodes found there.
                    next += inLibrary
                } else {
                    next += Int((Double(missing) * filesPerDisc).rounded())
                    guessing = true
                }
            }
            for file in byDisc[disc]!.sorted(by: { order($0) < order($1) }) {
                positions[file.id] = next
                if guessing { guessed.insert(file.id) }
                if !isOutlier(file) { next += 1 }
            }
            previous = disc
        }
        return (positions, guessed)
    }

    /// Season episodes plus nearby specials: everything a file of this season could be.
    /// On a specials disc (season 0) these are the specials with a plausible length for one of the files;
    /// shorts like Tardisodes and minisodes are left out.
    public static func candidates(season: Int, episodes: [EpisodeInfo], durations: [TimeInterval] = []) -> [EpisodeInfo] {
        if season == 0 {
            let lengths = durations.filter { $0 > 0 }.map { $0 / 60 }
            return episodes.filter { episode in
                guard episode.season == 0 else { return false }
                guard let runtime = episode.runtime, runtime >= 20 else { return episode.runtime == nil && lengths.isEmpty }
                return lengths.isEmpty || lengths.contains { abs($0 - Double(runtime)) <= specialLengthWindow }
            }
        }
        let seasonEpisodes = episodes.filter { $0.season == season }
        var specials = nearbySpecials(episodes: episodes, season: seasonEpisodes)
        // A file that fits no episode of the season by length may be a special from any time (a Christmas
        // special of the year before, in the box of the next season): the specials of that length compete too.
        let known = Set(specials.map(\.id))
        let runtimes = seasonEpisodes.flatMap { [$0.runtime, $0.altRuntime] }.compactMap { $0 }.filter { $0 > 0 }
        if !runtimes.isEmpty {
            for duration in durations where duration > 0 {
                let minutes = duration / 60
                guard !runtimes.contains(where: { abs(Double($0) - minutes) <= lengthMisfit(Double($0)) }) else { continue }
                for episode in episodes where episode.season == 0 && !known.contains(episode.id)
                    && !specials.contains(where: { $0.id == episode.id }) {
                    guard let runtime = episode.runtime(near: minutes), runtime >= 20,
                          abs(Double(runtime) - minutes) <= max(3, minutes * 0.1) else { continue }
                    specials.append(episode)
                }
            }
        }
        return seasonEpisodes + specials
    }

    /// The season of files whose disc name gives none, when their length rules out season 1: the only other
    /// season that has an episode of fitting length for every file (a feature-length miniseries that closes a
    /// series of 50-minute episodes). Nil keeps season 1: a file fits it, could be two of its episodes in one,
    /// or several seasons (or none) fit.
    public static func inferredSeason(episodes: [EpisodeInfo], durations: [TimeInterval]) -> Int? {
        let lengths = durations.map { $0 / 60 }
        guard !lengths.isEmpty, lengths.allSatisfy({ $0 > 0 }) else { return nil }
        func fits(_ minutes: Double, _ episode: EpisodeInfo) -> Bool {
            guard let runtime = episode.runtime(near: minutes) else { return false }
            return abs(Double(runtime) - minutes) <= lengthMisfit(Double(runtime))
        }
        let first = episodes.filter { $0.season == 1 }.sorted { $0.number < $1.number }
        let firstCandidates = candidates(season: 1, episodes: episodes, durations: durations)
        guard first.contains(where: { $0.runtime != nil }),
              !lengths.contains(where: { minutes in firstCandidates.contains { fits(minutes, $0) } }) else { return nil }
        // Two consecutive episodes joined into one title add up closely.
        let pairs = zip(first, first.dropFirst()).compactMap { pair -> Double? in
            guard let one = pair.0.runtime, let two = pair.1.runtime else { return nil }
            return Double(one + two)
        }
        guard !lengths.contains(where: { minutes in pairs.contains { abs($0 - minutes) <= $0 * 0.05 } }) else { return nil }
        let fitting = Dictionary(grouping: episodes.filter { $0.season > 1 }, by: \.season).filter { _, season in
            season.filter { episode in lengths.contains { fits($0, episode) } }.count >= lengths.count
                && lengths.allSatisfy { minutes in season.contains { fits(minutes, $0) } }
        }
        return fitting.count == 1 ? fitting.keys.first : nil
    }

    /// Minutes a file may differ from a listed runtime before the length counts as not fitting.
    static func lengthMisfit(_ listed: Double) -> Double { max(5, listed * 0.15) }

    /// Minutes a file may differ from a special's runtime to be considered for it (listed runtimes of specials are unreliable).
    public static let specialLengthWindow: Double = 15

    /// Specials (season 0) that belong to the season. TheTVDB says where it places each special ("airs before
    /// season 7, episode 1", "airs after season 10"); specials without that are taken by air date: shortly
    /// before, during or after the season.
    static func nearbySpecials(episodes: [EpisodeInfo], season: [EpisodeInfo]) -> [EpisodeInfo] {
        guard let number = season.first?.season else { return [] }
        let dates = season.compactMap { day($0.aired) }
        let range = dates.min().flatMap { first in dates.max().map { (first - specialWindowDays, $0 + specialWindowDays) } }
        return episodes.filter { episode in
            guard episode.season == 0 else { return false }
            if episode.airsBeforeSeason != nil || episode.airsAfterSeason != nil {
                if episode.airsBeforeSeason == number || episode.airsAfterSeason == number { return true }
                // Before the first episode of the next season: the end of this one.
                return episode.airsBeforeSeason == number + 1 && (episode.airsBeforeEpisode ?? 1) <= 1
            }
            guard let aired = day(episode.aired), let range else { return false }
            return aired >= range.0 && aired <= range.1
        }
    }

    /// Days since 1970 for "yyyy-mm-dd".
    static func day(_ text: String?) -> Double? {
        guard let text, text.count >= 10 else { return nil }
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var components = DateComponents()
        components.year = parts[0]
        components.month = parts[1]
        components.day = parts[2]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: components).map { $0.timeIntervalSince1970 / 86_400 }
    }
}

/// Hungarian algorithm for the best one-to-one assignment of rows (files) to columns (episodes).
enum Hungarian {
    /// Returns, per row, the assigned column (nil when there are more rows than columns).
    static func maximize(_ scores: [[Double]]) -> [Int?] {
        let rows = scores.count
        guard rows > 0, let columns = scores.first?.count, columns > 0 else {
            return Array(repeating: nil, count: rows)
        }
        let size = max(rows, columns)
        let top = scores.flatMap { $0 }.max() ?? 0
        // Square cost matrix; padding cells cost the most, so they are used only when needed.
        var cost = Array(repeating: Array(repeating: top + 1, count: size + 1), count: size + 1)
        for row in 0..<rows {
            for column in 0..<columns {
                cost[row + 1][column + 1] = top - scores[row][column]
            }
        }

        var u = Array(repeating: 0.0, count: size + 1)
        var v = Array(repeating: 0.0, count: size + 1)
        var match = Array(repeating: 0, count: size + 1) // column -> row
        var way = Array(repeating: 0, count: size + 1)
        for row in 1...size {
            match[0] = row
            var column0 = 0
            var minimum = Array(repeating: Double.infinity, count: size + 1)
            var used = Array(repeating: false, count: size + 1)
            repeat {
                used[column0] = true
                let row0 = match[column0]
                var delta = Double.infinity
                var column1 = 0
                for column in 1...size where !used[column] {
                    let current = cost[row0][column] - u[row0] - v[column]
                    if current < minimum[column] {
                        minimum[column] = current
                        way[column] = column0
                    }
                    if minimum[column] < delta {
                        delta = minimum[column]
                        column1 = column
                    }
                }
                for column in 0...size {
                    if used[column] {
                        u[match[column]] += delta
                        v[column] -= delta
                    } else {
                        minimum[column] -= delta
                    }
                }
                column0 = column1
            } while match[column0] != 0
            repeat {
                let column1 = way[column0]
                match[column0] = match[column1]
                column0 = column1
            } while column0 != 0
        }

        var result = Array<Int?>(repeating: nil, count: rows)
        for column in 1...size {
            let row = match[column] - 1
            if row >= 0, row < rows, column - 1 < columns {
                result[row] = column - 1
            }
        }
        return result
    }
}
