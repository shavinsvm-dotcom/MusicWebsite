import Foundation

@MainActor
final class ProviderResolver {
    static let shared = ProviderResolver()

    private let soundCloud = SoundCloudProvider()
    private let youtube = YouTubeProvider()

    func metadata(for url: URL) async throws -> ProviderTrack {
        if soundCloud.canHandle(url) {
            return try await soundCloud.metadata(for: url)
        }
        if youtube.canHandle(url) {
            return try await youtube.metadata(for: url)
        }
        throw ProviderError.unsupportedURL
    }

    func stream(for track: Track) async throws -> ProviderStream {
        switch track.source {
        case .soundcloud:
            do {
                return try await soundCloud.stream(for: track)
            } catch {
                // A search row can point at a track the API then refuses
                // (private, removed, region-locked). Find the same recording
                // elsewhere instead of stopping with "unsupported URL".
                if let fallback = await catalogFallback(for: track) {
                    return fallback
                }
                throw error
            }
        case .youtube:
            do {
                return try await youtube.stream(for: track)
            } catch {
                // YouTube now regularly asks anonymous clients to "confirm
                // you're not a bot" without offering a stream. SoundCloud
                // often carries the same recording, so use it as a playback
                // fallback instead of leaving the row unplayable.
                if let fallback = await catalogFallback(for: track) {
                    return fallback
                }
                throw error
            }
        case .local, .preview, .cloud:
            // Rows written by older builds carry no provider id. Match the
            // recording in the catalog rather than refusing to play it.
            if let fallback = await catalogFallback(for: track) {
                return fallback
            }
            throw ProviderError.unsupportedURL
        }
    }

    private func isBotCheck(_ error: Error) -> Bool {
        let message = error.localizedDescription.lowercased()
        return message.contains("bot")
            || message.contains("sign in")
            || message.contains("login required")
            || message.contains("browser session")
            || message.contains("protected stream")
    }

    /// Last resort for a row whose own stream cannot be resolved: match the
    /// recording on the other catalog and play that.
    private func catalogFallback(for track: Track) async -> ProviderStream? {
        if let soundCloud = await soundCloudFallback(for: track) {
            return soundCloud
        }

        let query = [track.title, track.artist]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty,
              let found = try? await CatalogClient.shared.search(query)
        else { return nil }

        let targetTitle = coreTitle(track.title)
        for candidate in found.tracks.prefix(6) {
            guard candidate.providerTrackID != track.providerTrackID,
                  coreTitle(candidate.title) == targetTitle
            else { continue }

            switch candidate.source {
            case .youtube:
                if let stream = try? await youtube.stream(for: candidate.track) {
                    return stream
                }
            case .soundcloud:
                if let stream = try? await soundCloud.stream(for: candidate.track) {
                    return stream
                }
            case .local, .preview, .cloud:
                continue
            }
        }
        return nil
    }

    private func soundCloudFallback(for track: Track) async -> ProviderStream? {
        let targetTitle = coreTitle(track.title)
        let targetArtist = normalize(track.artist)
        guard !targetTitle.isEmpty else { return nil }

        let query = [track.title, track.artist]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: " ")
        guard let candidates = try? await soundCloud.searchTracks(query) else {
            return nil
        }

        let ranked = candidates.compactMap { candidate -> (CatalogTrack, Int)? in
            let candidateTitle = coreTitle(candidate.title)
            var score: Int
            if candidateTitle == targetTitle {
                score = 6
            } else if candidateTitle.contains(targetTitle), targetTitle.count >= 4 {
                score = 3
            } else if targetTitle.contains(candidateTitle), candidateTitle.count >= 4 {
                score = 2
            } else {
                return nil
            }

            if !targetArtist.isEmpty, targetArtist != "unknown artist" {
                let candidateArtist = normalize(candidate.artist)
                if candidateArtist == targetArtist {
                    score += 3
                } else if candidateArtist.contains(targetArtist)
                            || targetArtist.contains(candidateArtist) {
                    score += 1
                }
            }

            if track.duration > 0, candidate.duration > 0 {
                let delta = abs(track.duration - candidate.duration)
                if delta <= 3 {
                    score += 2
                } else if delta <= 12 {
                    score += 1
                } else if delta > 20 {
                    return nil
                }
            }
            return (candidate, score)
        }
        guard let best = ranked.max(by: { $0.1 < $1.1 })?.0 else {
            return nil
        }
        return try? await soundCloud.stream(for: best.track)
    }

    private func coreTitle(_ value: String) -> String {
        normalize(
            value.replacingOccurrences(
                of: #"[\(\[\{].*?[\)\]\}]"#,
                with: "",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"\s+-\s+(remaster(ed)?|radio edit|single version|album version).*$"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
        )
    }

    private func normalize(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(
                of: #"[^a-z0-9]+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
