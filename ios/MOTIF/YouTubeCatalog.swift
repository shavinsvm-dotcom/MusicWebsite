import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// YouTube Music's InnerTube catalog, ported from Liner's `@liner/ytmusic`.
/// Search runs the mixed, song and video searches together and merges them the
/// way the desktop app does; album names are read from the row's album link
/// instead of a placeholder, so a saved song never becomes "YouTube Music".
actor YouTubeCatalog {
    struct ClientProfile: Sendable {
        let name: String
        let version: String
        let clientID: String
        let origin: String
        let userAgent: String
    }

    static let webRemix = ClientProfile(
        name: "WEB_REMIX",
        version: "1.20260911.08.00",
        clientID: "67",
        origin: "https://music.youtube.com",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    )

    static let web = ClientProfile(
        name: "WEB",
        version: "2.20260910.00.00",
        clientID: "1",
        origin: "https://www.youtube.com",
        userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    )

    private enum SearchFilter: String {
        case track
        case video
        case artist
        case album
        case playlist

        var params: String {
            switch self {
            case .track: return "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
            case .video: return "EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D"
            case .artist: return "EgWKAQIgAWoKEAkQBRAKEAMQBA%3D%3D"
            case .album: return "EgWKAQIYAWoKEAkQBRAKEAMQBA%3D%3D"
            case .playlist: return "EgWKAQIoAWoKEAkQBRAKEAMQBA%3D%3D"
            }
        }
    }

    private struct SearchEntry {
        let track: CatalogTrack?
        let collection: CatalogCollection?
    }

    private struct ParsedItem {
        var track: CatalogTrack?
        var collection: CatalogCollection?
    }

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        // Catalog and streaming work on cellular; downloads are the only
        // Wi-Fi-only transfers.
        configuration.allowsCellularAccess = true
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        configuration.httpAdditionalHeaders = [
            "User-Agent": YouTubeCatalog.webRemix.userAgent,
            "Accept-Language": "en-US,en;q=0.9"
        ]
        session = URLSession(configuration: configuration)
    }

    // MARK: - Search

    func search(_ rawQuery: String) async throws -> CatalogSearchResults {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 1 else { return CatalogSearchResults() }

        async let mixedTask = rawSearch(query, filter: nil)
        async let trackTask = rawSearch(query, filter: .track)
        async let videoTask = rawSearch(query, filter: .video)

        var mixed: [SearchEntry] = []
        var tracks: [SearchEntry] = []
        var videos: [SearchEntry] = []
        var firstError: Error?

        do { mixed = try await mixedTask } catch { firstError = error }
        do { tracks = try await trackTask } catch {
            if firstError == nil { firstError = error }
        }
        do { videos = try await videoTask } catch {
            if firstError == nil { firstError = error }
        }

        if mixed.isEmpty, tracks.isEmpty, videos.isEmpty, let firstError {
            throw firstError
        }
        return mergeSearch(
            query: query,
            mixed: mixed,
            tracks: tracks,
            videos: videos
        )
    }

    /// A typed search (artist / album / playlist) keeps the typed rows first
    /// and adds the matching top result, exactly like Liner's `searchTyped`.
    func search(_ rawQuery: String, type: CatalogKind) async throws -> CatalogSearchResults {
        guard type != .track else { return try await search(rawQuery) }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return CatalogSearchResults() }

        let filter: SearchFilter
        switch type {
        case .artist: filter = .artist
        case .album: filter = .album
        case .playlist: filter = .playlist
        case .track: filter = .track
        }
        async let mixedTask = rawSearch(query, filter: nil)
        async let typedTask = rawSearch(query, filter: filter)
        var mixed: [SearchEntry] = []
        var typed: [SearchEntry] = []
        do { mixed = try await mixedTask } catch {}
        do { typed = try await typedTask } catch {}
        if mixed.isEmpty, typed.isEmpty, type != .track {
            return try await search(query)
        }

        var result = CatalogSearchResults()
        var seen = Set<String>()
        func add(_ entry: SearchEntry) {
            let key: String
            if let track = entry.track { key = "track:\(track.id)" }
            else if let collection = entry.collection { key = "collection:\(collection.id)" }
            else { return }
            guard seen.insert(key).inserted else { return }
            if let track = entry.track { result.tracks.append(track) }
            if let collection = entry.collection { result.collections.append(collection) }
        }
        if let top = mixed.first, let collection = top.collection, collection.kind == type {
            add(top)
        }
        typed.forEach(add)
        return result
    }

    private func mergeSearch(
        query: String,
        mixed: [SearchEntry],
        tracks: [SearchEntry],
        videos: [SearchEntry]
    ) -> CatalogSearchResults {
        var entries: [SearchEntry] = []
        var seen = Set<String>()

        func add(_ entry: SearchEntry) {
            let key: String
            if let track = entry.track { key = "track:\(track.id)" }
            else if let collection = entry.collection { key = "collection:\(collection.id)" }
            else { return }
            guard seen.insert(key).inserted else { return }
            entries.append(entry)
        }

        func qualified(_ entry: SearchEntry) -> Bool {
            guard let track = entry.track else { return false }
            return SearchText.matchesQueryWell(
                query: query,
                title: track.title,
                artists: TrackMatching.artistNames(track.artist)
            ) && !SearchText.isJunkVideo(title: track.title, query: query)
        }

        let topResult = mixed.first
        if let topResult, topResult.track == nil { add(topResult) }
        tracks.filter(qualified).forEach(add)
        mixed.forEach(add)
        if let topResult, topResult.track != nil, qualified(topResult) { add(topResult) }
        videos.filter(qualified).forEach(add)
        tracks.forEach(add)

        var foundTracks: [CatalogTrack] = []
        var foundCollections: [CatalogCollection] = []
        for entry in entries {
            if let track = entry.track {
                guard !track.unavailable else { continue }
                foundTracks.append(track)
            }
            if let collection = entry.collection {
                foundCollections.append(collection)
            }
        }

        var result = CatalogSearchResults()
        result.tracks = Array(CatalogSearchRanking
            .dedupeRepeatedRecordings(foundTracks)
            .prefix(30))
        result.collections = Array(foundCollections.prefix(16))
        return result
    }

    private func rawSearch(_ query: String, filter: SearchFilter?) async throws -> [SearchEntry] {
        var body: [String: Any] = ["query": query]
        if let filter { body["params"] = filter.params }
        let response = try await request("search", body: body)
        return parseSearchEntries(response)
    }

    // MARK: - Search parsing

    private func parseSearchEntries(_ response: [String: Any]) -> [SearchEntry] {
        var entries: [SearchEntry] = []
        var seen = Set<String>()

        func add(_ item: ParsedItem) {
            let key: String
            if let track = item.track { key = "track:\(track.id)" }
            else if let collection = item.collection { key = "collection:\(collection.id)" }
            else { return }
            guard seen.insert(key).inserted else { return }
            entries.append(SearchEntry(track: item.track, collection: item.collection))
        }

        let tabs = array(record(record(response["contents"])?["tabbedSearchResultsRenderer"])?["tabs"])
        let firstTab = tabs.compactMap(record).first
        let tabContent = record(record(firstTab?["tabRenderer"])?["content"])
        let sections = array(record(tabContent?["sectionListRenderer"])?["contents"]).compactMap(record)

        for section in sections {
            if let card = record(section["musicCardShelfRenderer"]) {
                if let cardItem = mapCard(card) { add(cardItem) }
                let fallback = cardFallbackArtists(card)
                for child in array(card["contents"]) {
                    if let item = mapSearchItem(child, fallbackArtists: fallback) { add(item) }
                }
                continue
            }
            if let shelf = record(section["musicShelfRenderer"]) {
                for child in array(shelf["contents"]) {
                    if let item = mapSearchItem(child, fallbackArtists: []) { add(item) }
                }
            }
            if let itemSection = record(section["itemSectionRenderer"]) {
                for child in array(itemSection["contents"]) {
                    if let item = mapSearchItem(child, fallbackArtists: []) { add(item) }
                }
            }
        }

        if entries.isEmpty {
            walk(response) { record in
                if record["musicCardShelfRenderer"] != nil {
                    if let item = mapSearchItem(record, fallbackArtists: []) { add(item) }
                } else if record["musicResponsiveListItemRenderer"] != nil {
                    if let item = mapSearchItem(record, fallbackArtists: []) { add(item) }
                }
                return false
            }
        }
        return entries
    }

    private func cardFallbackArtists(_ card: [String: Any]) -> [String] {
        let titleRun = runs(card["title"]).first
        if let browse = browseEndpoint(titleRun) ?? browseEndpoint(card),
           pageType(browse) == "MUSIC_PAGE_TYPE_ARTIST",
           let name = text(card["title"]) {
            return [name]
        }
        return runsToArtists(runs(card["subtitle"])).map { $0.name }
    }

    private func mapSearchItem(_ raw: Any, fallbackArtists: [String]) -> ParsedItem? {
        if let outer = record(raw), let card = record(outer["musicCardShelfRenderer"]) {
            return mapCard(card)
        }
        if let track = mapTrack(raw, fallbackArtists: fallbackArtists) {
            return ParsedItem(track: track)
        }
        if let collection = mapRowCollection(raw) {
            return ParsedItem(collection: collection)
        }
        if let outer = record(raw),
           text(outer["title"]) != nil,
           outer["onTap"] != nil || outer["buttons"] != nil {
            return mapCard(outer)
        }
        return nil
    }

    private func mapCard(_ card: [String: Any]) -> ParsedItem? {
        guard let title = text(card["title"]), !title.isEmpty else { return nil }
        let titleRun = runs(card["title"]).first
        let browse = endpointFrom(card, titleRun: titleRun, kind: "browseEndpoint", idKey: "browseId")
        let watch = endpointFrom(card, titleRun: titleRun, kind: "watchEndpoint", idKey: "videoId")
        let subtitleRuns = runs(card["subtitle"])
        let cover = coverURL(card["thumbnail"])
        let type = pageType(browse)

        if type == "MUSIC_PAGE_TYPE_ARTIST", let browseID = browse?["browseId"] as? String {
            return ParsedItem(collection: CatalogCollection(
                id: "yt_artist:\(browseID)",
                browseID: browseID,
                kind: .artist,
                source: .youtube,
                title: title,
                subtitle: "Artist",
                artworkURL: cover,
                trackCount: nil,
                verified: hasVerifiedBadge(card)
            ))
        }
        if type == "MUSIC_PAGE_TYPE_ALBUM", let browseID = browse?["browseId"] as? String {
            let artists = runsToArtists(subtitleRuns, acceptUserChannel: false).map { $0.name }
            return ParsedItem(collection: CatalogCollection(
                id: "yt_album:\(browseID)",
                browseID: browseID,
                kind: .album,
                source: .youtube,
                title: title,
                subtitle: artists.isEmpty ? "Album" : artists.joined(separator: ", "),
                artworkURL: cover,
                trackCount: nil,
                year: yearFromRuns(subtitleRuns)
            ))
        }
        if type == "MUSIC_PAGE_TYPE_PLAYLIST", let browseID = browse?["browseId"] as? String {
            let author = subtitleRuns.compactMap { $0["text"] as? String }
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty && $0 != "•" }
            return ParsedItem(collection: CatalogCollection(
                id: "yt_playlist:\(browseID)",
                browseID: browseID,
                kind: .playlist,
                source: .youtube,
                title: title,
                subtitle: author ?? "Playlist",
                artworkURL: cover,
                trackCount: nil
            ))
        }
        if let videoID = watch?["videoId"] as? String {
            let linked = runsToArtists(subtitleRuns)
            let artists = linked.isEmpty
                ? plainSubtitleArtists(subtitleRuns)
                : linked
            let album = albumFromRuns(subtitleRuns)
            return ParsedItem(track: CatalogTrack(
                id: "yt:\(videoID)",
                source: .youtube,
                providerTrackID: "yt:\(videoID)",
                title: title,
                artist: artists.isEmpty ? "Unknown artist" : artists.map(\.name).joined(separator: ", "),
                album: album ?? "",
                duration: durationFromRuns(subtitleRuns),
                artworkURL: cover,
                pageURL: watchPageURL(videoID),
                year: yearFromRuns(subtitleRuns),
                plays: playsFromRuns(subtitleRuns),
                explicit: hasExplicitBadge(card),
                verified: hasVerifiedBadge(card)
                    || isOfficialVideoType(videoType(in: card))
            ))
        }
        return nil
    }

    private func mapTrack(
        _ raw: Any,
        fallbackArtists: [String],
        verifiedByDefault: Bool = false
    ) -> CatalogTrack? {
        let outer = record(raw) ?? [:]
        let renderer = record(outer["musicResponsiveListItemRenderer"]) ?? outer
        let columns = array(renderer["flexColumns"]).compactMap(record)
        guard let titleColumn = columns.first else { return nil }
        let titleText = record(titleColumn["musicResponsiveListItemFlexColumnRenderer"])?["text"]
        guard let title = text(titleText), !title.isEmpty else { return nil }
        let titleRun = runs(titleText).first
        guard let videoID = watchID(renderer) ?? watchID(titleRun) else { return nil }

        if isUnplayableRow(renderer) { return nil }

        let metadataRuns = columns.dropFirst().flatMap { column -> [[String: Any]] in
            runs(record(column["musicResponsiveListItemFlexColumnRenderer"])?["text"])
        }
        let fixed = array(renderer["fixedColumns"]).compactMap(record).flatMap { column in
            runs(record(column["musicResponsiveListItemFixedColumnRenderer"])?["text"])
        }
        let linked = runsToArtists(metadataRuns).map { $0.name }
        let artists = linked.isEmpty
            ? (fallbackArtists.isEmpty ? plainArtistNames(metadataRuns) : fallbackArtists)
            : linked
        let album = albumFromRuns(metadataRuns) ?? albumHeuristic(metadataRuns)
        let officialVideoType = videoType(in: renderer)

        return CatalogTrack(
            id: "yt:\(videoID)",
            source: .youtube,
            providerTrackID: "yt:\(videoID)",
            title: title,
            artist: artists.isEmpty ? "Unknown artist" : artists.joined(separator: ", "),
            album: album,
            duration: durationFromRuns(metadataRuns) > 0
                ? durationFromRuns(metadataRuns)
                : durationFromRuns(fixed),
            artworkURL: coverURL(renderer["thumbnail"])
                ?? URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"),
            pageURL: watchPageURL(videoID),
            year: yearFromRuns(metadataRuns),
            plays: playsFromRuns(metadataRuns),
            explicit: hasExplicitBadge(renderer),
            audioVariant: officialVideoType == "MUSIC_VIDEO_TYPE_OMV"
                ? "music-video"
                : nil,
            verified: verifiedByDefault
                || isOfficialVideoType(officialVideoType)
                || hasVerifiedBadge(renderer)
        )
    }

    private func mapRowCollection(_ raw: Any) -> CatalogCollection? {
        let outer = record(raw) ?? [:]
        let renderer = record(outer["musicResponsiveListItemRenderer"]) ?? outer
        let columns = array(renderer["flexColumns"]).compactMap(record)
        guard let titleColumn = columns.first else { return nil }
        let titleText = record(titleColumn["musicResponsiveListItemFlexColumnRenderer"])?["text"]
        guard let title = text(titleText), !title.isEmpty else { return nil }
        let titleRun = runs(titleText).first
        guard let browse = browseEndpoint(renderer) ?? browseEndpoint(titleRun),
              let browseID = browse["browseId"] as? String,
              let type = pageType(browse)
        else { return nil }

        let metadata = columns.dropFirst().compactMap { column in
            text(record(column["musicResponsiveListItemFlexColumnRenderer"])?["text"])
        }
        let metadataRuns = columns.dropFirst().flatMap { column -> [[String: Any]] in
            runs(record(column["musicResponsiveListItemFlexColumnRenderer"])?["text"])
        }
        let kind: CatalogKind
        let prefix: String
        switch type {
        case "MUSIC_PAGE_TYPE_ARTIST":
            kind = .artist
            prefix = "yt_artist"
        case "MUSIC_PAGE_TYPE_ALBUM":
            kind = .album
            prefix = "yt_album"
        case "MUSIC_PAGE_TYPE_PLAYLIST":
            kind = .playlist
            prefix = "yt_playlist"
        default:
            return nil
        }

        let artistNames = runsToArtists(metadataRuns).map { $0.name }
        let segments = metadataSegments(metadata)
        var subtitle = artistNames.joined(separator: ", ")
        if subtitle.isEmpty {
            subtitle = kind == .album || kind == .playlist
                ? segments.first ?? kind.rawValue
                : segments.first ?? "Artist"
        }
        let countText = metadata.joined(separator: " • ")
        return CatalogCollection(
            id: "\(prefix):\(browseID)",
            browseID: browseID,
            kind: kind,
            source: .youtube,
            title: title,
            subtitle: subtitle,
            artworkURL: coverURL(renderer["thumbnail"]),
            trackCount: trackCount(in: countText),
            year: kind == .album ? yearFromRuns(metadataRuns) : nil,
            verified: kind == .artist ? hasVerifiedBadge(renderer) : nil
        )
    }

    // MARK: - Home

    /// Liner's home browse: one request returns the Listen again, Quick picks
    /// and Trending shelves, so first open does not fan out into a search per
    /// seed artist.
    func home(limit: Int = 12) async throws -> CatalogHighlights {
        LaunchTrace.mark("home request started")
        let response = try await request("browse", body: ["browseId": "FEmusic_home"])
        LaunchTrace.mark("home response received")
        var highlights = CatalogHighlights()
        var seenTracks = Set<String>()
        var seenCollections = Set<String>()

        walk(response) { node in
            guard let carousel = node["musicCarouselShelfRenderer"] as? [String: Any] else {
                return false
            }
            if let header = record(record(carousel["header"])?["musicCarouselShelfBasicHeaderRenderer"]),
               let title = text(record(header["title"])) {
                LaunchTrace.mark("home shelf \(title)")
            }
            for raw in array(carousel["contents"]) {
                if let track = mapTrack(raw, fallbackArtists: []),
                   seenTracks.insert(track.id).inserted {
                    highlights.tracks.append(track)
                } else if let collection = mapHomeCollection(raw),
                          seenCollections.insert(collection.id).inserted {
                    switch collection.kind {
                    case .artist: highlights.artists.append(collection)
                    case .album: highlights.albums.append(collection)
                    default: break
                    }
                }
            }
            return true
        }

        highlights.tracks = Array(highlights.tracks.prefix(limit * 2))
        highlights.artists = Array(highlights.artists.prefix(limit))
        highlights.albums = Array(highlights.albums.prefix(limit))
        LaunchTrace.mark("home parsed \(highlights.tracks.count) tracks")
        return highlights
    }

    private func mapHomeCollection(_ raw: Any) -> CatalogCollection? {
        let outer = record(raw) ?? [:]
        let item = record(outer["musicTwoRowItemRenderer"]) ?? outer
        guard let title = text(item["title"]), !title.isEmpty else { return nil }
        let titleRun = runs(item["title"]).first
        guard let endpoint = browseEndpoint(titleRun) ?? browseEndpoint(item),
              let browseID = endpoint["browseId"] as? String,
              let type = pageType(endpoint)
        else { return nil }

        let subtitle = text(item["subtitle"]) ?? ""
        let artwork = coverURL(item["thumbnailRenderer"]) ?? coverURL(item["thumbnail"])
        switch type {
        case "MUSIC_PAGE_TYPE_ARTIST":
            return CatalogCollection(
                id: "yt_artist:\(browseID)",
                browseID: browseID,
                kind: .artist,
                source: .youtube,
                title: title,
                subtitle: subtitle.isEmpty ? "Artist" : subtitle,
                artworkURL: artwork,
                trackCount: nil,
                verified: hasVerifiedBadge(item)
            )
        case "MUSIC_PAGE_TYPE_ALBUM":
            return CatalogCollection(
                id: "yt_album:\(browseID)",
                browseID: browseID,
                kind: .album,
                source: .youtube,
                title: title,
                subtitle: subtitle.isEmpty ? "Album" : subtitle,
                artworkURL: artwork,
                trackCount: nil
            )
        case "MUSIC_PAGE_TYPE_PLAYLIST":
            return CatalogCollection(
                id: "yt_playlist:\(browseID)",
                browseID: browseID,
                kind: .playlist,
                source: .youtube,
                title: title,
                subtitle: subtitle.isEmpty ? "Playlist" : subtitle,
                artworkURL: artwork,
                trackCount: nil
            )
        default:
            return nil
        }
    }

    // MARK: - Details

    func details(for collection: CatalogCollection) async throws -> CatalogCollectionDetails {
        guard collection.source == .youtube else {
            throw CatalogError.unsupportedSource
        }
        if collection.kind == .artist {
            let artist = try await artist(for: collection)
            return CatalogCollectionDetails(
                collection: artist.collection,
                tracks: artist.tracks,
                artist: artist.collection.title,
                description: artist.bio,
                trackCount: artist.tracks.count
            )
        }

        let browseID = try await resolveBrowseID(collection.browseID)
        let response = try await request("browse", body: ["browseId": browseID])
        let header = findFirst(response, "musicResponsiveHeaderRenderer")
        let headerTitle = text(record(header?["title"]))
        let headerArtists = runsToArtists(runs(record(header?["straplineTextOne"])))
            .map { $0.name }
        let headerArtist = headerArtists.joined(separator: ", ")
        let year = yearFromRuns(runs(record(header?["subtitle"])))
        let cover = coverURL(record(header?["thumbnail"])) ?? collection.artworkURL
        let count = trackCount(in: text(record(header?["secondSubtitle"])) ?? "")
        let description = text(record(header?["description"]))
        let author = headerArtists.first
        let album = collection.kind == .album ? (headerTitle ?? collection.title) : nil

        var tracks = parseCollectionTracks(
            response,
            fallbackArtist: collection.isArtist ? collection.title : headerArtist,
            fallbackAlbum: album,
            artwork: cover
        )

        var token = continuationToken(response)
        var pages = 0
        while let current = token, pages < 3 {
            guard let page = try? await request("browse", body: ["continuation": current]) else {
                break
            }
            tracks.append(contentsOf: parseCollectionTracks(
                page,
                fallbackArtist: collection.isArtist ? collection.title : headerArtist,
                fallbackAlbum: album,
                artwork: cover
            ))
            token = continuationToken(page)
            pages += 1
        }

        var seen = Set<String>()
        tracks = tracks.filter { seen.insert($0.id).inserted }
        for index in tracks.indices {
            tracks[index] = tracks[index].withTrackNumber(index + 1)
        }
        guard !tracks.isEmpty || collection.isArtist else {
            throw CatalogError.notFound
        }

        let enriched = CatalogCollection(
            id: collection.id,
            browseID: collection.browseID,
            kind: collection.kind,
            source: collection.source,
            title: headerTitle ?? collection.title,
            subtitle: headerArtist.isEmpty ? collection.subtitle : headerArtist,
            artworkURL: cover,
            trackCount: count ?? tracks.count,
            year: year ?? collection.year
        )
        return CatalogCollectionDetails(
            collection: enriched,
            tracks: tracks,
            year: year,
            coverURL: cover,
            artist: headerArtist.isEmpty ? nil : headerArtist,
            author: author,
            description: description,
            trackCount: count ?? tracks.count
        )
    }

    private func parseCollectionTracks(
        _ response: [String: Any],
        fallbackArtist: String? = nil,
        fallbackAlbum: String? = nil,
        artwork: URL? = nil
    ) -> [CatalogTrack] {
        var tracks: [CatalogTrack] = []
        var seen = Set<String>()
        walk(response) { record in
            guard record["musicResponsiveListItemRenderer"] != nil else { return false }
            guard let track = mapTrack(
                record,
                fallbackArtists: fallbackArtist.map { [$0] } ?? [],
                verifiedByDefault: true
            ) else { return false }
            guard seen.insert(track.id).inserted else { return false }
            var value = track
            if value.album.isEmpty, let fallbackAlbum {
                value = value.withAlbum(fallbackAlbum)
            }
            if value.artworkURL == nil {
                value = value.withArtwork(artwork)
            }
            tracks.append(value)
            return false
        }
        return tracks
    }

    private func resolveBrowseID(_ browseID: String) async throws -> String {
        guard browseID.hasPrefix("OLAK5uy_") else { return browseID }
        let body = try await request("browse", body: ["browseId": "VL\(browseID)"])
        let raw = String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        guard let range = raw.range(of: #"MPREb_[\w-]+"#, options: .regularExpression) else {
            throw CatalogError.notFound
        }
        return String(raw[range])
    }

    // MARK: - Artists

    func artist(for collection: CatalogCollection) async throws -> CatalogArtistDetails {
        guard collection.source == .youtube else { throw CatalogError.unsupportedSource }
        let artistID = collection.browseID
        let response = try await request("browse", body: ["browseId": artistID])
        let header = artistHeader(response)
        guard let name = text(record(header?["title"])) else {
            throw CatalogError.notFound
        }
        let monthlyListeners = monthlyListenersText(header)
        let followers = SearchText.parseMonthlyListenersCount(
            text(record(record(header?["subscriptionButton"])?["subscribeButtonRenderer"])?["subscriberCountText"])
        )
        let bio = text(record(header?["description"]))
        let cover = coverURL(record(header?["thumbnail"]))
            ?? collection.artworkURL

        var tracks: [CatalogTrack] = []
        if let topSongs = artistTopSongsBrowse(response) {
            var body: [String: Any] = ["browseId": topSongs.browseId]
            if let params = topSongs.params { body["params"] = params }
            if let answer = try? await request("browse", body: body) {
                tracks = parseCollectionTracks(answer, fallbackArtist: name)
            }
        }
        if tracks.isEmpty {
            tracks = parseCollectionTracks(response, fallbackArtist: name)
        }
        if tracks.isEmpty, let channelID = channelID(in: response, fallback: artistID) {
            tracks = (try? await channelUploads(channelID: channelID, artistName: name)) ?? []
        }

        var albums: [CatalogCollection] = []
        var singles: [CatalogCollection] = []
        for carousel in releaseCarousels(response) {
            let releases = array(carousel.carousel["contents"]).compactMap(record)
                .compactMap { mapReleaseItem($0, isSingle: carousel.kind == "singles") }
            if carousel.kind == "albums" { albums.append(contentsOf: releases) }
            else { singles.append(contentsOf: releases) }
        }
        for browse in discographyBrowses(response) {
            var body: [String: Any] = ["browseId": browse.browseId]
            if let params = browse.params { body["params"] = params }
            guard let answer = try? await request("browse", body: body) else { continue }
            let releases = discographyItems(answer).compactMap {
                mapReleaseItem($0, isSingle: browse.kind == "singles")
            }
            if browse.kind == "albums" { albums.append(contentsOf: releases) }
            else { singles.append(contentsOf: releases) }
        }
        var seenAlbums = Set<String>()
        albums = albums.filter { seenAlbums.insert($0.id).inserted }
        var seenSingles = Set<String>()
        singles = singles.filter { seenSingles.insert($0.id).inserted }

        let page = CatalogCollection(
            id: collection.id,
            browseID: artistID,
            kind: .artist,
            source: .youtube,
            title: name,
            subtitle: monthlyListeners ?? collection.subtitle,
            artworkURL: cover,
            trackCount: tracks.count,
            verified: hasVerifiedBadge(header ?? [:])
        )
        return CatalogArtistDetails(
            collection: page,
            tracks: tracks,
            albums: albums,
            singles: singles,
            bio: bio,
            monthlyListeners: monthlyListeners
        )
    }

    private func artistHeader(_ body: [String: Any]) -> [String: Any]? {
        findFirst(body, "musicImmersiveHeaderRenderer")
            ?? findFirst(body, "musicVisualHeaderRenderer")
            ?? findFirst(body, "musicHeaderRenderer")
            ?? findFirst(body, "musicResponsiveHeaderRenderer")
    }

    private func monthlyListenersText(_ header: [String: Any]?) -> String? {
        guard let header else { return nil }
        if let direct = text(record(header["monthlyListenerCount"])) { return direct }
        let label = text(record(record(record(header["monthlyListenerCount"])?["accessibility"])?["accessibilityData"]))
        if let label, !label.isEmpty { return label }
        let pattern = #"[\d.,]+[KMBkmb]?\s*(?:monthly (?:audience|listeners)|слушателей за месяц|слухачів за місяць)"#
        for key in ["subtitle", "secondSubtitle"] {
            if let value = text(record(header[key])),
               let range = value.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                return String(value[range])
            }
        }
        return nil
    }

    private func artistTopSongsBrowse(_ body: [String: Any]) -> (browseId: String, params: String?)? {
        var found: (browseId: String, params: String?)?
        walk(body) { node in
            guard found == nil else { return true }
            guard let shelf = node["musicShelfRenderer"] as? [String: Any] else { return false }
            let titleRun = runs(shelf["title"]).first
            let endpoint = browseEndpoint(titleRun)
                ?? record(record(shelf["bottomEndpoint"])?["browseEndpoint"])
            guard let browseID = endpoint?["browseId"] as? String else { return false }
            found = (browseID, endpoint?["params"] as? String)
            return true
        }
        return found
    }

    private struct ReleaseCarousel {
        let kind: String
        let carousel: [String: Any]
    }

    private func releaseCarousels(_ body: [String: Any]) -> [ReleaseCarousel] {
        var found: [ReleaseCarousel] = []
        walk(body) { node in
            guard let carousel = node["musicCarouselShelfRenderer"] as? [String: Any] else {
                return false
            }
            let header = record(record(carousel["header"])?["musicCarouselShelfBasicHeaderRenderer"])
            let title = text(record(header?["title"]))?.lowercased()
            if title == "albums" {
                found.append(ReleaseCarousel(kind: "albums", carousel: carousel))
            } else if title == "singles & eps" {
                found.append(ReleaseCarousel(kind: "singles", carousel: carousel))
            }
            return true
        }
        return found
    }

    private struct DiscographyBrowse {
        let kind: String
        let browseId: String
        let params: String?
    }

    private func discographyBrowses(_ body: [String: Any]) -> [DiscographyBrowse] {
        var found: [DiscographyBrowse] = []
        for entry in releaseCarousels(body) {
            let header = record(record(entry.carousel["header"])?["musicCarouselShelfBasicHeaderRenderer"])
            let titleEndpoint = browseEndpoint(runs(record(header?["title"])).first)
            let more = record(record(record(header?["moreContentButton"])?["buttonRenderer"])?["navigationEndpoint"])
            let endpoint = titleEndpoint ?? record(more?["browseEndpoint"])
            guard pageType(endpoint) == "MUSIC_PAGE_TYPE_ARTIST_DISCOGRAPHY",
                  let browseID = endpoint?["browseId"] as? String
            else { continue }
            found.append(DiscographyBrowse(
                kind: entry.kind,
                browseId: browseID,
                params: endpoint?["params"] as? String
            ))
        }
        return found
    }

    private func discographyItems(_ body: [String: Any]) -> [Any] {
        var items: [Any] = []
        walk(body) { record in
            guard let grid = record["gridRenderer"] as? [String: Any] else { return false }
            items.append(contentsOf: array(grid["items"]))
            return true
        }
        return items
    }

    private func mapReleaseItem(_ raw: Any, isSingle: Bool) -> CatalogCollection? {
        let item = record(record(raw)?["musicTwoRowItemRenderer"]) ?? record(raw)
        guard let item, let title = text(item["title"]) else { return nil }
        let titleRun = runs(item["title"]).first
        let endpoint = browseEndpoint(titleRun) ?? browseEndpoint(item)
        guard pageType(endpoint) == "MUSIC_PAGE_TYPE_ALBUM",
              let browseID = endpoint?["browseId"] as? String
        else { return nil }
        return CatalogCollection(
            id: "yt_album:\(browseID)",
            browseID: browseID,
            kind: .album,
            source: .youtube,
            title: title,
            subtitle: isSingle ? "Single" : "Album",
            artworkURL: coverURL(item["thumbnailRenderer"]) ?? coverURL(item["thumbnail"]),
            trackCount: nil,
            year: yearFromRuns(runs(item["subtitle"]))
        )
    }

    private func channelID(in body: [String: Any], fallback: String) -> String? {
        if let linked = findFirst(body, "subscribeButtonRenderer")?["channelId"] as? String,
           linked.range(of: #"^UC[\w-]{22}$"#, options: .regularExpression) != nil {
            return linked
        }
        return fallback.range(of: #"^UC[\w-]{22}$"#, options: .regularExpression) != nil
            ? fallback
            : nil
    }

    private func channelUploads(channelID: String, artistName: String) async throws -> [CatalogTrack] {
        let uploadsID = "VLUU" + String(channelID.dropFirst(2))
        let body = try await request(
            "browse",
            body: ["browseId": uploadsID],
            profile: YouTubeCatalog.web
        )
        var tracks: [CatalogTrack] = []
        walk(body) { node in
            guard let lockup = node["lockupViewModel"] as? [String: Any] else { return false }
            guard (lockup["contentType"] as? String) == "LOCKUP_CONTENT_TYPE_VIDEO",
                  let videoID = lockup["contentId"] as? String,
                  let metadata = record(record(lockup["metadata"])?["lockupMetadataViewModel"]),
                  let title = text(record(metadata["title"])?["content"])
            else { return false }
            tracks.append(CatalogTrack(
                id: "yt:\(videoID)",
                source: .youtube,
                providerTrackID: "yt:\(videoID)",
                title: title,
                artist: artistName,
                album: "",
                duration: lockupDuration(lockup),
                artworkURL: URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"),
                pageURL: watchPageURL(videoID)
            ))
            return false
        }
        return tracks
    }

    private func lockupDuration(_ lockup: [String: Any]) -> Double {
        var found: Double = 0
        walk(lockup["contentImage"] ?? [:]) { record in
            guard let badge = record["thumbnailBadgeViewModel"] as? [String: Any],
                  let text = badge["text"] as? String,
                  let value = duration(from: text)
            else { return false }
            found = value
            return true
        }
        return found
    }

    // MARK: - Tracks, queue and radio

    func track(id: String) async throws -> CatalogTrack {
        let videoID = id.hasPrefix("yt:") ? String(id.dropFirst(3)) : id
        if let body = try? await request("next", body: ["videoId": videoID]),
           let item = queueItems(body).first(where: {
               record(record($0)?["playlistPanelVideoRenderer"])?["selected"] as? Bool == true
           }) ?? queueItems(body).first(where: {
               record(record($0)?["playlistPanelVideoRenderer"])?["videoId"] as? String == videoID
           }),
           let track = mapQueueTrack(item) {
            return track
        }
        let results = try? await search(videoID)
        if let match = results?.tracks.first(where: { $0.providerTrackID == "yt:\(videoID)" }) {
            return match
        }
        throw CatalogError.notFound
    }

    func tracks(ids: [String]) async throws -> [CatalogTrack] {
        let clean = Array(Set(ids.map {
            $0.hasPrefix("yt:") ? String($0.dropFirst(3)) : $0
        }))
        guard !clean.isEmpty else { return [] }

        var batches: [[String]] = []
        var start = 0
        while start < clean.count {
            batches.append(Array(clean[start..<min(start + 50, clean.count)]))
            start += 50
        }

        var tracks: [CatalogTrack] = []
        for batch in batches {
            guard let body = try? await request(
                "music/get_queue",
                body: ["videoIds": batch]
            ) else { continue }
            tracks.append(contentsOf: queueDataItems(body).compactMap(mapQueueTrack))
        }
        return tracks
    }

    func radio(id: String, limit: Int = 25) async throws -> [CatalogTrack] {
        let videoID = id.hasPrefix("yt:") ? String(id.dropFirst(3)) : id
        var items = queueItems(
            try await request("next", body: [
                "videoId": videoID,
                "playlistId": "RDAMVM\(videoID)"
            ])
        )
        if items.isEmpty {
            items = queueItems(try await request("next", body: ["videoId": videoID]))
        }
        var tracks: [CatalogTrack] = []
        for raw in items {
            if let track = mapQueueTrack(raw) { tracks.append(track) }
            if tracks.count >= limit { break }
        }
        return tracks
    }

    private func queueItems(_ response: [String: Any]) -> [Any] {
        let contents = record(response["contents"])
        let singleColumn = record(contents?["singleColumnMusicWatchNextResultsRenderer"])
        let watchNext = record(record(record(singleColumn?["tabbedRenderer"])?["watchNextTabbedResultsRenderer"]))
        for tab in array(watchNext?["tabs"]).compactMap(record) {
            let queue = record(record(record(tab["tabRenderer"])?["content"])?["musicQueueRenderer"])
            let panel = array(record(record(queue?["content"])?["playlistPanelRenderer"])?["contents"])
            if !panel.isEmpty { return panel }
        }
        let direct = array(record(record(singleColumn?["playlistPanelRenderer"]))?["contents"])
        if !direct.isEmpty { return direct }
        let twoColumn = record(contents?["twoColumnWatchNextResults"])
        return array(record(record(twoColumn?["playlist"])?["playlist"])?["contents"])
    }

    private func queueDataItems(_ response: [String: Any]) -> [Any] {
        array(response["queueDatas"]).compactMap(record).compactMap { data in
            let content = record(data["content"])
            if let wrapped = record(record(content?["playlistPanelVideoWrapperRenderer"])?["primaryRenderer"]) {
                return wrapped
            }
            return content
        }
    }

    private func mapQueueTrack(_ raw: Any) -> CatalogTrack? {
        let renderer = record(record(raw)?["playlistPanelVideoRenderer"]) ?? record(raw)
        guard let renderer,
              let videoID = renderer["videoId"] as? String,
              let title = text(renderer["title"])
        else { return nil }

        let byline = record(renderer["longBylineText"])
            ?? record(renderer["shortBylineText"])
            ?? record(renderer["bylineText"])
        let bylineRuns = runs(byline)
        var artists = runsToArtists(bylineRuns).map { $0.name }
        if artists.isEmpty {
            if let plain = text(byline) {
                artists = [plain.components(separatedBy: "•").first?
                    .trimmingCharacters(in: .whitespaces) ?? plain]
            } else {
                artists = ["Unknown artist"]
            }
        }
        let durationText = text(renderer["lengthText"]) ?? text(renderer["duration"]) ?? ""
        return CatalogTrack(
            id: "yt:\(videoID)",
            source: .youtube,
            providerTrackID: "yt:\(videoID)",
            title: title,
            artist: artists.joined(separator: ", "),
            album: albumFromRuns(bylineRuns) ?? "",
            duration: duration(from: durationText) ?? 0,
            artworkURL: coverURL(renderer["thumbnail"]),
            pageURL: watchPageURL(videoID),
            year: yearFromRuns(bylineRuns),
            plays: playsFromRuns(bylineRuns),
            explicit: hasExplicitBadge(renderer),
            verified: true
        )
    }

    // MARK: - InnerTube transport

    private func request(
        _ endpoint: String,
        body: [String: Any],
        profile: ClientProfile = YouTubeCatalog.webRemix
    ) async throws -> [String: Any] {
        guard let url = URL(string: "\(profile.origin)/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw CatalogError.badResponse
        }

        func send() async throws -> (Data, HTTPURLResponse) {
            let visitorData = await InnerTubeSession.shared.visitorData()
            var client: [String: Any] = [
                "clientName": profile.name,
                "clientVersion": profile.version,
                "hl": "en",
                "gl": "US"
            ]
            if !visitorData.isEmpty { client["visitorData"] = visitorData }

            var payload = body
            payload["context"] = [
                "client": client,
                "user": ["lockedSafetyMode": false]
            ]

            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.timeoutInterval = 12
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(profile.clientID, forHTTPHeaderField: "X-YouTube-Client-Name")
            request.setValue(profile.version, forHTTPHeaderField: "X-YouTube-Client-Version")
            request.setValue(profile.origin, forHTTPHeaderField: "X-Origin")
            request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
            if !visitorData.isEmpty {
                request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw CatalogError.badResponse
                }
                return (data, http)
            } catch let error as CatalogError {
                throw error
            } catch {
                throw CatalogError.unavailable("YouTube Music is unreachable.")
            }
        }

        var (data, http) = try await send()
        if http.statusCode == 401 || http.statusCode == 403 {
            await InnerTubeSession.shared.reset()
            (data, http) = try await send()
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogError.unavailable("YouTube Music returned HTTP \(http.statusCode).")
        }
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any]
        else { throw CatalogError.badResponse }
        return object
    }

    // MARK: - Row parsing helpers

    private func runsToArtists(
        _ runList: [[String: Any]],
        acceptUserChannel: Bool = true
    ) -> [(id: String, name: String)] {
        var artists: [(String, String)] = []
        for run in runList {
            let endpoint = browseEndpoint(run)
            let type = pageType(endpoint)
            let accepted = type == "MUSIC_PAGE_TYPE_ARTIST"
                || (acceptUserChannel && type == "MUSIC_PAGE_TYPE_USER_CHANNEL")
            guard accepted,
                  let browseID = endpoint?["browseId"] as? String,
                  let name = (run["text"] as? String)?.trimmingCharacters(in: .whitespaces),
                  !name.isEmpty
            else { continue }
            if !artists.contains(where: { $0.1.caseInsensitiveCompare(name) == .orderedSame }) {
                artists.append((browseID, name))
            }
        }
        return artists.map { (id: $0.0, name: $0.1) }
    }

    private func albumFromRuns(_ runList: [[String: Any]]) -> String? {
        for run in runList {
            guard pageType(browseEndpoint(run)) == "MUSIC_PAGE_TYPE_ALBUM",
                  let title = (run["text"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty
            else { continue }
            return title
        }
        return nil
    }

    private func plainArtistNames(_ runList: [[String: Any]]) -> [String] {
        let segments = runSegments(runList)
        for segment in segments {
            let lower = segment.lowercased()
            if ["song", "video", "episode", "single", "album", "ep", "playlist", "artist"]
                .contains(lower) { continue }
            if duration(from: segment) != nil { continue }
            if SearchText.isPlayCountText(segment) { continue }
            if segment.range(of: #"^\d{4}$"#, options: .regularExpression) != nil { continue }
            if lower.contains("monthly") || lower.contains("subscriber") { continue }
            let names = segment.components(separatedBy: ",")
                .flatMap { $0.components(separatedBy: " & ") }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !names.isEmpty { return names }
        }
        return []
    }

    private func plainSubtitleArtists(_ runList: [[String: Any]]) -> [(id: String, name: String)] {
        plainArtistNames(runList).map { (id: "", name: $0) }
    }

    private func albumHeuristic(_ runList: [[String: Any]]) -> String {
        let segments = runSegments(runList)
        var meaningful: [String] = []
        for segment in segments {
            let lower = segment.lowercased()
            if ["song", "video", "episode", "single", "album", "ep", "playlist", "artist"]
                .contains(lower) { continue }
            if duration(from: segment) != nil { continue }
            if SearchText.isPlayCountText(segment) { continue }
            if segment.range(of: #"^\d{4}$"#, options: .regularExpression) != nil { continue }
            if lower.contains("monthly") || lower.contains("subscriber") { continue }
            meaningful.append(segment)
        }
        // The first meaningful segment is the credited artist; the next one is
        // the album, when the row links one but the link was not readable.
        return meaningful.count >= 2 ? meaningful[1] : ""
    }

    private func runSegments(_ runList: [[String: Any]]) -> [String] {
        var segments: [String] = [""]
        for run in runList {
            guard let text = run["text"] as? String else { continue }
            if text.trimmingCharacters(in: .whitespaces) == "•" {
                segments.append("")
            } else {
                segments[segments.count - 1] += text
            }
        }
        return segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func metadataSegments(_ metadata: [String]) -> [String] {
        metadata
            .flatMap { $0.components(separatedBy: "•") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func yearFromRuns(_ runList: [[String: Any]]) -> Int? {
        runList.compactMap { run in
            guard let text = run["text"] as? String,
                  text.range(of: #"^\d{4}$"#, options: .regularExpression) != nil
            else { return nil }
            return Int(text)
        }.first
    }

    private func playsFromRuns(_ runList: [[String: Any]]) -> Int? {
        runList.compactMap { run in
            guard let text = run["text"] as? String else { return nil }
            return SearchText.parsePlayCount(text)
        }.first
    }

    private func durationFromRuns(_ runList: [[String: Any]]) -> Double {
        runList.compactMap { run in
            guard let text = run["text"] as? String else { return nil }
            return duration(from: text)
        }.first ?? 0
    }

    private func watchPageURL(_ videoID: String) -> URL {
        URL(string: "https://www.youtube.com/watch?v=\(videoID)")
            ?? URL(string: "https://www.youtube.com")!
    }

    private func duration(from value: String) -> Double? {
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        let seconds = numbers[numbers.count - 1]
        let minutes = numbers[numbers.count - 2]
        let hours = numbers.count == 3 ? numbers[0] : 0
        guard seconds < 60, numbers.count < 3 || minutes < 60 else { return nil }
        let total = hours * 3600 + minutes * 60 + seconds
        return total > 0 ? Double(total) : nil
    }

    private func trackCount(in value: String) -> Int? {
        guard let range = value.range(
            of: #"([\d,]+)\s+(?:songs?|tracks?)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) else { return nil }
        let digits = String(value[range])
            .replacingOccurrences(of: #"\s*(?:songs?|tracks?)\b"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: ",", with: "")
        return Int(digits)
    }

    private func endpointFrom(
        _ card: [String: Any],
        titleRun: [String: Any]?,
        kind: String,
        idKey: String
    ) -> [String: Any]? {
        var candidates: [Any] = []
        if let onTap = card["onTap"] { candidates.append(onTap) }
        if let endpoint = titleRun?["navigationEndpoint"] { candidates.append(endpoint) }
        if let endpoint = card["navigationEndpoint"] { candidates.append(endpoint) }
        if let overlay = record(record(card["thumbnailOverlay"])?["musicItemThumbnailOverlayRenderer"]),
           let content = record(overlay["content"]),
           let play = record(content["musicPlayButtonRenderer"]),
           let endpoint = play["playNavigationEndpoint"] {
            candidates.append(endpoint)
        }
        for button in array(card["buttons"]) {
            let renderer = record(record(button)?["buttonRenderer"])
            if let command = renderer?["command"] { candidates.append(command) }
            if let endpoint = renderer?["navigationEndpoint"] { candidates.append(endpoint) }
        }
        for candidate in candidates {
            if let endpoint = record(record(candidate)?[kind]),
               endpoint[idKey] is String {
                return endpoint
            }
        }
        return nil
    }

    /// YouTube Music attaches these types to official album tracks and label
    /// music videos. User-generated uploads do not have them.
    private func isOfficialVideoType(_ type: String?) -> Bool {
        type == "MUSIC_VIDEO_TYPE_ATV" || type == "MUSIC_VIDEO_TYPE_OMV"
    }

    /// The type sits under the play button's watch endpoint, not at the row's
    /// top level, so walk the renderer instead of reading one key.
    private func videoType(in value: Any) -> String? {
        var found: String?
        walk(value) { node in
            if let type = node["musicVideoType"] as? String {
                found = type
                return true
            }
            return false
        }
        return found
    }

    /// A verified artist row carries a check badge. Accept the badge shapes
    /// YouTube has used so an impostor page without one is never marked real.
    private func hasVerifiedBadge(_ value: Any, depth: Int = 0) -> Bool {
        guard depth < 24 else { return false }
        if let array = value as? [Any] {
            return array.contains { hasVerifiedBadge($0, depth: depth + 1) }
        }
        guard let node = record(value) else { return false }
        if let badge = record(node["musicInlineBadgeRenderer"]),
           let icon = record(badge["icon"]),
           let type = icon["iconType"] as? String,
           type.contains("VERIFIED") || type == "CHECK_CIRCLE_THICK" {
            return true
        }
        if let badge = record(node["metadataBadgeRenderer"]),
           let style = badge["style"] as? String,
           style.contains("VERIFIED") {
            return true
        }
        return node.values.contains { hasVerifiedBadge($0, depth: depth + 1) }
    }

    private func hasExplicitBadge(_ value: Any, depth: Int = 0) -> Bool {
        guard depth < 24 else { return false }
        if let array = value as? [Any] {
            return array.contains { hasExplicitBadge($0, depth: depth + 1) }
        }
        guard let node = record(value) else { return false }
        if let badge = record(node["musicInlineBadgeRenderer"]),
           let icon = record(badge["icon"]),
           (icon["iconType"] as? String) == "MUSIC_EXPLICIT_BADGE" {
            return true
        }
        return node.values.contains { hasExplicitBadge($0, depth: depth + 1) }
    }

    private func isUnplayableRow(_ renderer: [String: Any]) -> Bool {
        guard (renderer["musicItemRendererDisplayPolicy"] as? String)
            == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT"
        else { return false }
        if renderer["menu"] != nil { return false }
        let raw = String(
            decoding: (try? JSONSerialization.data(withJSONObject: renderer)) ?? Data(),
            as: UTF8.self
        )
        return !raw.contains("\"watchEndpoint\"")
    }

    private func continuationToken(_ body: [String: Any]) -> String? {
        if let item = findFirst(body, "continuationItemRenderer"),
           let token = continuationToken(endpoint: item["continuationEndpoint"]) {
            return token
        }
        if let token = findFirst(body, "continuationCommand")?["token"] as? String,
           !token.isEmpty {
            return token
        }
        if let token = continuationToken(endpoint: findFirst(body, "continuationEndpoint")) {
            return token
        }
        if let token = findFirst(body, "nextContinuationData")?["continuation"] as? String {
            return token
        }
        return findFirst(body, "reloadContinuationData")?["continuation"] as? String
    }

    private func continuationToken(endpoint: Any?) -> String? {
        guard let command = record(record(endpoint)?["continuationCommand"]),
              let token = command["token"] as? String,
              !token.isEmpty
        else { return nil }
        return token
    }

    private func coverURL(_ thumbnail: Any?) -> URL? {
        var entries: [(url: String, width: Int, height: Int)] = []
        walk(thumbnail ?? [:]) { record in
            if let thumbnails = record["thumbnails"] as? [[String: Any]] {
                for entry in thumbnails {
                    guard let value = entry["url"] as? String else { continue }
                    entries.append((
                        value,
                        (entry["width"] as? Int) ?? 0,
                        (entry["height"] as? Int) ?? 0
                    ))
                }
            }
            return false
        }
        guard !entries.isEmpty else { return nil }
        let square = entries
            .filter { $0.width > 0 && $0.height > 0 && $0.width == $0.height }
            .sorted { max($0.width, $0.height) > max($1.width, $1.height) }
            .first
        let chosen = square ?? entries.sorted {
            max($0.width, $0.height) > max($1.width, $1.height)
        }.first
        guard let chosen else { return nil }
        return URL(string: resizedArtwork(chosen.url))
    }

    private func resizedArtwork(_ value: String) -> String {
        if value.range(of: #"=w\d+-h\d+"#, options: .regularExpression) != nil {
            return value.replacingOccurrences(
                of: #"=w\d+-h\d+(?:-[a-zA-Z0-9_-]+)*"#,
                with: "=w544-h544-l90-rj",
                options: .regularExpression
            )
        }
        if value.range(of: #"=s\d+"#, options: .regularExpression) != nil {
            return value.replacingOccurrences(
                of: #"=s\d+(?:-[a-zA-Z0-9_-]+)*"#,
                with: "=w544-h544-l90-rj",
                options: .regularExpression
            )
        }
        return value
    }

    private func browseEndpoint(_ value: Any?) -> [String: Any]? {
        guard let node = record(value) else { return nil }
        return record(node["navigationEndpoint"])?["browseEndpoint"] as? [String: Any]
    }

    private func watchID(_ value: Any?) -> String? {
        if let data = record(record(value)?["playlistItemData"]),
           let videoID = data["videoId"] as? String {
            return videoID
        }
        if let endpoint = record(record(value)?["navigationEndpoint"]),
           let watch = record(endpoint["watchEndpoint"]),
           let videoID = watch["videoId"] as? String {
            return videoID
        }
        if let overlay = record(record(value)?["overlay"]),
           let renderer = record(overlay["musicItemThumbnailOverlayRenderer"]),
           let content = record(renderer["content"]),
           let play = record(content["musicPlayButtonRenderer"]),
           let endpoint = record(play["playNavigationEndpoint"]),
           let watch = record(endpoint["watchEndpoint"]),
           let videoID = watch["videoId"] as? String {
            return videoID
        }
        return nil
    }

    private func pageType(_ endpoint: [String: Any]?) -> String? {
        let config = record(endpoint?["browseEndpointContextSupportedConfigs"])
        return record(config?["browseEndpointContextMusicConfig"])?["pageType"] as? String
    }

    private func text(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        guard let record = record(value) else { return nil }
        if let simple = record["simpleText"] as? String {
            let trimmed = simple.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let content = record["content"] as? String {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        let joined = runs(value)
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private func runs(_ value: Any?) -> [[String: Any]] {
        array(record(value)?["runs"]).compactMap(record)
    }

    private func record(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private func array(_ value: Any?) -> [Any] {
        value as? [Any] ?? []
    }

    private func findFirst(_ value: Any, _ key: String) -> [String: Any]? {
        var found: [String: Any]?
        walk(value) { record in
            guard found == nil else { return true }
            if let child = record[key] as? [String: Any] {
                found = child
            }
            return false
        }
        return found
    }

    private func walk(
        _ value: Any,
        depth: Int = 0,
        visit: ([String: Any]) -> Bool
    ) {
        guard depth < 64 else { return }
        if let node = record(value) {
            if visit(node) { return }
            for child in node.values { walk(child, depth: depth + 1, visit: visit) }
        } else if let array = value as? [Any] {
            for child in array { walk(child, depth: depth + 1, visit: visit) }
        }
    }
}

/// The visitor id YouTube ties anonymous playability to. Read from
/// `sw.js_data` once and kept for 5.5 hours, like Liner's session store.
actor InnerTubeSession {
    static let shared = InnerTubeSession()

    private var cached: String?
    private var fetchedAt: Date?
    private var failedAt: Date?
    private var pending: Task<String, Never>?

    func visitorData() async -> String {
        if let cached, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 5.5 * 3600 {
            return cached
        }
        if let pending { return await pending.value }

        // Do not make every catalog request wait on a visitor fetch that this
        // network refuses. Remember the failure briefly and continue without
        // the header; YouTube accepts anonymous page requests without it.
        if let failedAt, Date().timeIntervalSince(failedAt) < 300 {
            return cached ?? ""
        }

        let task = Task { await InnerTubeSession.fetch() }
        pending = task
        let value = await task.value
        pending = nil
        if value.isEmpty {
            failedAt = Date()
        } else {
            cached = value
            fetchedAt = Date()
            failedAt = nil
        }
        return value.isEmpty ? (cached ?? "") : value
    }

    func reset() {
        cached = nil
        fetchedAt = nil
        failedAt = nil
    }

    private static func fetch() async -> String {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 5
        configuration.allowsCellularAccess = true
        let session = URLSession(configuration: configuration)

        // Both pages carry a visitor id on some builds. Racing them keeps the
        // first catalog request from paying two timeouts in a row.
        let scriptURL = URL(string: "https://www.youtube.com/sw.js_data")
        let homeURL = URL(string: "https://www.youtube.com/")
        async let script = fetchData(session: session, url: scriptURL)
        async let home = fetchData(session: session, url: homeURL)

        if let (data, _) = await script,
           let text = String(data: data, encoding: .utf8),
           let token = parseVisitorData(text) {
            return token
        }
        if let (data, _) = await home,
           let html = String(data: data, encoding: .utf8) {
            if let range = html.range(of: #"Cg[s-v][A-Za-z0-9_-]{20,}"#, options: .regularExpression) {
                return String(html[range])
            }
            if let range = html.range(of: #""VISITOR_DATA":"([^"]+)""#, options: .regularExpression) {
                return html[range]
                    .replacingOccurrences(of: "\"VISITOR_DATA\":\"", with: "")
                    .replacingOccurrences(of: "\"", with: "")
            }
        }
        return ""
    }

    private static func fetchData(
        session: URLSession,
        url: URL?
    ) async -> (Data, URLResponse)? {
        guard let url else { return nil }
        return try? await session.data(from: url)
    }

    private static func parseVisitorData(_ text: String) -> String? {
        guard let range = text.range(
            of: #"Cg[s-v][A-Za-z0-9_-]{20,}"#,
            options: .regularExpression
        ) else { return nil }
        return String(text[range])
    }
}
