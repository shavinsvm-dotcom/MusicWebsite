import Foundation

/// A show found through the public iTunes podcast directory. The feed URL is
/// the show's own RSS document, which is where episodes come from.
struct Podcast: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let author: String
    let artworkURL: URL?
    let feedURL: URL
}

/// One playable episode. Podcast audio is an ordinary HTTP MP3/M4A enclosure,
/// so the existing player can stream it without a provider download.
struct PodcastEpisode: Identifiable, Hashable {
    let id: String
    let title: String
    let duration: Double
    let audioURL: URL
    let publishedAt: Date?
    let summary: String

    var durationText: String {
        guard duration.isFinite, duration > 0 else { return "" }
        let total = Int(duration.rounded())
        if total >= 3_600 {
            return String(format: "%d:%02d:%02d", total / 3_600, (total % 3_600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

enum PodcastError: LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let message):
            return message
        }
    }
}

/// Discovery uses the iTunes Search API (keyless) and playback uses the show's
/// own RSS feed, so no podcast account or API key is required.
actor PodcastStore {
    static let shared = PodcastStore()

    private struct Cache<Value> {
        let storedAt: Date
        let value: Value
    }

    private let session: URLSession
    private var searchCache: [String: Cache<[Podcast]>] = [:]
    private var episodeCache: [String: Cache<[PodcastEpisode]>] = [:]

    private let searchLifetime: TimeInterval = 10 * 60
    private let episodeLifetime: TimeInterval = 30 * 60

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 45
        configuration.httpAdditionalHeaders = [
            "User-Agent": "MOTIF/1.0 (iOS)",
            "Accept": "application/json, application/rss+xml, application/xml, text/xml, */*"
        ]
        session = URLSession(configuration: configuration)
    }

    // MARK: - Search

    func search(query rawQuery: String) async throws -> [Podcast] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return [] }

        let key = query.lowercased()
        if let cached = searchCache[key],
           Date().timeIntervalSince(cached.storedAt) < searchLifetime {
            return cached.value
        }

        guard var components = URLComponents(string: "https://itunes.apple.com/search") else {
            throw PodcastError.unavailable("Podcast search is unavailable right now.")
        }
        components.queryItems = [
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "limit", value: "20")
        ]
        guard let url = components.url else {
            throw PodcastError.unavailable("Podcast search is unavailable right now.")
        }

        let data = try await load(url)
        let payload: SearchResponse
        do {
            payload = try JSONDecoder().decode(SearchResponse.self, from: data)
        } catch {
            throw PodcastError.unavailable("The podcast directory returned an unreadable response.")
        }

        var seen = Set<String>()
        let podcasts: [Podcast] = payload.results.compactMap { item in
            guard let title = item.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty,
                  let feedString = item.feedUrl,
                  let feedURL = Self.secureURL(feedString)
            else { return nil }

            let id = item.collectionId.map(String.init)
                ?? item.trackId.map(String.init)
                ?? feedURL.absoluteString
            guard seen.insert(id).inserted else { return nil }

            let author = item.artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let artwork = item.artworkUrl600
                .flatMap(Self.secureURL)
                ?? item.artworkUrl100.flatMap(Self.secureURL)

            return Podcast(
                id: id,
                title: title,
                author: author.isEmpty ? "Podcast" : author,
                artworkURL: artwork,
                feedURL: feedURL
            )
        }

        searchCache[key] = Cache(storedAt: Date(), value: podcasts)
        return podcasts
    }

    // MARK: - Episodes

    func episodes(for podcast: Podcast) async throws -> [PodcastEpisode] {
        let key = podcast.feedURL.absoluteString
        if let cached = episodeCache[key],
           Date().timeIntervalSince(cached.storedAt) < episodeLifetime {
            return cached.value
        }

        let candidates = Self.feedCandidates(for: podcast.feedURL)
        var lastError: Error?
        for candidate in candidates {
            do {
                let data = try await load(candidate)
                let parser = PodcastFeedParser()
                let xml = XMLParser(data: data)
                xml.delegate = parser
                guard xml.parse() else {
                    throw PodcastError.unavailable(
                        "This podcast feed could not be read. Try another show."
                    )
                }
                let episodes = parser.finish()
                guard !episodes.isEmpty else {
                    throw PodcastError.unavailable("This podcast has no playable episodes yet.")
                }
                episodeCache[key] = Cache(storedAt: Date(), value: episodes)
                return episodes
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw lastError
        }
        throw PodcastError.unavailable("This podcast is unavailable right now.")
    }

    // MARK: - Networking

    private func load(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(
            "MOTIF/1.0 (iOS)",
            forHTTPHeaderField: "User-Agent"
        )

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw PodcastError.unavailable("Couldn’t reach the podcast directory. Check your connection.")
        }

        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else {
            throw PodcastError.unavailable("The podcast service returned an error.")
        }
        return data
    }

    /// Feeds are built for http years ago; try the secure host first and then
    /// the address exactly as published.
    private static func feedCandidates(for url: URL) -> [URL] {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [url]
        }
        guard components.scheme?.lowercased() == "http" else { return [url] }
        components.scheme = "https"
        if let secure = components.url, secure != url {
            return [secure, url]
        }
        return [url]
    }

    private static func secureURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let secure = trimmed.hasPrefix("http://")
            ? "https://" + trimmed.dropFirst("http://".count)
            : trimmed
        guard let url = URL(string: secure),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    // MARK: - Decoding

    private struct SearchResponse: Decodable {
        let results: [Item]
    }

    private struct Item: Decodable {
        let trackId: Int?
        let collectionId: Int?
        let collectionName: String?
        let artistName: String?
        let artworkUrl600: String?
        let artworkUrl100: String?
        let feedUrl: String?
    }
}

/// Shows the listener chose to keep. A followed show survives relaunches and
/// is offered above the search results.
@MainActor
final class PodcastLibrary: ObservableObject {
    static let shared = PodcastLibrary()

    private static let storageKey = "motif.podcasts.followed.v1"

    @Published private(set) var followed: [Podcast] = []

    init() {
        load()
    }

    func isFollowing(_ podcast: Podcast) -> Bool {
        followed.contains { $0.id == podcast.id || $0.feedURL == podcast.feedURL }
    }

    func follow(_ podcast: Podcast) {
        guard !isFollowing(podcast) else { return }
        followed.insert(podcast, at: 0)
        save()
    }

    func unfollow(_ podcast: Podcast) {
        let next = followed.filter {
            $0.id != podcast.id && $0.feedURL != podcast.feedURL
        }
        guard next.count != followed.count else { return }
        followed = next
        save()
    }

    func toggle(_ podcast: Podcast) {
        if isFollowing(podcast) {
            unfollow(podcast)
        } else {
            follow(podcast)
        }
    }

    func reset() {
        followed = []
        UserDefaults.standard.removeObject(forKey: Self.storageKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([Podcast].self, from: data)
        else { return }
        followed = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(followed) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

// MARK: - RSS

/// Minimal RSS reader: enough of Apple's podcast namespace to get a title, a
/// date, an audio enclosure and a show note out of each item.
private final class PodcastFeedParser: NSObject, XMLParserDelegate {
    private struct Item {
        var title = ""
        var guid = ""
        var durationText = ""
        var pubDate = ""
        var summary = ""
        var content = ""
        var enclosureURL = ""
        var link = ""
    }

    private var items: [Item] = []
    private var current: Item?
    private var insideItem = false
    private var currentElement = ""
    private var text = ""

    private static let dateFormatters: [DateFormatter] = {
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEE, d MMM yyyy HH:mm:ss zzz",
            "dd MMM yyyy HH:mm:ss Z"
        ]
        return formats.map { format in
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            return formatter
        }
    }()

    func finish() -> [PodcastEpisode] {
        var seen = Set<String>()
        var episodes: [PodcastEpisode] = []

        for item in items {
            let audioString = item.enclosureURL.isEmpty ? item.link : item.enclosureURL
            guard let audioURL = Self.httpURL(audioString) else { continue }

            let identifier = item.guid.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = identifier.isEmpty ? audioURL.absoluteString : identifier
            guard seen.insert(id).inserted else { continue }

            let title = Self.plainText(item.title)
            guard !title.isEmpty else { continue }

            let summarySource = !item.summary.isEmpty
                ? item.summary
                : (!item.content.isEmpty ? item.content : "")
            let summary = Self.plainText(summarySource, limit: 280)

            episodes.append(
                PodcastEpisode(
                    id: id,
                    title: title,
                    duration: Self.parseDuration(item.durationText),
                    audioURL: audioURL,
                    publishedAt: Self.parseDate(item.pubDate),
                    summary: summary
                )
            )
        }

        episodes.sort { lhs, rhs in
            switch (lhs.publishedAt, rhs.publishedAt) {
            case let (left?, right?):
                return left > right
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            case (nil, nil):
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
        return Array(episodes.prefix(100))
    }

    // MARK: XMLParserDelegate

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let element = Self.localName(elementName)
        currentElement = element
        text = ""

        if element == "item" {
            insideItem = true
            current = Item()
            return
        }
        guard insideItem, element == "enclosure" else { return }
        if let url = attributeDict["url"] {
            current?.enclosureURL = url
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let value = String(data: CDATABlock, encoding: .utf8) {
            text += value
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let element = Self.localName(elementName)

        if element == "item" {
            if let current {
                items.append(current)
            }
            current = nil
            insideItem = false
            currentElement = ""
            text = ""
            return
        }

        guard insideItem, current != nil else {
            currentElement = ""
            text = ""
            return
        }

        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch element {
        case "title":
            if current?.title.isEmpty == true { current?.title = value }
        case "guid":
            if current?.guid.isEmpty == true { current?.guid = value }
        case "duration":
            if current?.durationText.isEmpty == true { current?.durationText = value }
        case "pubDate":
            if current?.pubDate.isEmpty == true { current?.pubDate = value }
        case "summary":
            if current?.summary.isEmpty == true { current?.summary = value }
        case "description":
            if current?.summary.isEmpty == true { current?.summary = value }
        case "encoded":
            if current?.content.isEmpty == true { current?.content = value }
        case "link":
            if current?.link.isEmpty == true { current?.link = value }
        default:
            break
        }

        currentElement = ""
        text = ""
    }

    // MARK: Helpers

    private static func localName(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init)?.lowercased() ?? name.lowercased()
    }

    private static func httpURL(_ value: String) -> URL? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        guard scheme == "http" || scheme == "https" else { return nil }
        guard let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        for formatter in dateFormatters {
            if let date = formatter.date(from: trimmed) { return date }
        }

        let iso = ISO8601DateFormatter()
        if let date = iso.date(from: trimmed) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return iso.date(from: trimmed)
    }

    private static func parseDuration(_ value: String) -> Double {
        let trimmed = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
        guard !trimmed.isEmpty else { return 0 }

        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":").compactMap { Double($0) }
            if parts.count == 3 {
                return parts[0] * 3_600 + parts[1] * 60 + parts[2]
            }
            if parts.count == 2 {
                return parts[0] * 60 + parts[1]
            }
            return 0
        }
        return Double(trimmed) ?? 0
    }

    private static func plainText(_ html: String, limit: Int = 400) -> String {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ""
        }
        var value = html.replacingOccurrences(
            of: "<[^>]+>",
            with: " ",
            options: .regularExpression
        )
        let entities: [(String, String)] = [
            ("&nbsp;", " "),
            ("&amp;", "&"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&lt;", "<"),
            ("&gt;", ">")
        ]
        for (entity, replacement) in entities {
            value = value.replacingOccurrences(of: entity, with: replacement)
        }
        value = value.replacingOccurrences(
            of: "\\s+",
            with: " ",
            options: .regularExpression
        )
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count > limit else { return value }
        return String(value.prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }
}
