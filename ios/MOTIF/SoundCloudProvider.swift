import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One SoundCloud search row with the upload details the matcher needs.
struct SoundCloudSearchHit {
    let track: CatalogTrack
    let uploader: String
    let publisherArtist: String?
    let plays: Int
}

/// SoundCloud's public web-player API, ported from Liner's
/// `@liner/soundcloud`: client-id discovery with refresh, search hits, resolve,
/// albums, playlists, artists, tracks, radio and stream transcodings.
actor SoundCloudProvider {
    private struct Candidate {
        let url: String
        let codec: String
        let protocolName: String
    }

    private var clientID: String?
    private let session: URLSession
    private let decoder = JSONDecoder()

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = true
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 45
        configuration.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "Accept-Language": "en-US,en;q=0.9"
        ]
        session = URLSession(configuration: configuration)
    }

    nonisolated func canHandle(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "soundcloud.com"
            || host.hasSuffix(".soundcloud.com")
            || host == "on.soundcloud.com"
    }

    // MARK: - Link resolution

    func metadata(for url: URL) async throws -> ProviderTrack {
        let payload = try await resolve(url: url)
        guard (payload["kind"] as? String) != nil else { throw ProviderError.badResponse }
        if let kind = payload["kind"] as? String, kind != "track" {
            throw ProviderError.unavailable(
                "That link is a SoundCloud \(kind), not a single track."
            )
        }
        guard let id = number(payload["id"]),
              let title = (payload["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { throw ProviderError.badResponse }

        let user = payload["user"] as? [String: Any]
        let publisher = payload["publisher_metadata"] as? [String: Any]
        let artist = (publisher?["artist"] as? String)?.trimmingCharacters(in: .whitespaces)
            ?? (user?["username"] as? String)
            ?? "SoundCloud"
        let album = (publisher?["album_title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let pageURL = (payload["permalink_url"] as? String)
            .flatMap(URL.init(string:))
            ?? URL(string: "https://soundcloud.com/")!
        let duration = max(0, Double(number(payload["full_duration"]).map(Double.init)
            ?? number(payload["duration"]).map(Double.init) ?? 0) / 1000)

        return ProviderTrack(
            source: .soundcloud,
            providerTrackID: "sc:\(id)",
            pageURL: pageURL,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            artworkURL: catalogArtwork(payload["artwork_url"] as? String)
                ?? catalogArtwork(user?["avatar_url"] as? String)
        )
    }

    private func resolve(url: URL) async throws -> [String: Any] {
        try await requestJSON("/resolve", query: [
            URLQueryItem(name: "url", value: url.absoluteString)
        ])
    }

    func resolveCatalogURL(_ url: URL) async throws -> CatalogCollection? {
        let payload = try await requestJSON("/resolve", query: [
            URLQueryItem(name: "url", value: url.absoluteString)
        ])
        switch payload["kind"] as? String {
        case "track":
            return nil
        case "playlist":
            guard let collection = playlistCollection(payload) else { return nil }
            return collection
        case "user":
            guard let collection = artistCollection(payload) else { return nil }
            return collection
        default:
            return nil
        }
    }

    // MARK: - Search

    func searchHits(_ query: String, limit: Int = 20) async throws -> [SoundCloudSearchHit] {
        let body = try await requestJSON("/search/tracks", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "\(limit)"),
            URLQueryItem(name: "linked_partitioning", value: "1")
        ])
        return (body["collection"] as? [[String: Any]] ?? [])
            .filter(isPlayableSearchResult)
            .compactMap { raw in
                guard let track = catalogTrack(raw) else { return nil }
                let user = raw["user"] as? [String: Any]
                let publisher = raw["publisher_metadata"] as? [String: Any]
                return SoundCloudSearchHit(
                    track: track,
                    uploader: (user?["username"] as? String) ?? track.artist,
                    publisherArtist: publisher?["artist"] as? String,
                    plays: number(raw["playback_count"]) ?? 0
                )
            }
    }

    func searchTracks(_ query: String) async throws -> [CatalogTrack] {
        try await searchHits(query).map(\.track)
    }

    func searchArtists(_ query: String) async throws -> [CatalogCollection] {
        let body = try await requestJSON("/search/users", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "10")
        ])
        return (body["collection"] as? [[String: Any]] ?? [])
            .compactMap(artistCollection)
    }

    func searchPlaylists(_ query: String) async throws -> [CatalogCollection] {
        let body = try await requestJSON("/search/playlists", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "10")
        ])
        return (body["collection"] as? [[String: Any]] ?? [])
            .compactMap(playlistCollection)
    }

    // MARK: - Details

    func details(for collection: CatalogCollection) async throws -> CatalogCollectionDetails {
        guard collection.source == .soundcloud else {
            throw CatalogError.unsupportedSource
        }

        switch collection.kind {
        case .artist:
            let artist = try await artist(for: collection)
            return CatalogCollectionDetails(
                collection: artist.collection,
                tracks: artist.tracks,
                artist: artist.collection.title,
                description: artist.bio,
                trackCount: artist.tracks.count
            )
        case .album, .playlist:
            let body = try await requestJSON("/playlists/\(collection.browseID)", query: [
                URLQueryItem(name: "representation", value: "full")
            ])
            let rawTracks = body["tracks"] as? [[String: Any]] ?? []
            var tracks = await hydrateCatalogTracks(rawTracks)
            let title = (body["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if collection.kind == .album, let title, !title.isEmpty {
                tracks = tracks.map { track in
                    track.album.isEmpty ? track.withAlbum(title) : track
                }
            }
            guard !tracks.isEmpty else { throw CatalogError.notFound }
            let owner = ((body["user"] as? [String: Any])?["username"] as? String)
            let enriched = CatalogCollection(
                id: collection.id,
                browseID: collection.browseID,
                kind: collection.kind,
                source: .soundcloud,
                title: title ?? collection.title,
                subtitle: owner ?? collection.subtitle,
                artworkURL: catalogArtwork(body["artwork_url"] as? String)
                    ?? collection.artworkURL,
                trackCount: number(body["track_count"]) ?? tracks.count,
                year: year(from: body),
                verified: (body["user"] as? [String: Any])?["verified"] as? Bool
            )
            return CatalogCollectionDetails(
                collection: enriched,
                tracks: tracks,
                year: year(from: body),
                coverURL: enriched.artworkURL,
                artist: owner,
                author: owner,
                description: (body["description"] as? String)?.nilIfEmpty,
                trackCount: number(body["track_count"]) ?? tracks.count
            )
        case .track:
            throw CatalogError.notFound
        }
    }

    func artist(for collection: CatalogCollection) async throws -> CatalogArtistDetails {
        guard let id = Int(collection.browseID) else { throw CatalogError.notFound }
        async let profileTask = requestJSON("/users/\(id)", query: [])
        async let topTask = requestJSON("/users/\(id)/toptracks", query: [
            URLQueryItem(name: "limit", value: "50")
        ])
        async let albumsTask = requestJSON("/users/\(id)/albums", query: [
            URLQueryItem(name: "limit", value: "30")
        ])

        let profile = try await profileTask
        let name = (profile["username"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? collection.title
        let followers = number(profile["followers_count"])
        let cover = catalogArtwork(profile["avatar_url"] as? String)
            ?? collection.artworkURL

        let top = try? await topTask
        let tracks = (top?["collection"] as? [[String: Any]] ?? [])
            .filter(isPlayableSearchResult)
            .compactMap(catalogTrack)

        let albumBody = try? await albumsTask
        let albums = (albumBody?["collection"] as? [[String: Any]] ?? [])
            .compactMap(playlistCollection)
            .map { value in
                CatalogCollection(
                    id: value.id,
                    browseID: value.browseID,
                    kind: .album,
                    source: .soundcloud,
                    title: value.title,
                    subtitle: value.subtitle,
                    artworkURL: value.artworkURL,
                    trackCount: value.trackCount,
                    year: value.year,
                    verified: value.verified
                )
            }

        let page = CatalogCollection(
            id: collection.id,
            browseID: collection.browseID,
            kind: .artist,
            source: .soundcloud,
            title: name,
            subtitle: followers.map { "\(SearchText.abbreviatedCount($0)) followers" }
                ?? "SoundCloud artist",
            artworkURL: cover,
            trackCount: tracks.count,
            verified: (profile["verified"] as? Bool) ?? false
        )
        return CatalogArtistDetails(
            collection: page,
            tracks: tracks,
            albums: albums,
            singles: [],
            bio: (profile["description"] as? String)?.nilIfEmpty,
            monthlyListeners: followers.map { "\(SearchText.abbreviatedCount($0)) followers" }
        )
    }

    func track(id: Int) async throws -> CatalogTrack {
        let body = try await requestJSON("/tracks/\(id)", query: [])
        guard let track = catalogTrack(body) else { throw CatalogError.notFound }
        return track
    }

    func tracks(ids: [Int]) async throws -> [CatalogTrack] {
        guard !ids.isEmpty else { return [] }
        var result: [CatalogTrack] = []
        var start = 0
        let unique = Array(Set(ids))
        while start < unique.count {
            let batch = Array(unique[start..<min(start + 50, unique.count)])
            let idsValue = batch.map(String.init).joined(separator: ",")
            let body = try await requestJSONArray("/tracks", query: [
                URLQueryItem(name: "ids", value: idsValue)
            ])
            result.append(contentsOf: body.compactMap(catalogTrack))
            start += 50
        }
        return result
    }

    func radio(id: Int, limit: Int = 25) async throws -> [CatalogTrack] {
        let body = try await requestJSON("/tracks/\(id)/related", query: [
            URLQueryItem(name: "limit", value: "\(limit)")
        ])
        return (body["collection"] as? [[String: Any]] ?? [])
            .filter(isPlayableSearchResult)
            .compactMap(catalogTrack)
    }

    private func hydrateCatalogTracks(_ raw: [[String: Any]]) async -> [CatalogTrack] {
        var result: [CatalogTrack] = []
        var missing: [Int] = []

        for item in raw {
            if item["title"] != nil {
                if let track = catalogTrack(item) { result.append(track) }
            } else if let id = number(item["id"]) {
                missing.append(id)
            }
        }

        if !missing.isEmpty, let hydrated = try? await tracks(ids: missing) {
            result.append(contentsOf: hydrated)
        }

        var seen = Set<String>()
        return result.filter { seen.insert($0.id).inserted }
    }

    // MARK: - Mapping

    private func isPlayableSearchResult(_ raw: [String: Any]) -> Bool {
        guard (raw["kind"] as? String) == "track" else { return false }
        if let streamable = raw["streamable"] as? Bool, !streamable { return false }
        let policy = (raw["policy"] as? String)?.uppercased()
        if policy == "BLOCK" || policy == "SNIP" { return false }
        if (raw["monetization_model"] as? String)?.uppercased() == "SUB_HIGH_TIER" {
            return false
        }
        let duration = number(raw["full_duration"]) ?? number(raw["duration"]) ?? 0
        return duration > 0
    }

    private func catalogTrack(_ raw: [String: Any]) -> CatalogTrack? {
        guard let id = number(raw["id"]),
              let title = (raw["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { return nil }

        let user = raw["user"] as? [String: Any]
        let publisher = raw["publisher_metadata"] as? [String: Any]
        let uploader = (user?["username"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let publisherArtist = (publisher?["artist"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = SearchText.parseArtistAndTitle(title)
        let artist = publisherArtist?.nilIfEmpty
            ?? (uploader?.isEmpty == false ? uploader : nil)
            ?? parsed.artist
            ?? "SoundCloud"
        let album = (publisher?["album_title"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        let artwork = catalogArtwork(raw["artwork_url"] as? String)
            ?? catalogArtwork(user?["avatar_url"] as? String)
        let durationMS = number(raw["full_duration"]) ?? number(raw["duration"]) ?? 0
        let pageURL = (raw["permalink_url"] as? String)
            .flatMap(URL.init(string:))
            ?? URL(string: "https://soundcloud.com/\(user?["permalink"] as? String ?? "")/\(raw["permalink"] as? String ?? "\(id)")")
            ?? URL(string: "https://soundcloud.com")!

        return CatalogTrack(
            id: "sc:\(id)",
            source: .soundcloud,
            providerTrackID: "sc:\(id)",
            title: title,
            artist: artist,
            album: album,
            duration: max(0, Double(durationMS) / 1000),
            artworkURL: artwork,
            pageURL: pageURL,
            year: year(from: raw),
            plays: number(raw["playback_count"]),
            explicit: (publisher?["explicit"] as? Bool) ?? false,
            verified: (user?["verified"] as? Bool) ?? false
        )
    }

    private func playlistCollection(_ raw: [String: Any]) -> CatalogCollection? {
        guard let id = number(raw["id"]),
              let title = (raw["title"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { return nil }
        let user = raw["user"] as? [String: Any]
        let owner = user?["username"] as? String
        let count = number(raw["track_count"])
        let isAlbum = (raw["is_album"] as? Bool) ?? false
        return CatalogCollection(
            id: "sc_\(isAlbum ? "album" : "playlist"):\(id)",
            browseID: "\(id)",
            kind: isAlbum ? .album : .playlist,
            source: .soundcloud,
            title: title,
            subtitle: owner ?? (isAlbum ? "Album" : "SoundCloud playlist"),
            artworkURL: catalogArtwork(raw["artwork_url"] as? String),
            trackCount: count,
            year: year(from: raw),
            verified: (user?["verified"] as? Bool) ?? false
        )
    }

    private func artistCollection(_ raw: [String: Any]) -> CatalogCollection? {
        guard let id = number(raw["id"]),
              let name = (raw["username"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty
        else { return nil }
        let followers = number(raw["followers_count"])
        return CatalogCollection(
            id: "sc_user:\(id)",
            browseID: "\(id)",
            kind: .artist,
            source: .soundcloud,
            title: name,
            subtitle: followers.map { "\(SearchText.abbreviatedCount($0)) followers" }
                ?? "SoundCloud artist",
            artworkURL: catalogArtwork(raw["avatar_url"] as? String),
            trackCount: nil,
            verified: (raw["verified"] as? Bool) ?? false
        )
    }

    private func catalogArtwork(_ value: String?) -> URL? {
        guard var value, !value.isEmpty else { return nil }
        value = value.replacingOccurrences(
            of: #"-(large|t\d+x\d+|crop|original|mini|tiny|small|badge|footer)(?=\.[a-z]+$)"#,
            with: "-t500x500",
            options: .regularExpression
        )
        return URL(string: value)
    }

    private func year(from raw: [String: Any]) -> Int? {
        let candidates = [
            raw["release_date"] as? String,
            raw["display_date"] as? String,
            raw["created_at"] as? String
        ]
        for value in candidates.compactMap({ $0 }) {
            if let year = value.split(separator: "-").first.flatMap({ Int($0) }),
               year >= 1900 {
                return year
            }
        }
        return nil
    }

    private func number(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? Double { return Int(value) }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    // MARK: - Streams

    func stream(for track: Track) async throws -> ProviderStream {
        guard let providerID = track.providerTrackID, providerID.hasPrefix("sc:"),
              let id = Int(providerID.dropFirst(3))
        else { throw ProviderError.notFound }

        let payload = try await requestJSON("/tracks/\(id)", query: [])
        return try await stream(from: payload)
    }

    private func stream(from payload: [String: Any]) async throws -> ProviderStream {
        let policy = (payload["policy"] as? String)?.uppercased() ?? "ALLOW"
        if policy == "BLOCK" {
            throw ProviderError.unavailable("This SoundCloud track is blocked.")
        }
        if policy == "SNIP" {
            throw ProviderError.unavailable(
                "SoundCloud only offers a preview of this track."
            )
        }
        if let streamable = payload["streamable"] as? Bool, !streamable {
            throw ProviderError.unavailable("This SoundCloud track is not streamable.")
        }
        if (payload["monetization_model"] as? String)?.uppercased() == "SUB_HIGH_TIER" {
            throw ProviderError.unavailable(
                "This SoundCloud track needs a SoundCloud Go+ subscription."
            )
        }

        let duration = number(payload["duration"]).map(Double.init)
        let fullDuration = number(payload["full_duration"]).map(Double.init)
        if let duration, let fullDuration,
           duration > 0, fullDuration > duration + 5_000 {
            throw ProviderError.unavailable(
                "SoundCloud only offers a preview of this track."
            )
        }

        let nested = (payload["media"] as? [String: Any])?["transcodings"]
        let transcodings = nested as? [[String: Any]]
            ?? payload["transcodings"] as? [[String: Any]]
            ?? []
        guard !transcodings.isEmpty else {
            throw ProviderError.unavailable("This SoundCloud track has no playable stream.")
        }
        if transcodings.allSatisfy({ $0["snipped"] as? Bool == true }) {
            throw ProviderError.unavailable(
                "SoundCloud only offers a preview of this track."
            )
        }

        let trackAuthorization = payload["track_authorization"] as? String
        let candidates: [Candidate] = transcodings.compactMap { item in
            guard item["snipped"] as? Bool != true,
                  let urlString = item["url"] as? String,
                  let format = item["format"] as? [String: Any],
                  let protocolName = format["protocol"] as? String,
                  let mime = (format["mime_type"] as? String)?.lowercased()
            else { return nil }

            // The mpegurl HLS preset is advertised but commonly returns 404.
            if protocolName == "hls" && mime.contains("mpegurl") {
                return nil
            }

            let codec: String
            if mime.contains("opus") {
                codec = "opus"
            } else if mime.contains("mp4") || mime.contains("aac") {
                codec = "aac"
            } else {
                codec = "mp3"
            }
            return Candidate(url: urlString, codec: codec, protocolName: protocolName)
        }

        let ranked = candidates
            .filter { $0.codec != "opus" }
            .sorted {
                rank(codec: $0.codec, protocolName: $0.protocolName)
                    < rank(codec: $1.codec, protocolName: $1.protocolName)
            }
        guard !ranked.isEmpty else {
            throw ProviderError.unavailable(
                "This SoundCloud track has no compatible AAC or MP3 stream."
            )
        }

        var lastError: Error?
        for chosen in ranked {
            do {
                var items = URLComponents(string: chosen.url)?.queryItems ?? []
                items.removeAll { $0.name == "client_id" || $0.name == "track_authorization" }
                if let trackAuthorization, !trackAuthorization.isEmpty {
                    items.append(
                        URLQueryItem(name: "track_authorization", value: trackAuthorization)
                    )
                }
                let streamPayload = try await requestJSON(
                    absoluteURL: try await absoluteURL(chosen.url, query: items)
                )
                guard let streamString = streamPayload["url"] as? String,
                      let streamURL = URL(string: streamString)
                else { throw ProviderError.badResponse }

                let isHLS = chosen.protocolName == "hls"
                let mimeType: String
                if isHLS {
                    mimeType = chosen.codec == "aac" ? "audio/mp4" : "audio/mpeg"
                } else {
                    mimeType = chosen.codec == "mp3" ? "audio/mpeg" : "audio/mp4"
                }

                return ProviderStream(
                    url: streamURL,
                    codec: chosen.codec,
                    mimeType: mimeType,
                    isHLS: isHLS,
                    expiresAt: expiry(from: streamURL)
                )
            } catch {
                // A preset can be advertised and still return 404 in a region;
                // try the next compatible transcoding instead of failing the
                // whole download.
                lastError = error
            }
        }

        throw lastError ?? ProviderError.unavailable(
            "This SoundCloud track has no playable stream."
        )
    }

    private func rank(codec: String, protocolName: String) -> Int {
        if protocolName == "progressive" && codec == "mp3" { return 0 }
        if protocolName == "progressive" { return 1 }
        if protocolName == "hls" && codec == "mp3" { return 2 }
        if protocolName == "hls" && codec == "aac" { return 3 }
        return 4
    }

    private func expiry(from url: URL) -> Date? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expire = components.queryItems?.first(where: { $0.name == "expire" })?.value,
              let seconds = TimeInterval(expire)
        else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    // MARK: - HTTP

    private func requestJSON(_ path: String, query: [URLQueryItem]) async throws -> [String: Any] {
        let url = try await catalogURL(path, query: query)
        return try await requestJSON(absoluteURL: url)
    }

    private func requestJSONArray(_ path: String, query: [URLQueryItem]) async throws -> [[String: Any]] {
        var attempt = 0
        while true {
            let url = try await catalogURL(path, query: query)
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.badResponse
            }
            if (http.statusCode == 401 || http.statusCode == 403), attempt == 0 {
                clientID = nil
                attempt = 1
                continue
            }
            guard (200..<300).contains(http.statusCode) else {
                throw ProviderError.unavailable("SoundCloud returned HTTP \(http.statusCode).")
            }
            guard let raw = try? JSONSerialization.jsonObject(with: data),
                  let object = raw as? [[String: Any]]
            else { throw ProviderError.badResponse }
            return object
        }
    }

    private func requestJSON(absoluteURL: URL) async throws -> [String: Any] {
        var url = absoluteURL
        var refreshed = false
        while true {
            let (data, response) = try await session.data(from: url)
            guard let http = response as? HTTPURLResponse else {
                throw ProviderError.badResponse
            }
            if (http.statusCode == 401 || http.statusCode == 403), !refreshed {
                refreshed = true
                if url.absoluteString.hasPrefix("https://api-v2.soundcloud.com") {
                    clientID = nil
                    url = try await addClientID(to: url)
                    continue
                }
            }
            guard (200..<300).contains(http.statusCode) else {
                throw ProviderError.unavailable("SoundCloud returned HTTP \(http.statusCode).")
            }
            guard let raw = try? JSONSerialization.jsonObject(with: data),
                  let object = raw as? [String: Any]
            else { throw ProviderError.badResponse }
            return object
        }
    }

    private func addClientID(to url: URL) async throws -> URL {
        var items = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems ?? []
        items.removeAll { $0.name == "client_id" }
        return try await absoluteURL(url.absoluteString, query: items)
    }

    private func catalogURL(_ path: String, query: [URLQueryItem]) async throws -> URL {
        try await absoluteURL(
            "https://api-v2.soundcloud.com\(path)",
            query: query
        )
    }

    private func absoluteURL(_ value: String, query: [URLQueryItem]) async throws -> URL {
        guard var components = URLComponents(string: value) else {
            throw ProviderError.badResponse
        }
        var items = query
        items.append(URLQueryItem(name: "client_id", value: try await clientIDValue()))
        components.queryItems = (components.queryItems ?? []).filter {
            $0.name != "client_id"
        } + items
        guard let url = components.url else { throw ProviderError.badResponse }
        return url
    }

    private func clientIDValue() async throws -> String {
        if let clientID { return clientID }

        let html = try await getString(URL(string: "https://soundcloud.com/")!)
        // The web player now embeds its expiring API client in a hydratable
        // payload rather than a `client_id` constant in a script bundle.
        if let id = firstMatch(
            "\"apiClient\"\\s*,\\s*\"data\"\\s*:\\s*\\{\\s*\"id\"\\s*:\\s*\"([A-Za-z0-9]{20,})\"",
            in: html
        ) {
            clientID = id
            return id
        }
        let scripts = matches(#"https://a-v2\.sndcdn\.com/assets/[^"']+\.js"#, in: html)
        for script in scripts.prefix(6) {
            guard let url = URL(string: script) else { continue }
            guard let javascript = try? await getString(url) else { continue }
            if let id = firstMatch(
                #"client_id\s*[:=]\s*["']([A-Za-z0-9]{20,})["']"#,
                in: javascript
            ) {
                clientID = id
                return id
            }
        }

        if let id = firstMatch(
            #"client_id\s*[:=]\s*["']([A-Za-z0-9]{20,})["']"#,
            in: html
        ) {
            clientID = id
            return id
        }

        throw ProviderError.unavailable(
            "SoundCloud did not expose a client ID. Try again later."
        )
    }

    private func getString(_ url: URL) async throws -> String {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { throw ProviderError.badResponse }
        return String(decoding: data, as: UTF8.self)
    }

    private func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let matchRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[matchRange])
    }

    private func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            return String(text[matchRange])
        }
    }
}

extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
