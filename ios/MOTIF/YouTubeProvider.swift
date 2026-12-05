import Foundation

/// Best-effort YouTube resolver. It reads the public watch page and uses an
/// unprotected `audio/mp4` adaptive format when YouTube provides one. It does
/// not implement BotGuard/PO tokens or signature deciphering, so many videos
/// will correctly fail with a clear message instead of playing something broken.
actor YouTubeProvider {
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
        return host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "youtu.be"
            || host.hasSuffix(".youtu.be")
    }

    func metadata(for url: URL) async throws -> ProviderTrack {
        let id = try videoID(from: url)
        let response = try await playerResponse(for: id)
        try validatePlayability(response)

        let details = response["videoDetails"] as? [String: Any] ?? [:]
        let title = details["title"] as? String ?? "YouTube"
        let artist = details["author"] as? String ?? "YouTube"
        let length = Double(details["lengthSeconds"] as? String ?? "") ?? 0
        let thumbnails = (details["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
        let artwork = thumbnails?.last?["url"] as? String

        return ProviderTrack(
            source: .youtube,
            providerTrackID: "yt:\(id)",
            pageURL: URL(string: "https://www.youtube.com/watch?v=\(id)")!,
            title: title,
            artist: artist,
            album: "YouTube",
            duration: max(0, length),
            artworkURL: artwork.flatMap(URL.init(string:))
        )
    }

    func stream(for track: Track) async throws -> ProviderStream {
        guard let providerID = track.providerTrackID, providerID.hasPrefix("yt:") else {
            throw ProviderError.notFound
        }
        let id = String(providerID.dropFirst(3))
        let response = try await playerResponse(for: id)
        try validatePlayability(response)

        guard let streaming = response["streamingData"] as? [String: Any],
              let formats = streaming["adaptiveFormats"] as? [[String: Any]]
        else {
            throw ProviderError.unavailable(
                "YouTube did not return an audio stream. It may require a browser session."
            )
        }

        let audio = formats.filter {
            ($0["mimeType"] as? String)?.hasPrefix("audio/mp4") == true
        }
        let preferred = audio.first(where: { ($0["itag"] as? Int) == 140 })
            ?? audio.first(where: { ($0["itag"] as? Int) == 139 })
            ?? audio.first

        guard let format = preferred else {
            throw ProviderError.unavailable("YouTube has no AAC audio for this track.")
        }
        guard let urlString = format["url"] as? String,
              let streamURL = URL(string: urlString)
        else {
            if format["signatureCipher"] != nil {
                throw ProviderError.youtubeExtractionUnavailable
            }
            throw ProviderError.unavailable("YouTube returned a protected stream URL.")
        }

        return ProviderStream(
            url: streamURL,
            codec: "aac",
            mimeType: "audio/mp4",
            isHLS: false,
            expiresAt: expiry(from: streamURL)
        )
    }

    private func validatePlayability(_ response: [String: Any]) throws {
        guard let status = response["playabilityStatus"] as? [String: Any] else { return }
        guard let state = status["status"] as? String, state != "OK" else { return }
        let reason = status["reason"] as? String ?? "YouTube refused playback."
        throw ProviderError.unavailable(reason)
    }

    private func playerResponse(for id: String) async throws -> [String: Any] {
        guard let url = URL(
            string: "https://www.youtube.com/watch?v=\(id)&hl=en&gl=US&bpctr=9999999999"
        ) else { throw ProviderError.badResponse }

        var request = URLRequest(url: url)
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else {
            throw ProviderError.unavailable("YouTube returned an unreadable page.")
        }

        let html = String(decoding: data, as: UTF8.self)
        return try jsonObject(after: "ytInitialPlayerResponse", in: html)
    }

    private func jsonObject(after marker: String, in html: String) throws -> [String: Any] {
        guard let markerRange = html.range(of: marker),
              let start = html[markerRange.upperBound...].firstIndex(of: "{")
        else {
            throw ProviderError.youtubeExtractionUnavailable
        }

        var depth = 0
        var inString = false
        var escaped = false
        var index = start

        while index < html.endIndex {
            let character = html[index]

            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else {
                if character == "\"" {
                    inString = true
                } else if character == "{" {
                    depth += 1
                } else if character == "}" {
                    depth -= 1
                    if depth == 0 {
                        let end = html.index(after: index)
                        let json = String(html[start..<end])
                        guard let data = json.data(using: .utf8),
                              let raw = try? JSONSerialization.jsonObject(with: data),
                              let object = raw as? [String: Any]
                        else { throw ProviderError.badResponse }
                        return object
                    }
                }
            }

            index = html.index(after: index)
        }

        throw ProviderError.youtubeExtractionUnavailable
    }

    private func videoID(from url: URL) throws -> String {
        if let host = url.host?.lowercased(), host == "youtu.be" {
            if let value = url.pathComponents.dropFirst().first, value.count == 11 {
                return value
            }
        }

        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let value = components.queryItems?.first(where: { $0.name == "v" })?.value,
           value.count == 11 {
            return value
        }

        let parts = url.pathComponents
        if let index = parts.firstIndex(of: "shorts"),
           parts.indices.contains(index + 1),
           parts[index + 1].count == 11 {
            return parts[index + 1]
        }
        if let index = parts.firstIndex(of: "embed"),
           parts.indices.contains(index + 1),
           parts[index + 1].count == 11 {
            return parts[index + 1]
        }

        guard let regex = try? NSRegularExpression(pattern: #"([A-Za-z0-9_-]{11})"#) else {
            throw ProviderError.unsupportedURL
        }
        let range = NSRange(url.absoluteString.startIndex..<url.absoluteString.endIndex, in: url.absoluteString)
        guard let match = regex.firstMatch(in: url.absoluteString, range: range),
              let matchRange = Range(match.range(at: 1), in: url.absoluteString)
        else { throw ProviderError.unsupportedURL }
        return String(url.absoluteString[matchRange])
    }

    private func expiry(from url: URL) -> Date? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let expire = components.queryItems?.first(where: { $0.name == "expire" })?.value,
              let seconds = TimeInterval(expire)
        else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }
}
