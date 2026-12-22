import Foundation

/// Lilt-style "For you" recommender. Seed scoring and section shaping come
/// from `RecommendationCore`. Candidate scoring is now an on-device port of
/// the Music-Recommendation-Engine-Project system in
/// `MusicRecommendationEngine`: item-similarity collaborative filtering, SVD
/// cosine similarity, a BPR artist model and popularity, blended together.
/// Catalogue data comes from `CatalogClient`.
@MainActor
final class ForYouRecommender: ObservableObject {
    enum Status: Equatable {
        case idle
        case loading
        case ready
        case empty
        case error(String)
    }

    struct Section: Identifiable {
        let id = UUID()
        let title: String
        let tracks: [CatalogTrack]
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var sections: [Section] = []

    private var loadedKey = ""
    private var requestSerial = 0

    /// Song keys shown on the last For You loads, saved across launches. A
    /// refresh skips them first, so the shelves change instead of repeating
    /// the same radio order every time.
    private static let recentShownKey = "motif.forYou.recentlyShown"
    private static let recentShownLimit = 240

    private struct SeedInfo {
        let seed: RecommendationCore.Seed
        let track: Track
        let catalogTrack: CatalogTrack?
    }

    /// One catalogue pool fetched from a seed or a BPR-similar artist.
    private struct Pool {
        let title: String
        /// The seed song that anchors the pool, if this is a seed pool.
        let anchorSongs: [String]
        let anchorArtists: [String]
        let tracks: [CatalogTrack]
    }

    private static func key(for track: Track) -> String {
        if let providerID = track.providerTrackID, !providerID.isEmpty {
            return providerID
        }
        return track.id.uuidString
    }

    private static func key(for track: CatalogTrack) -> String {
        track.providerTrackID
    }

    private static func catalogTrack(for track: Track) -> CatalogTrack? {
        guard track.isProvider, let providerID = track.providerTrackID, !providerID.isEmpty else {
            return nil
        }
        return CatalogTrack(
            id: providerID,
            source: track.source,
            providerTrackID: providerID,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            artworkURL: track.artworkURL,
            pageURL: track.streamURL ?? track.mediaURL
        )
    }

    /// Listening contexts for the "listener" rows of the recommendation
    /// matrix: saved songs, recent history, play history and each playlist.
    private static func libraryContexts(
        library: LibraryStore
    ) -> [MusicRecommendationEngine.Context] {
        var contexts: [MusicRecommendationEngine.Context] = []
        // Saved, recent and played often hold the same songs. Skip a context
        // whose song set is identical to one that is already added, so the
        // matrix has no duplicate listener rows.
        var seenSets = Set<Set<String>>()
        func add(_ id: String, _ tracks: [Track]) {
            guard !tracks.isEmpty else { return }
            let songs = tracks.map(Self.key(for:))
            guard seenSets.insert(Set(songs)).inserted else { return }
            contexts.append(
                MusicRecommendationEngine.Context(
                    id: id,
                    songs: songs,
                    artists: tracks.map(\.artist)
                )
            )
        }
        add("saved", library.favorites)
        add("recent", library.recentTracks)
        add(
            "played",
            library.tracks.filter { (library.playCounts[$0.id] ?? 0) > 0 }
        )
        for (index, playlist) in library.playlists.enumerated() {
            add("playlist:\(index)", library.tracks(in: playlist))
        }
        return contexts
    }

    /// User songs in priority order: seeds, saved, recent, played, then
    /// playlists. The engine keeps the first 400, so the strongest signals
    /// always take part in the matrix.
    private static func userSongs(
        library: LibraryStore,
        seedIDs: [String]
    ) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        func add(_ tracks: [Track]) {
            for track in tracks {
                let trackKey = Self.key(for: track)
                if seen.insert(trackKey).inserted { out.append(trackKey) }
            }
        }
        for id in seedIDs where seen.insert(id).inserted { out.append(id) }
        add(library.favorites)
        add(library.recentTracks)
        add(library.tracks.filter { (library.playCounts[$0.id] ?? 0) > 0 })
        for playlist in library.playlists {
            add(library.tracks(in: playlist))
        }
        return out
    }

    /// At most three seed artists from saved songs, playlists, plays and
    /// recent history, then a catalogue pool per seed, extra pools from the
    /// BPR similar-artist model, and one blended ranking of every candidate.
    func load(library: LibraryStore, force: Bool = false) async {
        let tracksByID = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0) })

        func seed(_ track: Track) -> RecommendationCore.Seed {
            RecommendationCore.Seed(
                id: Self.key(for: track),
                title: track.title,
                artist: track.artist
            )
        }

        let savedSeeds = library.favorites.map(seed)
        let playlistSeeds = library.playlists.map { playlist in
            library.tracks(in: playlist).map(seed)
        }
        let playEntries: [RecommendationCore.Play] = library.playCounts.compactMap { id, count in
            guard count > 0,
                  let track = tracksByID[id]
            else { return nil }
            return RecommendationCore.Play(seed: seed(track), count: count, last: 0)
        }
        let recentSeeds = library.recentTracks.map(seed)

        let rawSeeds = RecommendationCore.weightedSeeds(
            saved: savedSeeds,
            playlists: playlistSeeds,
            plays: playEntries,
            recent: recentSeeds
        )

        let allLibraryTracks = library.tracks
        let trackBySeedKey: [String: Track] = Dictionary(
            allLibraryTracks.map { (Self.key(for: $0), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // With no saves, plays or recents yet, seed from the songs already in
        // the library so For You still starts from the listener's own music.
        var seedSource = rawSeeds
        if seedSource.isEmpty {
            var artists = Set<String>()
            var fallback: [RecommendationCore.Seed] = []
            for track in allLibraryTracks {
                let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
                let artistKey = artist.lowercased()
                if !artistKey.isEmpty && artistKey != "unknown artist" {
                    guard artists.insert(artistKey).inserted else { continue }
                }
                fallback.append(seed(track))
                if fallback.count >= RecommendationCore.maxSeeds { break }
            }
            seedSource = fallback
        }

        let seedInfos: [SeedInfo] = seedSource.compactMap { item in
            guard let track = trackBySeedKey[item.id] else { return nil }
            return SeedInfo(
                seed: item,
                track: track,
                catalogTrack: Self.catalogTrack(for: track)
            )
        }

        guard !seedInfos.isEmpty else {
            requestSerial += 1
            status = .empty
            sections = []
            loadedKey = ""
            return
        }

        // Reload when the library shape changes, because the recommendation
        // matrix reads saved songs, plays, recents and playlists.
        let librarySignature = [
            "\(allLibraryTracks.count)",
            "\(library.favorites.count)",
            "\(library.playlists.count)",
            "\(library.recentTracks.count)"
        ].joined(separator: ",")
        let key = seedInfos.map(\.seed.id).joined(separator: "|") + "#" + librarySignature
        if !force {
            if loadedKey == key, status == .loading || status == .ready { return }
        }
        let previousShown = Set(sections.flatMap { $0.tracks.map(Self.key(for:)) })

        requestSerial += 1
        let serial = requestSerial
        loadedKey = key
        status = .loading
        sections = []

        // Known ids: saved, recent, playlists, played songs and the seeds.
        var known = Set<String>()
        for track in allLibraryTracks { known.insert(Self.key(for: track)) }
        for track in library.favorites { known.insert(Self.key(for: track)) }
        for track in library.recentTracks { known.insert(Self.key(for: track)) }
        for playlist in library.playlists {
            for track in library.tracks(in: playlist) { known.insert(Self.key(for: track)) }
        }
        for play in playEntries { known.insert(play.seed.id) }
        for info in seedInfos { known.insert(info.seed.id) }

        let storedSeen = Set(
            UserDefaults.standard.stringArray(forKey: Self.recentShownKey) ?? []
        )
        let rotateOut = storedSeen
            .union(previousShown)
            .subtracting(known)

        let infos = seedInfos
        let seedArtists = infos.map(\.seed.artist)
        let libraryContexts = Self.libraryContexts(library: library)

        // The project's BPR artist model picks related artists from the
        // listener's own history. Their catalogue results become extra pools,
        // like the web app that fetches top songs for similar artists.
        let similarArtists = Array(
            MusicRecommendationEngine.similarArtists(
                to: seedArtists,
                contexts: libraryContexts,
                limit: 4
            ).prefix(6)
        )

        let seedCount = infos.count
        let chartIndex = seedCount + similarArtists.count
        let featuredIndex = chartIndex + 1
        var collected: [Int: [CatalogTrack]] = [:]
        await withTaskGroup(of: (Int, [CatalogTrack]).self) { group in
            for (index, info) in infos.enumerated() {
                group.addTask {
                    var found: [CatalogTrack] = []
                    if let catalog = info.catalogTrack,
                       let radio = try? await CatalogClient.shared.radio(for: catalog, limit: 30),
                       !radio.isEmpty {
                        found = radio
                    } else {
                        let query = info.seed.artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? info.seed.title
                            : info.seed.artist
                        if query.count >= 2,
                           let search = try? await CatalogClient.shared.search(query) {
                            found = search.tracks
                        }
                    }
                    return (index, found)
                }
            }
            for (offset, artist) in similarArtists.enumerated() {
                let poolIndex = seedCount + offset
                group.addTask {
                    guard let search = try? await CatalogClient.shared.search(artist) else {
                        return (poolIndex, [])
                    }
                    return (poolIndex, Array(search.tracks.prefix(RecommendationCore.maxPerSection)))
                }
            }
            // Extra shelves so For You stays full: live charts and the home
            // page picks. Both run beside the seed pools and never block them.
            group.addTask {
                let charts = await MusicChartsStore.shared.charts()
                return (chartIndex, charts.tracks)
            }
            group.addTask {
                let home = await CatalogClient.shared.featured(limit: 12)
                return (featuredIndex, home.tracks)
            }
            for await (index, tracks) in group {
                collected[index] = tracks
            }
        }
        if Task.isCancelled || serial != requestSerial {
            if serial == requestSerial {
                // A cancelled view task must not leave For You stuck on an
                // error or a spinner. The next appearance retries.
                loadedKey = ""
                status = .idle
            }
            return
        }

        // Build one pool per seed plus one pool per similar artist with results.
        var pools: [Pool] = []
        for (index, info) in infos.enumerated() {
            pools.append(
                Pool(
                    title: RecommendationCore.sectionTitle(seed: info.seed),
                    anchorSongs: [info.seed.id],
                    anchorArtists: [info.seed.artist],
                    tracks: collected[index] ?? []
                )
            )
        }
        for (offset, artist) in similarArtists.enumerated() {
            let tracks = collected[seedCount + offset] ?? []
            guard !tracks.isEmpty else { continue }
            pools.append(
                Pool(
                    title: "More like \(artist)",
                    anchorSongs: [],
                    anchorArtists: [artist],
                    tracks: tracks
                )
            )
        }
        let seedPoolsEmpty = pools.prefix(seedCount).allSatisfy { $0.tracks.isEmpty }
        let chartTracks = collected[chartIndex] ?? []
        let featuredTracks = collected[featuredIndex] ?? []

        // When every seed radio call comes back empty (a provider hiccup or a
        // library row that cannot resolve), fall back to live charts, then the
        // provider home page, so For You still shows picks instead of an error.
        var fallbackTracks: [CatalogTrack] = []
        if seedPoolsEmpty {
            fallbackTracks = chartTracks
            if fallbackTracks.isEmpty {
                fallbackTracks = await CatalogClient.shared.featured().tracks
            }
            if Task.isCancelled || serial != requestSerial {
                if serial == requestSerial {
                    loadedKey = ""
                    status = .idle
                }
                return
            }
        }

        // Chart and home picks always add fresh shelves below the personal
        // ones, so the page never looks empty on a small library.
        let chartPool = chartTracks.isEmpty ? fallbackTracks : chartTracks
        if !chartPool.isEmpty {
            pools.append(
                Pool(
                    title: "Popular right now",
                    anchorSongs: [],
                    anchorArtists: [],
                    tracks: chartPool
                )
            )
        }
        if !featuredTracks.isEmpty {
            pools.append(
                Pool(
                    title: "Fresh discoveries",
                    anchorSongs: [],
                    anchorArtists: [],
                    tracks: featuredTracks
                )
            )
        }

        // Listener rows: the library contexts plus one context per pool.
        var contexts = libraryContexts
        var candidates: [MusicRecommendationEngine.Candidate] = []
        var catalogByKey: [String: CatalogTrack] = [:]
        for (poolIndex, pool) in pools.enumerated() {
            var songs = pool.anchorSongs
            var artists = pool.anchorArtists
            var seen = Set<String>()
            var freshPosition = 0
            let uniqueCount = max(1, Set(pool.tracks.map(Self.key(for:))).count)
            for track in pool.tracks {
                let trackKey = Self.key(for: track)
                guard seen.insert(trackKey).inserted else { continue }
                songs.append(trackKey)
                artists.append(track.artist)
                if catalogByKey[trackKey] == nil { catalogByKey[trackKey] = track }
                candidates.append(
                    MusicRecommendationEngine.Candidate(
                        id: trackKey,
                        artist: track.artist,
                        pool: poolIndex,
                        position: freshPosition,
                        poolSize: uniqueCount
                    )
                )
                freshPosition += 1
            }
            contexts.append(
                MusicRecommendationEngine.Context(
                    id: "pool:\(poolIndex)",
                    songs: songs,
                    artists: artists
                )
            )
        }

        // The scoring runs off the main thread so a large library never
        // blocks scrolling while For You loads.
        let userSongKeys = Self.userSongs(library: library, seedIDs: infos.map(\.seed.id))
        let excludedKeys = known
        let engineCandidates = candidates
        let engineContexts = contexts
        let engine = await Task.detached(priority: .userInitiated) {
            MusicRecommendationEngine.recommend(
                userSongs: userSongKeys,
                seedArtists: seedArtists,
                candidates: engineCandidates,
                contexts: engineContexts,
                excluding: excludedKeys
            )
        }.value
        guard serial == requestSerial else { return }

        // Rank each pool by the blended score; a fresh song belongs to the
        // first pool that offers it, as before. Songs shown on recent loads
        // are skipped in the first pass so a refresh gives new picks.
        func rankedPools(
            skipping skip: Set<String>
        ) -> (sections: [(title: String, tracks: [CatalogTrack])], used: Set<String>) {
            var result: [(title: String, tracks: [CatalogTrack])] = []
            var used = Set<String>()
            var seenTitles = Set<String>()
            for (poolIndex, pool) in pools.enumerated() {
                let ranked = candidates
                    .filter {
                        $0.pool == poolIndex
                            && !known.contains($0.id)
                            && !skip.contains($0.id)
                    }
                    .sorted { a, b in
                        let scoreA = engine.scores[a.id] ?? 0
                        let scoreB = engine.scores[b.id] ?? 0
                        if scoreA != scoreB { return scoreA > scoreB }
                        if a.position != b.position { return a.position < b.position }
                        return a.id < b.id
                    }
                var fresh: [CatalogTrack] = []
                for candidate in ranked {
                    guard !used.contains(candidate.id),
                          let track = catalogByKey[candidate.id]
                    else { continue }
                    used.insert(candidate.id)
                    fresh.append(track)
                    if fresh.count >= RecommendationCore.maxPerSection { break }
                }
                guard !fresh.isEmpty else { continue }
                let title = pool.title
                guard seenTitles.insert(title.lowercased()).inserted else { continue }
                result.append((title: title, tracks: fresh))
            }
            return (result, used)
        }

        let rotationCandidates = rotateOut
        var poolResult = rankedPools(skipping: rotationCandidates)
        var rotationApplied = !rotationCandidates.isEmpty && !poolResult.sections.isEmpty
        if poolResult.sections.isEmpty, !rotationCandidates.isEmpty {
            // Small catalogues run out of unseen picks: fall back so a refresh
            // never ends with an empty For You.
            poolResult = rankedPools(skipping: [])
            rotationApplied = false
        }
        let poolSections = poolResult.sections
        let used = poolResult.used

        guard !poolSections.isEmpty else {
            // Last resort: never show an error on For You. Build shelves from
            // the listener's own songs when the catalogue has nothing fresh.
            sections = Self.libraryFallbackSections(library: library)
            status = .ready
            return
        }

        let keySections = poolSections.map { $0.tracks.map(Self.key(for:)) }
        let mixedKeys = RecommendationCore.mix(sections: keySections)

        var output: [Section] = []
        if !mixedKeys.isEmpty {
            let mixedTracks = mixedKeys.compactMap { catalogByKey[$0] }
            if !mixedTracks.isEmpty {
                output.append(Section(title: "Made for you", tracks: mixedTracks))
            }
        }
        for item in poolSections {
            output.append(Section(title: item.title, tracks: item.tracks))
        }
        // Popularity model: the fresh songs with the most listeners across
        // the user's history and the catalogue pools, top 10. Songs already
        // shown in a shelf above are skipped so the shelf adds new picks.
        let popularTracks = engine.popularSongs.compactMap { id -> CatalogTrack? in
            guard !known.contains(id), !used.contains(id) else { return nil }
            if rotationApplied, rotationCandidates.contains(id) { return nil }
            return catalogByKey[id]
        }
        if !popularTracks.isEmpty,
           !output.contains(where: { $0.title == "Listeners also like" }) {
            output.append(Section(title: "Listeners also like", tracks: popularTracks))
        }

        // Remember what was shown so the next load rotates to new picks.
        let shownKeys = output.flatMap { $0.tracks.map(Self.key(for:)) }
        var history = UserDefaults.standard.stringArray(forKey: Self.recentShownKey) ?? []
        var seenHistory = Set(history)
        for item in shownKeys where seenHistory.insert(item).inserted {
            history.append(item)
        }
        if history.count > Self.recentShownLimit {
            history = Array(history.suffix(Self.recentShownLimit))
        }
        UserDefaults.standard.set(history, forKey: Self.recentShownKey)

        sections = output
        status = .ready
    }

    /// Last-resort shelves built from the listener's own library, used only
    /// when every catalogue call failed, so For You never shows an error.
    private static func libraryFallbackSections(library: LibraryStore) -> [Section] {
        var seen = Set<UUID>()
        var ordered: [Track] = []
        func add(_ tracks: [Track]) {
            for track in tracks where seen.insert(track.id).inserted {
                ordered.append(track)
            }
        }
        add(library.recentTracks)
        add(library.favorites)
        add(library.tracks.sorted {
            (library.playCounts[$0.id] ?? 0) > (library.playCounts[$1.id] ?? 0)
        })
        add(library.tracks)
        guard !ordered.isEmpty else { return [] }

        let limit = RecommendationCore.maxPerSection
        let first = ordered.prefix(limit).map(fallbackCatalogTrack(for:))
        let rest = ordered.dropFirst(limit).prefix(limit).map(fallbackCatalogTrack(for:))
        var output: [Section] = []
        if !first.isEmpty {
            output.append(Section(title: "From your library", tracks: Array(first)))
        }
        if !rest.isEmpty {
            output.append(Section(title: "More in your library", tracks: Array(rest)))
        }
        return output
    }

    /// A transient catalog row for a library song, so a local or downloaded
    /// song renders in the same shelf cards as a catalogue pick.
    private static func fallbackCatalogTrack(for track: Track) -> CatalogTrack {
        CatalogTrack(
            id: track.id.uuidString,
            source: track.source,
            providerTrackID: track.providerTrackID ?? "motif:\(track.id.uuidString)",
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: track.duration,
            artworkURL: track.artworkURL,
            pageURL: track.mediaURL,
            trackID: track.id,
            year: track.releaseYear
        )
    }
}
