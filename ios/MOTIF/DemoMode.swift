import Foundation

/// Launch switches used by the simulator screenshot job. Seeded content, the
/// skipped network refresh and the initial screen make captures deterministic;
/// normal launches are untouched.
enum DemoMode {
    enum Screen: String {
        case home
        case library
        case lyrics
        case player
        case settings
    }

    private static let screenPrefix = "--motif-screen="

    static var isEnabled: Bool {
        arguments.contains("--motif-screenshots")
    }

    static var screen: Screen? {
        guard let argument = arguments.first(where: { $0.hasPrefix(screenPrefix) }) else {
            return nil
        }
        return Screen(rawValue: String(argument.dropFirst(screenPrefix.count)))
    }

    private static var arguments: [String] {
        ProcessInfo.processInfo.arguments
    }

#if DEBUG
    /// For You rows that mirror the seeded demo library. The screenshot job
    /// must not wait on the live catalog, so these stand in for the network
    /// response and use the same titles and artists as the library seeds.
    static var highlights: CatalogHighlights {
        let songs: [(title: String, artist: String, album: String)] = [
            ("Midnight Drive", "Lilt", "After Hours"),
            ("Glass Horizon", "Nova Vale", "Soft Focus"),
            ("Paper Lanterns", "The Quiet Hours", "Night Swimming"),
            ("Slow Motion", "Ember & Ash", "Static Bloom"),
            ("Golden Hour", "Lilt", "After Hours")
        ]

        var highlights = CatalogHighlights()
        highlights.tracks = songs.enumerated().map { index, song in
            CatalogTrack(
                id: "demo-track-\(index)",
                source: .local,
                providerTrackID: "demo-track-\(index)",
                title: song.title,
                artist: song.artist,
                album: song.album,
                duration: 60,
                artworkURL: nil,
                pageURL: URL(fileURLWithPath: "/demo/lyrics-\(index)")
            )
        }
        highlights.albums = [
            ("After Hours", "Lilt", 2),
            ("Soft Focus", "Nova Vale", 1),
            ("Night Swimming", "The Quiet Hours", 1),
            ("Static Bloom", "Ember & Ash", 1)
        ].map { title, artist, count in
            CatalogCollection(
                id: "demo-album-\(title)",
                browseID: "",
                kind: .album,
                source: .local,
                title: title,
                subtitle: artist,
                artworkURL: nil,
                trackCount: count
            )
        }
        highlights.artists = [
            ("Lilt", "1.2M monthly listeners"),
            ("Nova Vale", "840K monthly listeners"),
            ("The Quiet Hours", "510K monthly listeners"),
            ("Ember & Ash", "390K monthly listeners")
        ].map { name, listeners in
            CatalogCollection(
                id: "demo-artist-\(name)",
                browseID: "",
                kind: .artist,
                source: .local,
                title: name,
                subtitle: listeners,
                artworkURL: nil,
                trackCount: nil,
                verified: true
            )
        }
        return highlights
    }
#endif
}
