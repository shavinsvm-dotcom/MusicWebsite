import SwiftUI
import UIKit

/// Shown until the saved library is applied. It hides the empty library
/// state that would otherwise appear for the first frames.
private struct LibraryLoadingView: View {
    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()
            ProgressView()
                .controlSize(.large)
                .tint(.secondary)
                .accessibilityLabel("Loading your library")
        }
    }
}

enum AppTab: String, Hashable {
    case forYou
    case newReleases
    case podcasts
    case search
    case library
}

struct RootView: View {
    @StateObject private var library = LibraryStore()
    @StateObject private var player = PlayerManager()
    @StateObject private var routeMonitor = AudioRouteMonitor()
    @StateObject private var ambient = AmbientModel()
    @State private var showNowPlaying = false
    @State private var selectedTab: AppTab = .forYou
    @State private var pendingSearch: String?
    @State private var attemptedLyricsIDs: Set<UUID> = []
    @State private var lyricsPreview: Track?
    @State private var showRootSettings = false
    @State private var pendingWidgetURL: URL?
    @State private var previousLaunchStage: String? =
        DemoMode.isEnabled ? nil : LaunchTrace.priorStage()
    @AppStorage("motif.appearance") private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage("motif.automaticLyrics") private var automaticLyrics = true

    /// Where the player presentation is in its cover morph.
    private enum PlayerPhase {
        case closed
        case opening
        case open
        case closing
    }

    @State private var playerPhase: PlayerPhase = .closed
    @State private var playerOverlayOpacity: Double = 0
    @State private var playerHeroHidden = true
    @State private var morphVisible = false
    @State private var morphOpacity: Double = 1
    @State private var morphHighResolution = false
    @State private var morphFrame: CGRect = .zero
    @State private var morphCornerRadius: CGFloat = 10.5
    @State private var morphURL: URL?
    @State private var morphSeed = ""
    @State private var morphLookupTitle: String?
    @State private var morphLookupArtist: String?
    @State private var morphLookupAlbum: String?
    @State private var morphToken = UUID()

    private var playerPresented: Binding<Bool> {
        Binding(
            get: { showNowPlaying },
            set: { showNowPlaying = $0 }
        )
    }

    private var resolvedColorScheme: ColorScheme? {
        AppAppearance.resolved(appearanceRaw)
    }

    var body: some View {
        ZStack {
            tabs
                .modifier(
                    MiniPlayerHost(
                        showNowPlaying: playerPresented,
                        hasTrack: player.current != nil,
                        player: player,
                        coverHidden: playerPhase != .closed
                    )
                )

            if playerPhase != .closed {
                playerCoverContent
                    .environmentObject(ambient)
                    .opacity(playerOverlayOpacity)
                    .ignoresSafeArea()
                    .zIndex(1)
            }

            if morphVisible {
                morphCover
                    .zIndex(2)
            }
        }
        .transaction { transaction in
                if DemoMode.isEnabled {
                    transaction.disablesAnimations = true
                }
            }
            .tint(Color.motifControlTint)
            .preferredColorScheme(resolvedColorScheme)
            // The saved library is read in the background. Until it lands, a
            // plain loading surface stands in for the tabs, so no screen can
            // flash "No songs" first.
            .overlay {
                if !library.hasLoaded {
                    LibraryLoadingView()
                }
            }
            .task {
                LaunchTrace.mark("root appeared")
                await library.ensureLoaded()
                await library.repairProviderCovers()
                LaunchTrace.mark("covers repaired")
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                LaunchTrace.finish()
            }
            .alert(
                "Last launch stopped",
                isPresented: Binding(
                    get: { previousLaunchStage != nil },
                    set: { if !$0 { previousLaunchStage = nil } }
                )
            ) {
                Button("OK") { previousLaunchStage = nil }
            } message: {
                Text(previousLaunchStage ?? "")
            }
            .environmentObject(library)
            .environmentObject(player)
            .environmentObject(player.progress)
            .environmentObject(player.nowPlaying)
            .environmentObject(ambient)
            .overlay {
                if !showNowPlaying {
                    AirPodsMomentOverlay(monitor: routeMonitor)
                }
            }
            .sheet(item: $lyricsPreview) { track in
                LyricsView(track: track)
                    .environmentObject(library)
                    .environmentObject(player)
                    .environmentObject(player.progress)
            }
            .sheet(isPresented: $showRootSettings) {
                SettingsView()
                    .environmentObject(library)
                    .environmentObject(player)
                    .environmentObject(ambient)
            }
            .onOpenURL { url in
                if url.isFileURL {
                    Task { await library.importFiles([url]) }
                    selectedTab = .library
                    return
                }

                guard url.scheme == "motif" else { return }
                handleDeepLink(url)
            }
            .onChange(of: library.tracks.count) { _ in
                resolvePendingWidgetURL()
            }
            .alert(
                "Playback stopped",
                isPresented: Binding(
                    get: { player.playbackError != nil },
                    set: { if !$0 { player.clearPlaybackError() } }
                )
            ) {
                Button("OK") { player.clearPlaybackError() }
            } message: {
                Text(player.playbackError ?? "")
            }
            .task {
                await preparePlayback()
            }
            .task(id: player.current?.id) {
                await fetchAutomaticLyrics()
            }
            .onChange(of: showNowPlaying) { presented in
                if presented {
                    openPlayer()
                } else {
                    closePlayer()
                }
            }
    }

    private func preparePlayback() async {
        player.onTrackStarted = { track in
            library.recordPlay(track)
        }
        player.automixContinuationProvider = { [weak library] current, excluded in
            guard let library else { return nil }
            let candidates = library.tracks.filter { !excluded.contains($0.id) }
            let sameAlbum = candidates.filter {
                !$0.album.isEmpty && $0.album == current.album
            }
            let sameArtist = candidates.filter { $0.artist == current.artist }
            return sameAlbum.randomElement()
                ?? sameArtist.randomElement()
                ?? candidates.randomElement()
        }
        if DemoMode.isEnabled {
            // Keep the demo captures offline and deterministic: no
            // remote cover lookups or animated cover work on the
            // simulator, which otherwise slow every cold launch.
            UserDefaults.standard.set(false, forKey: "motif.animatedCovers")
            // The demo tracks are seeded at the end of the library load.
            // Wait for it so the requested screen and playback always
            // start in the same way on a cold simulator launch.
            await library.ensureLoaded()
            if player.current == nil, let first = library.tracks.first {
                player.play(first, queue: library.tracks)
            }
            switch DemoMode.screen {
            case .library:
                selectedTab = .library
            case .lyrics:
                if let track = player.current ?? library.tracks.first {
                    lyricsPreview = track
#if DEBUG
                    if DemoMode.isEnabled {
                        // Park playback early in the long opening line so
                        // the captured sheet always shows the karaoke fill
                        // and glow, even when the simulator starts the
                        // audio clock slowly. The second seek covers an
                        // item that was not ready for the first.
                        player.seek(to: 10.0)
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            guard player.current?.id == track.id else { return }
                            player.seek(to: 10.0)
                        }
                    }
#endif
                }
            case .player:
                showNowPlaying = true
            case .settings:
                showRootSettings = true
            case .home, .none:
                break
            }
            return
        }
        await library.refreshLocalMetadata()
    }

    private func fetchAutomaticLyrics() async {
        guard let track = player.current else { return }

        // Auto-fetch lyrics for any track that is not already
        // word-synced. Manual picks are never replaced. The resolver
        // waits for the real playback duration, then prefers a valid
        // word-synced match over an exact-but-plain record.
        let libraryTrack = library.tracks.first { existing in
            existing.id == track.id
                || (track.remoteID != nil && existing.remoteID == track.remoteID)
        } ?? track
        let currentLevel = LyricsService.syncLevel(for: libraryTrack)
        guard automaticLyrics,
              !libraryTrack.isPodcastEpisode,
              libraryTrack.lyricsSource != .manual,
              currentLevel < .wordSynced,
              !attemptedLyricsIDs.contains(libraryTrack.id)
        else { return }

        let audioDuration = await audioDurationForLyrics(for: libraryTrack)
        if Task.isCancelled { return }
        if player.current?.id != track.id { return }

        guard let record = try? await LyricsService.findLyrics(
            for: libraryTrack,
            audioDuration: audioDuration
        ),
           record.hasUsableLyrics
        else {
            // Leave the track unmarked so a later play can retry after
            // a transient lyrics-service failure.
            return
        }

        attemptedLyricsIDs.insert(libraryTrack.id)

        // A manual pick can land while the network lookup is in
        // flight. Re-read the library before replacing anything.
        let latest = library.tracks.first(where: { $0.id == libraryTrack.id }) ?? libraryTrack
        guard latest.lyricsSource != .manual,
              LyricsService.syncLevel(for: latest) < record.syncLevel
        else { return }

        library.setLyrics(
            record.lyricsText,
            lyricsFile: record.lyricsfile,
            source: .automatic,
            for: latest
        )
    }

    private func handleDeepLink(_ url: URL) {
        switch url.host {
        case "nowplaying":
            playerPresented.wrappedValue = true
        case "library":
            selectedTab = .library
        case "lyrics":
            if let track = player.current ?? library.tracks.first {
                lyricsPreview = track
            }
        case "settings":
            showRootSettings = true
        case "play":
            guard let rawID = url.pathComponents.dropFirst().first,
                  let trackID = UUID(uuidString: rawID)
            else { return }

            if let track = library.tracks.first(where: { $0.id == trackID }) {
                player.play(track, queue: library.tracks)
                playerPresented.wrappedValue = true
                pendingWidgetURL = nil
            } else if library.tracks.isEmpty {
                pendingWidgetURL = url
                selectedTab = .library
            } else {
                selectedTab = .library
            }
        default:
            break
        }
    }

    private func resolvePendingWidgetURL() {
        guard let pending = pendingWidgetURL, !library.tracks.isEmpty else { return }
        pendingWidgetURL = nil
        handleDeepLink(pending)
    }

    private func audioDurationForLyrics(for track: Track) async -> TimeInterval? {
        for _ in 0..<20 {
            guard !Task.isCancelled else { return nil }
            if player.isDurationLoaded {
                guard player.duration.isFinite, player.duration >= 1 else { break }
                return player.duration
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        // The item may never report a duration (for example, an unavailable
        // stream). In that case the metadata duration is the best available.
        if player.duration.isFinite, player.duration >= 1 {
            return player.duration
        }
        guard track.duration.isFinite, track.duration >= 1 else { return nil }
        return track.duration
    }

    private var currentBackdrop: UIImage? {
        guard let url = player.current?.artworkURL else { return nil }
        // Cache-only: rendering the backdrop synchronously would stall the
        // unfold animation. PlayerBackdrop prepares the full backdrop when
        // the sheet is actually open; this only reads what is already cached.
        return PlaybackBackdropCache.shared.image(for: url)
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selectedTab) {
                Tab("For You", systemImage: "sparkles", value: AppTab.forYou) {
                    forYouTab
                }

                Tab("Catalogue", systemImage: "square.grid.2x2", value: AppTab.newReleases) {
                    newReleasesTab
                }

                Tab("Podcasts", systemImage: "dot.radiowaves.left.and.right", value: AppTab.podcasts) {
                    podcastsTab
                }

                Tab("Library", systemImage: "square.stack", value: AppTab.library) {
                    libraryTab
                }

                // A search-role tab renders as its own glass circle at the
                // trailing edge of the bar instead of a full-width tab.
                Tab(
                    "Search",
                    systemImage: "magnifyingglass",
                    value: AppTab.search,
                    role: .search
                ) {
                    searchTab
                }
            }
        } else {
            TabView(selection: $selectedTab) {
                forYouTab
                    .tabItem { Label("For You", systemImage: "sparkles") }
                    .tag(AppTab.forYou)

                newReleasesTab
                    .tabItem { Label("Catalogue", systemImage: "square.grid.2x2") }
                    .tag(AppTab.newReleases)

                podcastsTab
                    .tabItem { Label("Podcasts", systemImage: "dot.radiowaves.left.and.right") }
                    .tag(AppTab.podcasts)

                libraryTab
                    .tabItem { Label("Library", systemImage: "square.stack") }
                    .tag(AppTab.library)

                searchTab
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag(AppTab.search)
            }
        }
    }

    @ViewBuilder
    private var playerCoverContent: some View {
        if player.current?.isPodcastEpisode == true {
            PodcastNowPlayingView(
                backdropImage: currentBackdrop,
                onClose: { showNowPlaying = false }
            )
            .environmentObject(library)
            .environmentObject(player)
            .environmentObject(player.progress)
            .environmentObject(player.nowPlaying)
            .environmentObject(ambient)
            .overlay {
                AirPodsMomentOverlay(monitor: routeMonitor)
            }
        } else {
            NowPlayingView(
                backdropImage: currentBackdrop,
                onClose: { showNowPlaying = false },
                heroHidden: playerHeroHidden,
                onHeroChange: { frame, url in
                    PlayerMorphBridge.shared.heroFrame = frame
                    PlayerMorphBridge.shared.heroURL = url
                }
            )
            .environmentObject(library)
            .environmentObject(player)
            .environmentObject(player.progress)
            .environmentObject(player.nowPlaying)
            .environmentObject(ambient)
            .overlay {
                AirPodsMomentOverlay(monitor: routeMonitor)
            }
        }
    }

    // MARK: - Player cover morph

    /// The player opens as a root overlay, not a full screen cover, so a
    /// stand-in copy of the mini player cover can grow into the large cover
    /// and shrink back again. The mini player sits in its own system tree
    /// (the tab bar accessory), so both sides meet in PlayerMorphBridge.
    private func openPlayer() {
        guard playerPhase == .closed else { return }
        let token = UUID()
        morphToken = token

        // Insert the player first, so it can report where its cover sits.
        PlayerMorphBridge.shared.heroFrame = .zero
        playerPhase = .opening
        playerOverlayOpacity = 0

        let track = player.current
        if track == nil || track?.isPodcastEpisode == true {
            playerHeroHidden = false
            withAnimation(.easeOut(duration: 0.24)) {
                playerOverlayOpacity = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                guard morphToken == token else { return }
                playerPhase = .open
            }
            return
        }

        let bridge = PlayerMorphBridge.shared
        let screen = UIScreen.main.bounds
        let source = bridge.miniCoverFrame
        let hasSource = source.width > 1
            && source.height > 1
            && source.intersects(screen)
        morphFrame = hasSource ? source : fallbackStartFrame(screen)
        morphCornerRadius = hasSource ? bridge.miniCornerRadius : 10.5
        morphOpacity = 1
        morphHighResolution = false

        let miniURL = bridge.miniTrackID == track?.id ? bridge.miniCoverURL : nil
        setMorphArtwork(url: miniURL ?? track?.artworkURL, track: track)
        playerHeroHidden = true
        morphVisible = true

        waitForHeroFrame(token: token, attempt: 0) { target in
            guard morphToken == token else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.88)) {
                morphFrame = target
                morphCornerRadius = 0
                playerOverlayOpacity = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                guard morphToken == token else { return }
                withAnimation(.easeOut(duration: 0.1)) {
                    playerHeroHidden = false
                    morphOpacity = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    guard morphToken == token else { return }
                    morphVisible = false
                    morphOpacity = 1
                    playerPhase = .open
                }
            }
        }
    }

    private func closePlayer() {
        switch playerPhase {
        case .closed, .closing:
            return
        case .opening:
            // The close arrived mid-open. Settle straight to the closed state.
            let token = UUID()
            morphToken = token
            withAnimation(.easeOut(duration: 0.16)) {
                playerOverlayOpacity = 0
                morphVisible = false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                guard morphToken == token else { return }
                finishClosed()
            }
        case .open:
            if morphVisible && player.current?.isPodcastEpisode != true {
                beginCloseMorph()
            } else {
                let token = UUID()
                morphToken = token
                playerPhase = .closing
                withAnimation(.easeOut(duration: 0.2)) {
                    playerOverlayOpacity = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    guard morphToken == token else { return }
                    finishClosed()
                }
            }
        }
    }

    private func beginCloseMorph() {
        let token = UUID()
        morphToken = token
        playerPhase = .closing

        let bridge = PlayerMorphBridge.shared
        let track = player.current
        let reported = bridge.heroFrame
        let target = reported.width > 1 && reported.height > 1
            ? heroTargetFrame(reported)
            : fallbackHeroFrame()

        morphFrame = target
        morphCornerRadius = 0
        morphHighResolution = true
        morphOpacity = 0
        let miniURL = bridge.miniTrackID == track?.id ? bridge.miniCoverURL : nil
        setMorphArtwork(url: bridge.heroURL ?? miniURL ?? track?.artworkURL, track: track)
        morphVisible = true

        DispatchQueue.main.async {
            guard morphToken == token else { return }
            withAnimation(.easeOut(duration: 0.1)) {
                morphOpacity = 1
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard morphToken == token else { return }
                playerHeroHidden = true
                let mini = miniTargetFrame()
                withAnimation(.spring(response: 0.4, dampingFraction: 0.9)) {
                    morphFrame = mini
                    morphCornerRadius = max(bridge.miniCornerRadius, 8)
                    playerOverlayOpacity = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    guard morphToken == token else { return }
                    morphVisible = false
                    morphOpacity = 1
                    playerHeroHidden = true
                    finishClosed()
                }
            }
        }
    }

    private func finishClosed() {
        playerPhase = .closed
        playerOverlayOpacity = 0
        morphVisible = false
        morphOpacity = 1
        playerHeroHidden = true
    }

    /// The player reports its cover on the first layout pass. Poll it for a
    /// few frames so the stand-in flies to the exact spot.
    private func waitForHeroFrame(
        token: UUID,
        attempt: Int,
        then run: @escaping (CGRect) -> Void
    ) {
        let reported = PlayerMorphBridge.shared.heroFrame
        if reported.width > 1, reported.height > 1 {
            run(heroTargetFrame(reported))
            return
        }
        if attempt >= 12 {
            run(fallbackHeroFrame())
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) {
            guard morphToken == token, playerPhase == .opening else { return }
            waitForHeroFrame(token: token, attempt: attempt + 1, then: run)
        }
    }

    private func heroTargetFrame(_ rect: CGRect) -> CGRect {
        guard rect.width > 1, rect.height > 1 else { return fallbackHeroFrame() }
        guard !player.isPlaying else { return rect }
        // The large cover shrinks slightly while paused.
        let side = rect.width * 0.94
        return CGRect(
            x: rect.midX - side / 2,
            y: rect.midY - side / 2,
            width: side,
            height: side
        )
    }

    private func fallbackHeroFrame() -> CGRect {
        let screen = UIScreen.main.bounds
        let side = min(screen.width + 12, screen.height * 0.53)
        return CGRect(
            x: screen.midX - side / 2,
            y: screen.height * 0.38 - side / 2,
            width: side,
            height: side
        )
    }

    private func fallbackStartFrame(_ screen: CGRect) -> CGRect {
        CGRect(x: screen.minX + 24, y: screen.maxY - 96, width: 34, height: 34)
    }

    private func miniTargetFrame() -> CGRect {
        let bridge = PlayerMorphBridge.shared
        let frame = bridge.miniCoverFrame
        let screen = UIScreen.main.bounds
        if frame.width > 1, frame.height > 1, frame.intersects(screen) {
            return frame
        }
        return fallbackStartFrame(screen)
    }

    private func setMorphArtwork(url: URL?, track: Track?) {
        morphURL = url
        morphSeed = (track?.title ?? "") + (track?.artist ?? "")
        morphLookupTitle = track?.title
        morphLookupArtist = track?.artist
        morphLookupAlbum = track?.album
    }

    private var morphCover: some View {
        ArtworkView(
            url: morphURL,
            seed: morphSeed,
            highResolution: morphHighResolution,
            thumbnail: !morphHighResolution,
            lookupTitle: morphLookupTitle,
            lookupArtist: morphLookupArtist,
            lookupAlbum: morphLookupAlbum
        )
        .frame(width: morphFrame.width, height: morphFrame.height)
        .clipShape(
            RoundedRectangle(cornerRadius: morphCornerRadius, style: .continuous)
        )
        .opacity(morphOpacity)
        .position(x: morphFrame.midX, y: morphFrame.midY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var forYouTab: some View {
        withMiniPlayer(CatalogView(showNowPlaying: playerPresented))
    }

    private var newReleasesTab: some View {
        withMiniPlayer(NewReleasesView(showNowPlaying: playerPresented))
    }

    private var podcastsTab: some View {
        withMiniPlayer(
            PodcastsView(
                showNowPlaying: playerPresented,
                showsDoneButton: false
            )
        )
    }

    private var searchTab: some View {
        withMiniPlayer(
            SearchView(
                showNowPlaying: playerPresented,
                pendingQuery: $pendingSearch
            )
        )
    }

    private var libraryTab: some View {
        withMiniPlayer(LibraryView(showNowPlaying: playerPresented))
    }

    /// iOS 26 shows one mini player inside the tab bar accessory, which the
    /// system also folds into the minimized tab bar while scrolling. Older
    /// versions keep one mini player inset per tab, as before.
    @ViewBuilder
    private func withMiniPlayer<Content: View>(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            legacyMiniPlayer(content)
        }
    }

    private func legacyMiniPlayer<Content: View>(_ content: Content) -> some View {
        content.modifier(MiniPlayerInset(
            showNowPlaying: playerPresented,
            currentID: player.current?.id,
            coverHidden: playerPhase != .closed
        ))
    }

}

private struct MiniPlayerInset: ViewModifier {
    @Binding var showNowPlaying: Bool
    let currentID: UUID?
    let coverHidden: Bool

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            MiniPlayer(showNowPlaying: $showNowPlaying, coverHidden: coverHidden)
                .padding(.bottom, tabBarClearance)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(MotifMotion.control, value: currentID)
        }
    }

    /// Keep the mini player tight above the tab bar; the iOS 26 floating bar
    /// already contributes its own safe-area spacing.
    private var tabBarClearance: CGFloat { 0 }
}

/// Hosts the iOS 26 tab bar accessory mini player and lets the system
/// minimize the tab bar buttons and the player together while scrolling.
/// Older versions keep the per-tab mini player inset, so this does nothing.
private struct MiniPlayerHost: ViewModifier {
    @Binding var showNowPlaying: Bool
    let hasTrack: Bool
    let player: PlayerManager
    let coverHidden: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.1, *) {
            // 26.1+ keeps an empty accessory as a blank pill, so show and hide
            // it with isEnabled.
            content
                .tabViewBottomAccessory(isEnabled: hasTrack) {
                    accessory
                }
                .tabBarMinimizeBehavior(.onScrollDown)
        } else if #available(iOS 26.0, *) {
            // 26.0 hides the accessory when its content is empty.
            content
                .tabViewBottomAccessory {
                    if hasTrack {
                        accessory
                    }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
        #else
        content
        #endif
    }

    @available(iOS 26.0, *)
    private var accessory: some View {
        MiniPlayerBottomAccessory(
            showNowPlaying: $showNowPlaying,
            coverHidden: coverHidden
        )
        .environmentObject(player)
    }
}

/// The iOS 26 bottom accessory: the system provides the Liquid Glass capsule
/// and tucks the player inline with the tab bar while it is minimized.
@available(iOS 26.0, *)
private struct MiniPlayerBottomAccessory: View {
    @Binding var showNowPlaying: Bool
    let coverHidden: Bool
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayer(
            showNowPlaying: $showNowPlaying,
            coverHidden: coverHidden,
            presentation: placement == .inline ? .inline : .accessory
        )
    }
}
