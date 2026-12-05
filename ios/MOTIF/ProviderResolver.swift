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
            return try await soundCloud.stream(for: track)
        case .youtube:
            return try await youtube.stream(for: track)
        case .local, .preview, .cloud:
            throw ProviderError.unsupportedURL
        }
    }
}
