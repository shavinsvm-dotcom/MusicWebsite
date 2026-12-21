import Foundation

/// Live music charts from Deezer's public chart API. It needs no key. Each
/// chart row is resolved to a playable YouTube Music or SoundCloud item
/// through the app's own catalog, so the Catalogue tab follows real listening
/// trends instead of one provider's guesses.
actor MusicChartsStore {
    static let shared = MusicChartsStore()

    private var cached = CatalogHighlights()
    private var fetchedAt: Date?
    private var running: Task<CatalogHighlights, Never>?

    /// Chart picks, kept for 15 minutes. A refresh asks for a fresh chart.
    func charts(forceRefresh: Bool = false) async -> CatalogHighlights {
        if !forceRefresh,
           let fetchedAt,
           Date().timeIntervalSince(fetchedAt) < 900,
           !isEmpty(cached) {
            return cached
        }
        if let running { return await running.value }
        let work = Task { await self.load() }
        running = work
        let result = await work.value
        running = nil
        if !isEmpty(result) {
            cached = result
            fetchedAt = Date()
        }
        return result
    }

    private func isEmpty(_ value: CatalogHighlights) -> Bool {
        value.tracks.isEmpty && value.albums.isEmpty && value.artists.isEmpty
    }

    private func load() async -> CatalogHighlights {
        async let songs = chartRows(kind: "tracks", limit: 10)
        async let albums = chartRows(kind: "albums", limit: 8)
        async let artists = chartRows(kind: "artists", limit: 8)
        let (songRows, albumRows, artistRows) = await (songs, albums, artists)

        async let tracks = resolveTracks(songRows)
        async let resolvedAlbums = resolveAlbums(albumRows)
        async let resolvedArtists = resolveArtists(artistRows)
        return CatalogHighlights(
            artists: await resolvedArtists,
            albums: await resolvedAlbums,
            tracks: await tracks
        )
    }

    // MARK: - Deezer chart

    private struct Row: Decodable {
        let title: String?
        let name: String?
        let artist: Named?
        let coverXL: String?
        let pictureXL: String?

        struct Named: Decodable {
            let name: String?
        }

        enum CodingKeys: String, CodingKey {
            case title, name, artist
            case coverXL = "cover_xl"
            case pictureXL = "picture_xl"
        }
    }

    private struct Response: Decodable {
        let data: [Row]
    }

    private func chartRows(kind: String, limit: Int) async -> [Row] {
        guard let url = URL(
            string: "https://api.deezer.com/chart/0/\(kind)?limit=\(limit)"
        ) else { return [] }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let payload = try? JSONDecoder().decode(Response.self, from: data)
        else { return [] }
        return Array(payload.data.prefix(limit))
    }

    // MARK: - Resolve to playable catalog items

    private func resolveTracks(_ rows: [Row]) async -> [CatalogTrack] {
        let queries: [(Int, String)] = rows.enumerated().compactMap { index, row in
            let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let artist = row.artist?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty, !artist.isEmpty else { return nil }
            return (index, "\(title) \(artist)")
        }

        return await withTaskGroup(of: (Int, CatalogTrack)?.self) { group in
            for (index, query) in queries {
                group.addTask {
                    guard let found = try? await CatalogClient.shared.search(query),
                          let track = found.tracks.first
                    else { return nil }
                    return (index, track)
                }
            }
            var collected: [(Int, CatalogTrack)] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            var seen = Set<String>()
            return collected
                .sorted { $0.0 < $1.0 }
                .map(\.1)
                .filter { seen.insert($0.id).inserted }
        }
    }

    private func resolveAlbums(_ rows: [Row]) async -> [CatalogCollection] {
        let queries: [(Int, String)] = rows.enumerated().compactMap { index, row in
            let title = row.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let artist = row.artist?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !title.isEmpty else { return nil }
            return (index, artist.isEmpty ? title : "\(title) \(artist)")
        }

        return await withTaskGroup(of: (Int, CatalogCollection)?.self) { group in
            for (index, query) in queries {
                group.addTask {
                    guard let found = try? await CatalogClient.shared.search(query, type: .album),
                          let album = found.collections.first(where: { $0.kind == .album })
                    else { return nil }
                    return (index, album)
                }
            }
            var collected: [(Int, CatalogCollection)] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            var seen = Set<String>()
            return collected
                .sorted { $0.0 < $1.0 }
                .map(\.1)
                .filter { seen.insert($0.id).inserted }
        }
    }

    private func resolveArtists(_ rows: [Row]) async -> [CatalogCollection] {
        let queries: [(Int, String)] = rows.enumerated().compactMap { index, row in
            let name = row.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { return nil }
            return (index, name)
        }

        return await withTaskGroup(of: (Int, CatalogCollection)?.self) { group in
            for (index, query) in queries {
                group.addTask {
                    guard let found = try? await CatalogClient.shared.search(query, type: .artist),
                          let artist = found.collections.first(where: { $0.kind == .artist })
                    else { return nil }
                    return (index, artist)
                }
            }
            var collected: [(Int, CatalogCollection)] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            var seen = Set<String>()
            return collected
                .sorted { $0.0 < $1.0 }
                .map(\.1)
                .filter { seen.insert($0.id).inserted }
        }
    }
}
