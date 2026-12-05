import SwiftUI

/// New albums pulled from Deezer's public catalogue. Tapping one opens the
/// catalog search for that release.
struct NewReleasesView: View {
    @Binding var showNowPlaying: Bool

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
                if isLoading && releases.isEmpty {
                    CatalogLoadingView()
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                } else if releases.isEmpty {
                    Text("New releases are unavailable right now. Pull to refresh.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                } else {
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
                    .padding(.top, 6)
                    .padding(.bottom, 120)
                }
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .refreshable {
                await load(force: true)
            }
            .navigationTitle("New releases")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .onAppear {
                // The tab can sit off screen for days; fetch again each time
                // it is opened so "new" is actually new.
                Task { await load(force: true) }
            }
        }
    }

    private func load(force: Bool) async {
        let next = await NewReleasesStore.shared.releases(forceRefresh: force)
        releases = next
        isLoading = false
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
