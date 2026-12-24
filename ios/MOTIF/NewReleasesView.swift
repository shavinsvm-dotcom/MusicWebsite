import SwiftUI

/// Catalogue: popular songs, artists and albums from the global catalogue,
/// plus fresh releases. Search stays in its own tab.
struct NewReleasesView: View {
    @EnvironmentObject private var player: PlayerManager
    @Binding var showNowPlaying: Bool

    @StateObject private var featured = CatalogFeaturedModel()
    @State private var charts = CatalogHighlights()
    @State private var releases: [NewRelease] = []
    @State private var isLoading = true
    @Namespace private var pageTransition

    private var columns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 16),
            GridItem(.flexible(), spacing: 16)
        ]
    }

    /// Live charts first. The provider's own home shelves are the fallback
    /// when the chart API or the catalog search does not answer.
    private var catalogue: CatalogHighlights {
        if !isEmpty(charts) { return charts }
        return featured.highlights
    }

    private var hasContent: Bool {
        !isEmpty(catalogue)
    }

    private func isEmpty(_ value: CatalogHighlights) -> Bool {
        value.tracks.isEmpty && value.albums.isEmpty && value.artists.isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if isLoading && !hasContent && releases.isEmpty {
                        loadingState
                    } else {
                        if !hasContent && featured.didFail {
                            errorBanner
                        }
                        popularSongs
                        popularArtists
                        popularAlbums
                        newReleases
                        if !hasContent && releases.isEmpty && !isLoading {
                            emptyState
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 120)
                .motifPageEntrance()
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .refreshable {
                await load(force: true)
            }
            .navigationTitle("Catalogue")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .task {
                await load(force: false)
            }
        }
        .motifPageNamespace(pageTransition)
    }

    private func load(force: Bool) async {
        async let fresh = NewReleasesStore.shared.releases(forceRefresh: force)
        let live = await MusicChartsStore.shared.charts(forceRefresh: force)
        if !isEmpty(live) {
            charts = live
        } else if force {
            await featured.reload()
        } else {
            await featured.loadIfNeeded()
        }
        releases = await fresh
        isLoading = false
    }

    private var loadingState: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Loading the catalogue…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private var errorBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(.secondary)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text("The catalogue could not load")
                    .font(.subheadline.weight(.semibold))
                Text(featured.errorMessage ?? "The catalog did not answer.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button("Try Again") {
                Task { await load(force: true) }
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var popularSongs: some View {
        let songs = catalogue.tracks
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Popular Songs")
                CarouselScroll {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(songs.prefix(12)) { track in
                            TrendingSongCard(track: track) {
                                player.play(
                                    track.track,
                                    queue: songs.map(\.track)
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
    }

    @ViewBuilder
    private var popularArtists: some View {
        let artists = catalogue.artists
        if !artists.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Popular Artists")
                CarouselScroll {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(artists) { artist in
                            NavigationLink {
                                CatalogCollectionView(
                                    collection: artist,
                                    showNowPlaying: $showNowPlaying
                                )
                            } label: {
                                CatalogCollectionCard(
                                    collection: artist,
                                    size: MotifShelf.threeUpWidth
                                )
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.97))
                            .carouselItemTransition()
                            .motifZoomSource(artist.id)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var popularAlbums: some View {
        let albums = catalogue.albums
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Popular Albums")
                CarouselScroll {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in
                            NavigationLink {
                                CatalogCollectionView(
                                    collection: album,
                                    showNowPlaying: $showNowPlaying
                                )
                            } label: {
                                CatalogCollectionCard(
                                    collection: album,
                                    size: MotifShelf.threeUpWidth
                                )
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.97))
                            .carouselItemTransition()
                            .motifZoomSource(album.id)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
                }
            }
        }
    }

    @ViewBuilder
    private var newReleases: some View {
        if !releases.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "New Releases")
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(releases) { release in
                        NavigationLink {
                            NewReleaseDetailView(
                                release: release,
                                showNowPlaying: $showNowPlaying
                            )
                        } label: {
                            NewReleaseTile(release: release)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.97))
                        .motifZoomSource(release.id)
                        .accessibilityLabel("\(release.title), \(release.artist)")
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(.tertiary)

            Text("The catalogue is empty")
                .font(.system(size: 20, weight: .semibold))

            Text("Check your connection and try again.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Refresh") {
                Task { await load(force: true) }
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 36)
    }
}

private struct NewReleaseTile: View {
    let release: NewRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    MotifCover(
                        title: release.title,
                        artist: release.artist,
                        album: release.title,
                        card: true,
                        suppliedArtwork: release.artworkURL
                    )
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            Text(release.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Text(release.artist)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A release stays inside the Catalogue tab: the catalog is searched for the
/// album and its songs are listed here.
struct NewReleaseDetailView: View {
    let release: NewRelease
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var player: PlayerManager
    @State private var tracks: [CatalogTrack] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var landed = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header

                if landed {
                    if isLoading {
                        CatalogLoadingView()
                            .padding(.horizontal, 20)
                    } else if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 20)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(tracks) { track in
                                CatalogTrackRow(
                                    track: track,
                                    queue: tracks,
                                    player: player,
                                    showNowPlaying: $showNowPlaying,
                                    artworkURL: release.artworkURL
                                )
                                if track.id != tracks.last?.id {
                                    Divider().opacity(0.35)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }

                Spacer(minLength: 120)
            }
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(AppBackground())
        .motifZoomDestination(release.id)
        .motifLandingReveal($landed)
        .navigationTitle(release.title)
        .navigationBarTitleDisplayMode(.inline)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
        .task {
            await load()
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            MotifCover(
                title: release.title,
                artist: release.artist,
                album: release.title,
                card: true,
                suppliedArtwork: release.artworkURL
            )
            .frame(width: 220, height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.24), radius: 14, y: 8)

            if landed {
                Text(release.title)
                    .font(.system(size: 28, weight: .bold))
                    .tracking(-0.7)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)

                Text(release.artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 22)
    }

    private func load() async {
        do {
            let query = "\(release.artist) \(release.title)"
            let found = try await CatalogClient.shared.search(query)
            if let collection = found.collections.first(where: { $0.kind == .album })
                ?? found.collections.first,
               let details = try? await CatalogClient.shared.details(for: collection),
               !details.tracks.isEmpty {
                tracks = details.tracks
            } else {
                tracks = found.tracks
            }
            if tracks.isEmpty {
                errorMessage = "No songs were found for this release."
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
