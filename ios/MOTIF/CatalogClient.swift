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
        async let soundCloudHits = soundcloud.searchHits(query)
        async let soundCloudArtists = soundcloud.searchArtists(query)
        async let soundCloudPlaylists = soundcloud.searchPlaylists(query)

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

        let hits = (try? await soundCloudHits) ?? []
        if let artists = try? await soundCloudArtists {
            collections.append(contentsOf: artists)
        }
        if let playlists = try? await soundCloudPlaylists {
            collections.append(contentsOf: playlists)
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
        // One home browse returns a full page. The old implementation searched
        // twelve artists, then eight in chunks of three, and each search fanned
        // out into mixed, song and video requests; that burst is what killed
        // first open.
        if let highlights = try? await youtube.home(limit: limit),
           !(highlights.tracks.isEmpty
             && highlights.albums.isEmpty
             && highlights.artists.isEmpty) {
            return highlights
        }

        // A single seed keeps For You populated when the home page is not
        // available, without going back to a search fan-out.
        if let fallback = try? await youtube.search("Daft Punk") {
            var result = CatalogHighlights()
            result.artists = Array(fallback.collections
                .filter { $0.kind == .artist }
                .prefix(limit))
            result.albums = Array(fallback.collections
                .filter { $0.kind == .album }
                .prefix(limit))
            result.tracks = Array(fallback.tracks.prefix(limit * 2))
            if !(result.artists.isEmpty && result.albums.isEmpty && result.tracks.isEmpty) {
                return result
            }
        }

        // YouTube can answer with an empty page on some networks. SoundCloud's
        // public API is independent, so For You still has shelves to show.
        return await soundCloudFeatured(limit: limit)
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
