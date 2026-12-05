import Foundation

/// One recording as the matcher sees it: the cleaned title, every credited
/// artist and the length. Ported from Liner's `sourceProfile`.
struct RecordingProfile {
    let title: String
    let meta: SearchText.SoundCloudMetadata
    let baseTitle: String
    let fullClean: String
    let versionTags: Set<String>
    let artists: [String]
    let primaryArtist: String
    let hasTwoParts: Bool
    let part0Clean: String
    let part1Clean: String
    let duration: Double

    init(title: String, artists: [String], duration: Double = 0) {
        let meta = SearchText.cleanSoundCloudMetadata(
            rawTitle: title,
            uploaderArtist: artists.first
        )
        var all = artists.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        if !meta.artist.isEmpty,
           !all.contains(where: { SearchText.artistsMatch($0, meta.artist) }) {
            all.append(meta.artist)
        }

        let parsed = SearchText.parseArtistAndTitle(title)
        let parts = SearchText.titleParts(SearchText.stripJunk(title))
        let twoParts = parts.count == 2 && parts[0].count >= 2 && !parts[1].isEmpty

        self.title = title
        self.meta = meta
        self.baseTitle = SearchText.cleanBaseTitle(
            parsed.title.isEmpty ? title : parsed.title
        )
        self.fullClean = SearchText.cleanBaseTitle(title)
        self.versionTags = meta.versionTags
        self.artists = all
        self.primaryArtist = all.first ?? ""
        self.hasTwoParts = twoParts
        self.part0Clean = twoParts ? SearchText.cleanBaseTitle(parts[0]) : ""
        self.part1Clean = twoParts ? SearchText.cleanBaseTitle(parts[1]) : ""
        self.duration = duration
    }
}

/// One catalogue row scored against a recording.
struct RankedCandidate {
    let track: CatalogTrack
    let score: Int
    let delta: Double?
    let isDisqualified: Bool
    let titleExact: Bool
    let bestTitleRatio: Int
    let artistExact: Bool
    let bestArtistRatio: Int
    let titleClean: String
    let primaryArtist: String
    let versionMatches: Bool
}

/// The outcome of matching an imported or recognised recording to the catalog.
enum TrackMatchDecision {
    case match(CatalogTrack, score: Int)
    case rejected(reason: String, best: RankedCandidate?)
}

/// Liner's recording matcher: title and artist similarity, version tags and
/// length, with the same acceptance thresholds. Used by link imports, Shazam
/// results, album recognition and the cross-catalog playback fallback.
enum TrackMatching {
    static let disqualifiedDelta: Double = 15

    static func artistNames(_ value: String) -> [String] {
        var names: [String] = []
        let folded = value.replacingOccurrences(
            of: #"\s+(?:feat\.?|ft\.?|with)\s+"#,
            with: ",",
            options: [.regularExpression, .caseInsensitive]
        )
        for part in folded.components(separatedBy: CharacterSet(charactersIn: ",&/")) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !names.contains(where: {
                $0.caseInsensitiveCompare(trimmed) == .orderedSame
            }) {
                names.append(trimmed)
            }
        }
        return names
    }

    private static func bestRatio(_ left: String, _ right: String) -> Int {
        max(
            SearchText.tokenSortRatio(left, right),
            SearchText.tokenSetRatio(left, right)
        )
    }

    private static func isNearSubstring(_ left: String, _ right: String) -> Bool {
        let minimum = min(left.count, right.count)
        let maximum = max(left.count, right.count)
        guard maximum > 0 else { return false }
        return minimum >= 4
            && Double(minimum) / Double(maximum) >= 0.7
            && (left.contains(right) || right.contains(left))
    }

    static func artistScore(
        profile: RecordingProfile,
        candidateArtists: [String]
    ) -> (exact: Bool, ratio: Int) {
        let primary = candidateArtists.first ?? ""
        let direct = SearchText.artistsMatch(profile.primaryArtist, primary)
            || (!profile.meta.artist.isEmpty && candidateArtists.contains {
                SearchText.artistsMatch(profile.meta.artist, $0)
            })
            || profile.artists.contains { source in
                candidateArtists.contains { SearchText.artistsMatch(source, $0) }
            }
        let inTitle = candidateArtists.contains { artist in
            let normalized = SearchText.normalizeTrackString(artist)
            guard normalized.count >= 3 else { return false }
            return profile.fullClean.contains(normalized)
                || SearchText.toPhoneticLatin(profile.title)
                    .contains(SearchText.toPhoneticLatin(artist))
        }
        if direct || inTitle { return (true, 100) }

        var ratio = 0
        for source in profile.artists {
            for candidate in candidateArtists {
                ratio = max(ratio, bestRatio(source, candidate))
                ratio = max(
                    ratio,
                    SearchText.tokenSortRatio(
                        SearchText.toPhoneticLatin(source),
                        SearchText.toPhoneticLatin(candidate)
                    )
                )
            }
        }
        return (ratio >= 85, ratio)
    }

    static func titleRatio(
        profile: RecordingProfile,
        candidateBaseTitle: String,
        candidateFullClean: String
    ) -> Int {
        var ratio = max(
            bestRatio(profile.baseTitle, candidateBaseTitle),
            max(
                bestRatio(profile.fullClean, candidateFullClean),
                max(
                    bestRatio(profile.baseTitle, candidateFullClean),
                    bestRatio(profile.fullClean, candidateBaseTitle)
                )
            )
        )
        if isNearSubstring(profile.baseTitle, candidateBaseTitle)
            || isNearSubstring(profile.fullClean, candidateFullClean) {
            ratio = max(ratio, 92)
        }
        let phonetic = bestRatio(
            SearchText.toPhoneticLatin(profile.baseTitle),
            SearchText.toPhoneticLatin(candidateBaseTitle)
        )
        return max(ratio, phonetic)
    }

    static func invertedMatch(
        profile: RecordingProfile,
        candidateBaseTitle: String,
        candidateArtists: [String]
    ) -> (title: Int, artist: Int)? {
        guard profile.hasTwoParts else { return nil }
        let title = bestRatio(profile.part0Clean, candidateBaseTitle)
        let artist = candidateArtists
            .map { bestRatio(profile.part1Clean, SearchText.cleanBaseTitle($0)) }
            .max() ?? 0
        return title >= 85 && artist >= 85 ? (title, artist) : nil
    }

    static func rank(
        profile: RecordingProfile,
        candidate: CatalogTrack
    ) -> RankedCandidate {
        let parsed = SearchText.parseArtistAndTitle(candidate.title)
        let baseTitle = SearchText.cleanBaseTitle(
            parsed.title.isEmpty ? candidate.title : parsed.title
        )
        let fullClean = SearchText.cleanBaseTitle(candidate.title)
        let versions = SearchText.compareVersionTags(
            source: profile.versionTags,
            candidate: SearchText.versionTags(candidate.title)
        )

        var candidateArtists = artistNames(candidate.artist)
        if let parsedArtist = parsed.artist,
           !candidateArtists.contains(where: {
               SearchText.artistsMatch($0, parsedArtist)
           }) {
            candidateArtists.append(parsedArtist)
        }
        let primaryArtist = candidateArtists.first ?? ""

        var title = titleRatio(
            profile: profile,
            candidateBaseTitle: baseTitle,
            candidateFullClean: fullClean
        )
        var artist = artistScore(profile: profile, candidateArtists: candidateArtists)

        if let inverted = invertedMatch(
            profile: profile,
            candidateBaseTitle: baseTitle,
            candidateArtists: candidateArtists
        ) {
            title = max(title, inverted.title)
            artist = (true, max(artist.ratio, inverted.artist))
        }

        let delta: Double? = {
            guard profile.duration > 0, candidate.duration > 0 else { return nil }
            return abs(profile.duration - candidate.duration)
        }()

        var raw = Int((45.0 * Double(title) / 100).rounded())
            + Int((30.0 * Double(artist.ratio) / 100).rounded())
        if let delta {
            if delta <= 3 { raw += 30 }
            else if delta <= 5 { raw += 22 }
            else if delta <= 8 { raw += 12 }
            else if delta <= 12 { raw += 2 }
            else if delta <= disqualifiedDelta { raw -= 20 }
            else { raw -= 100 }
        } else {
            raw += 10
        }
        raw += versions.bonus
        raw -= versions.penalty

        return RankedCandidate(
            track: candidate,
            score: max(0, min(100, raw)),
            delta: delta,
            isDisqualified: (delta ?? 0) > disqualifiedDelta,
            titleExact: title >= 90,
            bestTitleRatio: title,
            artistExact: artist.exact,
            bestArtistRatio: artist.ratio,
            titleClean: baseTitle,
            primaryArtist: primaryArtist,
            versionMatches: versions.matches
        )
    }

    static func isSameRecording(
        _ profile: RecordingProfile,
        _ candidate: CatalogTrack
    ) -> Bool {
        let ranked = rank(profile: profile, candidate: candidate)
        return isConfirmed(ranked)
    }

    private static func isConfirmed(_ ranked: RankedCandidate) -> Bool {
        guard !ranked.isDisqualified, ranked.versionMatches else { return false }
        if let delta = ranked.delta {
            if ranked.artistExact && ranked.bestTitleRatio >= 85 {
                return delta <= 10
            }
            return ranked.bestTitleRatio >= 92
                && ranked.titleClean.count >= 4
                && delta <= 2
        }
        return ranked.artistExact && ranked.bestTitleRatio >= 90
    }

    static func evaluate(
        profile: RecordingProfile,
        candidates: [CatalogTrack]
    ) -> TrackMatchDecision {
        let ranked = candidates
            .map { rank(profile: profile, candidate: $0) }
            .sorted { $0.score > $1.score }
        guard let best = ranked.first else {
            return .rejected(reason: "no_catalog_candidates", best: nil)
        }
        if best.isDisqualified {
            return .rejected(reason: "duration_mismatch", best: best)
        }
        if isAmbiguous(best: best, second: ranked.dropFirst().first) {
            return .rejected(reason: "ambiguous_match", best: best)
        }
        guard let accepted = acceptedScore(best) else {
            return .rejected(reason: "low_confidence_match", best: best)
        }
        return .match(best.track, score: accepted)
    }

    private static func isAmbiguous(
        best: RankedCandidate,
        second: RankedCandidate?
    ) -> Bool {
        guard let second, !second.isDisqualified, best.score - second.score < 10 else {
            return false
        }
        let duplicate = best.titleClean == second.titleClean
            && SearchText.artistsMatch(best.primaryArtist, second.primaryArtist)
            && (best.delta ?? .infinity) <= 3
                && (second.delta ?? .infinity) <= 3
        let clearWinner = best.score >= 75
            && best.versionMatches
            && best.artistExact
            && (best.delta ?? .infinity) <= 4
        return !duplicate && !clearWinner
            && (!best.titleExact || !best.versionMatches)
    }

    private static func acceptedScore(_ best: RankedCandidate) -> Int? {
        func within(_ limit: Double) -> Bool {
            (best.delta ?? 0) <= limit
        }
        if best.bestTitleRatio >= 85,
           best.artistExact,
           best.versionMatches,
           within(10) {
            return max(best.score, 95)
        }
        if best.bestTitleRatio >= 88,
           best.titleClean.count >= 4,
           best.delta != nil,
           within(3),
           best.versionMatches {
            return max(best.score, 88)
        }
        if best.artistExact,
           within(4),
           best.bestTitleRatio >= 70,
           best.versionMatches {
            return max(best.score, 85)
        }
        if best.score >= 75,
           best.bestTitleRatio >= 75,
           best.artistExact || best.bestArtistRatio >= 70,
           best.versionMatches,
           within(8) {
            return best.score
        }
        return nil
    }

    /// Searches both catalogs for the recording and accepts only a confident
    /// match, exactly like Liner's `findCatalogMatch`.
    static func findCatalogMatch(
        title: String,
        artist: String,
        duration: Double = 0
    ) async -> CatalogTrack? {
        let profile = RecordingProfile(
            title: [artist, title]
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: " "),
            artists: artist.isEmpty ? [] : [artist],
            duration: duration
        )
        let meta = SearchText.cleanSoundCloudMetadata(
            rawTitle: title,
            uploaderArtist: artist
        )
        var candidates: [CatalogTrack] = []

        func search(_ query: String) async -> [CatalogTrack] {
            guard let results = try? await CatalogClient.shared.search(query) else {
                return []
            }
            return results.tracks
        }

        candidates = await search(meta.searchQuery)
        var decision = evaluate(profile: profile, candidates: candidates)

        func attempt(_ query: String) async {
            let extra = await search(query)
            guard !extra.isEmpty else { return }
            var seen = Set(candidates.map(\.id))
            candidates.append(contentsOf: extra.filter { seen.insert($0.id).inserted })
            let next = evaluate(profile: profile, candidates: candidates)
            if case .match = next {
                decision = next
            } else if case .rejected(_, nil) = next {
                decision = next
            }
        }

        if case .match(let match, let score) = decision {
            if score < 75 { await attempt(meta.searchQuery) }
        } else {
            await attempt(meta.searchQuery)
            if meta.title.count > 3, meta.title != meta.searchQuery {
                await attempt(meta.title)
            }
        }
        if case .match(let match, _) = decision { return match }
        return nil
    }
}
