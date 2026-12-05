import Foundation

/// Minimal SoundCloud client. It uses the same public web player API as the
/// website, caches the scraped client id, and exposes one playable stream for
/// the download pipeline. It deliberately does not implement search.
actor SoundCloudProvider {
    private struct Candidate {
        let url: String
        let codec: String
        let protocolName: String
    }

    private var clientID: String?
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = false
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

    func metadata(for url: URL) async throws -> ProviderTrack {
        let payload = try await resolve(url: url)
        return try map(payload)
    }

    func stream(for track: Track) async throws -> ProviderStream {
        guard let providerID = track.providerTrackID, providerID.hasPrefix("sc:"),
              let id = Int(providerID.dropFirst(3))
        else { throw ProviderError.notFound }

        let payload = try await trackPayload(id: id)
        return try await stream(from: payload)
    }

    private func resolve(url: URL) async throws -> [String: Any] {
        guard var components = URLComponents(
            string: "https://api-v2.soundcloud.com/resolve"
        ) else { throw ProviderError.badResponse }
        components.queryItems = [
            URLQueryItem(name: "url", value: url.absoluteString),
            URLQueryItem(name: "client_id", value: try await clientIDValue())
        ]
        guard let endpoint = components.url else { throw ProviderError.badResponse }
        return try await getJSON(endpoint)
    }

    private func trackPayload(id: Int) async throws -> [String: Any] {
        guard var components = URLComponents(
            string: "https://api-v2.soundcloud.com/tracks/\(id)"
        ) else { throw ProviderError.badResponse }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: try await clientIDValue())
        ]
        guard let endpoint = components.url else { throw ProviderError.badResponse }
        return try await getJSON(endpoint)
    }

    private func map(_ payload: [String: Any]) throws -> ProviderTrack {
        guard let id = payload["id"] as? Int,
              let title = payload["title"] as? String
        else { throw ProviderError.badResponse }

        if let kind = payload["kind"] as? String, kind != "track" {
            throw ProviderError.unavailable(
                "That link is a SoundCloud \(kind), not a single track."
            )
        }

        let artist = (payload["user"] as? [String: Any])?["username"] as? String
            ?? "SoundCloud"
        let pageURL = (payload["permalink_url"] as? String)
            .flatMap(URL.init(string:))
            ?? URL(string: "https://soundcloud.com/")!

        let artworkString = (payload["artwork_url"] as? String)?
            .replacingOccurrences(of: "-large", with: "-t500x500")
        let artworkURL = artworkString.flatMap(URL.init(string:))

        let durationMS: Double
        if let value = payload["duration"] as? Double {
            durationMS = value
        } else if let value = payload["duration"] as? Int {
            durationMS = Double(value)
        } else {
            durationMS = 0
        }

        return ProviderTrack(
            source: .soundcloud,
            providerTrackID: "sc:\(id)",
            pageURL: pageURL,
            title: title,
            artist: artist,
            album: "SoundCloud",
            duration: max(0, durationMS / 1000),
            artworkURL: artworkURL
        )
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

        let duration = (payload["duration"] as? Double)
            ?? (payload["duration"] as? Int).map(Double.init)
        let fullDuration = (payload["full_duration"] as? Double)
            ?? (payload["full_duration"] as? Int).map(Double.init)
        if let duration, let fullDuration,
           duration > 0, fullDuration > duration + 5_000 {
            throw ProviderError.unavailable(
                "SoundCloud only offers a preview of this track."
            )
        }

        // Current SoundCloud responses nest transcodings under `media`; older
        // responses kept them at the top level.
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
                guard var components = URLComponents(string: chosen.url) else {
                    throw ProviderError.badResponse
                }
                var items = components.queryItems ?? []
                items.removeAll { $0.name == "client_id" || $0.name == "track_authorization" }
                items.append(URLQueryItem(name: "client_id", value: try await clientIDValue()))
                if let trackAuthorization, !trackAuthorization.isEmpty {
                    items.append(
                        URLQueryItem(name: "track_authorization", value: trackAuthorization)
                    )
                }
                components.queryItems = items
                guard let endpoint = components.url else { throw ProviderError.badResponse }

                let streamPayload = try await getJSON(endpoint)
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

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.badResponse
        }
        if http.statusCode == 401 || http.statusCode == 403 {
            clientID = nil
            throw ProviderError.unavailable(
                "SoundCloud rejected the request. Tap Add again to refresh the session."
            )
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.unavailable("SoundCloud returned HTTP \(http.statusCode).")
        }
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any]
        else { throw ProviderError.badResponse }
        return object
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

    private func expiry(from url: URL) -> Date? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expire = components.queryItems?.first(where: { $0.name == "expire" })?.value,
              let seconds = TimeInterval(expire)
        else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
