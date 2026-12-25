import SwiftUI

/// A clean playlist page: artwork, name, count, Play and Shuffle, then one
/// flat list of songs. Everything else lives in the toolbar menu, and song
/// actions sit on long press. A lazy stack replaces the List so the push and
/// the zoom stay light even for long playlists.
struct PlaylistDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    let playlistID: UUID
    @Binding var showNowPlaying: Bool

    @State private var showEditDetails = false
    @State private var showEditTracks = false
    @State private var showAddSongs = false

    private var playlist: Playlist? {
        library.playlists.first(where: { $0.id == playlistID })
    }

    private var tracks: [Track] {
        guard let playlist else { return [] }
        return library.tracks(in: playlist)
    }

    private var downloadable: [Track] {
        tracks.filter { $0.isDownloadable && !library.isDownloaded($0) }
    }

    private var isDownloading: Bool {
        tracks.contains { library.isDownloading($0) }
    }

    private var playlistArtworkURL: URL? {
        playlist?.customCoverURL ?? tracks.compactMap(\.artworkURL).first
    }

    var body: some View {
        let rows = tracks
        ZStack {
            DetailBackdrop(artworkURL: playlistArtworkURL)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header(rows)

                    if rows.isEmpty {
                        emptyState
                    } else {
                        ForEach(rows) { track in
                            PlaylistTrackRow(
                                track: track,
                                player: player,
                                queue: rows,
                                playlistID: playlistID,
                                showNowPlaying: $showNowPlaying
                            )
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 120)
            }
            .scrollIndicators(.hidden)
        }
        .motifZoomDestination(playlistID.uuidString)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                menu
            }
        }
        .sheet(isPresented: $showEditDetails) {
            if let playlist {
                PlaylistEditorView(playlist: playlist)
            }
        }
        .sheet(isPresented: $showEditTracks) {
            PlaylistTracksEditor(playlistID: playlistID)
        }
        .sheet(isPresented: $showAddSongs) {
            AddSongsView(playlistID: playlistID)
                .environmentObject(library)
        }
    }

    // MARK: - Header

    private func header(_ rows: [Track]) -> some View {
        VStack(spacing: 9) {
            PlaylistArtwork(
                playlist: playlist ?? Playlist(name: "Playlist"),
                tracks: rows,
                card: false
            )
            .aspectRatio(1, contentMode: .fit)
            .frame(width: 216, height: 216)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 16, y: 8)
            .padding(.bottom, 5)
            .accessibilityHidden(true)

            Text(playlist?.name ?? "Playlist")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.4)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if let description = playlist?.description, !description.isEmpty {
                Text(description)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(subtitle(rows))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            if !rows.isEmpty {
                HStack(spacing: 10) {
                    LiltPrimaryButton(
                        title: "Play",
                        systemImage: "play.fill",
                        height: 40,
                        expands: false,
                        accessibilityLabel: "Play playlist"
                    ) {
                        play(shuffled: false)
                    }

                    GlassIconButton(
                        systemImage: "shuffle",
                        label: "Shuffle playlist",
                        size: 40
                    ) {
                        play(shuffled: true)
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 6)
        .padding(.bottom, 18)
    }

    // MARK: - Empty

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("No songs yet")
                .font(.system(size: 20, weight: .semibold))

            Text("Add songs from your library to fill this playlist.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24)

            LiltPrimaryButton(
                title: "Add Songs",
                systemImage: "plus",
                height: 40,
                expands: false
            ) {
                showAddSongs = true
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    // MARK: - Toolbar menu

    private var menu: some View {
        Menu {
            if let playlist {
                if !tracks.isEmpty {
                    Section {
                        Button {
                            play(shuffled: false)
                        } label: {
                            Label("Play", systemImage: "play.fill")
                        }

                        Button {
                            play(shuffled: true)
                        } label: {
                            Label("Shuffle", systemImage: "shuffle")
                        }

                        Button {
                            Task { await library.downloadAll(downloadable) }
                        } label: {
                            Label(
                                downloadable.isEmpty ? "Downloaded" : "Download",
                                systemImage: downloadable.isEmpty
                                    ? "checkmark.circle"
                                    : "arrow.down.circle"
                            )
                        }
                        .disabled(downloadable.isEmpty || isDownloading)
                    }
                }

                Section {
                    Button {
                        showAddSongs = true
                    } label: {
                        Label("Add songs", systemImage: "plus")
                    }

                    Button {
                        showEditDetails = true
                    } label: {
                        Label("Edit details", systemImage: "pencil")
                    }

                    Button {
                        showEditTracks = true
                    } label: {
                        Label("Edit tracks", systemImage: "arrow.up.arrow.down")
                    }
                }

                Section {
                    Button {
                        generateCover()
                    } label: {
                        Label(
                            playlist.customCoverURL == nil ? "Generate cover" : "Generate new cover",
                            systemImage: "wand.and.stars"
                        )
                    }

                    Button {
                        library.duplicatePlaylist(playlist)
                        MotifHaptics.play(.light)
                    } label: {
                        Label("Duplicate", systemImage: "plus.square.on.square")
                    }

                    ShareLink(item: "\(playlist.name) — a playlist on Lilt") {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                }

                Section {
                    Button(role: .destructive) {
                        library.deletePlaylist(playlist)
                        dismiss()
                    } label: {
                        Label("Delete playlist", systemImage: "trash")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
    }

    // MARK: - Data

    private func subtitle(_ rows: [Track]) -> String {
        let songText = rows.count == 1 ? "1 song" : "\(rows.count) songs"
        guard let durationText = durationText(rows) else { return songText }
        return "\(songText) · \(durationText)"
    }

    private func durationText(_ rows: [Track]) -> String? {
        let total = Int(rows.reduce(0) { $0 + $1.duration }.rounded())
        guard total > 0 else { return nil }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 {
            return "\(hours) hr \(minutes) min"
        }
        return "\(minutes) min"
    }

    @MainActor
    private func generateCover() {
        guard let playlist else { return }
        Task {
            guard await library.generatePlaylistCover(playlist.id) else { return }
            MotifHaptics.play(.success)
        }
    }

    private func play(shuffled: Bool) {
        guard let first = tracks.first else { return }
        if player.isShuffled != shuffled {
            player.toggleShuffle()
        }
        player.play(first, queue: tracks)
        showNowPlaying = true
    }
}

private struct PlaylistTrackRow: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var nowPlaying: NowPlayingMarker

    let track: Track
    /// A plain reference so the row never observes the whole player.
    let player: PlayerManager
    let queue: [Track]
    let playlistID: UUID
    @Binding var showNowPlaying: Bool

    private var isCurrent: Bool {
        nowPlaying.trackID == track.id
    }

    var body: some View {
        Button {
            player.play(track, queue: queue)
            showNowPlaying = true
        } label: {
            HStack(spacing: 12) {
                ArtworkView(
                    url: track.artworkURL,
                    seed: track.title + track.artist,
                    thumbnail: true
                )
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(track.artist)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(track.durationText)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(MotifPressStyle(scale: 0.985, opacity: 0.9))
        .contextMenu {
            Button {
                player.playNext(track)
                MotifHaptics.play(.light)
            } label: {
                Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
            }

            Button {
                player.addToQueue(track)
                MotifHaptics.play(.light)
            } label: {
                Label("Add to Queue", systemImage: "text.badge.plus")
            }

            Button {
                library.toggleFavorite(track)
                MotifHaptics.play(.light)
            } label: {
                Label(
                    library.isFavorite(track) ? "Remove favorite" : "Favorite",
                    systemImage: library.isFavorite(track) ? "heart.slash" : "heart"
                )
            }

            Divider()

            Button(role: .destructive) {
                library.remove(track, from: playlistID)
            } label: {
                Label("Remove from playlist", systemImage: "minus.circle")
            }
        }
    }
}
