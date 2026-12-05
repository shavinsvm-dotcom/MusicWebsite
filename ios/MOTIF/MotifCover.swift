import SwiftUI

/// MOTIF's own cover art. Catalog rows never draw a YouTube or SoundCloud
/// thumbnail; they get artwork drawn from the app's own pipeline, upgraded to
/// the animated motion cover once that has been resolved and cached.
struct MotifCover: View {
    let title: String
    let artist: String
    var album: String = ""
    var thumbnail = false
    var card = false
    var highResolution = false
    /// Resolving motion artwork is a network lookup, so rows skip it and only
    /// covers that are actually on screen ask for the animated artwork.
    var resolveMotion = false

    @ObservedObject private var motion = MotionArtworkStore.shared
    @State private var motionURL: URL?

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
                url: nil,
                seed: seed,
                highResolution: highResolution,
                thumbnail: thumbnail,
                card: card
            )

            if !thumbnail, let motionURL {
                MotionArtworkView(url: motionURL, isActive: true)
            }
        }
        .clipped()
        .task(id: seed) {
            guard !thumbnail else { return }

            if let cached = motion.playbackURL(for: motionTrack) {
                motionURL = cached
                return
            }
            guard resolveMotion else { return }

            await motion.prepareForPlayback(motionTrack)
            motionURL = motion.playbackURL(for: motionTrack)
        }
    }
}
