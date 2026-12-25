import SwiftUI

struct PlaylistDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let playlistID: UUID
    @Binding var showNowPlaying: Bool

    @State private var showEditDetails = false
    @State private var showEditTracks = false
    @State private var showAddSongs = false
    @State private var showsInlineTitle = false
    @State private var landed = false

    private var playlist: Playlist? {
        library.playlists.first(where: { $0.id == playlistID })
    }

    private var tracks: [Track] {
        guard let playlist else { return [] }
        return library.tracks(in: playlist)
    }

    private var playlistArtworkURL: URL? {
        playlist?.customCoverURL ?? tracks.compactMap(\.artworkURL).first
    }

    var body: some View {
        List {
            headerSection

            if landed {
                if tracks.isEmpty {
                    emptySection
                } else {
                    tracksSection
                }

                Color.clear
                    .frame(height: 96)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .accessibilityHidden(true)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .coordinateSpace(name: "playlistDetail")
        .background {
            DetailBackdrop(artworkURL: playlistArtworkURL)
        }
        .motifZoomDestination(playlistID.uuidString)
        .motifLandingReveal($landed)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(playlist?.name ?? "Playlist")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                    .opacity(showsInlineTitle ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showsInlineTitle)
                    .accessibilityHidden(!showsInlineTitle)
            }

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

    private var headerSection: some View {
        Section {
            VStack(spacing: 14) {
                artworkHero

                if landed {
                    VStack(spacing: 8) {
                        Text(playlist?.name ?? "Playlist")
                            .font(.system(size: 26, weight: .bold))
                            .tracking(-0.6)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(.primary)
                            .motifTextShadow()
                            // The Bool transform means the action runs only when
                            // the title crosses the bar, not on every scroll frame.
                            .onGeometryChange(for: Bool.self) { proxy in
                                proxy.frame(in: .named("playlistDetail")).maxY < 74
                            } action: { collapsed in
                                guard collapsed != showsInlineTitle else { return }
                                withAnimation(reduceMotion ? nil : MotifMotion.control) {
                                    showsInlineTitle = collapsed
                                }
                            }

                        if let description = playlist?.description, !description.isEmpty {
                            Text(description)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text(metadataText)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)

                    if !tracks.isEmpty {
                        actions
                            .padding(.top, 4)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 18)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var artworkHero: some View {
        PlaylistArtwork(
            playlist: playlist ?? Playlist(name: "Playlist"),
            tracks: tracks,
            card: false
        )
        .frame(width: 232, height: 232)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
        }
        .shadow(color: .black.opacity(0.22), radius: 16, y: 10)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            actionButton(
                title: "Play",
                systemImage: "play.fill",
                filled: true,
                accessibilityLabel: "Play playlist"
            ) {
                play(shuffled: false)
            }

            actionButton(
                title: "Shuffle",
                systemImage: "shuffle",
                filled: false,
                accessibilityLabel: "Shuffle playlist"
            ) {
                play(shuffled: true)
            }
        }
    }

    @ViewBuilder
    private func actionButton(
        title: String,
        systemImage: String,
        filled: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            if filled {
                pillLabel(title: title, systemImage: systemImage)
                    .foregroundStyle(Color(uiColor: .systemBackground))
                    .background(Color.primary, in: Capsule())
                    .motifShadow(0.75)
                    .contentShape(Capsule())
            } else {
                pillLabel(title: title, systemImage: systemImage)
                    .foregroundStyle(.primary)
                    .nativeGlass(Capsule(), interactive: true)
                    .motifShadow(0.55)
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.94))
        .accessibilityLabel(accessibilityLabel)
    }

    private func pillLabel(title: String, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .bold))
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
    }

    // MARK: - Tracks

    private var tracksSection: some View {
        Section {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                PlaylistTrackRow(
                    track: track,
                    player: player,
                    index: index + 1,
                    queue: tracks,
                    playlistID: playlistID
                )
                .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        library.toggleFavorite(track)
                        MotifHaptics.play(.light)
                    } label: {
                        Label(
                            library.isFavorite(track) ? "Unfavorite" : "Favorite",
                            systemImage: library.isFavorite(track) ? "heart.slash" : "heart"
                        )
                    }
                    .tint(.gray)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        library.remove(track, from: playlistID)
                    } label: {
                        Label("Remove", systemImage: "minus.circle")
                    }
                    .tint(.gray)
                }
            }
        }
    }

    // MARK: - Empty

    private var emptySection: some View {
        Section {
            VStack(spacing: 14) {
                EmptyPlaylistArtwork()

                Text("No songs yet")
                    .font(.system(size: 21, weight: .semibold))
                    .tracking(-0.3)

                Text("Add a few songs from your library and they'll line up here.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)

                LiltPrimaryButton(
                    title: "Add Songs",
                    systemImage: "plus",
                    height: 42,
                    expands: false
                ) {
                    showAddSongs = true
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    // MARK: - Toolbar menu

    private var menu: some View {
        Menu {
            if let playlist {
                Section {
                    Button {
                        generateCover()
                    } label: {
                        Label(
                            playlist.customCoverURL == nil ? "Generate cover" : "Generate new cover",
                            systemImage: "wand.and.stars"
                        )
                    }

                    if playlist.customCoverURL != nil {
                        Button {
                            library.clearPlaylistCover(playlist.id)
                            MotifHaptics.play(.light)
                        } label: {
                            Label("Use song artwork instead", systemImage: "square.grid.2x2")
                        }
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

    private var metadataText: String {
        let count = tracks.count
        let songText = count == 1 ? "1 song" : "\(count) songs"
        guard let durationText else { return "Playlist · \(songText)" }
        return "Playlist · \(songText) · \(durationText)"
    }

    private var durationText: String? {
        let total = Int(tracks.reduce(0) { $0 + $1.duration }.rounded())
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
    }
}

private struct PlaylistTrackRow: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var nowPlaying: NowPlayingMarker

    let track: Track
    /// A plain reference so the row never observes the whole player.
    let player: PlayerManager
    let index: Int
    let queue: [Track]
    let playlistID: UUID

    private var isCurrent: Bool {
        nowPlaying.trackID == track.id
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isCurrent {
                    PlayingWaveform(isPlaying: nowPlaying.isPlaying, color: .primary)
                } else {
                    Text("\(index)")
                        .font(.system(size: 15, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 24, alignment: .center)
            .accessibilityHidden(true)

            Button {
                player.play(track, queue: queue)
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(
                        url: track.artworkURL,
                        seed: track.title + track.artist,
                        thumbnail: true,
                        lookupTitle: track.title,
                        lookupArtist: track.artist,
                        lookupAlbum: track.album
                    )
                    .frame(width: 46, height: 46)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title)
                            .font(.system(size: 16, weight: isCurrent ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text(track.artist)
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Text(track.durationText)
                        .font(.system(size: 13, weight: .regular).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.985, opacity: 0.9))
            .accessibilityLabel("Play \(track.title) by \(track.artist)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background {
            if isCurrent {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
            }
        }
        .animation(.easeOut(duration: 0.2), value: isCurrent)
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

            Divider()

            Button {
                library.toggleFavorite(track)
                MotifHaptics.play(.light)
            } label: {
                Label(
                    library.isFavorite(track) ? "Remove favorite" : "Favorite",
                    systemImage: library.isFavorite(track) ? "heart.slash" : "heart"
                )
            }

            Button(role: .destructive) {
                library.remove(track, from: playlistID)
            } label: {
                Label("Remove from Playlist", systemImage: "minus.circle")
            }
        }
    }
}

private struct EmptyPlaylistArtwork: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.045))
                .frame(width: 88, height: 88)
                .rotationEffect(.degrees(-9))
                .offset(x: -18, y: 3)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.065))
                .frame(width: 88, height: 88)
                .rotationEffect(.degrees(7))
                .offset(x: 16, y: 4)

            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.primary.opacity(0.085))
                .frame(width: 92, height: 92)
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                }
                .overlay {
                    Image(systemName: "music.note")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(.secondary)
                }
        }
        .frame(height: 118)
        .accessibilityHidden(true)
    }
}
