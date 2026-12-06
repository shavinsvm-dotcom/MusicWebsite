import Foundation

/// The Liner catalog model: YouTube Music is the primary catalog, SoundCloud
/// adds its own tracks, artists and playlists, and no track needs to be added
/// to the library before it can be played.
actor CatalogClient {
    static let shared = CatalogClient()

    private let youtube = YouTubeCatalog()
    private let soundcloud = SoundCloudProvider()

    // MARK: - Search

    func search(_ rawQuery: String) async throws -> CatalogSearchResults {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return CatalogSearchResults() }

        async let youtubeResult = youtube.search(query)

        // Supplementary SoundCloud rows are time-boxed so a slow endpoint can
        // never hold the YouTube results hostage. All three still start now.
        async let soundCloudHits = timed(seconds: 3) {
            try await self.soundcloud.searchHits(query)
        }
        async let soundCloudArtists = timed(seconds: 3) {
            try await self.soundcloud.searchArtists(query)
        }
        async let soundCloudPlaylists = timed(seconds: 3) {
            try await self.soundcloud.searchPlaylists(query)
        }

        var results = CatalogSearchResults()
        var youtubeError: Error?
        var youtubeTracks: [CatalogTrack] = []
        var collections: [CatalogCollection] = []

        do {
            let value = try await youtubeResult
            youtubeTracks = value.tracks
            collections.append(contentsOf: value.collections)
        } catch {
            youtubeError = error
        }

        let hits = (await soundCloudHits) ?? []

        let artistCollections = await soundCloudArtists
        if let artistCollections {
            collections.append(contentsOf: artistCollections)
        }

        let playlistCollections = await soundCloudPlaylists
        if let playlistCollections {
            collections.append(contentsOf: playlistCollections)
        }

        if youtubeTracks.isEmpty, hits.isEmpty, collections.isEmpty, let youtubeError {
            throw youtubeError
        }

        results.tracks = CatalogSearchRanking.merge(
            query: query,
            youtube: youtubeTracks,
            soundCloudHits: hits
        )
        var seen = Set<String>()
        results.collections = Array(collections
            .filter { seen.insert($0.id).inserted }
            .prefix(16))
        results.tracks = Array(results.tracks.prefix(30))
        return results
    }

    func search(_ rawQuery: String, type: CatalogKind) async throws -> CatalogSearchResults {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return CatalogSearchResults() }
        switch type {
        case .track:
            return try await search(query)
        case .artist, .album, .playlist:
            var results = try await youtube.search(query, type: type)
            if type == .artist, let artists = try? await soundcloud.searchArtists(query) {
                results.collections.append(contentsOf: artists)
            }
            if type == .playlist, let playlists = try? await soundcloud.searchPlaylists(query) {
                results.collections.append(contentsOf: playlists)
            }
            var seen = Set<String>()
            results.collections = results.collections.filter {
                seen.insert($0.id).inserted
            }
            return results
        }
    }

    /// Real artist pages and their albums for the Browse sections. Every seed
    /// is an artist name and only artist and album pages are kept, so the page
    /// shows real releases instead of random uploads.
    func featured(limit: Int = 12) async -> CatalogHighlights {
        // YouTube and SoundCloud are independent, so start both at once. A
        // bounded home request means a slow or empty YouTube page can never
        // hold the whole feed hostage while SoundCloud already has shelves.
        let soundCloud = Task { await self.soundCloudFeatured(limit: limit) }
        defer { soundCloud.cancel() }

        var result = await timed(seconds: 9) {
            try await self.youtube.home(limit: limit)
        } ?? CatalogHighlights()

        // Only wait for SoundCloud when YouTube left a shelf empty. A complete
        // YouTube page should not sit behind a slower fallback provider.
        if result.tracks.isEmpty || result.albums.isEmpty || result.artists.isEmpty {
            let cloud = await timed(seconds: 7) {
                await soundCloud.value
            } ?? CatalogHighlights()
            if result.tracks.isEmpty { result.tracks = cloud.tracks }
            if result.albums.isEmpty { result.albums = cloud.albums }
            if result.artists.isEmpty { result.artists = cloud.artists }
        }

        if result.tracks.isEmpty && result.albums.isEmpty && result.artists.isEmpty {
            // One search is enough to recover a home page that comes back
            // empty. It runs only after the bounded home call has failed.
            if let fallback = await timed(seconds: 7, {
                try await self.youtube.search("Daft Punk")
            }) {
                result.artists = Array(fallback.collections
                    .filter { $0.kind == .artist }
                    .prefix(limit))
                result.albums = Array(fallback.collections
                    .filter { $0.kind == .album }
                    .prefix(limit))
                result.tracks = Array(fallback.tracks.prefix(limit * 2))
            }
        }

        result.tracks = Array(result.tracks.prefix(limit * 2))
        result.artists = Array(result.artists.prefix(limit))
        result.albums = Array(result.albums.prefix(limit))
        return result
    }

    /// A network call that cannot keep the feed waiting forever. URLSession
    /// observes Task cancellation, so a timed-out request stops instead of
    /// running in the background.
    private func timed<T: Sendable>(
        seconds: Double,
        _ operation: @escaping @Sendable () async throws -> T
    ) async -> T? {
        let work = Task { try await operation() }
        let timeout = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            work.cancel()
        }
        defer { timeout.cancel() }
        return try? await work.value
    }

    private func soundCloudFeatured(limit: Int) async -> CatalogHighlights {
        var result = CatalogHighlights()
        var seenTracks = Set<String>()
        var seenCollections = Set<String>()
        let seeds = ["Daft Punk", "Frank Ocean", "Tame Impala", "SZA"]

        for seed in seeds {
            if let hits = try? await soundcloud.searchHits(seed, limit: 8) {
                for hit in hits
                where (hit.track.verified || hit.publisherArtist != nil)
                && seenTracks.insert(hit.track.id).inserted {
                    result.tracks.append(hit.track)
                }
            }
            if let artists = try? await soundcloud.searchArtists(seed) {
                for artist in artists.prefix(2)
                where artist.isVerifiedArtist && seenCollections.insert(artist.id).inserted {
                    result.artists.append(artist)
                }
            }
            if let playlists = try? await soundcloud.searchPlaylists(seed) {
                for album in playlists where album.kind == .album
                && seenCollections.insert(album.id).inserted {
                    result.albums.append(album)
                }
            }
            if result.tracks.count >= limit * 2 { break }
        }

        result.tracks = Array(result.tracks.prefix(limit * 2))
        result.artists = Array(result.artists.prefix(limit))
        result.albums = Array(result.albums.prefix(limit))
        return result
    }

    // MARK: - Pages

    func details(for collection: CatalogCollection) async throws -> CatalogCollectionDetails {
        switch collection.source {
        case .youtube:
            return try await youtube.details(for: collection)
        case .soundcloud:
            return try await soundcloud.details(for: collection)
        case .local, .preview, .cloud:
            throw CatalogError.unsupportedSource
        }
    }

    func artist(for collection: CatalogCollection) async throws -> CatalogArtistDetails {
        switch collection.source {
        case .youtube:
            return try await youtube.artist(for: collection)
        case .soundcloud:
            return try await soundcloud.artist(for: collection)
        case .local, .preview, .cloud:
            throw CatalogError.unsupportedSource
        }
    }

    // MARK: - Tracks and radio

    func track(withID id: String) async throws -> CatalogTrack {
        if id.hasPrefix("sc:"), let value = Int(id.dropFirst(3)) {
            return try await soundcloud.track(id: value)
        }
        return try await youtube.track(id: id)
    }

    func tracks(ids: [String]) async throws -> [CatalogTrack] {
        let youtubeIDs = ids.filter { !$0.hasPrefix("sc:") }
        let soundCloudIDs = ids.compactMap { value -> Int? in
            value.hasPrefix("sc:") ? Int(value.dropFirst(3)) : nil
        }
        async let youtubeTracks = youtube.tracks(ids: youtubeIDs)
        async let soundCloudTracks = soundcloud.tracks(ids: soundCloudIDs)
        var result: [CatalogTrack] = []
        if let value = try? await youtubeTracks { result.append(contentsOf: value) }
        if let value = try? await soundCloudTracks { result.append(contentsOf: value) }
        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    func radio(for track: CatalogTrack, limit: Int = 25) async throws -> [CatalogTrack] {
        switch track.source {
        case .soundcloud:
            guard let id = Int(track.providerTrackID.dropFirst(3)) else {
                throw CatalogError.notFound
            }
            return try await soundcloud.radio(id: id, limit: limit)
        case .youtube:
            return try await youtube.radio(id: track.providerTrackID, limit: limit)
        case .local, .preview, .cloud:
            throw CatalogError.unsupportedSource
        }
    }

    /// Album recognition: find the release a track belongs to when the row did
    /// not carry an album name. Returns nil rather than a placeholder, so the
    /// library never shows "YouTube Music" as an album.
    func album(for track: CatalogTrack) async throws -> CatalogCollection? {
        let query = [track.artist, track.title]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty else { return nil }
        let results = try await search(query, type: .album)
        let artistNames = TrackMatching.artistNames(track.artist)
        return results.collections.first { collection in
            guard collection.kind == .album else { return false }
            if track.album.isEmpty { return true }
            return SearchText.overlap(collection.title, track.album) >= 0.4
                || artistNames.contains { name in
                    SearchText.artistsMatch(name, collection.subtitle)
                }
        }
    }
}
