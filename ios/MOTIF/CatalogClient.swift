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

    /// Artist pages for the Browse landing. Every seed is a real artist name
    /// and only artist pages are kept, so the landing page shows verified
    /// artist channels instead of a random pile of uploads.
    func featuredArtists(limit: Int = 12) async -> [CatalogCollection] {
        let seeds = [
            "Daft Punk", "Frank Ocean", "SZA", "Kendrick Lamar",
            "Tame Impala", "Radiohead", "The Weeknd", "Billie Eilish",
            "Bad Bunny", "Ariana Grande", "Fleetwood Mac", "Tyler, The Creator"
        ]
        let catalog = youtube
        var found: [Int: CatalogCollection] = [:]

        await withTaskGroup(of: (index: Int, artist: CatalogCollection?).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    guard let results = try? await catalog.search(seed) else {
                        return (index, nil)
                    }
                    let artist = results.collections.first {
                        $0.kind == .artist
                            && $0.artworkURL != nil
                            && !$0.title.isEmpty
                    }
                    return (index, artist)
                }
            }

            for await result in group {
                if let artist = result.artist {
                    found[result.index] = artist
                }
            }
        }

        return Array(seeds.indices.compactMap { found[$0] }.prefix(limit))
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
