import SwiftUI

/// The catalog content shown on For You: real artist pages, their albums, and
/// the popular songs behind them. The landing page never fills with unrelated
/// tracks, and search lives in its own tab.
@MainActor
final class CatalogFeaturedModel: ObservableObject {
    @Published private(set) var highlights = CatalogHighlights()
    @Published private(set) var isLoading = false
    @Published private(set) var didFail = false
    @Published private(set) var errorMessage: String?

    var artists: [CatalogCollection] { highlights.artists }
    var albums: [CatalogCollection] { highlights.albums }
    var tracks: [CatalogTrack] { highlights.tracks }

    private var hasLoaded = false

    init() {
        #if DEBUG
        if DemoMode.isEnabled {
            highlights = DemoMode.highlights
            hasLoaded = true
        }
        #endif
    }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await reload()
    }

    /// Called when the tab comes back after an empty first load. The old model
    /// marked itself loaded before the request finished, so a launch that beat
    /// Wi-Fi left For You permanently blank until the app was restarted.
    func retryIfNeeded() async {
        guard didFail, !isLoading else { return }
        await reload()
    }

    func reload() async {
        guard !isLoading else { return }
        #if DEBUG
        if DemoMode.isEnabled {
            highlights = DemoMode.highlights
            hasLoaded = true
            didFail = false
            errorMessage = nil
            isLoading = false
            return
        }
        #endif
        isLoading = true
        didFail = false
        errorMessage = nil
        LaunchTrace.mark("featured load started")
        let previous = highlights
        let next = await CatalogClient.shared.featured()
        let empty = next.artists.isEmpty && next.albums.isEmpty && next.tracks.isEmpty
        // A failed refresh keeps the shelves already on screen instead of
        // replacing them with an error message.
        if empty && !previous.artists.isEmpty {
            didFail = false
        } else {
            highlights = next
            didFail = empty
            if empty {
                errorMessage = "The catalog did not answer. Check your connection and try again."
            } else {
                hasLoaded = true
            }
        }
        isLoading = false
        LaunchTrace.mark("featured loaded \(next.artists.count) artists, \(next.tracks.count) tracks")
    }
}

@MainActor
final class CatalogCollectionModel: ObservableObject {
    @Published private(set) var details: CatalogCollectionDetails?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    func load(_ collection: CatalogCollection) async {
        guard details?.collection.id != collection.id else { return }
        isLoading = true
        errorMessage = nil
        do {
            details = try await CatalogClient.shared.details(for: collection)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

struct CatalogView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager
    @Binding var showNowPlaying: Bool

    @StateObject private var featured = CatalogFeaturedModel()
    @StateObject private var recommendations = ForYouRecommender()
    @ObservedObject private var profile = ProfileStore.shared
    @State private var startedPrefetch = false
    @State private var showProfile = false
    @Namespace private var pageTransition

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if hasTaste {
                        // Personal shelves only: every pick starts from the
                        // listener's own music, never from the global charts.
                        recommendationsSection
                        yourArtistsSection
                        jumpBackIn
                    } else if featured.isLoading && featured.tracks.isEmpty
                        && featured.albums.isEmpty && featured.artists.isEmpty {
                        loadingState
                    } else {
                        if featured.didFail {
                            errorBanner
                        }
                        artistSection
                        trendingSongs
                        topAlbums
                        jumpBackIn
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 120)
                .motifPageEntrance()
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .refreshable {
                if !hasTaste {
                    await featured.reload()
                }
                await recommendations.load(library: library, force: true)
                prefetchPopularSongs()
            }
            .navigationTitle("For You")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showProfile = true
                    } label: {
                        ZStack {
                            Circle().fill(Color.primary.opacity(0.08))
                            Text(profile.account?.initial ?? "L")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                        }
                        .frame(width: 30, height: 30)
                        .nativeGlass(Circle(), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Profile")
                }
            }
            .task {
                LaunchTrace.mark("for you appeared")
                await library.ensureLoaded()
                await recommendations.load(library: library)
                if !hasTaste {
                    await featured.loadIfNeeded()
                }
                prefetchPopularSongs()
            }
            .onChange(of: library.tracks.count) { _ in
                Task { await recommendations.load(library: library) }
            }
            .onChange(of: library.favorites.count) { _ in
                Task { await recommendations.load(library: library) }
            }
            .onChange(of: library.recentTrackIDs) { _ in
                Task { await recommendations.load(library: library) }
            }
            .onChange(of: library.playlists.count) { _ in
                Task { await recommendations.load(library: library) }
            }
            .onAppear {
                if hasTaste {
                    // Retry personal shelves when a previous load was cut
                    // short or came back empty.
                    if recommendations.sections.isEmpty,
                       recommendations.status != .loading {
                        Task { await recommendations.load(library: library, force: true) }
                    }
                    return
                }
                guard featured.didFail, !featured.isLoading else { return }
                Task { await featured.retryIfNeeded() }
            }
            .sheet(isPresented: $showProfile) {
                ProfileView()
            }
        }
        .motifPageNamespace(pageTransition)
    }

    /// True once the listener has music of their own. For You then shows
    /// only personal shelves; global catalog charts are kept for a brand-new
    /// empty library.
    private var hasTaste: Bool {
        !library.tracks.isEmpty
            || !library.favorites.isEmpty
            || !library.recentTrackIDs.isEmpty
            || !library.playlists.isEmpty
    }

    /// Artists ranked by the listener's own signals: plays first, then saved
    /// songs, then recent plays, then library size. Built through the same
    /// artist builder as the Library tab so names and covers match.
    private var listeningArtists: [LibraryArtistGroup] {
        let favorites = library.favoriteIDs
        let recent = Set(library.recentTrackIDs)
        var weighted: [Track] = []
        weighted.reserveCapacity(library.tracks.count * 2)
        for track in library.tracks {
            let plays = min(library.playCounts[track.id] ?? 0, 3)
            let saved = favorites.contains(track.id) ? 2 : 0
            let fresh = recent.contains(track.id) ? 1 : 0
            let weight = plays + saved + fresh
            guard weight > 0 else { continue }
            for _ in 0..<weight { weighted.append(track) }
        }
        let ranked = LibraryArtistBuilder.artists(from: weighted)
        if !ranked.isEmpty { return Array(ranked.prefix(8)) }
        return Array(library.artistGroups.prefix(8))
    }

    @ViewBuilder
    private var yourArtistsSection: some View {
        let artists = listeningArtists
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Your Artists")
                CarouselScroll {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(artists) { artist in
                            NavigationLink {
                                LibraryArtistDetailView(
                                    artistName: artist.name,
                                    showNowPlaying: $showNowPlaying
                                )
                            } label: {
                                LibraryArtistGridCard(artist: artist)
                                    .frame(width: MotifShelf.threeUpWidth)
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.97))
                            .carouselItemTransition()
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
                }
            }
        }
    }

    /// Lilt's recommendation engine: "Made for you" plus "More like …"
    /// shelves built from the listener's saved songs, playlists, plays and
    /// recent history. Each shelf is a horizontal carousel of song cards.
    @ViewBuilder
    private var recommendationsSection: some View {
        if !recommendations.sections.isEmpty {
            ForEach(recommendations.sections) { section in
                VStack(alignment: .leading, spacing: 12) {
                    SectionTitle(title: section.title)
                    CarouselScroll {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(section.tracks) { track in
                                TrendingSongCard(track: track) {
                                    player.play(
                                        track.track,
                                        queue: section.tracks.map(\.track)
                                    )
                                    showNowPlaying = true
                                }
                                .carouselItemTransition()
                            }
                        }
                        .padding(.horizontal, 2)
                        .padding(.bottom, 2)
                    }
                }
            }
        } else if case .error(let message) = recommendations.status {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if recommendations.status == .ready {
            Text(RecommendationCore.emptyPicksMessage)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var loadingState: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Loading For You…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
    }

    private var errorBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.secondary)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("For You could not load")
                    .font(.subheadline.weight(.semibold))
                Text(featured.errorMessage ?? "The catalog did not answer.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button("Try Again") {
                Task { await featured.reload() }
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    /// Popular songs are copied into Tigris before they are played, so
    /// playback reads from storage instead of a fresh provider stream. Keep
    /// this off the launch burst and limit it: downloading the whole shelf
    /// while the catalog was still parsing is what made first open fragile.
    private func prefetchPopularSongs() {
        guard !DemoMode.isEnabled, !startedPrefetch else { return }
        let tracks = Array(featured.tracks.prefix(2))
        guard !tracks.isEmpty else { return }
        startedPrefetch = true
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            LaunchTrace.mark("prefetch started")
            await TigrisCache.shared.prefetch(tracks)
            LaunchTrace.mark("prefetch finished")
        }
    }


    @ViewBuilder
    private var trendingSongs: some View {
        if !featured.tracks.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Songs")
                CarouselScroll {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(featured.tracks.prefix(10)) { track in
                            TrendingSongCard(track: track) {
                                player.play(track.track, queue: featured.tracks.map(\.track))
                                showNowPlaying = true
                            }
                            .carouselItemTransition()
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var topAlbums: some View {
        if featured.isLoading && featured.albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Top Albums")
                albumSkeletonRow
            }
        } else if !featured.albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Top Albums")
                catalogCarousel(featured.albums)
            }
        }
    }

    @ViewBuilder
    private var artistSection: some View {
        if featured.isLoading && featured.artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Artists")
                artistSkeletonRow
            }
        } else if !featured.artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Artists")
                CarouselScroll {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(featured.artists) { artist in
                            NavigationLink {
                                CatalogCollectionView(
                                    collection: artist,
                                    showNowPlaying: $showNowPlaying
                                )
                            } label: {
                                CatalogCollectionCard(collection: artist, size: MotifShelf.threeUpWidth)
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.97))
                            .carouselItemTransition()
                        }
                    }
                    .padding(.horizontal, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var jumpBackIn: some View {
        let albums = Array(
            LibraryAlbumBuilder.albums(from: library.recentTracks).prefix(10)
        )
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Jump Back In")
                libraryCarousel(albums)
            }
        }
    }

    private func catalogCarousel(_ albums: [CatalogCollection]) -> some View {
        CarouselScroll {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { album in
                    NavigationLink {
                        CatalogCollectionView(
                            collection: album,
                            showNowPlaying: $showNowPlaying
                        )
                    } label: {
                        CatalogCollectionCard(collection: album, size: MotifShelf.threeUpWidth)
                    }
                    .buttonStyle(MotifPressStyle(scale: 0.97))
                    .carouselItemTransition()
                }
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
    }

    private func libraryCarousel(_ albums: [LibraryAlbumGroup]) -> some View {
        CarouselScroll {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { album in
                    NavigationLink {
                        LibraryAlbumDetailView(
                            album: album,
                            showNowPlaying: $showNowPlaying
                        )
                    } label: {
                        ForYouAlbumCard(album: album)
                    }
                    .buttonStyle(MotifPressStyle(scale: 0.96, opacity: 0.92))
                    .carouselItemTransition()
                }
            }
            .padding(.horizontal, 2)
            .padding(.bottom, 2)
        }
    }

    private var artistSkeletonRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        Circle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(width: MotifShelf.threeUpWidth, height: MotifShelf.threeUpWidth)

                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 80, height: 8)

                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                            .frame(width: 50, height: 7)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollDisabled(true)
        .accessibilityHidden(true)
    }

    private var albumSkeletonRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(0..<4, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 9) {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                            .frame(width: MotifShelf.threeUpWidth, height: MotifShelf.threeUpWidth)

                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 80, height: 8)

                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                            .frame(width: 60, height: 7)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollDisabled(true)
        .accessibilityHidden(true)
    }
}

/// A saved album on For You. Its cover comes from MOTIF's own artwork so a
/// saved provider row never shows a YouTube or SoundCloud thumbnail.
private struct ForYouAlbumCard: View {
    let album: LibraryAlbumGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            MotifCover(
                title: album.title,
                artist: album.artist,
                album: album.title,
                card: true,
                resolveMotion: true
            )
            .frame(width: MotifShelf.threeUpWidth, height: MotifShelf.threeUpWidth)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .motifShadow(0.85)
            .motifZoomSource("album:\(album.id)", clip: .rounded(12))

            Text(album.title)
                .font(.system(size: 14, weight: .semibold))
                .tracking(-0.1)
                .lineLimit(1)
                .truncationMode(.tail)
                .motifTextShadow()

            Text(album.artist.isEmpty ? "\(album.tracks.count) songs" : album.artist)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: MotifShelf.threeUpWidth, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct CatalogLoadingView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<6, id: \.self) { index in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 50, height: 50)

                    VStack(alignment: .leading, spacing: 7) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(index.isMultiple(of: 2) ? 0.09 : 0.06))
                            .frame(width: index.isMultiple(of: 2) ? 190 : 150, height: 8)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.05))
                            .frame(width: 110, height: 7)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.vertical, 8)
            }
        }
        .accessibilityHidden(true)
    }
}

struct CatalogTrackRow: View {
    let track: CatalogTrack
    let queue: [CatalogTrack]
    let player: PlayerManager
    @Binding var showNowPlaying: Bool
    var artworkURL: URL? = nil

    @EnvironmentObject private var library: LibraryStore

    private var isSaved: Bool {
        library.containsProviderTrack(track.providerTrackID)
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                play()
            } label: {
                MotifCover(
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    thumbnail: true,
                    suppliedArtwork: artworkURL
                )
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .motifShadow(0.5)
                .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.9))
            .accessibilityLabel("Play \(track.title)")

            Button {
                play()
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.99, opacity: 0.9))

            Spacer(minLength: 4)

            if isSaved {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Saved")
            }

            if !track.durationText.isEmpty {
                Text(track.durationText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Menu {
                Button {
                    play()
                } label: {
                    Label("Play", systemImage: "play.fill")
                }

                Button {
                    player.playNext(track.track)
                } label: {
                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }

                Button {
                    player.addToQueue(track.track)
                } label: {
                    Label("Add to Queue", systemImage: "text.badge.plus")
                }

                Divider()

                Button {
                    saveAndDownload()
                } label: {
                    Label("Save and download", systemImage: "arrow.down.circle")
                }

                Button {
                    _ = library.addProviderTrack(track.providerTrack)
                } label: {
                    Label(
                        isSaved ? "In library" : "Save to library",
                        systemImage: isSaved ? "checkmark" : "plus"
                    )
                }
                .disabled(isSaved)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.88))
        }
        .padding(.vertical, 6)
    }

    private var detail: String {
        var parts = [track.artist.trimmingCharacters(in: .whitespacesAndNewlines)]
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !album.isEmpty,
           album.caseInsensitiveCompare("YouTube Music") != .orderedSame,
           album.caseInsensitiveCompare("SoundCloud") != .orderedSame,
           !parts.contains(album) {
            parts.append(album)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func play() {
        player.play(
            track.track,
            queue: queue.map(\.track)
        )
    }

    private func saveAndDownload() {
        let added = library.addProviderTrack(track.providerTrack)
        if added || library.containsProviderTrack(track.providerTrackID) {
            library.enqueueDownload(track.track)
        }
    }
}


struct TrendingSongCard: View {
    let track: CatalogTrack
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                MotifCover(
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    card: true
                )
                .frame(width: MotifShelf.threeUpWidth, height: MotifShelf.threeUpWidth)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .motifShadow(0.85)

                Text(track.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .motifTextShadow()
                Text(track.artist)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: MotifShelf.threeUpWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(MotifPressStyle(scale: 0.97))
        .accessibilityLabel("Play \(track.title) by \(track.artist)")
    }
}

struct CatalogCollectionCard: View {
    let collection: CatalogCollection
    var size: CGFloat? = 146

    private var artworkShape: AnyShape {
        collection.isArtist
            ? AnyShape(Circle())
            : AnyShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            artwork
                .clipShape(artworkShape)
                .motifShadow(0.85)
                // The cover alone feeds the zoom, clipped to its own outline so
                // no square of background travels with a round artist photo.
                .motifZoomSource(
                    collection.id,
                    clip: collection.isArtist ? .circle : .rounded(12)
                )

            Text(collection.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: size ?? .infinity, alignment: .leading)
                .motifTextShadow()

            Text(collection.displaySubtitle)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: size ?? .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(collection.title), \(collection.displaySubtitle)")
    }

    @ViewBuilder
    private var artwork: some View {
        let view = MotifCover(
            title: collection.title,
            artist: collection.subtitle,
            album: collection.isArtist ? collection.title : collection.title,
            card: true,
            artistPhoto: collection.isArtist,
            resolveMotion: true
        )
        if let size {
            view.frame(width: size, height: size)
        } else {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { view }
        }
    }
}

struct CatalogCollectionView: View {
    let collection: CatalogCollection
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var library: LibraryStore
    @StateObject private var model = CatalogCollectionModel()
    @State private var artworkURL: URL?
    @State private var landed = false

    var body: some View {
        ZStack {
            DetailBackdrop(artworkURL: artworkURL)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header

                    if landed {
                        if model.isLoading {
                            CatalogLoadingView()
                                .padding(.horizontal, 20)
                        } else if let error = model.errorMessage {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                                .padding(.top, 4)
                        } else if let details = model.details {
                            if details.tracks.isEmpty {
                                Text("No songs were returned for this page.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 20)
                                    .padding(.top, 4)
                            } else {
                                LazyVStack(spacing: 0) {
                                    ForEach(details.tracks) { track in
                                        CatalogTrackRow(
                                            track: track,
                                            queue: details.tracks,
                                            player: player,
                                            showNowPlaying: $showNowPlaying,
                                            artworkURL: artworkURL
                                        )
                                        if track.id != details.tracks.last?.id {
                                            Divider().opacity(0.35)
                                        }
                                    }
                                }
                                .padding(.horizontal, 20)
                            }
                        }
                    }

                    Spacer(minLength: 120)
                }
                .padding(.top, collection.isArtist ? 0 : 8)
            }
            .scrollIndicators(.hidden)
        }
        .motifZoomDestination(collection.id)
        .motifLandingReveal($landed)
        .navigationTitle(collection.isArtist ? "" : collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
        .task {
            if collection.isArtist {
                artworkURL = await ArtistPhotoStore.shared.cachedPhoto(name: collection.title)
                if artworkURL == nil {
                    artworkURL = await ArtistPhotoStore.shared.photo(name: collection.title)
                }
            } else {
                artworkURL = await CatalogArtworkStore.shared.cachedArtwork(
                    title: collection.title,
                    artist: collection.subtitle,
                    album: collection.title
                )
                if artworkURL == nil {
                    artworkURL = await CatalogArtworkStore.shared.artwork(
                        title: collection.title,
                        artist: collection.subtitle,
                        album: collection.title
                    )
                }
            }
            await model.load(collection)
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            if collection.isArtist {
                artistHero
            } else {
                collectionCover
            }

            if landed {
                if collection.isArtist {
                    artistTitleBlock
                } else {
                    collectionTitleBlock
                }

                actionRow
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 22)
    }

    /// Edge-to-edge artist photo that fades into the page. The full-width
    /// frame gives the zoom from a round card a true photo to grow into, so
    /// no empty background shows around it.
    private var artistHero: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 380)
            .overlay {
                MotifCover(
                    title: collection.title,
                    artist: collection.subtitle,
                    album: "",
                    highResolution: true,
                    artistPhoto: true,
                    suppliedArtwork: artworkURL
                )
            }
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.64),
                        .init(color: .black.opacity(0.35), location: 0.84),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .padding(.horizontal, -20)
            .accessibilityHidden(true)
    }

    private var collectionCover: some View {
        MotifCover(
            title: collection.title,
            artist: collection.subtitle,
            album: collection.title,
            card: true,
            suppliedArtwork: artworkURL,
            resolveMotion: true
        )
        .frame(width: 236, height: 236)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.24), radius: 14, y: 8)
    }

    private var artistTitleBlock: some View {
        VStack(spacing: 6) {
            Text(collection.title)
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.8)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .motifTextShadow()

            Text(headerSubtitle)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .padding(.top, -24)
        .padding(.horizontal, 8)
    }

    private var collectionTitleBlock: some View {
        VStack(spacing: 8) {
            Text(collection.kind.rawValue.uppercased())
                .font(.system(size: 9, weight: .bold))
                .tracking(1.6)
                .foregroundStyle(.tertiary)

            Text(collection.title)
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.6)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)

            Text(headerSubtitle)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 8)
        }
    }

    @ViewBuilder
    private var actionRow: some View {
        if let details = model.details, !details.tracks.isEmpty {
            HStack(spacing: 10) {
                LiltPrimaryButton(
                    title: "Play",
                    systemImage: "play.fill",
                    expands: false,
                    accessibilityLabel: "Play \(collection.title)"
                ) {
                    guard let first = details.tracks.first else { return }
                    player.play(
                        first.track,
                        queue: details.tracks.map(\.track)
                    )
                    showNowPlaying = true
                }

                if collection.isArtist {
                    GlassIconButton(
                        systemImage: "shuffle",
                        label: "Shuffle \(collection.title)",
                        size: 42
                    ) {
                        if !player.isShuffled {
                            player.toggleShuffle()
                        }
                        guard let first = details.tracks.first else { return }
                        player.play(
                            first.track,
                            queue: details.tracks.map(\.track)
                        )
                        showNowPlaying = true
                    }
                } else if collection.kind == .album || collection.kind == .playlist {
                    GlassActionButton(
                        title: albumDownloadTitle(details.tracks),
                        systemImage: albumIsDownloaded(details.tracks)
                            ? "checkmark.circle"
                            : "arrow.down.circle",
                        accessibilityLabel: "Download \(collection.title) for offline"
                    ) {
                        downloadAlbum(details.tracks)
                    }
                    .disabled(
                        albumIsDownloaded(details.tracks)
                        || albumIsDownloading(details.tracks)
                    )
                }
            }
            .padding(.top, 6)
        }
    }

    private func albumIsDownloaded(_ tracks: [CatalogTrack]) -> Bool {
        let downloadables = tracks.map(\.track).filter(\.isDownloadable)
        guard !downloadables.isEmpty else { return false }
        return downloadables.allSatisfy { library.isDownloaded($0) }
    }

    private func albumIsDownloading(_ tracks: [CatalogTrack]) -> Bool {
        tracks.map(\.track).contains { library.isDownloading($0) }
    }

    private func albumDownloadTitle(_ tracks: [CatalogTrack]) -> String {
        if albumIsDownloaded(tracks) { return "Downloaded" }
        if albumIsDownloading(tracks) { return "Downloading" }
        return "Download"
    }

    private func downloadAlbum(_ tracks: [CatalogTrack]) {
        let songs = tracks.map(\.track).filter(\.isDownloadable)
        guard !songs.isEmpty else { return }
        library.add(songs)
        Task { await library.downloadAll(songs) }
    }

    private var headerSubtitle: String {
        var parts = [collection.displaySubtitle]
        if let count = model.details?.tracks.count, count > 0 {
            parts.append(count == 1 ? "1 song" : "\(count) songs")
        } else if let count = collection.trackCount, count > 0 {
            parts.append(count == 1 ? "1 song" : "\(count) songs")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
