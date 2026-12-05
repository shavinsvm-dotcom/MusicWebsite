import Foundation

/// YouTube resolver adapted from Liner's InnerTube playback strategy. The
/// public watch page often returns AAC formats without a playable URL, while
/// the VISIONOS and ANDROID_VR clients return direct googlevideo URLs without
/// a PO token or player-JS deciphering. If those clients are refused, the next
/// profile is tried before the import is rejected.
actor YouTubeProvider {
    private struct ClientProfile {
        let name: String
        let version: String
        let clientID: String
        let origin: String
        let userAgent: String
        let context: [String: Any]
    }

    private static let profiles: [ClientProfile] = [
        ClientProfile(
            name: "VISIONOS",
            version: "1.02",
            clientID: "101",
            origin: "https://www.youtube.com",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15",
            context: [
                "osName": "visionOS",
                "osVersion": "26.5.23O471",
                "deviceMake": "Apple",
                "deviceModel": "RealityDevice17,1"
            ]
        ),
        ClientProfile(
            name: "ANDROID_VR",
            version: "1.65.10",
            clientID: "28",
            origin: "https://www.youtube.com",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            context: [
                "osName": "Android",
                "osVersion": "12L",
                "deviceMake": "Oculus",
                "deviceModel": "Quest 3",
                "androidSdkVersion": 32
            ]
        ),
        ClientProfile(
            name: "WEB_REMIX",
            version: "1.20260911.08.00",
            clientID: "67",
            origin: "https://music.youtube.com",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            context: [:]
        )
    ]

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
        var lastError: Error?

        for profile in Self.profiles {
            do {
                let response = try await playerResponseWithBotRetry(for: id, profile: profile)
                try validatePlayability(response)
                let details = response["videoDetails"] as? [String: Any] ?? [:]
                return ProviderTrack(
                    source: .youtube,
                    providerTrackID: "yt:\(id)",
                    pageURL: URL(string: "https://www.youtube.com/watch?v=\(id)")!,
                    title: details["title"] as? String ?? "YouTube",
                    artist: details["author"] as? String ?? "YouTube",
                    album: "YouTube",
                    duration: max(0, Double(details["lengthSeconds"] as? String ?? "") ?? 0),
                    artworkURL: artworkURL(from: details)
                )
            } catch {
                lastError = error
            }
        }

        throw lastError ?? ProviderError.unavailable("YouTube is unavailable.")
    }

    func stream(for track: Track) async throws -> ProviderStream {
        guard let providerID = track.providerTrackID, providerID.hasPrefix("yt:") else {
            throw ProviderError.notFound
        }
        let id = String(providerID.dropFirst(3))
        var lastError: Error?

        for profile in Self.profiles {
            do {
                let response = try await playerResponseWithBotRetry(for: id, profile: profile)
                try validatePlayability(response)
                guard let format = bestAudioFormat(in: response) else {
                    throw ProviderError.unavailable(
                        "\(profile.name) returned no AAC audio for this track."
                    )
                }
                guard let urlString = format["url"] as? String,
                      let streamURL = URL(string: urlString)
                else {
                    if format["signatureCipher"] != nil {
                        throw ProviderError.youtubeExtractionUnavailable
                    }
                    throw ProviderError.unavailable(
                        "\(profile.name) returned a protected stream URL."
                    )
                }

                let contentLength = int64Value(format["contentLength"])
                try await assertReachable(streamURL, contentLength: contentLength)

                return ProviderStream(
                    url: streamURL,
                    codec: "aac",
                    mimeType: "audio/mp4",
                    isHLS: false,
                    expiresAt: expiry(from: streamURL),
                    contentLength: contentLength
                )
            } catch {
                lastError = error
            }
        }

        throw lastError ?? ProviderError.youtubeExtractionUnavailable
    }

    private func playerResponseWithBotRetry(
        for id: String,
        profile: ClientProfile
    ) async throws -> [String: Any] {
        var response = try await playerResponse(for: id, profile: profile)
        if needsFreshVisitor(response) {
            await YouTubeVisitorStore.shared.reset()
            response = try await playerResponse(for: id, profile: profile)
        }
        return response
    }

    private func needsFreshVisitor(_ response: [String: Any]) -> Bool {
        guard let status = response["playabilityStatus"] as? [String: Any],
              let state = status["status"] as? String,
              state != "OK"
        else { return false }
        let reason = (status["reason"] as? String ?? "").lowercased()
        return reason.contains("bot") || reason.contains("sign in")
    }

    private func playerResponse(
        for id: String,
        profile: ClientProfile
    ) async throws -> [String: Any] {
        guard let endpoint = URL(
            string: "\(profile.origin)/youtubei/v1/player?prettyPrint=false"
        ) else { throw ProviderError.badResponse }

        let visitorData = await YouTubeVisitorStore.shared.value()
        var client: [String: Any] = [
            "clientName": profile.name,
            "clientVersion": profile.version,
            "hl": "en",
            "gl": "US",
            "userAgent": profile.userAgent
        ]
        if let visitorData, !visitorData.isEmpty {
            client["visitorData"] = visitorData
        }
        for (key, value) in profile.context {
            client[key] = value
        }

        let body: [String: Any] = [
            "videoId": id,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "context": [
                "client": client,
                "user": ["lockedSafetyMode": false]
            ]
        ]

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(profile.clientID, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(profile.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue(profile.origin, forHTTPHeaderField: "X-Origin")
        request.setValue(profile.userAgent, forHTTPHeaderField: "User-Agent")
        if let visitorData, !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.badResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            throw ProviderError.unavailable(
                "YouTube \(profile.name) returned HTTP \(http.statusCode)."
            )
        }
        guard let raw = try? JSONSerialization.jsonObject(with: data),
              let object = raw as? [String: Any]
        else { throw ProviderError.badResponse }
        return object
    }

    private func validatePlayability(_ response: [String: Any]) throws {
        guard let status = response["playabilityStatus"] as? [String: Any] else { return }
        guard let state = status["status"] as? String, state == "OK" else {
            let reason = status["reason"] as? String ?? "YouTube refused playback."
            throw ProviderError.unavailable(reason)
        }
    }

    private func bestAudioFormat(in response: [String: Any]) -> [String: Any]? {
        guard let streaming = response["streamingData"] as? [String: Any],
              let formats = streaming["adaptiveFormats"] as? [[String: Any]]
        else { return nil }

        let audio = formats.filter { format in
            guard let mime = format["mimeType"] as? String else { return false }
            return mime.hasPrefix("audio/mp4") && !mime.contains("video")
        }
        return audio.first(where: { intValue($0["itag"]) == 140 })
            ?? audio.first(where: { intValue($0["itag"]) == 139 })
            ?? audio.first
    }

    private func artworkURL(from details: [String: Any]) -> URL? {
        let thumbnails = (details["thumbnail"] as? [String: Any])?["thumbnails"]
            as? [[String: Any]]
        guard let value = thumbnails?.last?["url"] as? String else { return nil }
        return URL(string: value)
    }

    /// Liner probes the first bytes of a googlevideo URL before accepting it;
    /// an expired or region-refused URL otherwise fails only after download.
    private func assertReachable(_ url: URL, contentLength: Int64?) async throws {
        let offset = (contentLength ?? 0) > 1_048_576 ? 1_048_576 : 0
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(offset)", forHTTPHeaderField: "Range")
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200 || http.statusCode == 206
        else {
            throw ProviderError.unavailable(
                "YouTube refused the audio stream (HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0))."
            )
        }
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

    private func intValue(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    private func int64Value(_ value: Any?) -> Int64? {
        if let value = value as? Int64 { return value }
        if let value = value as? NSNumber { return value.int64Value }
        if let value = value as? String { return Int64(value) }
        return nil
    }
}

/// YouTube binds anonymous playability to a visitor session. The app never
/// sends cookies, but a visitor id from the public YouTube page makes the
/// player request look like the web player and lets us refresh that session
/// once when YouTube asks for a bot check.
private actor YouTubeVisitorStore {
    static let shared = YouTubeVisitorStore()

    private var cached: String?
    private var loading = false

    func value() async -> String? {
        if let cached { return cached }
        guard !loading else { return nil }
        loading = true
        defer { loading = false }

        guard let url = URL(string: "https://www.youtube.com/") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let html = String(data: data, encoding: .utf8),
              let match = html.range(
                of: #"\"VISITOR_DATA\":\"([^\"]+)\""#,
                options: .regularExpression
              )
        else { return nil }

        let token = html[match]
            .replacingOccurrences(of: "\"VISITOR_DATA\":\"", with: "")
            .replacingOccurrences(of: "\"", with: "")
        guard !token.isEmpty else { return nil }
        cached = token
        return token
    }

    func reset() {
        cached = nil
    }
}
