import Foundation

/// Lilt-style "For you" recommender. Seed scoring and section shaping come
/// from `RecommendationCore`; catalogue data comes from `CatalogClient`.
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

    private struct SeedInfo {
        let seed: RecommendationCore.Seed
        let track: Track
        let catalogTrack: CatalogTrack?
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

    /// Port of `loadForYou()`: at most three seed artists from saved songs,
    /// playlists, plays and recent history, then radio per seed with a search
    /// fallback, 12 fresh picks per seed, a "Made for you" mix and seed shelves.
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

        let seedInfos: [SeedInfo] = rawSeeds.compactMap { item in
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

        let key = seedInfos.map(\.seed.id).joined(separator: "|")
        if !force {
            if loadedKey == key, status == .loading || status == .ready { return }
        }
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

        let infos = seedInfos
        var collected: [Int: [CatalogTrack]] = [:]
        await withTaskGroup(of: (Int, [CatalogTrack]).self) { group in
            for (index, info) in infos.enumerated() {
                group.addTask {
                    var found: [CatalogTrack] = []
                    if let catalog = info.catalogTrack,
                       let radio = try? await CatalogClient.shared.radio(for: catalog, limit: 20),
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
            for await (index, tracks) in group {
                collected[index] = tracks
            }
        }
        guard serial == requestSerial else { return }

        let groups = infos.enumerated().map { index, info in
            (info: info, tracks: collected[index] ?? [])
        }

        var catalogByKey: [String: CatalogTrack] = [:]
        for group in groups {
            for track in group.tracks where catalogByKey[Self.key(for: track)] == nil {
                catalogByKey[Self.key(for: track)] = track
            }
        }

        // Keep up to 12 fresh tracks per seed, shared across seeds.
        var used = Set<String>()
        var freshSections: [(title: String, tracks: [CatalogTrack])] = []
        for group in groups {
            var fresh: [CatalogTrack] = []
            for track in group.tracks {
                let key = Self.key(for: track)
                if known.contains(key) || used.contains(key) { continue }
                used.insert(key)
                fresh.append(track)
                if fresh.count >= RecommendationCore.maxPerSection { break }
            }
            if !fresh.isEmpty {
                freshSections.append(
                    (RecommendationCore.sectionTitle(seed: group.info.seed), fresh)
                )
            }
        }

        guard !freshSections.isEmpty else {
            let allFailed = groups.allSatisfy { $0.tracks.isEmpty }
            status = allFailed ? .error(RecommendationCore.errorMessage) : .ready
            sections = []
            return
        }

        let keySections = freshSections.map { $0.tracks.map(Self.key(for:)) }
        let mixedKeys = RecommendationCore.mix(sections: keySections)

        var output: [Section] = []
        if !mixedKeys.isEmpty {
            let mixedTracks = mixedKeys.compactMap { catalogByKey[$0] }
            if !mixedTracks.isEmpty {
                output.append(Section(title: "Made for you", tracks: mixedTracks))
            }
        }
        for item in freshSections {
            output.append(Section(title: item.title, tracks: item.tracks))
        }

        sections = output
        status = .ready
    }
}
