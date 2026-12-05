import Foundation

enum ProviderError: LocalizedError {
    case unsupportedURL
    case notFound
    case unavailable(String)
    case badResponse
    case youtubeExtractionUnavailable

    var errorDescription: String? {
        switch self {
        case .unsupportedURL:
            return "That link is not a supported SoundCloud or YouTube track."
        case .notFound:
            return "The track could not be found."
        case .unavailable(let message):
            return message
        case .badResponse:
            return "The provider returned an unreadable response."
        case .youtubeExtractionUnavailable:
            return "YouTube requires a browser session for this track. SoundCloud downloads are the reliable path."
        }
    }
}

struct ProviderTrack: Identifiable, Hashable {
    let source: Track.Source
    let providerTrackID: String
    let pageURL: URL
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let artworkURL: URL?

    var id: String { providerTrackID }

    /// Provider rows keep a stable page URL in `streamURL` so removing a
    /// download can restore the row without re-resolving it.
    var track: Track {
        Track(
            title: title,
            artist: artist,
            album: album,
            artworkURL: artworkURL,
            mediaURL: pageURL,
            duration: duration,
            source: source,
            streamURL: pageURL,
            providerTrackID: providerTrackID
        )
    }
}

struct ProviderStream {
    let url: URL
    let codec: String
    let mimeType: String
    let isHLS: Bool
    let expiresAt: Date?
    var contentLength: Int64? = nil
}
