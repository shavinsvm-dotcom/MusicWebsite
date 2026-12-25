import SwiftUI
import UIKit

/// Non-YouTube cover artwork for catalog items. MOTIF asks the iTunes Search
/// API — the same keyless catalogue the library enricher uses — for the album
/// cover, remembers the answer, and never touches a provider thumbnail.
actor CatalogArtworkStore {
    static let shared = CatalogArtworkStore()

    private static let cacheKey = "motif.catalog.artwork"

    private var resolved: [String: String]
    private var inFlight: Set<String> = []

    init() {
        resolved = (UserDefaults.standard.dictionary(forKey: Self.cacheKey) as? [String: String]) ?? [:]
    }

    func cachedArtwork(title: String, artist: String, album: String) -> URL? {
        let key = Self.key(title: title, artist: artist, album: album)
        return resolved[key].flatMap(URL.init(string:))
    }

    func artwork(title: String, artist: String, album: String) async -> URL? {
        // Demo screenshots stay offline and keep the seeded placeholder covers.
        guard !DemoMode.isEnabled else { return nil }
        let key = Self.key(title: title, artist: artist, album: album)
        if let value = resolved[key] { return URL(string: value) }
        guard !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        defer { inFlight.remove(key) }

        let trimmedAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)

        // Deezer answers remixes, live takes and SoundCloud uploads that the
        // iTunes album lookup misses, and it has no per-IP request cap.
        if let deezer = await Self.deezerArtwork(title: title, artist: artist) {
            resolved[key] = deezer.absoluteString
            UserDefaults.standard.set(resolved, forKey: Self.cacheKey)
            return deezer
        }

        guard let match = await ArtworkFinder.find(
            title: title,
            artist: artist,
            album: trimmedAlbum.isEmpty ? title : trimmedAlbum
        ) else { return nil }

        resolved[key] = match.artworkURL.absoluteString
        UserDefaults.standard.set(resolved, forKey: Self.cacheKey)
        return match.artworkURL
    }

    /// Looks up a cover again for a row whose current cover is wrong. The old
    /// cached answer is dropped first so the lookup cannot return it again.
    func freshArtwork(title: String, artist: String, album: String) async -> URL? {
        guard !DemoMode.isEnabled else { return nil }
        let key = Self.key(title: title, artist: artist, album: album)
        resolved.removeValue(forKey: key)
        UserDefaults.standard.set(resolved, forKey: Self.cacheKey)

        let trimmedAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        var found = await Self.deezerArtwork(title: title, artist: artist)
        if found == nil,
           let match = await ArtworkFinder.find(
               title: title,
               artist: artist,
               album: trimmedAlbum.isEmpty ? title : trimmedAlbum
           ) {
            found = match.artworkURL
        }
        guard let found else { return nil }
        resolved[key] = found.absoluteString
        UserDefaults.standard.set(resolved, forKey: Self.cacheKey)
        return found
    }

    private static func deezerArtwork(title: String, artist: String) async -> URL? {
        let query = [artist, title]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !query.isEmpty,
              var components = URLComponents(string: "https://api.deezer.com/search")
        else { return nil }
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let payload = try? JSONDecoder().decode(DeezerTrackSearch.self, from: data),
              let first = payload.data.first,
              let cover = first.album.coverBig ?? first.album.coverMedium,
              !cover.isEmpty
        else { return nil }
        return URL(string: cover)
    }

    private struct DeezerTrackSearch: Decodable {
        let data: [Track]

        struct Track: Decodable {
            let album: Album
        }

        struct Album: Decodable {
            let coverBig: String?
            let coverMedium: String?

            enum CodingKeys: String, CodingKey {
                case coverBig = "cover_big"
                case coverMedium = "cover_medium"
            }
        }
    }

    private static func key(title: String, artist: String, album: String) -> String {
        [artist, album, title]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .joined(separator: "|")
    }
}

/// Real artist photos for the catalog's artist shelves. Deezer's public
/// artist search needs no key, so an artist card shows a photo instead of an
/// album cover or a monogram.
actor ArtistPhotoStore {
    static let shared = ArtistPhotoStore()

    private static let cacheKey = "motif.catalog.artistPhotos"

    private var resolved: [String: String]
    private var inFlight: Set<String> = []

    init() {
        resolved = (UserDefaults.standard.dictionary(forKey: Self.cacheKey) as? [String: String]) ?? [:]
    }

    func cachedPhoto(name: String) -> URL? {
        resolved[name.lowercased()].flatMap(URL.init(string:))
    }

    func photo(name: String) async -> URL? {
        // Demo screenshots stay offline and keep the seeded placeholder covers.
        guard !DemoMode.isEnabled else { return nil }
        let key = name.lowercased()
        if let value = resolved[key] { return URL(string: value) }
        guard !inFlight.contains(key) else { return nil }
        inFlight.insert(key)
        defer { inFlight.remove(key) }

        guard var components = URLComponents(
            string: "https://api.deezer.com/search/artist"
        ) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "q", value: name),
            URLQueryItem(name: "limit", value: "1")
        ]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let payload = try? JSONDecoder().decode(DeezerResponse.self, from: data),
              let first = payload.data.first,
              let picture = first.pictureBig ?? first.pictureMedium,
              !picture.isEmpty
        else { return nil }

        resolved[key] = picture
        UserDefaults.standard.set(resolved, forKey: Self.cacheKey)
        return URL(string: picture)
    }

    private struct DeezerResponse: Decodable {
        let data: [Artist]
    }

    private struct Artist: Decodable {
        let pictureBig: String?
        let pictureMedium: String?

        enum CodingKeys: String, CodingKey {
            case pictureBig = "picture_big"
            case pictureMedium = "picture_medium"
        }
    }
}

/// MOTIF's own cover art. A row never draws a YouTube or SoundCloud
/// thumbnail: it asks the artwork pipeline for a real cover, keeps the
/// generated two-tone cover as the last resort, and only plays the animated
/// motion artwork while the card holds the middle of its shelf.
struct MotifCover: View {
    let title: String
    let artist: String
    var album: String = ""
    var thumbnail = false
    var card = false
    var highResolution = false
    /// An artist card looks for a real artist photo before album artwork.
    var artistPhoto = false
    /// A cover the caller already resolved, so a page of rows shares one
    /// lookup instead of asking for the same album repeatedly.
    var suppliedArtwork: URL?
    /// Resolving motion artwork is a network lookup, so rows skip it and only
    /// a card that is actually in focus asks for the animated artwork.
    var resolveMotion = false

    @ObservedObject private var motion = MotionArtworkStore.shared
    @Environment(\.isInCarouselShelf) private var inShelf
    @State private var artworkURL: URL?
    @State private var motionURL: URL?
    @State private var isFocused = false

    private var seed: String {
        let value = title.isEmpty ? artist : title + artist
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var motionTrack: Track {
        Track(
            title: title,
            artist: artist,
            album: album.isEmpty ? title : album,
            artworkURL: nil,
            mediaURL: URL(string: "https://motif.local/cover")!,
            duration: 0,
            source: .local
        )
    }

    var body: some View {
        ZStack {
            ArtworkView(
                url: artworkURL,
                seed: seed,
                highResolution: highResolution,
                thumbnail: thumbnail,
                card: card
            )

            if !thumbnail, motionIsActive, let motionURL {
                MotionArtworkView(url: motionURL, isActive: true)
            }
        }
        .clipped()
        .modifier(
            ShelfFocusModifier(
                enabled: inShelf && resolveMotion,
                isFocused: $isFocused
            )
        )
        .task(id: "\(seed)|\(suppliedArtwork?.absoluteString ?? "")") {
            await loadArtwork()
        }
        .task(id: motionIsActive) {
            guard motionIsActive else { return }
            await loadMotion()
        }
    }

    /// Only the card holding the middle of a shelf plays motion artwork.
    /// Grid cards and off-screen neighbours stay static, so a scrolling page
    /// never runs several video layers at once.
    private var motionIsActive: Bool {
        guard !thumbnail, resolveMotion else { return false }
        return inShelf && isFocused
    }

    private func loadArtwork() async {
        // Demo screenshots keep placeholder covers and skip all network work.
        guard !DemoMode.isEnabled else { return }
        guard artworkURL == nil else { return }

        if let suppliedArtwork {
            artworkURL = suppliedArtwork
            return
        }



        if artistPhoto {
            if let cached = await ArtistPhotoStore.shared.cachedPhoto(name: title) {
                artworkURL = cached
                return
            }
            if let photo = await ArtistPhotoStore.shared.photo(name: title) {
                artworkURL = photo
                return
            }
        }

        if let cached = await CatalogArtworkStore.shared.cachedArtwork(
            title: title,
            artist: artist,
            album: album
        ) {
            artworkURL = cached
            return
        }

        if let found = await CatalogArtworkStore.shared.artwork(
            title: title,
            artist: artist,
            album: album
        ) {
            artworkURL = found
        }
    }

    private func loadMotion() async {
        guard !DemoMode.isEnabled, !thumbnail, resolveMotion else { return }

        if motionURL == nil, let cached = motion.playbackURL(for: motionTrack) {
            motionURL = cached
        }
        guard resolveMotion, motionURL == nil else { return }

        await motion.prepareForPlayback(motionTrack)
        motionURL = motion.playbackURL(for: motionTrack)
    }

}

/// Tracks whether a shelf card sits in the middle of the screen. iOS 18 uses
/// the system's scroll visibility callback, which costs nothing per frame.
/// Older systems fall back to a throttled frame check (one update per 16 pt).
private struct ShelfFocusModifier: ViewModifier {
    let enabled: Bool
    @Binding var isFocused: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            if #available(iOS 18.0, *) {
                content.onScrollVisibilityChange(threshold: 0.6) { visible in
                    update(visible)
                }
            } else {
                content.background {
                    GeometryReader { proxy in
                        let frame = proxy.frame(in: .named(motifShelfSpace))
                        Color.clear
                            .onAppear { update(focused(frame)) }
                            .onChange(of: Int(frame.midX / 16)) { _ in
                                update(focused(frame))
                            }
                    }
                }
            }
        } else {
            content
        }
    }

    private func focused(_ frame: CGRect) -> Bool {
        abs(frame.midX - MotifShelf.contentWidth / 2) <= max(frame.width * 0.62, 64)
    }

    private func update(_ next: Bool) {
        guard next != isFocused else { return }
        withAnimation(.easeOut(duration: 0.22)) {
            isFocused = next
        }
    }
}
