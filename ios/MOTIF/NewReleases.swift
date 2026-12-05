import Foundation

/// New albums from Deezer's public catalogue — the app's non-YouTube source
/// for release names and covers. Tapping one opens a catalog search for it.
struct NewRelease: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkURL: URL?
}

/// Personalized shelves for the New to You tab: the artist pages behind the
/// listener's most-played library artists, with their albums and songs.
struct NewToYouContent {
    var artists: [CatalogCollection] = []
    var albums: [CatalogCollection] = []
    var songs: [CatalogTrack] = []

    var isEmpty: Bool {
        artists.isEmpty && albums.isEmpty && songs.isEmpty
    }
}

actor NewToYouStore {
    static let shared = NewToYouStore()

    private var cached = NewToYouContent()
    private var cachedSeeds = ""
    private var fetchedAt: Date?

    func content(
        for seeds: [String],
        forceRefresh: Bool = false
    ) async -> NewToYouContent {
        let key = seeds.joined(separator: "|")
        if !forceRefresh,
           key == cachedSeeds,
           let fetchedAt,
           Date().timeIntervalSince(fetchedAt) < 900,
           !cached.isEmpty {
            return cached
        }

        var result = NewToYouContent()
        if seeds.isEmpty {
            result = await featured()
        } else {
            for seed in seeds.prefix(3) {
                guard let found = try? await CatalogClient.shared.search(seed, type: .artist),
                      let artist = found.collections.first(where: { $0.kind == .artist })
                else { continue }

                if !artist.isVerifiedArtist {
                    guard artist.source == .youtube else { continue }
                    let verified = await ArtistVerifier.shared
                        .verifiedArtists([artist.title])
                    guard verified.contains(ArtistVerifier.key(artist.title)) else {
                        continue
                    }
                }
                if !result.artists.contains(where: { $0.id == artist.id }) {
                    result.artists.append(artist)
                }
                guard let details = try? await CatalogClient.shared.artist(for: artist) else {
                    continue
                }
                for album in details.albums + details.singles
                where !result.albums.contains(where: { $0.id == album.id }) {
                    result.albums.append(album)
                }
                for track in details.tracks
                where !result.songs.contains(where: { $0.id == track.id }) {
                    result.songs.append(track)
                }
            }
            if result.isEmpty {
                result = await featured()
            }
        }

        result.albums = Array(
            result.albums
                .sorted { ($0.year ?? 0) > ($1.year ?? 0) }
                .prefix(10)
        )
        result.songs = Array(result.songs.prefix(12))

        cached = result
        cachedSeeds = key
        fetchedAt = Date()
        return result
    }

    private func featured() async -> NewToYouContent {
        let highlights = await CatalogClient.shared.featured(limit: 6)
        return NewToYouContent(
            artists: highlights.artists,
            albums: highlights.albums,
            songs: highlights.tracks
        )
    }
}

actor NewReleasesStore {
    static let shared = NewReleasesStore()

    private var cached: [NewRelease] = []
    private var fetchedAt: Date?

    func releases(forceRefresh: Bool = false) async -> [NewRelease] {
        if !forceRefresh,
           let fetchedAt,
           Date().timeIntervalSince(fetchedAt) < 3600,
           !cached.isEmpty {
            return cached
        }

        var found: [NewRelease] = []
        var seen = Set<String>()
        for term in ["pop", "hip hop", "rock", "r&b"] {
            guard let batch = try? await search(term) else { continue }
            for release in batch where seen.insert(release.id).inserted {
                found.append(release)
            }
        }

        if !found.isEmpty {
            cached = Array(found.prefix(18))
            fetchedAt = Date()
        }
        return cached
    }

    private func search(_ term: String) async throws -> [NewRelease] {
        guard var components = URLComponents(
            string: "https://api.deezer.com/search/album"
        ) else { return [] }
        components.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "order", value: "DATE_DESC"),
            URLQueryItem(name: "limit", value: "8")
        ]
        guard let url = components.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return [] }

        let payload = try JSONDecoder().decode(Response.self, from: data)
        return payload.data.compactMap { album in
            guard let cover = album.coverXL ?? album.coverBig,
                  let artwork = URL(string: cover) else { return nil }
            return NewRelease(
                id: String(album.id),
                title: album.title,
                artist: album.artist.name,
                artworkURL: artwork
            )
        }
    }

    private struct Response: Decodable {
        let data: [Album]
    }

    private struct Album: Decodable {
        let id: Int
        let title: String
        let artist: Artist
        let coverXL: String?
        let coverBig: String?

        enum CodingKeys: String, CodingKey {
            case id, title, artist
            case coverXL = "cover_xl"
            case coverBig = "cover_big"
        }

        struct Artist: Decodable {
            let name: String
        }
    }
}
