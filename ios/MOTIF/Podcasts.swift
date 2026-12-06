import Combine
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

    private struct HTTPStatusError: LocalizedError {
        let status: Int

        var errorDescription: String? {
            "The podcast service returned an error (HTTP \(status))."
        }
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

    func episodes(
        for podcast: Podcast,
        bypassCache: Bool = false
    ) async throws -> [PodcastEpisode] {
        let key = podcast.feedURL.absoluteString
        if !bypassCache,
           let cached = episodeCache[key],
           Date().timeIntervalSince(cached.storedAt) < episodeLifetime {
            return cached.value
        }

        let candidates = Self.feedCandidates(for: podcast.feedURL)
        var lastError: Error?
        var emptyFeed = false
        var missingFeed = false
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
                    emptyFeed = true
                    throw PodcastError.unavailable("This podcast has no playable episodes yet.")
                }
                episodeCache[key] = Cache(storedAt: Date(), value: episodes)
                return episodes
            } catch {
                if let http = error as? HTTPStatusError,
                   http.status == 404 || http.status == 410 {
                    missingFeed = true
                }
                lastError = error
            }
        }

        // A failed revalidation should keep the last good snapshot rather than
        // making an in-progress show vanish while the listener is offline. A
        // deleted feed or an empty feed is not a network failure, so its stale
        // items stay dropped.
        if !emptyFeed, !missingFeed, let cached = episodeCache[key] {
            return cached.value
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

        guard let http = response as? HTTPURLResponse else {
            throw PodcastError.unavailable("The podcast service returned an error.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw HTTPStatusError(status: http.statusCode)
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

// MARK: - Pure progress rules

/// The show metadata kept alongside a progress entry so a non-followed show
/// can still be recovered after relaunch.
struct PodcastShowSnapshot: Codable, Equatable {
    let feedURL: URL
    let title: String
    let author: String
    let artworkURL: URL?
}

/// The persisted, UI-independent shape of one episode's listening state.
struct PodcastProgressRecord: Codable, Equatable {
    var position: Double
    var duration: Double
    var isPlayed: Bool
    /// Used only to order Continue Listening. Optional so older saved data
    /// decodes without a migration.
    var updatedAt: Date?
    var show: PodcastShowSnapshot? = nil
}

/// Pure state transitions shared by the app store and the executable harness.
enum PodcastProgressPolicy {
    static func episodeKey(feedURL: URL, episodeID: String) -> String {
        "\(feedURL.absoluteString)#\(episodeID)"
    }

    static     func fraction(entry: PodcastProgressRecord?) -> Double? {
        guard let entry,
              !entry.isPlayed,
              entry.position.isFinite,
              entry.duration.isFinite,
              entry.position > 5,
              entry.duration > 10
        else { return nil }
        return min(max(entry.position / entry.duration, 0), 1)
    }

    static func resumePosition(
        entry: PodcastProgressRecord?,
        trackDuration: Double
    ) -> Double? {
        guard let entry,
              !entry.isPlayed,
              entry.position.isFinite,
              entry.duration.isFinite
        else { return nil }
        let knownDuration = trackDuration > 1
            ? min(entry.duration, trackDuration)
            : entry.duration
        guard knownDuration.isFinite else { return nil }
        guard knownDuration > 10 else { return nil }
        let position = min(max(entry.position, 0), knownDuration)
        guard position > 5, position < knownDuration - 1 else { return nil }
        return position
    }

    static func recordedEntry(
        existing: PodcastProgressRecord?,
        position: Double,
        duration: Double,
        markPlayed: Bool
    ) -> PodcastProgressRecord? {
        guard position.isFinite,
              duration.isFinite,
              duration > 1
        else { return nil }

        // A finished episode stays finished until playback deliberately
        // restarts. Passive saves must not undo the mark.
        if !markPlayed, existing?.isPlayed == true {
            return nil
        }

        let clamped = min(max(position, 0), duration)
        let finished = markPlayed || clamped >= duration - 1
        return PodcastProgressRecord(
            position: finished ? 0 : clamped,
            duration: duration,
            isPlayed: finished,
            updatedAt: Date()
        )
    }

    static func playedEntry(duration: Double, isPlayed: Bool) -> PodcastProgressRecord {
        PodcastProgressRecord(
            position: 0,
            duration: duration.isFinite ? max(duration, 1) : 1,
            isPlayed: isPlayed,
            updatedAt: Date()
        )
    }
}

// MARK: - Podcast progress store

/// Remembers where each podcast episode stopped and whether it has been
/// finished. Kept on the player so the resume position is available to the
/// playback engine and the episode rows without another root-level object.
@MainActor
final class PodcastProgressStore: ObservableObject {
    typealias Entry = PodcastProgressRecord

    private static let storageKey = "motif.podcast.progress.v1"
    private let defaults: UserDefaults
    private var writeTask: Task<Void, Never>?

    @Published private(set) var entries: [String: Entry] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    func isPlayed(_ track: Track) -> Bool {
        entries[Self.key(for: track)]?.isPlayed == true
    }

    func lastListenedAt(for track: Track) -> Date? {
        entries[Self.key(for: track)]?.updatedAt
    }

    func fraction(for track: Track) -> Double? {
        PodcastProgressPolicy.fraction(entry: entries[Self.key(for: track)])
    }

    func remainingText(for track: Track) -> String? {
        guard let entry = entries[Self.key(for: track)],
              !entry.isPlayed,
              entry.position.isFinite,
              entry.duration.isFinite
        else { return nil }
        let rawRemaining = max(entry.duration - entry.position, 0)
        guard rawRemaining.isFinite, rawRemaining > 1 else { return nil }
        // Keep corrupt or absurd persisted durations out of Int conversion.
        let remaining = min(rawRemaining, 359_999)
        if remaining >= 3_600 {
            let hours = max(1, Int(remaining) / 3_600)
            let minutes = (Int(remaining) % 3_600) / 60
            return minutes > 0
                ? "\(hours) hr \(minutes) min left"
                : "\(hours) hr left"
        }
        guard remaining >= 60 else { return "Less than a minute left" }
        return "\(max(1, Int(ceil(remaining / 60)))) min left"
    }

    func resumePosition(for track: Track) -> Double? {
        PodcastProgressPolicy.resumePosition(
            entry: entries[Self.key(for: track)],
            trackDuration: track.duration
        )
    }

    func record(
        track: Track,
        position: Double,
        duration: Double,
        markPlayed: Bool = false
    ) {
        let key = Self.key(for: track)
        guard var next = PodcastProgressPolicy.recordedEntry(
            existing: entries[key],
            position: position,
            duration: duration,
            markPlayed: markPlayed
        ) else { return }
        next.show = PodcastShowSnapshot(track: track) ?? entries[key]?.show
        if let existing = entries[key],
           existing.isPlayed == next.isPlayed,
           abs(existing.position - next.position) < 0.5,
           abs(existing.duration - next.duration) < 0.5,
           existing.show == next.show {
            return
        }
        entries[key] = next
        scheduleWrite()
    }

    func setPlayed(_ track: Track, played: Bool) {
        let key = Self.key(for: track)
        let duration = max(max(entries[key]?.duration ?? 0, track.duration), 1)
        var next = PodcastProgressPolicy.playedEntry(
            duration: duration,
            isPlayed: played
        )
        next.show = PodcastShowSnapshot(track: track) ?? entries[key]?.show
        entries[key] = next
        scheduleWrite()
    }

    /// Distinct shows recoverable from in-progress entries.
    func continueListeningShows() -> [Podcast] {
        var seen = Set<String>()
        var result: [Podcast] = []
        for entry in entries.values where !entry.isPlayed {
            guard PodcastProgressPolicy.fraction(entry: entry) != nil,
                  let show = entry.show,
                  seen.insert(show.feedURL.absoluteString).inserted
            else { continue }
            result.append(show.podcast)
        }
        return result
    }

    func hasInProgress(feedURL: URL) -> Bool {
        let prefix = Self.episodeKey(feedURL: feedURL, episodeID: "")
        return entries.contains {
            $0.key.hasPrefix(prefix)
                && !$0.value.isPlayed
                && PodcastProgressPolicy.fraction(entry: $0.value) != nil
        }
    }

    func inProgressEpisodeKeys() -> Set<String> {
        var keys = Set<String>()
        for (key, entry) in entries where key.hasPrefix("episode:") {
            guard !entry.isPlayed,
                  PodcastProgressPolicy.fraction(entry: entry) != nil
            else { continue }
            keys.insert(key)
        }
        return keys
    }

    static func episodeKey(feedURL: URL, episodeID: String) -> String {
        "episode:\(PodcastProgressPolicy.episodeKey(feedURL: feedURL, episodeID: episodeID))"
    }

    func clear(_ track: Track) {
        guard entries.removeValue(forKey: Self.key(for: track)) != nil else { return }
        scheduleWrite()
    }

    func clearAll() {
        writeTask?.cancel()
        writeTask = nil
        entries = [:]
        defaults.removeObject(forKey: Self.storageKey)
    }

    private static func key(for track: Track) -> String {
        if let episodeID = track.podcastEpisodeID, !episodeID.isEmpty {
            return "episode:\(episodeID)"
        }
        if let remoteID = track.remoteID, !remoteID.isEmpty {
            return "remote:\(remoteID)"
        }
        return "track:\(track.id.uuidString)"
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.storageKey),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return }
        entries = decoded.filter {
            !$0.key.isEmpty
                && $0.value.position.isFinite
                && $0.value.duration.isFinite
                && $0.value.duration > 0
        }
    }

    private func scheduleWrite() {
        writeTask?.cancel()
        writeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            self?.write()
        }
    }

    private func write() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}

extension PodcastShowSnapshot {
    init?(track: Track) {
        guard let feedURL = track.podcastFeedURL else { return nil }
        self.init(
            feedURL: feedURL,
            title: track.album,
            author: track.artist,
            artworkURL: track.artworkURL
        )
    }

    var podcast: Podcast {
        Podcast(
            id: feedURL.absoluteString,
            title: title,
            author: author,
            artworkURL: artworkURL,
            feedURL: feedURL
        )
    }
}

extension Podcast {
    /// Builds the exact track shape used by episode rows, resume state, and
    /// the show's player queue. One builder keeps those surfaces aligned.
    func episodeTrack(_ episode: PodcastEpisode) -> Track {
        Track(
            title: episode.title,
            artist: author,
            album: title,
            artworkURL: artworkURL,
            mediaURL: episode.audioURL,
            duration: episode.duration,
            source: .local,
            isPodcast: true,
            episodeSummary: episode.summary.isEmpty ? nil : episode.summary,
            episodePublishedAt: episode.publishedAt,
            podcastEpisodeID: PodcastProgressPolicy.episodeKey(
                feedURL: feedURL,
                episodeID: episode.id
            ),
            podcastFeedURL: feedURL
        )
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

        let seconds: Double
        if trimmed.contains(":") {
            let parts = trimmed.split(separator: ":").compactMap { Double($0) }
            if parts.count == 3 {
                seconds = parts[0] * 3_600 + parts[1] * 60 + parts[2]
            } else if parts.count == 2 {
                seconds = parts[0] * 60 + parts[1]
            } else {
                seconds = 0
            }
        } else {
            seconds = Double(trimmed) ?? 0
        }
        return seconds.isFinite && seconds > 0 ? seconds : 0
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
