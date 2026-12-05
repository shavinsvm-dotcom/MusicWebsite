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
        try await stream(for: track, allowFallback: true)
    }

    private func stream(for track: Track, allowFallback: Bool) async throws -> ProviderStream {
        do {
            switch track.source {
            case .soundcloud:
                return try await soundCloud.stream(for: track)
            case .youtube:
                return try await youtube.stream(for: track)
            case .local, .preview, .cloud:
                // Rows written by older builds carry no provider id. Match the
                // recording in the catalog rather than refusing to play it.
                guard allowFallback, let fallback = await catalogStream(for: track) else {
                    throw ProviderError.unsupportedURL
                }
                return fallback
            }
        } catch {
            // A search row can point at a track the provider then refuses
            // (private, removed, region-locked, bot check). Match the same
            // recording in the other catalog instead of stopping with
            // "unsupported URL".
            guard allowFallback, let fallback = await catalogStream(for: track) else {
                throw error
            }
            return fallback
        }
    }

    /// Last resort for a row whose own stream cannot be resolved: ask Liner's
    /// recording matcher for a confident match and play that, without falling
    /// back again so two rows cannot bounce between each other.
    private func catalogStream(for track: Track) async -> ProviderStream? {
        guard let match = await TrackMatching.findCatalogMatch(
            title: track.title,
            artist: track.artist,
            duration: track.duration
        ) else { return nil }
        guard match.providerTrackID != track.providerTrackID else { return nil }
        return try? await stream(for: match.track, allowFallback: false)
    }
}
