import AVKit
import Foundation
import SwiftUI
import UIKit

/// Screen positions shared by the mini player cover and the full player cover.
/// They live in separate view trees (the mini player sits in the tab bar
/// accessory), so the root view flies a stand-in cover between these frames.
final class PlayerMorphBridge {
    static let shared = PlayerMorphBridge()

    var miniCoverFrame: CGRect = .zero
    var miniCornerRadius: CGFloat = 10.5
    var miniTrackID: UUID?
    var miniCoverURL: URL?
    var heroFrame: CGRect = .zero
    var heroURL: URL?
}

struct MiniPlayer: View {
    /// How the mini player is drawn.
    /// - `floating`: own glass pill above the tab bar (iOS 16–18).
    /// - `accessory`: inside the system tab accessory, which supplies the
    ///   Liquid Glass capsule (iOS 26).
    /// - `inline`: tucked into the minimized tab bar (iOS 26).
    enum Presentation {
        case floating
        case accessory
        case inline
    }

    @EnvironmentObject private var player: PlayerManager
    @Binding var showNowPlaying: Bool
    var coverHidden: Bool = false
    var presentation: Presentation = .floating
    @State private var artworkURL: URL?
    @State private var previousPulse = 0
    @State private var nextPulse = 0
    @State private var playBounce = false

    private var isInline: Bool { presentation == .inline }
    private var isFloating: Bool { presentation == .floating }

    var body: some View {
        Group {
            if let track = player.current {
                if isInline {
                    inlinePlayer(track)
                } else {
                    fullPlayer(track)
                }
            }
        }
        .animation(MotifMotion.control, value: player.current == nil)
        .task(id: player.current?.id) {
            guard let track = player.current else {
                artworkURL = nil
                return
            }
            // Drop the last song's resolved cover first so it can never
            // flash when the mini player returns.
            artworkURL = nil
            await resolveArtwork(track)
        }
    }

    // MARK: - Full pill

    private func fullPlayer(_ track: Track) -> some View {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        showNowPlaying = true
                    } label: {
                        HStack(spacing: 9) {
                            cover(track, size: 34, cornerRadius: 10.5, ring: true)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(track.title)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .contentTransition(.opacity)
                                Text(track.artist)
                                    .font(.system(size: 10, weight: .regular))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .contentTransition(.opacity)
                            }

                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(MotifPressStyle(scale: 0.98, opacity: 0.9))
                    .layoutPriority(1)
                    .accessibilityLabel("Open player")
                    .accessibilityIdentifier("mini.player")

                    GlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                previousPulse += 1
                                withAnimation(MotifMotion.control) {
                                    player.previous()
                                }
                            } label: {
                                Image(systemName: "backward.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .motifBounce(tick: previousPulse)
                                    .frame(width: 30, height: 30)
                                    .background { Circle().fill(Color.motifGlassHighlight) }
                                    .contentShape(Circle())
                                    .playerGlass(Circle(), interactive: true)
                            }
                            .buttonStyle(PlayerControlPressStyle())
                            .accessibilityLabel("Previous")

                            Button {
                                playBounce = true
                                withAnimation(MotifMotion.control) {
                                    player.toggle()
                                }
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 150_000_000)
                                    playBounce = false
                                }
                            } label: {
                                PlayPauseGlyph(isPlaying: player.isPlaying, size: 15)
                                    .scaleEffect(playBounce ? 1.16 : 1)
                                    .animation(
                                        .spring(response: 0.22, dampingFraction: 0.55),
                                        value: playBounce
                                    )
                                    .frame(width: 34, height: 34)
                                    .background { Circle().fill(Color.motifGlassHighlight) }
                                    .contentShape(Circle())
                                    .playerGlass(Circle(), interactive: true)
                            }
                            .buttonStyle(PlayerControlPressStyle(scale: 0.93, pressedOpacity: 0.9, haptic: .medium))
                            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

                            Button {
                                nextPulse += 1
                                withAnimation(MotifMotion.control) {
                                    player.next()
                                }
                            } label: {
                                Image(systemName: "forward.fill")
                                    .font(.system(size: 12, weight: .semibold))
                                    .motifBounce(tick: nextPulse)
                                    .frame(width: 30, height: 30)
                                    .background { Circle().fill(Color.motifGlassHighlight) }
                                    .contentShape(Circle())
                                    .playerGlass(Circle(), interactive: true)
                            }
                            .buttonStyle(PlayerControlPressStyle())
                            .accessibilityLabel("Next")
                        }
                    }
                }
                .animation(MotifMotion.artwork, value: track.id)
                .padding(.horizontal, isFloating ? 8 : 10)
                .frame(height: isFloating ? 46 : 50)
                .frame(maxWidth: .infinity)
            }
            .background {
                if isFloating {
                    Color.clear
                        .playerGlass(Capsule())
                }
            }
            .contentShape(Capsule())
            .motifShadow(isFloating ? 1.0 : 0)
            .padding(.horizontal, isFloating ? 20 : 0)
            .padding(.bottom, isFloating ? 6 : 0)
            .transition(
                isFloating
                    ? .move(edge: .bottom).combined(with: .opacity)
                    : .opacity
            )
    }

    // MARK: - Inline (minimized tab bar)

    private func inlinePlayer(_ track: Track) -> some View {
        HStack(spacing: 6) {
            Button {
                showNowPlaying = true
            } label: {
                HStack(spacing: 7) {
                    cover(track, size: 26, cornerRadius: 7.5, ring: false)
                    Text(track.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.9))
            .layoutPriority(1)
            .accessibilityLabel("Open player")
            .accessibilityIdentifier("mini.player")

            Button {
                playBounce = true
                withAnimation(MotifMotion.control) {
                    player.toggle()
                }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    playBounce = false
                }
            } label: {
                PlayPauseGlyph(isPlaying: player.isPlaying, size: 13)
                    .scaleEffect(playBounce ? 1.16 : 1)
                    .animation(
                        .spring(response: 0.22, dampingFraction: 0.55),
                        value: playBounce
                    )
                    .frame(width: 26, height: 26)
                    .background { Circle().fill(Color.motifGlassHighlight) }
                    .contentShape(Circle())
            }
            .buttonStyle(PlayerControlPressStyle(scale: 0.93, pressedOpacity: 0.9, haptic: .medium))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
        }
        .frame(height: 34)
        .padding(.horizontal, 4)
        .animation(MotifMotion.artwork, value: track.id)
        .transition(.opacity)
    }

    // MARK: - Cover

    private func cover(
        _ track: Track,
        size: CGFloat,
        cornerRadius: CGFloat,
        ring: Bool
    ) -> some View {
        ArtworkView(
            url: artworkURL ?? track.artworkURL,
            seed: track.title + track.artist,
            thumbnail: true
        )
        .id(track.id)
        .frame(width: size, height: size)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        reportCoverFrame(
                            proxy.frame(in: .global),
                            track: track,
                            cornerRadius: cornerRadius
                        )
                    }
                    .onChange(of: proxy.frame(in: .global)) { frame in
                        reportCoverFrame(
                            frame,
                            track: track,
                            cornerRadius: cornerRadius
                        )
                    }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            if ring {
                ArtworkProgressRing(size: size + 2, cornerRadius: cornerRadius + 1)
            }
        }
        // The root view hides this cover while its stand-in copy flies between
        // the mini player and the player, so no second cover is on screen.
        .opacity(coverHidden ? 0 : 1)
        .transition(.opacity)
    }

    /// Writes the mini player cover's screen frame for the player morph.
    private func reportCoverFrame(_ frame: CGRect, track: Track, cornerRadius: CGFloat) {
        let bridge = PlayerMorphBridge.shared
        bridge.miniCoverFrame = frame
        bridge.miniCornerRadius = cornerRadius
        bridge.miniTrackID = track.id
        bridge.miniCoverURL = artworkURL ?? track.artworkURL
    }

    private func reportResolvedCover(_ url: URL?, track: Track) {
        let bridge = PlayerMorphBridge.shared
        bridge.miniCoverURL = url ?? track.artworkURL
        bridge.miniTrackID = track.id
    }

    /// The mini player draws the catalog's own cover, since provider
    /// thumbnails are blocked.
    private func resolveArtwork(_ track: Track) async {
        // Demo screenshots keep placeholder covers and skip all network work.
        guard !DemoMode.isEnabled else { return }
        if let url = track.artworkURL, !ArtworkImageCache.isProviderThumbnail(url) {
            artworkURL = url
            reportResolvedCover(url, track: track)
            return
        }

        if let cached = await CatalogArtworkStore.shared.cachedArtwork(
            title: track.title,
            artist: track.artist,
            album: track.album
        ) {
            artworkURL = cached
            reportResolvedCover(cached, track: track)
            return
        }

        let resolved = await CatalogArtworkStore.shared.artwork(
            title: track.title,
            artist: track.artist,
            album: track.album
        )
        artworkURL = resolved
        reportResolvedCover(resolved, track: track)
    }

}

/// Reports the big player cover's screen frame so the stand-in cover can
/// land on it exactly. The cover stays laid out while hidden, so the frame is
/// valid from the first layout pass.
private struct HeroCoverFrameReporter: ViewModifier {
    let url: URL?
    let report: (CGRect, URL?) -> Void

    func body(content: Content) -> some View {
        content.background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        report(proxy.frame(in: .global), url)
                    }
                    .onChange(of: proxy.frame(in: .global)) { frame in
                        report(frame, url)
                    }
                    .onChange(of: url) { newURL in
                        report(proxy.frame(in: .global), newURL)
                    }
            }
        }
    }
}

private struct PlayerBackdrop: View {
    let artworkURL: URL?
    let cachedImage: UIImage?

    @State private var image: UIImage?
    @State private var gradient = PlayerGradient.fallback

    private var displayImage: UIImage? {
        image ?? cachedImage
    }

    var body: some View {
        GeometryReader { geometry in
            let screen = geometry.size

            ZStack {
                Color.black

                // The wash only shows while the pre-blurred cover is still
                // being prepared. Once it arrives the gradient is dropped
                // entirely, so no full-screen mesh sits under an opaque image.
                if displayImage == nil {
                    PlayerGradientView(gradient: gradient)
                }

                // The cache image is already blurred and colour-graded, so it
                // is drawn as a plain fill instead of paying for another live
                // full-surface blur on every frame.
                if let displayImage {
                    Image(uiImage: displayImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: screen.width, height: screen.height)
                        .clipped()
                        .opacity(0.6)
                        .transition(.opacity)
                }

                // The backdrop already mirrors the bottom's blurred
                // refraction band above the cover, so the top only needs a
                // light scrim to keep the bar readable. The bottom falloff
                // stays exactly as it was.
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.38), location: 0),
                        .init(color: .black.opacity(0.15), location: 0.12),
                        .init(color: .black.opacity(0.00), location: 0.30),
                        .init(color: .black.opacity(0.22), location: 0.50),
                        .init(color: .black.opacity(0.34), location: 0.66),
                        .init(color: .black.opacity(0.72), location: 0.88),
                        .init(color: .black, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            // Pin the backdrop to the screen. Without a definite height the
            // resizable image reports its own aspect-derived height, which
            // stretches the player's root ZStack and clips its chrome.
            .frame(width: screen.width, height: screen.height)
            .clipped()
            .animation(MotifMotion.artwork, value: artworkURL)
            .animation(MotifMotion.settle, value: displayImage != nil)
        }
        .ignoresSafeArea()
        .task(id: artworkURL) {
            await load()
        }
    }

    private func load() async {
        guard let artworkURL else {
            image = nil
            gradient = .fallback
            return
        }

        image = PlaybackBackdropCache.shared.image(for: artworkURL)
        gradient = PlaybackBackdropCache.shared.gradient(for: artworkURL) ?? .fallback

        async let gradientTask = PlaybackBackdropCache.shared.prepareGradient(for: artworkURL)
        async let imageTask = PlaybackBackdropCache.shared.prepare(for: artworkURL)

        let nextGradient = await gradientTask
        guard !Task.isCancelled else { return }
        gradient = nextGradient

        if let prepared = await imageTask {
            guard !Task.isCancelled else { return }
            image = prepared
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var library: LibraryStore

    let backdropImage: UIImage?
    let onClose: () -> Void
    /// Keeps the large cover hidden while the stand-in cover flies to it.
    var heroHidden: Bool = false
    /// Reports the large cover's screen frame and artwork URL.
    var onHeroChange: ((CGRect, URL?) -> Void)? = nil

    @ObservedObject private var motionArtwork = MotionArtworkStore.shared
    @AppStorage("motif.animatedCovers") private var animatedCovers = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showQueue = false
    @State private var contentRevealed = false
    @State private var lyricsTrack: Track?
    @State private var lyricsFinderTrack: Track?
    /// The URL the backdrop blurs. Provider thumbnails are blocked, so the
    /// catalog's resolved artwork stands in for them.
    @State private var artworkSource: URL?
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 58
    @ScaledMetric(relativeTo: .body) private var artistSize: CGFloat = 14
    @ScaledMetric(relativeTo: .caption) private var metaSize: CGFloat = 11

    private var currentTrack: Track? {
        guard let current = player.current else { return nil }
        return library.resolve(current)
    }

    private var isMotionActive: Bool {
        player.isPlaying
            && !showQueue
            && lyricsTrack == nil
            && lyricsFinderTrack == nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let track = currentTrack {
                backdrop(track)
                content(track)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "music.note")
                        .font(.system(size: 34, weight: .light))
                    Text("Nothing playing")
                        .font(.headline)
                }
                .foregroundStyle(.white.opacity(0.8))
            }
        }
        .environment(\.colorScheme, .dark)
        .onAppear { revealContent() }
        .task(id: currentTrack.map { "\($0.id)-\(animatedCovers)" }) {
            guard animatedCovers, let track = currentTrack else { return }
            await motionArtwork.prepareForPlayback(track)
        }
        .sheet(isPresented: $showQueue) {
            UpNextView()
                .environmentObject(player)
        }
        .sheet(item: $lyricsTrack) { track in
            LyricsView(track: track)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(player.progress)
        }
        .sheet(item: $lyricsFinderTrack) { track in
            LyricsFinderView(track: track)
                .environmentObject(library)
        }
        .alert(
            "Couldn’t complete that",
            isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { if !$0 { library.errorMessage = nil } }
            )
        ) {
            Button("OK") { library.errorMessage = nil }
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    /// The zoom shows only the cover and its backdrop. The rest of the
    /// player fades in after the zoom lands, so nothing stretches or jumps.
    private func revealContent() {
        guard !contentRevealed else { return }
        if reduceMotion {
            contentRevealed = true
            return
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            withAnimation(.easeOut(duration: 0.28)) {
                contentRevealed = true
            }
        }
    }

    private func backdrop(_ track: Track) -> some View {
        PlayerBackdrop(
            artworkURL: artworkSource,
            cachedImage: backdropImage
        )
        .task(id: track.id) {
            // Never keep the previous song's resolved cover while this song
            // resolves its own.
            artworkSource = nil
            await resolveArtworkSource(track)
        }
    }

    private func resolveArtworkSource(_ track: Track) async {
        // Demo screenshots keep placeholder covers and skip all network work.
        guard !DemoMode.isEnabled else { return }
        if let url = track.artworkURL, !ArtworkImageCache.isProviderThumbnail(url) {
            artworkSource = url
            return
        }

        if let cached = await CatalogArtworkStore.shared.cachedArtwork(
            title: track.title,
            artist: track.artist,
            album: track.album
        ) {
            artworkSource = cached
            return
        }

        artworkSource = await CatalogArtworkStore.shared.artwork(
            title: track.title,
            artist: track.artist,
            album: track.album
        )
    }


    private func content(_ track: Track) -> some View {
        GeometryReader { geometry in
            // Slightly wider than the screen so the artwork never exposes a
            // side seam; the extra edge is clipped by the display.
            let artSide = min(
                geometry.size.width + 12,
                geometry.size.height * 0.53
            )
            let motionURL = animatedCovers ? motionArtwork.playbackURL(for: track) : nil

            ZStack(alignment: .top) {
                ZStack {
                    ArtworkView(
                        url: artworkSource ?? track.artworkURL,
                        seed: track.title + track.artist,
                        highResolution: true
                    )

                    if let motionURL {
                        MotionArtworkView(url: motionURL, isActive: isMotionActive)
                            .frame(width: artSide, height: artSide)
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    } else {
                        // Static artwork keeps the hand-off; once motion is
                        // primary, its frame owns the hero instead.
                        if let backdropImage {
                            Image(uiImage: backdropImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: artSide, height: artSide)
                                .mask(
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black, location: 0),
                                            .init(color: .black.opacity(0.84), location: 0.09),
                                            .init(color: .black.opacity(0.36), location: 0.18),
                                            .init(color: .clear, location: 0.30),
                                            .init(color: .clear, location: 0.69),
                                            .init(color: .black.opacity(0.72), location: 0.91),
                                            .init(color: .black, location: 1)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .opacity(0.86)
                                .allowsHitTesting(false)
                        }

                    }
                }
                .compositingGroup()
                .id(track.id)
                .transition(
                    .asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.94)),
                        removal: .opacity
                    )
                )
                .frame(width: artSide, height: artSide)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black.opacity(0.55), location: 0.09),
                            .init(color: .black, location: 0.24),
                            .init(color: .black, location: 0.62),
                            .init(color: .black.opacity(0.40), location: 0.85),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .opacity(heroHidden ? 0 : 1)
                .modifier(
                    HeroCoverFrameReporter(url: artworkSource ?? track.artworkURL) { frame, url in
                        onHeroChange?(frame, url)
                        return ()
                    }
                )
                .scaleEffect(player.isPlaying ? 1 : 0.94)
                .animation(LiltMotion.release, value: player.isPlaying)
                .position(
                    x: geometry.size.width / 2,
                    y: geometry.size.height * 0.38
                )
                .animation(LiltMotion.smooth, value: track.id)

                VStack(spacing: 0) {
                    Spacer(minLength: 0)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(track.title)
                            .font(
                                .system(
                                    size: min(titleSize, 68),
                                    weight: .black
                                )
                            )
                            .tracking(-1.6)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                            .minimumScaleFactor(0.55)
                            .allowsTightening(true)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                            .motifTextShadow()

                        Text(track.artist)
                            .font(
                                .system(
                                    size: min(artistSize, 17),
                                    weight: .medium
                                )
                            )
                            .foregroundStyle(.white.opacity(0.60))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .contentTransition(.opacity)
                            .motifTextShadow()

                        HStack(spacing: 7) {
                            Image(systemName: "opticaldisc")
                                .font(.system(size: 10, weight: .medium))
                            Text(metadataText(track))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .font(
                            .system(
                                size: min(metaSize, 13),
                                weight: .medium
                            )
                        )
                        .foregroundStyle(.white.opacity(0.56))
                        .padding(.top, 1)
                        .contentTransition(.opacity)
                        .motifTextShadow()

                        HStack(spacing: 8) {
                            Button {
                                showQueue = true
                            } label: {
                                Label("Up Next", systemImage: "list.bullet")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.78))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .playerGlass(Capsule(), interactive: true)
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.94))
                            .accessibilityLabel("Up Next")

                            Menu {
                                lyricsOptions(track)
                            } label: {
                                Label(
                                    track.lyrics?.isEmpty == false ? "Lyrics" : "Find Lyrics",
                                    systemImage: "quote.bubble"
                                )
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.78))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .playerGlass(Capsule(), interactive: true)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.94))
                            .accessibilityLabel("Lyrics")
                            .accessibilityIdentifier("player.lyrics")
                        }
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
                    .animation(MotifMotion.artwork, value: track.id)

                    NowPlayingScrubber()
                        .padding(.horizontal, 20)
                        .padding(.top, 10)

                    controls(track)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                        .padding(.bottom, -14)
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .opacity(contentRevealed ? 1 : 0)

                VStack(spacing: 0) {
                    topBar(track)
                        .padding(.top, 4)
                    Spacer(minLength: 0)
                }
                .opacity(contentRevealed ? 1 : 0)
            }
        }
    }

    private func topBar(_ track: Track) -> some View {
        ZStack {
            GlassGroup(spacing: 10) {
                HStack {
                    Button {
                        onClose()
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .playerGlass(Circle())
                }
                .buttonStyle(PlayerControlPressStyle())
                .accessibilityLabel("Close player")

                Spacer()

                HStack(spacing: 8) {
                    AirPlayRoutePicker()
                        .frame(width: 40, height: 40)
                        .playerGlass(Circle())

                    Menu {
                        Section("This Song") {
                            if track.isDownloadable {
                                if library.isDownloaded(track) {
                                    Button(role: .destructive) {
                                        library.removeDownload(track)
                                    } label: {
                                        Label("Remove download", systemImage: "icloud.slash")
                                    }
                                } else {
                                    Button {
                                        Task {
                                            // The player can show a catalog
                                            // row the library has not saved
                                            // yet; save it so the download has
                                            // a row to attach to.
                                            library.add([track])
                                            await library.download(track)
                                        }
                                    } label: {
                                        Label("Download for offline", systemImage: "arrow.down.circle")
                                    }
                                    .disabled(library.isDownloading(track))
                                }
                            }

                        }

                        if !library.playlists.isEmpty {
                            Menu {
                                ForEach(library.playlists) { playlist in
                                    Button(playlist.name) {
                                        library.add(track, to: playlist.id)
                                    }
                                }
                            } label: {
                                Label("Add to Playlist", systemImage: "text.badge.plus")
                            }
                        }

                        Section("Playback") {
                            Button {
                                MotifHaptics.play(.light)
                                player.setAutomix(!player.automixEnabled)
                            } label: {
                                Label(
                                    player.automixEnabled ? "Automix · On" : "Automix",
                                    systemImage: "waveform.path.ecg"
                                )
                            }

                            Menu {
                                if player.isSleepTimerActive {
                                    Button {
                                        player.cancelSleepTimer()
                                    } label: {
                                        Label("Cancel Sleep Timer", systemImage: "xmark.circle")
                                    }
                                    Divider()
                                }

                                ForEach([5, 10, 15, 30, 45, 60], id: \.self) { minutes in
                                    Button("\(minutes) minutes") {
                                        player.setSleepTimer(minutes: minutes)
                                    }
                                }
                            } label: {
                                Label(
                                    player.sleepTimerRemainingText.map { "Sleep Timer · \($0)" } ?? "Sleep Timer",
                                    systemImage: "moon.zzz"
                                )
                            }

                            Menu {
                                ForEach([0, 2, 4, 6, 8, 12], id: \.self) { seconds in
                                    Button {
                                        player.setCrossfade(Double(seconds))
                                    } label: {
                                        HStack {
                                            Text(seconds == 0 ? "Off" : "\(seconds) seconds")
                                            if abs(player.crossfadeDuration - Double(seconds)) < 0.01 {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Label(
                                    player.crossfadeDuration > 0
                                        ? "Crossfade · \(Int(player.crossfadeDuration))s"
                                        : "Crossfade",
                                    systemImage: "arrow.left.arrow.right"
                                )
                            }
                        }

                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .playerGlass(Circle())
                }
                .buttonStyle(PlayerControlPressStyle())
                .accessibilityLabel("More options")
                }
                }
            }

            Text("Now playing")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.8)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.82))
                .shadow(color: .black.opacity(0.50), radius: 6, y: 1)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 24)
        .frame(height: 44)
    }

    private func controls(_ track: Track) -> some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
            FavoriteHeartButton(isFavorite: library.isFavorite(track)) {
                withAnimation(MotifMotion.control) {
                    library.toggleFavorite(track)
                }
            }

            circularButton(icon: "shuffle", active: player.isShuffled) {
                withAnimation(MotifMotion.control) {
                    player.toggleShuffle()
                }
            }
            .accessibilityLabel(player.isShuffled ? "Turn shuffle off" : "Shuffle")

            repeatButton

            Spacer(minLength: 2)

            Button {
                withAnimation(MotifMotion.control) {
                    player.previous()
                }
            } label: {
                Image(systemName: "backward.end.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .playerGlass(Circle())
            }
            .buttonStyle(PlayerControlPressStyle())
            .accessibilityLabel("Previous")

            Button {
                withAnimation(MotifMotion.control) {
                    player.toggle()
                }
            } label: {
                PlayPauseGlyph(isPlaying: player.isPlaying, size: 25, weight: .bold)
                    .foregroundStyle(.white)
                    .frame(width: 68, height: 68)
                    .playerGlass(Circle())
            }
            .buttonStyle(PlayerControlPressStyle(scale: 0.93, pressedOpacity: 0.9, haptic: .medium))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            .accessibilityIdentifier("player.playPause")

            Button {
                withAnimation(MotifMotion.control) {
                    player.next()
                }
            } label: {
                Image(systemName: "forward.end.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 42, height: 42)
                    .playerGlass(Circle())
            }
            .buttonStyle(PlayerControlPressStyle())
            .accessibilityLabel("Next")
            }
            .shadow(color: .black.opacity(0.30), radius: 12, y: 5)
        }
    }

    private func circularButton(
        icon: String,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(active ? Color.white : Color.white.opacity(0.62))
                .motifBounce(active)
                .frame(width: 42, height: 42)
                .motifReplace()
                .playerGlass(Circle())
        }
        .buttonStyle(PlayerControlPressStyle(haptic: .selection))
    }

    private var repeatButton: some View {
        Button {
            withAnimation(MotifMotion.control) {
                player.cycleRepeat()
            }
        } label: {
            ZStack(alignment: .bottom) {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.62) : Color.white)
                    .motifBounce(player.repeatMode != .off)

                if player.repeatMode != .off {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 3.5, height: 3.5)
                        .offset(y: 2)
                        .transition(.opacity)
                }
            }
            .animation(MotifMotion.control, value: player.repeatMode)
            .frame(width: 42, height: 42)
            .playerGlass(Circle())
        }
        .buttonStyle(PlayerControlPressStyle(haptic: .selection))
        .accessibilityLabel("Repeat")
        .accessibilityValue(repeatLabel)
    }

    private var repeatLabel: String {
        switch player.repeatMode {
        case .off: return "Off"
        case .all: return "All"
        case .one: return "One"
        }
    }

    @ViewBuilder
    private func lyricsOptions(_ track: Track) -> some View {
        if track.lyrics?.isEmpty == false {
            Button {
                lyricsTrack = track
            } label: {
                Label("View Lyrics", systemImage: "quote.bubble")
            }

            Divider()
        }

        Button {
            lyricsFinderTrack = track
        } label: {
            Label(
                track.lyrics?.isEmpty == false ? "Find Different Lyrics" : "Find Lyrics Online",
                systemImage: "globe"
            )
        }
    }


    private func metadataText(_ track: Track) -> String {
        let album = track.album.isEmpty ? "Single" : track.album
        guard let year = track.releaseYear else { return album }
        return "\(album) · \(year)"
    }

}

/// The transport heart. Tapping it pops the symbol, twists it back to rest and
/// fires a quick spark burst without blocking the next tap.
private struct FavoriteHeartButton: View {
    let isFavorite: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var burstProgress: CGFloat = 1
    @State private var heartScale: CGFloat = 1
    @State private var heartRotation: Double = 0
    @State private var pulseToken = 0

    var body: some View {
        Button {
            let adding = !isFavorite
            action()
            MotifHaptics.play(adding ? .success : .soft)
            animate(adding: adding)
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(isFavorite ? Color.white : Color.white.opacity(0.62))
                .shadow(color: .white.opacity(isFavorite ? 0.34 : 0), radius: 6)
                .scaleEffect(heartScale)
                .rotationEffect(.degrees(heartRotation))
                .motifReplace()
                .frame(width: 42, height: 42)
                .playerGlass(Circle())
                .overlay {
                    heartBurst
                }
                .contentShape(Circle())
        }
        .buttonStyle(PlayerControlPressStyle(scale: 1, pressedOpacity: 1, haptic: nil))
        .accessibilityLabel(isFavorite ? "Remove favorite" : "Favorite")
        .accessibilityValue(isFavorite ? "Favorite" : "Not favorite")
    }

    private var heartBurst: some View {
        ZStack {
            if isFavorite, burstProgress < 1 {
                ForEach(0..<8, id: \.self) { index in
                    spark(index: index)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func spark(index: Int) -> some View {
        let angle = Double(index) / 8 * 2 * Double.pi
        let distance = 9 + 15 * burstProgress

        return Image(systemName: index.isMultiple(of: 2) ? "heart.fill" : "circle.fill")
            .font(.system(size: index.isMultiple(of: 2) ? 5 : 2.5, weight: .bold))
            .foregroundStyle(.white)
            .offset(
                x: CGFloat(cos(angle)) * distance,
                y: CGFloat(sin(angle)) * distance
            )
            .scaleEffect(1 - burstProgress * 0.55)
            .opacity(Double(1 - burstProgress))
    }

    private func animate(adding: Bool) {
        guard !reduceMotion else { return }

        pulseToken += 1
        let token = pulseToken

        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            burstProgress = 0
            heartScale = 0.82
            heartRotation = adding ? -16 : 12
        }

        withAnimation(.spring(response: 0.26, dampingFraction: 0.46)) {
            heartScale = adding ? 1.32 : 1.20
            heartRotation = 0
        }
        withAnimation(.easeOut(duration: 0.52)) {
            burstProgress = 1
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            guard token == pulseToken else { return }
            withAnimation(.spring(response: 0.32, dampingFraction: 0.64)) {
                heartScale = 1
            }
        }
    }
}

struct NowPlayingScrubber: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var progress: PlaybackProgress

    @State private var isScrubbing = false
    @State private var sliderValue = 0.0
    @State private var lastSeekAt = Date.distantPast

    private var duration: Double {
        max(player.duration, 0)
    }

    var body: some View {
        VStack(spacing: 4) {
            // The system slider keeps Apple's thumb and drag feel. Only the
            // track is taller so the position is easier to read and drag.
            ThickSlider(
                value: $sliderValue,
                range: 0...max(duration, 1),
                isEnabled: duration > 0,
                onEditingChanged: { editing, value in
                    if editing {
                        isScrubbing = true
                        MotifHaptics.play(.light)
                    } else {
                        let target = clamped(value)
                        sliderValue = target
                        player.seek(to: target)
                        lastSeekAt = Date()
                        isScrubbing = false
                    }
                }
            )
            .frame(height: 34)
            .opacity(duration > 0 ? 1 : 0.45)
            // Bridge the 4 Hz progress ticks without animating the thumb
            // while a finger is on it.
            .animation(
                isScrubbing ? nil : .linear(duration: 0.24),
                value: sliderValue
            )
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(timeText(sliderValue)) of \(timeText(duration))")

            HStack {
                Text(timeText(sliderValue))
                Spacer()
                Text(timeText(max(duration - sliderValue, 0)))
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.white.opacity(0.66))
            .shadow(color: .black.opacity(0.40), radius: 4, y: 1)
            .padding(.horizontal, 2)
        }
        .onAppear {
            sliderValue = clamped(progress.elapsed)
        }
        .onChange(of: player.current?.id) { _ in
            // A new track starts at zero; never animate the old position
            // rewinding across the slider.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                sliderValue = 0
            }
            lastSeekAt = Date()
        }
        .onChange(of: progress.elapsed) { elapsed in
            guard !isScrubbing,
                  Date().timeIntervalSince(lastSeekAt) > 0.35
            else { return }
            let next = clamped(elapsed)
            guard abs(next - sliderValue) > 0.02 else { return }
            sliderValue = next
        }
        .onChange(of: duration) { _ in
            guard !isScrubbing,
                  Date().timeIntervalSince(lastSeekAt) > 0.35
            else { return }
            sliderValue = clamped(progress.elapsed)
        }
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, 0), duration)
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Apple's `UISlider` with a taller track. It keeps the system thumb, the
/// system drag physics and the system accessibility adjustments; only the
/// track height changes.
private struct ThickSlider: UIViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let isEnabled: Bool
    /// Called with the editing state and the slider's exact value, so the
    /// final seek never reads a stale SwiftUI binding.
    let onEditingChanged: (Bool, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> ThickTrackSlider {
        let slider = ThickTrackSlider()
        slider.minimumTrackTintColor = .white
        slider.maximumTrackTintColor = UIColor.white.withAlphaComponent(0.24)
        slider.isContinuous = true
        slider.addTarget(
            context.coordinator,
            action: #selector(Coordinator.valueChanged(_:)),
            for: .valueChanged
        )
        slider.addTarget(
            context.coordinator,
            action: #selector(Coordinator.touchDown(_:)),
            for: [.touchDown, .touchDragEnter]
        )
        slider.addTarget(
            context.coordinator,
            action: #selector(Coordinator.touchUp(_:)),
            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
        )
        return slider
    }

    func updateUIView(_ slider: ThickTrackSlider, context: Context) {
        context.coordinator.parent = self
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(range.upperBound)
        slider.isEnabled = isEnabled
        guard !context.coordinator.isEditing else { return }
        let target = Float(min(max(value, range.lowerBound), range.upperBound))
        if abs(slider.value - target) > 0.0001 {
            slider.value = target
        }
    }

    final class Coordinator: NSObject {
        var parent: ThickSlider
        var isEditing = false

        init(_ parent: ThickSlider) {
            self.parent = parent
        }

        @objc func valueChanged(_ slider: UISlider) {
            parent.value = Double(slider.value)
        }

        @objc func touchDown(_ slider: UISlider) {
            guard !isEditing else { return }
            isEditing = true
            parent.onEditingChanged(true, Double(slider.value))
        }

        @objc func touchUp(_ slider: UISlider) {
            guard isEditing else { return }
            let final = Double(slider.value)
            parent.value = final
            isEditing = false
            parent.onEditingChanged(false, final)
        }
    }
}

private final class ThickTrackSlider: UISlider {
    private let trackHeight: CGFloat = 8

    override func trackRect(forBounds bounds: CGRect) -> CGRect {
        let base = super.trackRect(forBounds: bounds)
        return CGRect(
            x: base.minX,
            y: base.midY - trackHeight / 2,
            width: base.width,
            height: trackHeight
        )
    }
}

struct UpNextView: View {
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let current = player.current {
                    Section("Now Playing") {
                        QueueRow(
                            track: current,
                            isCurrent: true,
                            isPlaying: player.isPlaying
                        )
                    }
                }

                Section("Next Up") {
                    if player.upNextTracks.isEmpty {
                        Text("Nothing queued. Add songs from any song’s menu.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(player.upNextTracks.enumerated()), id: \.element.id) { index, track in
                            Button {
                                player.jumpTo(track)
                                dismiss()
                            } label: {
                                QueueRow(track: track, isCurrent: false)
                            }
                            .buttonStyle(.plain)
                            .swipeActions {
                                Button(role: .destructive) {
                                    player.removeFromUpNext(at: IndexSet(integer: index))
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                            .accessibilityHint("Plays this song now")
                        }
                        .onMove { source, destination in
                            player.moveUpNext(from: source, to: destination)
                        }
                        .onDelete { offsets in
                            player.removeFromUpNext(at: offsets)
                        }
                    }
                }
            }
            .navigationTitle("Up Next")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        if !player.upNextTracks.isEmpty {
                            Button("Clear") {
                                player.clearUpNext()
                            }
                        }

                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .presentationDetents([.medium, .large])
    }
}

struct AirPlayRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .white
        picker.activeTintColor = .white
        picker.prioritizesVideoDevices = false
        picker.backgroundColor = .clear
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}

private struct QueueRow: View {
    let track: Track
    let isCurrent: Bool
    var isPlaying = false

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(
                url: track.artworkURL,
                seed: track.title + track.artist,
                thumbnail: true
            )
            .frame(width: 44, height: 44)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isCurrent {
                PlayingWaveform(isPlaying: isPlaying)
                    .frame(width: 14, height: 12)
            }

            Text(track.durationText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}
