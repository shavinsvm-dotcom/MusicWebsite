import SwiftUI

/// New to You: releases and songs from the artists in this listener's
/// library. When the personalized shelves have nothing to show, it falls back
/// to Deezer's fresh releases so the tab is never blank.
struct NewReleasesView: View {
    @EnvironmentObject private var library: LibraryStore
    @Binding var showNowPlaying: Bool

    @State private var content = NewToYouContent()
    @State private var releases: [NewRelease] = []
    @State private var isLoading = true

    private var columns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14)
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    if isLoading && content.isEmpty && releases.isEmpty {
                        CatalogLoadingView()
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
                    } else if !content.isEmpty {
                        intro
                        if !content.artists.isEmpty { artistSection }
                        if !content.albums.isEmpty { albumSection }
                        if !content.songs.isEmpty { songSection }
                    } else if !releases.isEmpty {
                        intro
                        freshReleases
                    } else {
                        emptyState
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 120)
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .refreshable {
                await load(force: true)
            }
            .navigationTitle("New to You")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .onAppear {
                // The tab can sit off screen for days; fetch again each time
                // it is opened so "new" is actually new.
                Task { await load(force: true) }
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("From your artists")
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.4)
            Text("New albums and songs from the artists you already play.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
    }

    private var artistSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Artists you play")
            CarouselScroll {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(content.artists) { artist in
                        NavigationLink {
                            CatalogCollectionView(
                                collection: artist,
                                showNowPlaying: $showNowPlaying
                            )
                        } label: {
                            CatalogCollectionCard(collection: artist, size: 112)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.97))
                        .carouselItemTransition()
                    }
                }
                .padding(.horizontal, 22)
            }
        }
    }

    private var albumSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "New albums for you")
            CarouselScroll {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(content.albums) { album in
                        NavigationLink {
                            CatalogCollectionView(
                                collection: album,
                                showNowPlaying: $showNowPlaying
                            )
                        } label: {
                            CatalogCollectionCard(collection: album, size: 146)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.97))
                        .carouselItemTransition()
                    }
                }
                .padding(.horizontal, 22)
            }
        }
    }

    private var songSection: some View {
        let songs = Array(content.songs.prefix(12))
        return VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title: "Songs for you")
            LazyVStack(spacing: 0) {
                ForEach(songs) { track in
                    CatalogTrackRow(
                        track: track,
                        queue: songs,
                        player: player,
                        showNowPlaying: $showNowPlaying
                    )
                    if track.id != songs.last?.id {
                        Divider().opacity(0.35)
                    }
                }
            }
            .padding(.horizontal, 20)
        }
    }

    @EnvironmentObject private var player: PlayerManager

    private var freshReleases: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Fresh releases")
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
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
                    .accessibilityLabel("\(release.title), \(release.artist)")
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.secondary)
            Text("Nothing new yet.")
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.4)
            Text(
                library.tracks.isEmpty
                    ? "Save a few artists and their new music will wait for you here."
                    : "The catalog did not answer. Pull to refresh."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private func load(force: Bool) async {
        let next = await NewToYouStore.shared.content(
            for: seedArtists(),
            forceRefresh: force
        )
        content = next
        if next.isEmpty {
            releases = await NewReleasesStore.shared.releases(forceRefresh: force)
        } else {
            releases = []
        }
        isLoading = false
    }

    /// The most-played artists in the library, then the most-saved ones.
    private func seedArtists() -> [String] {
        var scores: [String: (name: String, score: Int)] = [:]
        for track in library.tracks {
            let name = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  name != "Imported",
                  name.caseInsensitiveCompare("Unknown artist") != .orderedSame
            else { continue }
            let key = name.lowercased()
            let current = scores[key] ?? (name, 0)
            scores[key] = (
                current.name,
                current.score + (library.playCounts[track.id] ?? 0) + 1
            )
        }
        return scores.values
            .sorted {
                if $0.score == $1.score {
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return $0.score > $1.score
            }
            .prefix(4)
            .map { $0.name }
    }
}

private struct NewReleaseTile: View {
    let release: NewRelease

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(0.15), radius: 10, y: 6)

            Text(release.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Text(release.artist)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A release stays inside the New tab: the catalog is searched for the album
/// and its songs are listed here.
struct NewReleaseDetailView: View {
    let release: NewRelease
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var player: PlayerManager
    @State private var tracks: [CatalogTrack] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header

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

                Spacer(minLength: 120)
            }
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(AppBackground())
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
            .shadow(color: .black.opacity(0.24), radius: 24, y: 12)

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
