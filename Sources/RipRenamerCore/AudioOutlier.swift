import Foundation

/// Finds files whose audio clearly differs from the rest of a batch, e.g. an English stereo bonus feature
/// among the German 5.1 episodes of a box set. Such a file is most likely an extra, not an episode.
public enum AudioOutlier {
    /// File ID → reason, for files that lack a language most of the others have and have fewer channels.
    /// With four or more files a language counts as the batch's when 75 % of the others have it. With two or three
    /// files the difference must be clear-cut: the others all have the language and more channels.
    public static func find(_ tracks: [String: [AudioTrack]]) -> [String: String] {
        guard tracks.count >= 2 else { return [:] }
        func languages(_ list: [AudioTrack]) -> Set<String> {
            Set(list.compactMap { $0.language?.lowercased() }.filter { $0 != "und" && !$0.isEmpty })
        }
        func channels(_ list: [AudioTrack]) -> Int { list.map(\.channels).max() ?? 0 }
        var result: [String: String] = [:]
        for (id, list) in tracks {
            let others = tracks.filter { $0.key != id }.values
            // Languages that at least 75 % of the other files carry.
            var counts: [String: Int] = [:]
            for other in others { for language in languages(other) { counts[language, default: 0] += 1 } }
            let small = tracks.count < 4
            let majority = Set(counts.filter {
                small ? $0.value == others.count : Double($0.value) >= Double(others.count) * 0.75
            }.keys)
            guard !majority.isEmpty, !majority.isSubset(of: languages(list)) else { continue }
            let sortedChannels = others.map(channels).sorted()
            let typical = small ? sortedChannels[0] : sortedChannels[others.count / 2]
            guard channels(list) < typical else { continue }
            let missing = majority.subtracting(languages(list)).sorted().joined(separator: ", ")
            result[id] = "Audio differs from the rest of the batch (no \(missing) track, "
                + "\(channels(list)) channels instead of \(typical)): probably a bonus feature. Pick an episode by hand if it is one."
        }
        return result
    }
}
