import Foundation

/// The Liner catalog model: YouTube Music is the primary catalog, SoundCloud
/// adds its own tracks, artists and playlists, and no track needs to be added
/// to the library before it can be played.
actor CatalogClient {
    static let shared = CatalogClient()

    private let youtube = YouTubeCatalog()
    private let soundcloud = SoundCloudProvider()

    func search(_ rawQuery: String) async throws -> CatalogSearchResults {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return CatalogSearchResults() }

        async let youtubeResult = youtube.search(query)
        async let soundCloudTracks = soundcloud.searchTracks(query)
        async let soundCloudArtists = soundcloud.searchArtists(query)
        async let soundCloudPlaylists = soundcloud.searchPlaylists(query)

        var results = CatalogSearchResults()
        var errors: [Error] = []

        do {
            let youtubeResults = try await youtubeResult
            results.tracks.append(contentsOf: youtubeResults.tracks)
            results.collections.append(contentsOf: youtubeResults.collections)
        } catch {
            errors.append(error)
        }

        if let tracks = try? await soundCloudTracks {
            results.tracks.append(contentsOf: tracks)
        }
        if let artists = try? await soundCloudArtists {
            results.collections.append(contentsOf: artists)
        }
        if let playlists = try? await soundCloudPlaylists {
            results.collections.append(contentsOf: playlists)
        }

        if results.isEmpty, let error = errors.first {
            throw error
        }

        // Keep one row per recording, but prefer the SoundCloud copy when
        // both catalogs have it: SoundCloud's direct stream is the reliable
        // playback path when YouTube asks an anonymous client to sign in.
        var mergedTracks: [CatalogTrack] = []
        var trackIndex: [String: Int] = [:]
        for track in results.tracks {
            let key = recordingKey(track)
            if let index = trackIndex[key] {
                if track.source == .soundcloud {
                    mergedTracks[index] = track
                }
            } else {
                trackIndex[key] = mergedTracks.count
                mergedTracks.append(track)
            }
        }
        var seenCollections = Set<String>()
        results.collections = results.collections.filter {
            seenCollections.insert($0.id).inserted
        }
        results.tracks = Array(mergedTracks.prefix(30))
        results.collections = Array(results.collections.prefix(16))
        return results
    }

    /// Real artist pages and their albums for the Browse sections. Every seed
    /// is an artist name and only artist and album pages are kept, so the page
    /// shows real releases instead of random uploads.
    func featured(limit: Int = 12) async -> CatalogHighlights {
        let seeds = [
            "Daft Punk", "Frank Ocean", "SZA", "Kendrick Lamar",
            "Tame Impala", "Radiohead", "The Weeknd", "Billie Eilish",
            "Bad Bunny", "Ariana Grande", "Fleetwood Mac", "Tyler, The Creator"
        ]
        let catalog = youtube
        var artists: [Int: CatalogCollection] = [:]
        var albums: [Int: [CatalogCollection]] = [:]
        var tracks: [Int: [CatalogTrack]] = [:]

        await withTaskGroup(
            of: (
                index: Int,
                artist: CatalogCollection?,
                albums: [CatalogCollection],
                tracks: [CatalogTrack]
            ).self
        ) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    guard let results = try? await catalog.search(seed) else {
                        return (index, nil, [], [])
                    }
                    let artist = results.collections.first {
                        $0.kind == .artist
                            && $0.artworkURL != nil
                            && !$0.title.isEmpty
                    }
                    let albums = results.collections.filter {
                        $0.kind == .album
                            && $0.artworkURL != nil
                            && !$0.title.isEmpty
                    }
                    return (index, artist, albums, Array(results.tracks.prefix(2)))
                }
            }

            for await result in group {
                if let artist = result.artist {
                    artists[result.index] = artist
                }
                if !result.albums.isEmpty {
                    albums[result.index] = result.albums
                }
                if !result.tracks.isEmpty {
                    tracks[result.index] = result.tracks
                }
            }
        }

        var highlights = CatalogHighlights()
        highlights.artists = Array(seeds.indices.compactMap { artists[$0] }.prefix(limit))

        var seen = Set<String>()
        let mergedAlbums = seeds.indices
            .flatMap { albums[$0] ?? [] }
            .filter { seen.insert($0.id).inserted }
        highlights.albums = Array(mergedAlbums.prefix(limit))

        var seenTracks = Set<String>()
        let mergedTracks = seeds.indices
            .flatMap { tracks[$0] ?? [] }
            .filter { seenTracks.insert($0.id).inserted }
        highlights.tracks = Array(mergedTracks.prefix(limit * 2))
        return highlights
    }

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

    private func recordingKey(_ track: CatalogTrack) -> String {
        let title = track.title
            .lowercased()
            .replacingOccurrences(
                of: #"[\(\[\{].*?[\)\]\}]"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"[^a-z0-9]+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespaces)
        let artist = track.artist
            .lowercased()
            .replacingOccurrences(
                of: #"[^a-z0-9]+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespaces)
        return "\(artist)|\(title)"
    }
}
