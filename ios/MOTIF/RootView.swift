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
    @Namespace private var playerTransition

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
        tabs
            .modifier(
                MiniPlayerHost(
                    // The direct state binding keeps the zoom transition working
                    // from the tab bar accessory on iOS 26.
                    showNowPlaying: $showNowPlaying,
                    hasTrack: player.current != nil,
                    player: player,
                    transitionSourceID: playerTransitionID,
                    transitionNamespace: playerTransition
                )
            )
            .transaction { transaction in
                if DemoMode.isEnabled {
                    transaction.disablesAnimations = true
                }
            }
            .tint(.primary)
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
            .fullScreenCover(isPresented: $showNowPlaying) {
                playerCoverContent
                    .environmentObject(ambient)
                    .modifier(
                        PlayerZoomDestination(
                            sourceID: playerTransitionID,
                            namespace: playerTransition
                        )
                    )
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
                    forYouTab.motifTabArrival(selectedTab == .forYou)
                }

                Tab("Catalogue", systemImage: "square.grid.2x2", value: AppTab.newReleases) {
                    newReleasesTab.motifTabArrival(selectedTab == .newReleases)
                }

                Tab("Podcasts", systemImage: "dot.radiowaves.left.and.right", value: AppTab.podcasts) {
                    podcastsTab.motifTabArrival(selectedTab == .podcasts)
                }

                Tab("Library", systemImage: "square.stack", value: AppTab.library) {
                    libraryTab.motifTabArrival(selectedTab == .library)
                }

                // A search-role tab renders as its own glass circle at the
                // trailing edge of the bar instead of a full-width tab.
                Tab(
                    "Search",
                    systemImage: "magnifyingglass",
                    value: AppTab.search,
                    role: .search
                ) {
                    searchTab.motifTabArrival(selectedTab == .search)
                }
            }
        } else {
            TabView(selection: $selectedTab) {
                forYouTab
                    .motifTabArrival(selectedTab == .forYou)
                    .tabItem { Label("For You", systemImage: "sparkles") }
                    .tag(AppTab.forYou)

                newReleasesTab
                    .motifTabArrival(selectedTab == .newReleases)
                    .tabItem { Label("Catalogue", systemImage: "square.grid.2x2") }
                    .tag(AppTab.newReleases)

                podcastsTab
                    .motifTabArrival(selectedTab == .podcasts)
                    .tabItem { Label("Podcasts", systemImage: "dot.radiowaves.left.and.right") }
                    .tag(AppTab.podcasts)

                libraryTab
                    .motifTabArrival(selectedTab == .library)
                    .tabItem { Label("Library", systemImage: "square.stack") }
                    .tag(AppTab.library)

                searchTab
                    .motifTabArrival(selectedTab == .search)
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                    .tag(AppTab.search)
            }
        }
    }

    private var playerTransitionID: String {
        "now-playing-\(selectedTab.rawValue)"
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
        }
    }

    private var forYouTab: some View {
        withMiniPlayer(CatalogView(showNowPlaying: playerPresented), tab: .forYou)
    }

    private var newReleasesTab: some View {
        withMiniPlayer(NewReleasesView(showNowPlaying: playerPresented), tab: .newReleases)
    }

    private var podcastsTab: some View {
        withMiniPlayer(
            PodcastsView(
                showNowPlaying: playerPresented,
                showsDoneButton: false
            ),
            tab: .podcasts
        )
    }

    private var searchTab: some View {
        withMiniPlayer(
            SearchView(
                showNowPlaying: playerPresented,
                pendingQuery: $pendingSearch
            ),
            tab: .search
        )
    }

    private var libraryTab: some View {
        withMiniPlayer(LibraryView(showNowPlaying: playerPresented), tab: .library)
    }

    /// iOS 26 shows one mini player inside the tab bar accessory, which the
    /// system also folds into the minimized tab bar while scrolling. Older
    /// versions keep one mini player inset per tab, as before.
    @ViewBuilder
    private func withMiniPlayer<Content: View>(_ content: Content, tab: AppTab) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            legacyMiniPlayer(content, tab: tab)
        }
    }

    private func legacyMiniPlayer<Content: View>(_ content: Content, tab: AppTab) -> some View {
        content.modifier(MiniPlayerInset(
            showNowPlaying: playerPresented,
            currentID: player.current?.id,
            transitionSourceID: "now-playing-\(tab.rawValue)",
            transitionNamespace: playerTransition
        ))
    }

}

private struct PlayerZoomDestination: ViewModifier {
    let sourceID: String
    let namespace: Namespace.ID

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.navigationTransition(
                .zoom(sourceID: sourceID, in: namespace)
            )
        } else {
            content
        }
    }
}

private struct MiniPlayerInset: ViewModifier {
    @Binding var showNowPlaying: Bool
    let currentID: UUID?
    let transitionSourceID: String
    let transitionNamespace: Namespace.ID

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) {
            MiniPlayer(
                showNowPlaying: $showNowPlaying,
                transitionSourceID: transitionSourceID,
                transitionNamespace: transitionNamespace
            )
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
    let transitionSourceID: String
    let transitionNamespace: Namespace.ID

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
            transitionSourceID: transitionSourceID,
            transitionNamespace: transitionNamespace
        )
        .environmentObject(player)
    }
}

/// The iOS 26 bottom accessory: the system provides the Liquid Glass capsule
/// and tucks the player inline with the tab bar while it is minimized.
@available(iOS 26.0, *)
private struct MiniPlayerBottomAccessory: View {
    @Binding var showNowPlaying: Bool
    let transitionSourceID: String
    let transitionNamespace: Namespace.ID
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayer(
            showNowPlaying: $showNowPlaying,
            transitionSourceID: transitionSourceID,
            transitionNamespace: transitionNamespace,
            presentation: placement == .inline ? .inline : .accessory
        )
    }
}
