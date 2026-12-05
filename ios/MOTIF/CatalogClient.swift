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
