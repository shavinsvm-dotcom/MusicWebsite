import Foundation

enum CatalogError: LocalizedError {
    case unsupportedSource
    case notFound
    case badResponse
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedSource:
            return "This catalog item is not supported."
        case .notFound:
            return "That catalog page could not be loaded."
        case .badResponse:
            return "The catalog returned an unreadable response."
        case .unavailable(let message):
            return message
        }
    }
}

enum CatalogKind: String, Hashable {
    case track
    case artist
    case album
    case playlist
}

/// One playable song in the global catalog. `trackID` stays stable while the
/// result row is on screen, so the player and row selection refer to the same
/// queue entry without adding the song to the library first.
struct CatalogTrack: Identifiable, Hashable {
    let id: String
    let source: Track.Source
    let providerTrackID: String
    let title: String
    let artist: String
    var album: String
    let duration: Double
    var artworkURL: URL?
    let pageURL: URL
    let trackID: UUID
    /// The release year when the catalog shows one.
    var year: Int? = nil
    /// Plays or views as the catalog rounds them, when the row shows a count.
    var plays: Int? = nil
    var explicit: Bool = false
    /// "music-video" or "premium-only" when the row is not the plain song.
    var audioVariant: String? = nil
    /// A row YouTube Music lists but cannot play (upcoming album, greyed out).
    var unavailable: Bool = false
    var trackNumber: Int? = nil
    /// Official catalog music (an art track or official music video) or a
    /// verified SoundCloud uploader. Used by the "Verified only" filter.
    var verified: Bool = false

    init(
        id: String,
        source: Track.Source,
        providerTrackID: String,
        title: String,
        artist: String,
        album: String,
        duration: Double,
        artworkURL: URL?,
        pageURL: URL,
        trackID: UUID = UUID(),
        year: Int? = nil,
        plays: Int? = nil,
        explicit: Bool = false,
        audioVariant: String? = nil,
        unavailable: Bool = false,
        trackNumber: Int? = nil,
        verified: Bool = false
    ) {
        self.id = id
        self.source = source
        self.providerTrackID = providerTrackID
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.artworkURL = artworkURL
        self.pageURL = pageURL
        self.trackID = trackID
        self.year = year
        self.plays = plays
        self.explicit = explicit
        self.audioVariant = audioVariant
        self.unavailable = unavailable
        self.trackNumber = trackNumber
        self.verified = verified
    }

    func withAlbum(_ value: String) -> CatalogTrack {
        guard !value.isEmpty, album != value else { return self }
        var copy = self
        copy.album = value
        return copy
    }

    func withArtwork(_ value: URL?) -> CatalogTrack {
        guard let value, artworkURL == nil else { return self }
        var copy = self
        copy.artworkURL = value
        return copy
    }

    func withTrackNumber(_ value: Int) -> CatalogTrack {
        var copy = self
        copy.trackNumber = value
        return copy
    }

    init(_ providerTrack: ProviderTrack) {
        self.init(
            id: providerTrack.providerTrackID,
            source: providerTrack.source,
            providerTrackID: providerTrack.providerTrackID,
            title: providerTrack.title,
            artist: providerTrack.artist,
            album: providerTrack.album,
            duration: providerTrack.duration,
            artworkURL: providerTrack.artworkURL,
            pageURL: providerTrack.pageURL
        )
    }

    var providerTrack: ProviderTrack {
        ProviderTrack(
            source: source,
            providerTrackID: providerTrackID,
            pageURL: pageURL,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            artworkURL: artworkURL
        )
    }

    /// The transient row handed to the player. Its media URL is the provider
    /// page until PlayerManager resolves the real stream.
    var track: Track {
        var track = providerTrack.track
        track.id = trackID
        return track
    }

    var durationText: String {
        guard duration.isFinite, duration > 0 else { return "" }
        let total = Int(duration.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct CatalogCollection: Identifiable, Hashable {
    let id: String
    let browseID: String
    let kind: CatalogKind
    let source: Track.Source
    let title: String
    let subtitle: String
    let artworkURL: URL?
    let trackCount: Int?
    var year: Int? = nil
    /// An explicit platform verification result. `nil` means the row did not
    /// carry a badge; albums and playlists from the official catalog stay
    /// visible, while artists must be explicitly verified.
    var verified: Bool? = nil

    var isArtist: Bool { kind == .artist }

    /// Artist rows carry follower or listener counts; keep them compact in
    /// cards and detail headers instead of showing every digit.
    var displaySubtitle: String {
        isArtist ? SearchText.abbreviatingCounts(in: subtitle) : subtitle
    }

    var isVerified: Bool { verified ?? true }

    /// Only an explicit platform badge counts for an artist. The old listener
    /// heuristic let impostor pages with bought followers through.
    var isVerifiedArtist: Bool {
        guard isArtist else { return true }
        return verified == true
    }
}

struct CatalogSearchResults {
    var tracks: [CatalogTrack] = []
    var collections: [CatalogCollection] = []
    var isEmpty: Bool { tracks.isEmpty && collections.isEmpty }
}

/// A full artist page, including the releases behind the page carousels.
struct CatalogArtistDetails {
    let collection: CatalogCollection
    let tracks: [CatalogTrack]
    let albums: [CatalogCollection]
    let singles: [CatalogCollection]
    let bio: String?
    let monthlyListeners: String?
}

/// The catalog content shown before a search: real artist pages and their
/// albums, so the Browse page never fills with unrelated tracks.
struct CatalogHighlights {
    var artists: [CatalogCollection] = []
    var albums: [CatalogCollection] = []
    /// Popular songs from the same searches. They seed the Tigris song cache
    /// ahead of playback.
    var tracks: [CatalogTrack] = []
}

struct CatalogCollectionDetails {
    let collection: CatalogCollection
    let tracks: [CatalogTrack]
    var year: Int? = nil
    var coverURL: URL? = nil
    var artist: String? = nil
    var author: String? = nil
    var description: String? = nil
    var trackCount: Int? = nil
}
