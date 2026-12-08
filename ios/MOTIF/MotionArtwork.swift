import AVFoundation
import Foundation
import SwiftUI
import UIKit

// MARK: - Errors

enum MotionArtworkError: Error {
    case badResponse
    case unauthorized
    case rateLimited
    case status(Int)
}

struct MotionArtworkResolution {
    let squareURL: URL
    let tallURL: URL?
}

extension Notification.Name {
    static let motionArtworkCacheChanged = Notification.Name("motif.motionArtworkCacheChanged")
}

// MARK: - Resolver

/// Finds the official Apple Music motion artwork for an album and returns its
/// HLS URL. The catalog *search* endpoint is currently the only place Apple
/// exposes `editorialVideo`; the album detail endpoint leaves it out.
actor MotionArtworkResolver {
    private static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    private let session: URLSession
    private var bearerToken: String?
    private var bearerFetchedAt: Date?
    private var backoffUntil: Date?
    private var lastSearchAt: Date?

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = ["Accept-Language": "en-US,en;q=0.9"]
        session = URLSession(configuration: configuration)
    }

    func resolve(track: Track) async throws -> MotionArtworkResolution? {
        if let backoffUntil, backoffUntil > Date() {
            throw MotionArtworkError.rateLimited
        }

        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)

        // The album is the usual search anchor. A missing or wrong album tag is
        // why a song can resolve to nothing while the rest of its record works,
        // so the title gets a second, narrower try.
        var terms: [String] = []
        func addTerm(_ parts: [String]) {
            let term = parts
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !term.isEmpty, !terms.contains(term) else { return }
            terms.append(term)
        }
        addTerm([artist, album.isEmpty ? title : album])
        addTerm([artist, title])
        guard !terms.isEmpty else { return nil }

        // A phone set to a storefront with a thinner catalogue would otherwise
        // never see motion artwork that only the US store carries.
        var storefronts = [Self.storefront]
        if storefronts[0] != "us" { storefronts.append("us") }

        for storefront in storefronts {
            guard let bearer = try await fetchToken(storefront: storefront) else { continue }

            for term in terms {
                do {
                    let data = try await search(term: term, storefront: storefront, token: bearer)
                    if let resolution = Self.motionResolution(in: data, track: track) {
                        return resolution
                    }
                } catch MotionArtworkError.unauthorized {
                    // Web player tokens rotate; drop the cached one and retry once.
                    bearerToken = nil
                    bearerFetchedAt = nil
                    guard let refreshed = try await fetchToken(storefront: storefront) else {
                        break
                    }
                    let data = try await search(term: term, storefront: storefront, token: refreshed)
                    if let resolution = Self.motionResolution(in: data, track: track) {
                        return resolution
                    }
                }
            }
        }
        return nil
    }

    // MARK: Token

    private func fetchToken(storefront: String) async throws -> String? {
        if let bearerToken, let bearerFetchedAt,
           Date().timeIntervalSince(bearerFetchedAt) < 45 * 60 {
            return bearerToken
        }

        guard let pageURL = URL(string: "https://music.apple.com/\(storefront)/browse") else {
            return nil
        }
        var pageRequest = URLRequest(url: pageURL)
        pageRequest.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        pageRequest.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        let (pageData, pageResponse) = try await session.data(for: pageRequest)
        guard let pageHTTP = pageResponse as? HTTPURLResponse,
              pageHTTP.statusCode == 200,
              let html = String(data: pageData, encoding: .utf8) else {
            throw MotionArtworkError.badResponse
        }

        let assets = Self.matches(#"/assets/[^"']+\.js"#, in: html)
        for asset in assets.prefix(6) {
            guard let url = URL(string: "https://music.apple.com\(asset)") else { continue }
            let (jsData, _) = try await session.data(from: url)
            guard let js = String(data: jsData, encoding: .utf8) else { continue }
            if let found = Self.matches(
                #"["'](eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+)["']"#,
                in: js
            ).first {
                bearerToken = found
                bearerFetchedAt = Date()
                return found
            }
        }
        return nil
    }

    // MARK: Search

    private func search(term: String, storefront: String, token: String) async throws -> Data {
        await throttle()

        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "types", value: "albums"),
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "extend", value: "editorialVideo"),
            URLQueryItem(name: "platform", value: "web")
        ]
        guard let url = components?.url else { throw MotionArtworkError.badResponse }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MotionArtworkError.badResponse
        }
        switch http.statusCode {
        case 200..<300:
            return data
        case 401:
            throw MotionArtworkError.unauthorized
        case 403, 429:
            backoffUntil = Date().addingTimeInterval(90)
            throw MotionArtworkError.rateLimited
        default:
            throw MotionArtworkError.status(http.statusCode)
        }
    }

    private func throttle() async {
        if let lastSearchAt {
            let delay = 1.0 - Date().timeIntervalSince(lastSearchAt)
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
        }
        lastSearchAt = Date()
    }

    // MARK: Parsing

    private static func motionResolution(in data: Data, track: Track) -> MotionArtworkResolution? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any],
              let results = root["results"] as? [String: Any],
              let albums = results["albums"] as? [String: Any],
              let items = albums["data"] as? [[String: Any]] else {
            return nil
        }

        let wantedArtist = normalized(track.artist)
        let wantedAlbum = normalized(track.album)
        let wantedBase = baseAlbum(wantedAlbum)
        // A single is named after its song; when the album tag is missing that
        // name is the only thing left to match on.
        let wantedTitle = baseAlbum(normalized(track.title))
        var best: (score: Int, resolution: MotionArtworkResolution)?

        for item in items {
            guard let attributes = item["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String,
                  let artist = attributes["artistName"] as? String,
                  let editorial = attributes["editorialVideo"] as? [String: Any],
                  let square = motionVideoURL(
                      in: editorial["motionDetailSquare"] ?? editorial["motionSquareVideo1x1"]
                  ) else { continue }

            let tall = motionVideoURL(
                in: editorial["motionDetailTall"] ?? editorial["motionTallVideo3x4"]
            )

            let foundArtist = normalized(artist)
            let foundAlbum = normalized(name)
            let foundBase = baseAlbum(foundAlbum)

            var artistPoints = 0
            if wantedArtist.isEmpty {
                // No usable artist tag: the album or title still has to line up.
                artistPoints = 2
            } else if foundArtist == wantedArtist {
                artistPoints = 4
            } else if foundArtist.contains(wantedArtist) || wantedArtist.contains(foundArtist) {
                artistPoints = 2
            } else {
                continue
            }

            var albumPoints = 0
            if !wantedBase.isEmpty,
               foundAlbum == wantedAlbum || foundBase == wantedBase
                || foundAlbum.hasPrefix(wantedBase) {
                albumPoints = 4
            } else if !wantedTitle.isEmpty,
                      foundAlbum == wantedTitle || foundBase == wantedTitle {
                // The single for this song shares the record's artwork.
                albumPoints = 3
            }

            // An artist-only match is too loose; the record has to line up too.
            guard albumPoints > 0 else { continue }
            let score = artistPoints + albumPoints
            if score > (best?.score ?? -1) {
                best = (
                    score,
                    MotionArtworkResolution(squareURL: square, tallURL: tall)
                )
            }
        }

        return best?.resolution
    }

    private static func motionVideoURL(in value: Any?) -> URL? {
        guard let detail = value as? [String: Any] else { return nil }
        for key in ["video", "videoUrl", "hlsUrl", "url"] {
            if let string = detail[key] as? String,
               let url = URL(string: string) {
                return url
            }
        }
        return nil
    }

    private static func baseAlbum(_ value: String) -> String {
        value
            .replacingOccurrences(
                of: #"\b(deluxe|expanded|remaster(ed)?|anniversary|edition|version|bonus|special|explicit|clean)\b.*$"#,
                with: "",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespaces)
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            let matchRange = match.numberOfRanges > 1 ? match.range(at: 1) : match.range
            return Range(matchRange, in: text).map { String(text[$0]) }
        }
    }

    private static var storefront: String {
        let code = Locale.current.region?.identifier.lowercased() ?? "us"
        return code.count == 2 ? code : "us"
    }
}

// MARK: - Store

struct MotionArtworkLink: Codable {
    var streamURL: URL
    var tallStreamURL: URL?
    var resolvedAt: Date
    var tallResolvedAt: Date?
    var localFileName: String?
    var localBytes: Int64?
    var tallLocalFileName: String?
    var tallLocalBytes: Int64?
    var downloadedAt: Date?
    var lastUsedAt: Date?
}

/// Scan progress lives in its own observable object: covers observe the store
/// for links, and publishing a counter for every album walked made every
/// visible cover redraw on each step of a long scan.
@MainActor
final class MotionArtworkScanProgress: ObservableObject {
    @Published fileprivate(set) var isScanning = false
    @Published fileprivate(set) var done = 0
    @Published fileprivate(set) var total = 0
    @Published fileprivate(set) var lastFound: Int?
}

/// Keeps the resolved HLS URL plus an optional app-private offline copy.
/// Resolving is on demand; the scan only fills the URL index so the next play
/// is instant.
@MainActor
final class MotionArtworkStore: ObservableObject {
    @MainActor static let shared = MotionArtworkStore()

    @Published private(set) var links: [String: MotionArtworkLink] = [:]
    @Published private(set) var savedCoverCount = 0
    @Published private(set) var savedCoverBytes: Int64 = 0
    let scanProgress = MotionArtworkScanProgress()

    private var missing: [String: Date] = [:]
    private var inFlight: Set<String> = []
    private let resolver = MotionArtworkResolver()
    private let stateURL: URL
    private let mediaDirectory: URL
    private let cache = MotionArtworkCache()
    private var downloadTask: Task<Void, Never>?
    private var downloadKey: String?
    private let cacheLimit: Int64 = 300 * 1024 * 1024
    private let missingLifetime: TimeInterval = 30 * 24 * 60 * 60
    private static let offlineDefaultsKey = "motif.offlineAnimatedCovers"

    private struct DiskState: Codable {
        var links: [String: MotionArtworkLink] = [:]
        var missing: [String: Date] = [:]
    }

    private init() {
        let support = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
        let directory = support.appendingPathComponent("MotionArtwork", isDirectory: true)
        let media = directory.appendingPathComponent("Media", isDirectory: true)
        Self.preparePrivateDirectory(directory)
        Self.preparePrivateDirectory(media)
        stateURL = directory.appendingPathComponent("index.json")
        mediaDirectory = media
        load()
        reconcileLocalFiles()
    }

    static func albumKey(for track: Track) -> String {
        let artist = normalized(track.artist)
        let album = normalized(track.album)
        if album.isEmpty {
            return "\(artist)|\(normalized(track.title))"
        }
        return "\(artist)|\(album)"
    }

    func streamURL(for track: Track) -> URL? {
        links[Self.albumKey(for: track)]?.streamURL
    }

    /// Uses the app-private offline copy when there is one, otherwise streams.
    func playbackURL(for track: Track) -> URL? {
        guard let link = links[Self.albumKey(for: track)] else { return nil }
        if let local = localURL(for: link) { return local }
        return link.streamURL
    }

    /// The square local file for the in-app motion cover.
    func cachedArtworkFileURL(for track: Track) -> URL? {
        guard let link = links[Self.albumKey(for: track)] else { return nil }
        return localURL(for: link)
    }

    /// The tall local file the iPhone Lock Screen uses for full-bleed motion.
    func cachedTallArtworkFileURL(for track: Track) -> URL? {
        guard let link = links[Self.albumKey(for: track)] else { return nil }
        return tallLocalURL(for: link)
    }

    /// Called when playback starts. A miss is cached for 30 days; a network
    /// failure is not, so a later play tries again.
    func prepareForPlayback(_ track: Track) async {
        guard !Task.isCancelled else { return }
        let key = Self.albumKey(for: track)

        if var link = links[key] {
            touch(key)

            // Links saved before tall artwork support need one fresh resolve.
            if link.tallResolvedAt == nil {
                do {
                    if let resolution = try await resolver.resolve(track: track) {
                        link.streamURL = resolution.squareURL
                        link.tallStreamURL = resolution.tallURL
                        link.tallResolvedAt = Date()
                        links[key] = link
                        missing[key] = nil
                        save()
                    } else {
                        link.tallResolvedAt = Date()
                        links[key] = link
                        save()
                    }
                } catch {
                    // Keep the existing square link; a later play tries again.
                }
            }

            guard !Task.isCancelled else { return }
            startDownloadIfNeeded(key)
            return
        }

        if let missingAt = missing[key],
           Date().timeIntervalSince(missingAt) < missingLifetime { return }
        if inFlight.contains(key) { return }

        inFlight.insert(key)
        defer { inFlight.remove(key) }

        do {
            guard let resolution = try await resolver.resolve(track: track) else {
                missing[key] = Date()
                save()
                return
            }
            guard !Task.isCancelled else { return }
            links[key] = MotionArtworkLink(
                streamURL: resolution.squareURL,
                tallStreamURL: resolution.tallURL,
                resolvedAt: Date(),
                tallResolvedAt: Date()
            )
            missing[key] = nil
            save()
            startDownloadIfNeeded(key)
        } catch {
            // Leave unresolved; playback keeps the static cover.
        }
    }

    /// `force` clears the miss cache: a user asking again should retry the
    /// albums that failed, not reuse a month-old "not found".
    @discardableResult
    func scan(tracks: [Track], force: Bool = false) async -> Int {
        guard !scanProgress.isScanning else { return scanProgress.lastFound ?? 0 }
        if force {
            missing.removeAll()
        }

        var seen = Set<String>()
        var unique: [Track] = []
        for track in tracks {
            let key = Self.albumKey(for: track)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            unique.append(track)
        }
        guard !unique.isEmpty else {
            scanProgress.lastFound = 0
            return 0
        }

        scanProgress.isScanning = true
        scanProgress.done = 0
        scanProgress.total = unique.count
        scanProgress.lastFound = nil
        var found = 0
        // Links publish in batches and the index is written with them. Setting
        // the dictionary and saving once per album made every visible cover
        // redraw and the main actor block on disk during a long scan.
        var resolvedLinks: [String: MotionArtworkLink] = [:]

        for track in unique {
            if Task.isCancelled { break }
            let key = Self.albumKey(for: track)

            if links[key] != nil {
                found += 1
                scanProgress.done += 1
                continue
            }
            if let missingAt = missing[key],
               Date().timeIntervalSince(missingAt) < missingLifetime {
                scanProgress.done += 1
                continue
            }
            if inFlight.contains(key) {
                scanProgress.done += 1
                continue
            }

            inFlight.insert(key)
            var resolved: MotionArtworkResolution?
            var definitiveMiss = false
            do {
                resolved = try await resolver.resolve(track: track)
                definitiveMiss = resolved == nil
            } catch MotionArtworkError.rateLimited {
                inFlight.remove(key)
                break
            } catch {
                // Network failure: leave the album for a later scan.
            }
            inFlight.remove(key)

            if let resolved {
                resolvedLinks[key] = MotionArtworkLink(
                    streamURL: resolved.squareURL,
                    tallStreamURL: resolved.tallURL,
                    resolvedAt: Date(),
                    tallResolvedAt: Date()
                )
                found += 1
            } else if definitiveMiss {
                missing[key] = Date()
            }
            scanProgress.done += 1

            if resolvedLinks.count >= 20 {
                links.merge(resolvedLinks) { _, new in new }
                resolvedLinks.removeAll(keepingCapacity: true)
                save()
            }
        }

        if !resolvedLinks.isEmpty {
            links.merge(resolvedLinks) { _, new in new }
        }
        save()

        scanProgress.lastFound = found
        scanProgress.isScanning = false
        // New links can belong to the song already on screen, so let the player
        // refresh its artwork instead of waiting for the next track.
        if found > 0 {
            NotificationCenter.default.post(name: .motionArtworkCacheChanged, object: nil)
        }
        return found
    }

    // MARK: - Offline cache

    private var offlineEnabled: Bool {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Self.offlineDefaultsKey) != nil else { return true }
        return defaults.bool(forKey: Self.offlineDefaultsKey)
    }

    private func touch(_ key: String) {
        guard let link = links[key],
              link.localFileName != nil || link.tallLocalFileName != nil else { return }
        links[key]?.lastUsedAt = Date()
        save()
    }

    private func startDownloadIfNeeded(_ key: String) {
        guard offlineEnabled, let link = links[key] else { return }
        let needsSquare = link.localFileName == nil
        let needsTall = link.tallStreamURL != nil && link.tallLocalFileName == nil
        guard needsSquare || needsTall else { return }
        if downloadKey == key, downloadTask != nil { return }

        downloadTask?.cancel()
        downloadKey = key
        let squareURL = link.streamURL
        let tallURL = needsTall ? link.tallStreamURL : nil
        let squareDestination = mediaURL(for: key)
        let tallDestination = tallMediaURL(for: key)
        let existingSquareName = link.localFileName
        let existingSquareBytes = link.localBytes ?? 0

        downloadTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.downloadKey == key {
                    self.downloadTask = nil
                    self.downloadKey = nil
                }
            }

            var squareName = existingSquareName
            var squareBytes = existingSquareBytes
            if needsSquare {
                do {
                    squareBytes = try await self.cache.download(
                        streamURL: squareURL,
                        to: squareDestination
                    )
                    squareName = squareDestination.lastPathComponent
                } catch {
                    return
                }

                guard !Task.isCancelled,
                      self.links[key]?.streamURL == squareURL,
                      let downloadedSquareName = squareName
                else {
                    try? FileManager.default.removeItem(at: squareDestination)
                    return
                }

                // Publish the square cut immediately; the tall cut can follow.
                self.installLocalFile(
                    for: key,
                    fileName: downloadedSquareName,
                    bytes: squareBytes,
                    tallFileName: nil,
                    tallBytes: nil
                )
            }

            guard let squareName else { return }

            var tallName: String?
            var tallBytes: Int64?
            if let tallURL {
                do {
                    tallBytes = try await self.cache.download(
                        streamURL: tallURL,
                        to: tallDestination
                    )
                    tallName = tallDestination.lastPathComponent
                } catch {
                    // The square cover is still usable; retry the tall cut later.
                }
            }

            guard !Task.isCancelled else {
                if tallName != nil { try? FileManager.default.removeItem(at: tallDestination) }
                return
            }
            guard self.links[key]?.streamURL == squareURL else {
                if tallName != nil { try? FileManager.default.removeItem(at: tallDestination) }
                return
            }
            if needsTall, self.links[key]?.tallStreamURL != tallURL {
                if tallName != nil { try? FileManager.default.removeItem(at: tallDestination) }
                tallName = nil
                tallBytes = nil
            }

            if let tallName, let tallBytes {
                self.installLocalFile(
                    for: key,
                    fileName: squareName,
                    bytes: squareBytes,
                    tallFileName: tallName,
                    tallBytes: tallBytes
                )
            }
        }
    }

    private func installLocalFile(
        for key: String,
        fileName: String,
        bytes: Int64,
        tallFileName: String?,
        tallBytes: Int64?
    ) {
        guard var link = links[key] else { return }
        if link.localFileName == nil {
            link.localFileName = fileName
            link.localBytes = bytes
            link.downloadedAt = Date()
        }
        if let tallFileName, let tallBytes, link.tallLocalFileName == nil {
            link.tallLocalFileName = tallFileName
            link.tallLocalBytes = tallBytes
        }
        link.lastUsedAt = Date()
        links[key] = link
        enforceCacheLimit(keeping: key)
        save()
        refreshSavedCoverUsage()
        NotificationCenter.default.post(name: .motionArtworkCacheChanged, object: nil)
    }

    /// Settings reads this to show the private cache without exposing its files.
    func refreshSavedCoverUsage() {
        var count = 0
        var bytes: Int64 = 0

        for link in links.values {
            guard let name = link.localFileName else { continue }
            let url = mediaDirectory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            count += 1
            bytes += fileSize > 0 ? Int64(fileSize) : (link.localBytes ?? 0)

            if let tallName = link.tallLocalFileName {
                let tallURL = mediaDirectory.appendingPathComponent(tallName)
                if FileManager.default.fileExists(atPath: tallURL.path) {
                    let tallSize = (try? tallURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    bytes += tallSize > 0 ? Int64(tallSize) : (link.tallLocalBytes ?? 0)
                }
            }
        }

        savedCoverCount = count
        savedCoverBytes = bytes
    }

    func clearSavedCovers() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadKey = nil

        for (key, link) in Array(links) {
            if let name = link.localFileName {
                try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(name))
            }
            if let name = link.tallLocalFileName {
                try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(name))
            }
            links[key]?.localFileName = nil
            links[key]?.localBytes = nil
            links[key]?.tallLocalFileName = nil
            links[key]?.tallLocalBytes = nil
            links[key]?.downloadedAt = nil
            links[key]?.lastUsedAt = nil
        }

        if let files = try? FileManager.default.contentsOfDirectory(
            at: mediaDirectory,
            includingPropertiesForKeys: nil
        ) {
            for file in files {
                try? FileManager.default.removeItem(at: file)
            }
        }

        save()
        refreshSavedCoverUsage()
        NotificationCenter.default.post(name: .motionArtworkCacheChanged, object: nil)
    }

    private func localURL(for link: MotionArtworkLink) -> URL? {
        guard let name = link.localFileName else { return nil }
        let url = mediaDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func tallLocalURL(for link: MotionArtworkLink) -> URL? {
        guard let name = link.tallLocalFileName else { return nil }
        let url = mediaDirectory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func mediaURL(for key: String) -> URL {
        mediaDirectory.appendingPathComponent(MotionArtworkCache.fileName(for: key))
    }

    private func tallMediaURL(for key: String) -> URL {
        let squareName = MotionArtworkCache.fileName(for: key)
        let tallName = squareName.replacingOccurrences(of: ".mp4", with: "-tall.mp4")
        return mediaDirectory.appendingPathComponent(tallName)
    }

    private func reconcileLocalFiles() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: mediaDirectory,
            includingPropertiesForKeys: nil
        )) ?? []
        var referenced = Set<String>()

        for (key, link) in Array(links) {
            if let name = link.localFileName {
                let url = mediaDirectory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    referenced.insert(name)
                } else {
                    links[key]?.localFileName = nil
                    links[key]?.localBytes = nil
                    links[key]?.downloadedAt = nil
                }
            }

            if let name = link.tallLocalFileName {
                let url = mediaDirectory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    referenced.insert(name)
                } else {
                    links[key]?.tallLocalFileName = nil
                    links[key]?.tallLocalBytes = nil
                }
            }
        }

        for file in files where !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }

        enforceCacheLimit(keeping: nil)
        save()
        refreshSavedCoverUsage()
    }

    private func enforceCacheLimit(keeping key: String?) {
        var entries: [(key: String, bytes: Int64, used: Date)] = []

        for (key, link) in links {
            var bytes: Int64 = 0
            var foundFile = false

            if let name = link.localFileName {
                let url = mediaDirectory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    bytes += Int64(fileSize)
                    foundFile = true
                }
            }

            if let name = link.tallLocalFileName {
                let url = mediaDirectory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) {
                    let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    bytes += Int64(fileSize)
                    foundFile = true
                }
            }

            guard foundFile else { continue }
            entries.append((
                key,
                bytes,
                link.lastUsedAt ?? link.downloadedAt ?? link.resolvedAt
            ))
        }

        var total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > cacheLimit else { return }

        entries.sort { $0.used < $1.used }
        for entry in entries {
            guard total > cacheLimit else { break }
            if entry.key == key { continue }
            if let name = links[entry.key]?.localFileName {
                try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(name))
            }
            if let name = links[entry.key]?.tallLocalFileName {
                try? FileManager.default.removeItem(at: mediaDirectory.appendingPathComponent(name))
            }
            links[entry.key]?.localFileName = nil
            links[entry.key]?.localBytes = nil
            links[entry.key]?.tallLocalFileName = nil
            links[entry.key]?.tallLocalBytes = nil
            links[entry.key]?.downloadedAt = nil
            total -= entry.bytes
        }
    }

    private static func preparePrivateDirectory(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var directory = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? directory.setResourceValues(values)
        try? FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: directory.path
        )
    }

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(DiskState.self, from: data) else {
            return
        }
        links = state.links
        missing = state.missing
    }

    private func save() {
        let state = DiskState(links: links, missing: missing)
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Streaming view

struct MotionArtworkView: View {
    let url: URL
    let isActive: Bool

    @State private var ready = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        LoopingVideo(
            url: url,
            isActive: isActive && !reduceMotion && scenePhase == .active,
            onReady: { ready = true }
        )
        .opacity(ready ? 1 : 0)
        .animation(.easeOut(duration: 0.55), value: ready)
        .allowsHitTesting(false)
        .background(Color.clear)
        .onChange(of: url) { _ in ready = false }
        .onDisappear { ready = false }
    }
}

private struct LoopingVideo: UIViewRepresentable {
    let url: URL
    let isActive: Bool
    let onReady: () -> Void

    func makeUIView(context: Context) -> LoopingVideoUIView {
        let view = LoopingVideoUIView()
        view.onReady = onReady
        view.load(url)
        return view
    }

    func updateUIView(_ view: LoopingVideoUIView, context: Context) {
        if view.loadedURL != url {
            view.load(url)
        }
        view.setActive(isActive)
    }
}

private final class LoopingVideoUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var isReady = false
    private var notifiedReady = false
    private var active = false

    var onReady: (() -> Void)?
    private(set) var loadedURL: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = UIColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func load(_ url: URL) {
        teardown()
        loadedURL = url
        isReady = false
        notifiedReady = false

        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = true
        self.player = player
        playerLayer.player = player

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .readyToPlay else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.isReady = true
                if self.active { self.player?.play() }
                if !self.notifiedReady {
                    self.notifiedReady = true
                    self.onReady?()
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            guard let self, let player = self.player else { return }
            player.seek(to: .zero)
            if self.active { player.play() }
        }

        if active { player.play() }
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        if active {
            player?.play()
        } else {
            player?.pause()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    private func teardown() {
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player?.pause()
        playerLayer.player = nil
        player = nil
    }

    deinit {
        teardown()
    }
}
