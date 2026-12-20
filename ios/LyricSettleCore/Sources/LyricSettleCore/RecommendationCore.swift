import Foundation

/// Pure port of Lilt's "For you" recommendation rules (`buildSeeds`,
/// `loadForYou`). The catalogue and UI live in the app; this file only scores
/// seeds and shapes the sections.
public enum RecommendationCore {
    public static let maxSeeds = 3
    public static let maxPerSection = 12
    public static let maxMixed = 18

    public struct Seed: Equatable {
        public var id: String
        public var title: String
        public var artist: String

        public init(id: String, title: String, artist: String) {
            self.id = id
            self.title = title
            self.artist = artist
        }
    }

    public struct Play: Equatable {
        public var seed: Seed
        public var count: Int
        public var last: Double

        public init(seed: Seed, count: Int, last: Double) {
            self.seed = seed
            self.count = count
            self.last = last
        }
    }

    /// Weights: saved +5, each playlist +3, each play +min(5, count), recent
    /// +1. Tracks merge by id, sort by weight then last play, and each artist
    /// gives at most one seed.
    public static func weightedSeeds(
        saved: [Seed],
        playlists: [[Seed]],
        plays: [Play],
        recent: [Seed]
    ) -> [Seed] {
        struct Entry {
            var seed: Seed
            var weight: Int
            var last: Double
            var order: Int
        }
        var scores: [String: Entry] = [:]
        var order = 0
        func add(_ seed: Seed, _ weight: Int, last: Double = 0) {
            if var entry = scores[seed.id] {
                entry.weight += weight
                entry.last = max(entry.last, last)
                entry.seed = seed
                scores[seed.id] = entry
            } else {
                scores[seed.id] = Entry(seed: seed, weight: weight, last: last, order: order)
                order += 1
            }
        }

        for seed in saved { add(seed, 5) }
        for playlist in playlists {
            for seed in playlist { add(seed, 3) }
        }
        for play in plays { add(play.seed, min(5, max(0, play.count)), last: play.last) }
        for seed in recent { add(seed, 1) }

        let ranked = scores.values.sorted { a, b in
            if a.weight != b.weight { return a.weight > b.weight }
            if a.last != b.last { return a.last > b.last }
            return a.order < b.order
        }

        var out: [Seed] = []
        var artists = Set<String>()
        for entry in ranked {
            let artist = entry.seed.artist
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if !artist.isEmpty && artist != "unknown artist" {
                if artists.contains(artist) { continue }
                artists.insert(artist)
            }
            out.append(entry.seed)
            if out.count >= maxSeeds { break }
        }
        return out
    }

    /// Keeps up to 12 fresh keys per seed group, in order, shared across groups.
    public static func freshKeys(groups: [[String]], known: Set<String>) -> [[String]] {
        var used = Set<String>()
        var out: [[String]] = []
        for group in groups {
            var fresh: [String] = []
            for key in group {
                if known.contains(key) || used.contains(key) { continue }
                used.insert(key)
                fresh.append(key)
                if fresh.count >= maxPerSection { break }
            }
            if !fresh.isEmpty { out.append(fresh) }
        }
        return out
    }

    /// "Made for you": round-robin across sections, index 0..11, max 18.
    public static func mix(sections: [[String]]) -> [String] {
        var mix: [String] = []
        var seen = Set<String>()
        for i in 0..<maxPerSection {
            var added = false
            for section in sections where i < section.count {
                let key = section[i]
                if seen.contains(key) { continue }
                seen.insert(key)
                mix.append(key)
                added = true
                if mix.count >= maxMixed { break }
            }
            if !added || mix.count >= maxMixed { break }
        }
        return mix
    }

    public static func sectionTitle(seed: Seed) -> String {
        let artist = seed.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if artist.isEmpty || artist.lowercased() == "unknown artist" {
            return "More like “\(seed.title)”"
        }
        return "More like \(artist)"
    }

    public static let emptyPicksMessage = "No new picks right now. Play more songs or save a few."
    public static let errorMessage = "Could not load picks right now."
}
