import Foundation

/// YouTube Music's public WEB_REMIX catalog. This is the part of Liner that
/// makes the whole catalog searchable without importing links: every search
/// returns playable video ids, and artist/album/playlist browse ids resolve to
/// their track lists.
actor YouTubeCatalog {
    private struct Profile {
        static let name = "WEB_REMIX"
        static let version = "1.20260911.08.00"
        static let clientID = "67"
        static let origin = "https://music.youtube.com"
        static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    }

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = false
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 45
        configuration.httpAdditionalHeaders = [
            "User-Agent": Profile.userAgent,
            "Accept-Language": "en-US,en;q=0.9"
        ]
        session = URLSession(configuration: configuration)
    }

    func search(_ query: String) async throws -> CatalogSearchResults {
        let response = try await request(
            "search",
            body: ["query": query]
        )
        return parseSearch(response)
    }

    func details(for collection: CatalogCollection) async throws -> CatalogCollectionDetails {
        guard collection.source == .youtube else {
            throw CatalogError.unsupportedSource
        }
        let response = try await request(
            "browse",
            body: ["browseId": collection.browseID]
        )
        let header = findFirst(response, "musicResponsiveHeaderRenderer")
        let headerArtist = text(record(header?["straplineTextOne"]))
            ?? text(record(header?["subtitle"]))
        let tracks = parseCollectionTracks(
            response,
            fallbackArtist: collection.isArtist ? collection.title : headerArtist
        )
        guard !tracks.isEmpty || collection.isArtist else {
            throw CatalogError.notFound
        }
        return CatalogCollectionDetails(
            collection: collection,
            tracks: tracks
        )
    }

    private func request(
        _ endpoint: String,
        body: [String: Any]
    ) async throws -> [String: Any] {
        guard let url = URL(
            string: "\(Profile.origin)/youtubei/v1/\(endpoint)?prettyPrint=false"
        ) else { throw CatalogError.badResponse }

        let payload: [String: Any] = [
            "context": [
                "client": [
                    "clientName": Profile.name,
                    "clientVersion": Profile.version,
                    "hl": "en",
                    "gl": "US"
                ],
                "user": ["lockedSafetyMode": false]
            ]
        ].merging(body) { _, new in new }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Profile.clientID, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(Profile.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(Profile.origin, forHTTPHeaderField: "X-Origin")
        request.setValue(Profile.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CatalogError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw CatalogError.unavailable(
                "YouTube Music returned HTTP \(http.statusCode)."
            )
        }
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any]
        else { throw CatalogError.badResponse }
        return object
    }

    private func parseSearch(_ response: [String: Any]) -> CatalogSearchResults {
        var result = CatalogSearchResults()
        var seenTracks = Set<String>()
        var seenCollections = Set<String>()

        func appendTrack(_ track: CatalogTrack?) {
            guard let track, seenTracks.insert(track.id).inserted else { return }
            result.tracks.append(track)
        }
        func appendCollection(_ collection: CatalogCollection?) {
            guard let collection,
                  seenCollections.insert(collection.id).inserted
            else { return }
            result.collections.append(collection)
        }

        // The tabbed response is one tab; read its section list without
        // depending on a rigid tab index.
        let searchRenderer = record(record(response["contents"])?["tabbedSearchResultsRenderer"])
        let tabs = array(searchRenderer?["tabs"])
        let firstTab = tabs.compactMap(record).first
        let tabRenderer = record(firstTab?["tabRenderer"])
        let sectionList = record(tabRenderer?["content"])?["sectionListRenderer"]
        let sectionItems = array(record(sectionList)?["contents"])

        for section in sectionItems.compactMap(record) {
            if let card = record(section["musicCardShelfRenderer"]) {
                if let item = parseCard(card) {
                    appendCollection(item.collection)
                    appendTrack(item.track)
                }
                let cardArtist = cardFallbackArtist(card)
                for child in array(card["contents"]) {
                    if let item = parseRow(child, fallbackArtist: cardArtist, requiresOfficial: true) {
                        appendCollection(item.collection)
                        appendTrack(item.track)
                    }
                }
                continue
            }

            if let shelf = record(section["musicShelfRenderer"]) {
                for child in array(shelf["contents"]) {
                    if let item = parseRow(child, requiresOfficial: true) {
                        appendCollection(item.collection)
                        appendTrack(item.track)
                    }
                }
            }

            if let itemSection = record(section["itemSectionRenderer"]) {
                for child in array(itemSection["contents"]) {
                    if let item = parseRow(child, requiresOfficial: true) {
                        appendCollection(item.collection)
                        appendTrack(item.track)
                    }
                }
            }
        }

        // Search can also return a single item section with rows at the top
        // level on older responses.
        if result.isEmpty {
            walk(response) { record in
                guard record["musicResponsiveListItemRenderer"] != nil else { return }
                if let item = parseRow(record, requiresOfficial: true) {
                    appendCollection(item.collection)
                    appendTrack(item.track)
                }
            }
        }

        return result
    }

    private func parseCollectionTracks(
        _ response: [String: Any],
        fallbackArtist: String? = nil
    ) -> [CatalogTrack] {
        var tracks: [CatalogTrack] = []
        var seen = Set<String>()
        walk(response) { record in
            guard record["musicResponsiveListItemRenderer"] != nil else { return }
            guard let item = parseRow(record, fallbackArtist: fallbackArtist),
                  let track = item.track
            else { return }
            guard seen.insert(track.id).inserted else { return }
            tracks.append(track)
        }
        return tracks
    }

    private func cardFallbackArtist(_ card: [String: Any]) -> String? {
        let titleRun = runs(card["title"]).first
        if let browse = browseEndpoint(titleRun) ?? browseEndpoint(card),
           pageType(browse) == "MUSIC_PAGE_TYPE_ARTIST" {
            return text(card["title"])
        }
        return artistSegment(metadataSegments([text(card["subtitle"]) ?? ""]))
    }

    private struct ParsedItem {
        var track: CatalogTrack?
        var collection: CatalogCollection?
    }

    private func parseCard(_ card: [String: Any]) -> ParsedItem? {
        let title = text(card["title"])
        guard let title, !title.isEmpty else { return nil }
        let titleRun = runs(card["title"]).first
        let subtitle = text(card["subtitle"]) ?? ""
        let thumbnail = artwork(card["thumbnail"])

        if let browse = browseEndpoint(titleRun) ?? browseEndpoint(card),
           let browseID = browse["browseId"] as? String {
            switch pageType(browse) {
            case "MUSIC_PAGE_TYPE_ARTIST":
                return ParsedItem(collection: CatalogCollection(
                    id: "yt_artist:\(browseID)",
                    browseID: browseID,
                    kind: .artist,
                    source: .youtube,
                    title: title,
                    subtitle: subtitle,
                    artworkURL: thumbnail,
                    trackCount: nil
                ))
            case "MUSIC_PAGE_TYPE_ALBUM":
                return ParsedItem(collection: CatalogCollection(
                    id: "yt_album:\(browseID)",
                    browseID: browseID,
                    kind: .album,
                    source: .youtube,
                    title: title,
                    subtitle: collectionSubtitle([subtitle], fallback: "Album"),
                    artworkURL: thumbnail,
                    trackCount: nil
                ))
            case "MUSIC_PAGE_TYPE_PLAYLIST":
                return ParsedItem(collection: CatalogCollection(
                    id: "yt_playlist:\(browseID)",
                    browseID: browseID,
                    kind: .playlist,
                    source: .youtube,
                    title: title,
                    subtitle: collectionSubtitle([subtitle], fallback: "Playlist"),
                    artworkURL: thumbnail,
                    trackCount: trackCount(in: subtitle)
                ))
            default:
                break
            }
        }

        if let videoID = watchID(titleRun) ?? watchID(card) {
            return ParsedItem(track: track(
                id: videoID,
                title: title,
                metadata: [subtitle],
                artworkURL: thumbnail ?? videoArtwork(videoID)
            ))
        }
        return nil
    }

    private func parseRow(
        _ raw: Any,
        fallbackArtist: String? = nil,
        requiresOfficial: Bool = false
    ) -> ParsedItem? {
        let outer = record(raw) ?? [:]
        let renderer = record(outer["musicResponsiveListItemRenderer"]) ?? outer
        let columns = array(renderer["flexColumns"]).compactMap(record)
        guard let titleColumn = columns.first else { return nil }
        let title = text(
            record(titleColumn["musicResponsiveListItemFlexColumnRenderer"])?["text"]
        )
        guard let title, !title.isEmpty else { return nil }

        let metadata = columns.dropFirst().compactMap { column in
            text(record(column["musicResponsiveListItemFlexColumnRenderer"])?["text"])
        }
        let metadataText = metadata.joined(separator: " • ")
        let thumbnail = artwork(renderer["thumbnail"])
        let titleRun = runs(
            record(titleColumn["musicResponsiveListItemFlexColumnRenderer"])?["text"]
        ).first

        if let browse = browseEndpoint(renderer) ?? browseEndpoint(titleRun),
           let browseID = browse["browseId"] as? String {
            let page = pageType(browse)
            let kind: CatalogKind?
            let prefix: String?
            switch page {
            case "MUSIC_PAGE_TYPE_ARTIST":
                kind = .artist; prefix = "yt_artist"
            case "MUSIC_PAGE_TYPE_ALBUM":
                kind = .album; prefix = "yt_album"
            case "MUSIC_PAGE_TYPE_PLAYLIST":
                kind = .playlist; prefix = "yt_playlist"
            default:
                kind = nil; prefix = nil
            }
            if let kind, let prefix {
                return ParsedItem(collection: CatalogCollection(
                    id: "\(prefix):\(browseID)",
                    browseID: browseID,
                    kind: kind,
                    source: .youtube,
                    title: title,
                    subtitle: collectionSubtitle(metadata, fallback: title),
                    artworkURL: thumbnail,
                    trackCount: trackCount(in: metadataText)
                ))
            }
        }

        // User-generated uploads are covers, re-uploads and lyric videos;
        // only the label's own track rows are offered.
        if let videoType = renderer["musicVideoType"] as? String,
           videoType == "MUSIC_VIDEO_TYPE_UGC" {
            return nil
        }

        // A verified song row carries the album it belongs to, while an
        // unofficial upload only names the artist.
        if requiresOfficial, !hasAlbumLink(columns) {
            return nil
        }

        guard let videoID = watchID(renderer) else { return nil }
        return ParsedItem(track: track(
            id: videoID,
            title: title,
            metadata: metadata,
            fallbackArtist: fallbackArtist,
            artworkURL: thumbnail ?? videoArtwork(videoID)
        ))
    }

    private func hasAlbumLink(_ columns: [[String: Any]]) -> Bool {
        columns.dropFirst().contains { column in
            let text = record(column["musicResponsiveListItemFlexColumnRenderer"])?["text"]
            guard let browse = browseEndpoint(text) else { return false }
            return pageType(browse) == "MUSIC_PAGE_TYPE_ALBUM"
        }
    }

    private func track(
        id: String,
        title: String,
        metadata: [String],
        fallbackArtist: String? = nil,
        artworkURL: URL?
    ) -> CatalogTrack {
        let segments = metadataSegments(metadata)
        let detectedArtist = artistSegment(segments)
        let artist = detectedArtist.isEmpty ? (fallbackArtist ?? "") : detectedArtist
        let duration = segments.compactMap(duration(from:)).first ?? 0
        let album = albumSegment(segments)
        return CatalogTrack(
            id: "yt:\(id)",
            source: .youtube,
            providerTrackID: "yt:\(id)",
            title: title,
            artist: artist.isEmpty ? "Unknown artist" : artist,
            album: album.isEmpty ? "YouTube Music" : album,
            duration: duration,
            artworkURL: artworkURL,
            pageURL: URL(string: "https://www.youtube.com/watch?v=\(id)")!
        )
    }

    private func collectionSubtitle(
        _ metadata: [String],
        fallback: String
    ) -> String {
        let segments = metadataSegments(metadata)
            .filter { !$0.isEmpty && $0 != "•" }
        guard !segments.isEmpty else { return fallback }
        let artist = artistSegment(segments)
        if !artist.isEmpty {
            return artist
        }
        return segments.prefix(2).joined(separator: " · ")
    }

    private func artistSegment(_ segments: [String]) -> String {
        for segment in segments.dropFirst() {
            let value = segment.trimmingCharacters(in: .whitespaces)
            if value.isEmpty { continue }
            let lower = value.lowercased()
            if ["song", "video", "album", "single", "ep", "playlist", "artist"]
                .contains(lower) { continue }
            if duration(from: value) != nil { continue }
            if value.lowercased().contains("plays") { continue }
            if value.lowercased().contains("views") { continue }
            if value.lowercased().contains("monthly") { continue }
            if value.range(of: #"^\d{4}$"#, options: .regularExpression) != nil { continue }
            return value
        }
        return ""
    }

    private func albumSegment(_ segments: [String]) -> String {
        guard segments.count > 2 else { return "" }
        let candidate = segments[2].trimmingCharacters(in: .whitespaces)
        if duration(from: candidate) != nil { return "" }
        if candidate.lowercased().contains("play") { return "" }
        return candidate
    }

    private func metadataSegments(_ metadata: [String]) -> [String] {
        metadata
            .flatMap { $0.components(separatedBy: "•") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func duration(from value: String) -> Double? {
        let pattern = #"^(\d{1,2}):(\d{2})$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = value as NSString
        guard let match = regex.firstMatch(
            in: value,
            range: NSRange(location: 0, length: ns.length)
        ), match.numberOfRanges == 3,
           let minutes = Int(ns.substring(with: match.range(at: 1))),
           let seconds = Int(ns.substring(with: match.range(at: 2)))
        else { return nil }
        return Double(minutes * 60 + seconds)
    }

    private func trackCount(in value: String) -> Int? {
        let pattern = #"([\d,]+)\s+(?:songs?|tracks?)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        else { return nil }
        let ns = value as NSString
        guard let match = regex.firstMatch(
            in: value,
            range: NSRange(location: 0, length: ns.length)
        ), match.numberOfRanges > 1
        else { return nil }
        return Int(ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: ""))
    }

    // MARK: - InnerTube JSON helpers

    private func record(_ value: Any?) -> [String: Any]? {
        value as? [String: Any]
    }

    private func array(_ value: Any?) -> [Any] {
        value as? [Any] ?? []
    }

    private func runs(_ value: Any?) -> [[String: Any]] {
        array(record(value)?["runs"]).compactMap(record)
    }

    private func text(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        guard let record = record(value) else { return nil }
        if let simple = record["simpleText"] as? String {
            let trimmed = simple.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        let value = runs(value).compactMap { $0["text"] as? String }.joined()
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func browseEndpoint(_ value: Any?) -> [String: Any]? {
        guard let record = record(value) else { return nil }
        let endpoint = record["navigationEndpoint"] as? [String: Any]
        return endpoint?["browseEndpoint"] as? [String: Any]
    }

    private func watchEndpoint(_ value: Any?) -> [String: Any]? {
        guard let record = record(value) else { return nil }
        let endpoint = record["navigationEndpoint"] as? [String: Any]
        return endpoint?["watchEndpoint"] as? [String: Any]
    }

    private func watchID(_ value: Any?) -> String? {
        if let id = record(value)?["playlistItemData"] as? [String: Any],
           let videoID = id["videoId"] as? String {
            return videoID
        }
        if let id = watchEndpoint(value)?["videoId"] as? String { return id }
        if let overlay = record(record(value)?["overlay"])?["musicItemThumbnailOverlayRenderer"],
           let content = record(overlay)?["content"],
           let play = record(content)?["musicPlayButtonRenderer"],
           let id = watchEndpoint(play)?["videoId"] as? String {
            return id
        }
        return nil
    }

    private func pageType(_ endpoint: [String: Any]?) -> String? {
        let config = record(endpoint?["browseEndpointContextSupportedConfigs"])
        return record(config?["browseEndpointContextMusicConfig"])?["pageType"] as? String
    }

    private func artwork(_ value: Any?) -> URL? {
        if let object = record(value) {
            if let thumbnails = array(object["thumbnails"]).compactMap({ self.record($0) }).last,
               let string = thumbnails["url"] as? String {
                return URL(string: resizedArtwork(string))
            }
            for child in object.values {
                if let url = artwork(child) { return url }
            }
        }
        if let array = value as? [Any] {
            for child in array {
                if let url = artwork(child) { return url }
            }
        }
        return nil
    }

    private func resizedArtwork(_ string: String) -> String {
        string.replacingOccurrences(
            of: #"=w\d+-h\d+"#,
            with: "=w544-h544",
            options: .regularExpression
        )
    }

    private func videoArtwork(_ videoID: String) -> URL? {
        URL(string: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg")
    }

    private func findFirst(_ value: Any, _ key: String) -> [String: Any]? {
        var found: [String: Any]?
        walk(value) { record in
            if found == nil, let child = record[key] as? [String: Any] {
                found = child
            }
        }
        return found
    }

    private func walk(_ value: Any, visit: ([String: Any]) -> Void) {
        if let record = record(value) {
            visit(record)
            for child in record.values { walk(child, visit: visit) }
        } else if let array = value as? [Any] {
            for child in array { walk(child, visit: visit) }
        }
    }
}
