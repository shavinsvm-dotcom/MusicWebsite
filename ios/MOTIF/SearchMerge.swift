import Foundation

/// A catalogue row with the score it earned in a search.
struct ScoredCatalogTrack {
    let track: CatalogTrack
    var score: Double
}

/// Liner's search-quality rules: which rows are relevant, how a row is ranked
/// and how SoundCloud hits are folded into YouTube Music's result list.
enum CatalogSearchRanking {
    private static let rankDecay = 5.0
    private static let coverageWeight = 0.55
    private static let precisionWeight = 0.25
    private static let positionWeight = 0.2
    private static let junkFactor = 0.5
    private static let unaskedVersionFactor = 0.7
    private static let crossPlatformBonus = 0.1

    private static func share(_ tokens: [String], _ haystack: String, empty: Double) -> Double {
        guard !tokens.isEmpty else { return empty }
        return Double(tokens.filter { haystack.contains($0) }.count) / Double(tokens.count)
    }

    private static func titleTokens(_ title: String) -> [String] {
        let parsed = SearchText.parseArtistAndTitle(title)
        let base = SearchText.cleanSearchTitle(
            parsed.title.isEmpty ? title : parsed.title
        )
        let withoutBrackets = base.replacingOccurrences(
            of: #"[([{][^)\]}]*[)\]}]+"#,
            with: " ",
            options: .regularExpression
        )
        return SearchText.queryTokens(withoutBrackets).filter { $0.count > 1 }
    }

    private static func hasUnaskedVersion(query: String, title: String) -> Bool {
        let asked = SearchText.versionTags(query)
        return SearchText.versionTags(title).contains { !asked.contains($0) }
    }

    static func relevance(query: String, track: CatalogTrack, rank: Int) -> Double {
        let haystack = SearchText.normalizeSearchText("\(track.title) \(track.artist)")
        let coverage = share(SearchText.queryTokens(query), haystack, empty: 1)
        let precision = share(
            titleTokens(track.title),
            SearchText.normalizeSearchText(query),
            empty: 0
        )
        let position = 1 / (1 + Double(rank) / rankDecay)
        let score = coverageWeight * coverage
            + precisionWeight * precision
            + positionWeight * position
        let junk = SearchText.isJunkVideo(title: track.title, query: query) ? junkFactor : 1
        let version = hasUnaskedVersion(query: query, title: track.title)
            ? unaskedVersionFactor
            : 1
        return score * junk * version
    }

    static func isRelevant(query: String, track: CatalogTrack) -> Bool {
        SearchText.matchesQueryWell(
            query: query,
            title: track.title,
            artists: TrackMatching.artistNames(track.artist)
        ) && !SearchText.isJunkVideo(title: track.title, query: query)
    }

    /// Keeps the first copy of each recording, so a search does not show the
    /// same song three times because YouTube returned three uploads.
    static func dedupeRepeatedRecordings(_ tracks: [CatalogTrack]) -> [CatalogTrack] {
        var kept: [CatalogTrack] = []
        var profiles: [RecordingProfile] = []
        for track in tracks {
            let profile = RecordingProfile(
                title: track.title,
                artists: TrackMatching.artistNames(track.artist),
                duration: track.duration
            )
            if profiles.contains(where: { TrackMatching.isSameRecording($0, track) }) {
                continue
            }
            profiles.append(profile)
            kept.append(track)
        }
        return kept
    }

    private static func isOriginalUpload(_ hit: SoundCloudSearchHit) -> Bool {
        let parsed = SearchText.parseArtistAndTitle(hit.track.title)
        let claimed = [hit.publisherArtist, parsed.artist].compactMap { $0 }
        guard !claimed.isEmpty else { return false }
        return claimed.allSatisfy {
            SearchText.artistsMatch($0, hit.uploader)
        }
    }

    static func soundCloudHitScore(
        query: String,
        hit: SoundCloudSearchHit,
        rank: Int
    ) -> Double {
        let relevance = relevance(query: query, track: hit.track, rank: rank)
        let origin = isOriginalUpload(hit) ? 1.15 : 1
        return relevance * origin + 0.01 * log10(Double(max(0, hit.plays)) + 1)
    }

    /// Liner's `mergeSoundCloudTracks`: score both catalogs, drop a SoundCloud
    /// upload when YouTube already has the same recording (giving that row a
    /// small cross-platform bonus), drop duplicates among SoundCloud hits, then
    /// interleave the remaining rows by score.
    static func merge(
        query: String,
        youtube: [CatalogTrack],
        soundCloudHits: [SoundCloudSearchHit]
    ) -> [CatalogTrack] {
        guard !soundCloudHits.isEmpty else { return youtube }

        var youtubeScored = youtube.enumerated().map { index, track in
            ScoredCatalogTrack(
                track: track,
                score: relevance(query: query, track: track, rank: index)
            )
        }

        let candidates = soundCloudHits
            .filter { isRelevant(query: query, track: $0.track) }
            .enumerated()
            .map { index, hit in
                ScoredCatalogTrack(
                    track: hit.track,
                    score: soundCloudHitScore(query: query, hit: hit, rank: index)
                )
            }
            .sorted { $0.score > $1.score }

        var extra: [ScoredCatalogTrack] = []
        for candidate in candidates {
            let profile = RecordingProfile(
                title: candidate.track.title,
                artists: TrackMatching.artistNames(candidate.track.artist),
                duration: candidate.track.duration
            )
            if let twin = youtubeScored.firstIndex(where: {
                TrackMatching.isSameRecording(profile, $0.track)
            }) {
                youtubeScored[twin].score += crossPlatformBonus
                continue
            }
            if extra.contains(where: {
                TrackMatching.isSameRecording(profile, $0.track)
            }) {
                continue
            }
            extra.append(candidate)
        }

        guard !extra.isEmpty else { return youtubeScored.map(\.track) }

        var merged: [CatalogTrack] = []
        var left = 0
        var right = 0
        while left < youtubeScored.count || right < extra.count {
            let takeYoutube = right >= extra.count
                || (left < youtubeScored.count && youtubeScored[left].score >= extra[right].score)
            if takeYoutube {
                merged.append(youtubeScored[left].track)
                left += 1
            } else {
                merged.append(extra[right].track)
                right += 1
            }
        }
        return merged
    }

    /// Places merged tracks back into the slots the primary result list had,
    /// so collections and top results keep their positions.
    static func placeTracks(
        primary: [CatalogTrack],
        merged: [CatalogTrack]
    ) -> [CatalogTrack] {
        guard !primary.isEmpty, merged.count >= primary.count else { return merged }
        var queue = merged
        return primary.map { _ in
            queue.isEmpty ? primary[0] : queue.removeFirst()
        }
    }
}
