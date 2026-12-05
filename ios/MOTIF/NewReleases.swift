import Foundation

/// New albums from Deezer's public catalogue — the app's non-YouTube source
/// for release names and covers. Tapping one opens a catalog search for it.
struct NewRelease: Identifiable, Hashable {
    let id: String
    let title: String
    let artist: String
    let artworkURL: URL?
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
