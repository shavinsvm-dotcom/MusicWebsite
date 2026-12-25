import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct LibraryView: View {
    private enum LibrarySection: String, CaseIterable, Identifiable, Hashable {
        case songs
        case playlists
        case albums
        case artists

        var id: String { rawValue }

        var title: String {
            switch self {
            case .songs: return "Songs"
            case .playlists: return "Playlists"
            case .albums: return "Albums"
            case .artists: return "Artists"
            }
        }
    }

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager
    @Binding var showNowPlaying: Bool

    @AppStorage("motif.library.section") private var sectionRaw = LibrarySection.songs.rawValue
    @AppStorage("motif.library.sort") private var sortRaw = SongSort.recentlyAdded.rawValue

    @State private var showImporter = false
    @State private var showDownloads = false
    @State private var showSettings = false
    @State private var showCreatePlaylist = false
    @State private var showSmartPlaylist = false
    @State private var searchText = ""
    @State private var importError: String?
    @Namespace private var pageTransition
    @Namespace private var sectionPill

    private var section: LibrarySection {
        LibrarySection(rawValue: sectionRaw) ?? .songs
    }

    private var sectionBinding: Binding<LibrarySection> {
        Binding(
            get: { section },
            set: { next in
                guard next != section else { return }
                withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                    sectionRaw = next.rawValue
                }
                MotifHaptics.play(.selection)
            }
        )
    }

    private var sort: SongSort {
        SongSort(rawValue: sortRaw) ?? .recentlyAdded
    }

    private var hasContent: Bool {
        !library.tracks.isEmpty || !library.playlists.isEmpty
    }

    private var sortedTracks: [Track] {
        library.sortedTracks(by: sort)
    }

    private var albums: [LibraryAlbumGroup] {
        library.albumGroups
    }

    private var artists: [LibraryArtistGroup] {
        library.artistGroups
    }

    private var searchTokens: [String] {
        SearchText.normalizeWords(searchText)
            .split(separator: " ")
            .map(String.init)
    }

    private var isSearching: Bool {
        !searchTokens.isEmpty
    }

    private func matches(_ values: String...) -> Bool {
        guard isSearching else { return true }
        let haystack = SearchText.normalizeWords(values.joined(separator: " "))
        return searchTokens.allSatisfy { haystack.contains($0) }
    }

    private var filteredTracks: [Track] {
        sortedTracks.filter { matches($0.title, $0.artist, $0.album) }
    }

    private var filteredAlbums: [LibraryAlbumGroup] {
        albums.filter { matches($0.title, $0.artist) }
    }

    private var filteredArtists: [LibraryArtistGroup] {
        artists.filter { matches($0.name) }
    }

    private var filteredPlaylists: [Playlist] {
        library.playlists.filter { matches($0.name) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if hasContent {
                        librarySearchField
                        sectionChips
                        sectionHeader
                    }

                    activityRow

                    if hasContent {
                        // The chips slide above; the grid swaps in place with no
                        // offset or fade, so the top never jumps while filtering.
                        Group {
                            switch section {
                            case .songs:
                                songs
                            case .playlists:
                                playlistsGrid
                            case .albums:
                                albumsGrid
                            case .artists:
                                artistsGrid
                            }
                        }
                    } else {
                        emptyState
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 120)
                .motifPageEntrance()
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                    .accessibilityIdentifier("library.settings")

                    Menu {
                        Button {
                            showImporter = true
                        } label: {
                            Label("Import audio", systemImage: "square.and.arrow.down")
                        }

                        Button {
                            showCreatePlaylist = true
                        } label: {
                            Label("New playlist", systemImage: "music.note.list")
                        }

                        Button {
                            showSmartPlaylist = true
                        } label: {
                            Label("Smart playlist", systemImage: "sparkles")
                        }

                        Divider()

                        Button {
                            showDownloads = true
                        } label: {
                            Label("Download manager", systemImage: "arrow.down.circle")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add music")
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.audio],
                allowsMultipleSelection: true
            ) { result in
                switch result {
                case .success(let urls):
                    Task { await library.importFiles(urls) }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
            .sheet(isPresented: $showDownloads) {
                DownloadManagerView()
                    .environmentObject(library)
            }
            .sheet(isPresented: $showCreatePlaylist) {
                PlaylistEditorView()
            }
            .sheet(isPresented: $showSmartPlaylist) {
                SmartPlaylistView()
                    .environmentObject(library)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
                    .environmentObject(player)
                    .environmentObject(library)
            }
            .task {
                await library.repairAlbumNames()
            }
            .alert(
                "Couldn’t add music",
                isPresented: Binding(
                    get: { importError != nil || library.errorMessage != nil },
                    set: {
                        if !$0 {
                            importError = nil
                            library.errorMessage = nil
                        }
                    }
                )
            ) {
                Button("OK") {
                    importError = nil
                    library.errorMessage = nil
                }
            } message: {
                Text(importError ?? library.errorMessage ?? "")
            }
        }
        .motifPageNamespace(pageTransition)
    }

    private var sectionCount: Int {
        switch section {
        case .songs: return filteredTracks.count
        case .playlists: return filteredPlaylists.count
        case .albums: return filteredAlbums.count
        case .artists: return filteredArtists.count
        }
    }

    private var sectionHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(section.title)
                .font(.system(size: 20, weight: .semibold))
                .tracking(-0.3)
                .lineLimit(1)
                .motifTextShadow()

            Text("\(sectionCount)")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            if section == .songs {
                songHeaderControls
            }
        }
        .frame(minHeight: 32)
    }

    private var songHeaderControls: some View {
        HStack(spacing: 8) {
            Button {
                play(filteredTracks)
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 30, height: 30)
                    .rowControl(Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PlayerControlPressStyle())
            .disabled(filteredTracks.isEmpty)
            .accessibilityLabel("Play all songs")

            Button {
                play(filteredTracks, shuffled: true)
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .rowControl(Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(PlayerControlPressStyle())
            .disabled(filteredTracks.isEmpty)
            .accessibilityLabel("Shuffle all songs")

            Menu {
                ForEach(SongSort.allCases) { option in
                    Button {
                        sortRaw = option.rawValue
                    } label: {
                        if sort == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .rowControl(Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel("Sort songs, \(sort.title)")
        }
    }

    private var librarySearchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Search your library", text: $searchText)
                .font(.system(size: 14))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear library search")
            }
        }
        .padding(.horizontal, 15)
        .frame(height: 42)
        .nativeGlass(Capsule(), interactive: true)
        .motifShadow(0.55)
        .accessibilityElement(children: .contain)
    }

    private var sectionChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LibrarySection.allCases) { option in
                    Button {
                        sectionBinding.wrappedValue = option
                    } label: {
                        sectionChipLabel(option)
                    }
                    .buttonStyle(MotifPressStyle(scale: 0.95, haptic: nil))
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(section == option ? .isSelected : [])
                }
            }
            .padding(.vertical, 2)
        }
        .accessibilityLabel("Library section")
    }

    private func sectionChipLabel(_ option: LibrarySection) -> some View {
        let selected = section == option
        return Text(option.title)
            .font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(height: 36)
            .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.primary)
            .background {
                if selected {
                    // One ink pill slides between the chips as the section
                    // changes instead of a hard swap.
                    Capsule()
                        .fill(Color.primary)
                        .motifShadow(0.6)
                        .matchedGeometryEffect(id: "library.section.pill", in: sectionPill)
                } else {
                    // Flat translucent fill: stable while the pill slides and
                    // far cheaper than live glass on four moving chips.
                    Capsule()
                        .fill(Color.primary.opacity(0.06))
                        .overlay {
                            Capsule()
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                        }
                }
            }
            .contentShape(Capsule())
    }

    @ViewBuilder
    private var activityRow: some View {
        if isWorking, let message = activityMessage {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.secondary)

                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
    }

    private var isWorking: Bool {
        !library.enrichingIDs.isEmpty
    }

    private var activityMessage: String? {
        if !library.enrichingIDs.isEmpty {
            return library.enrichmentMessage ?? "Updating song details…"
        }
        return nil
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "square.stack")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.secondary)

            Text("Nothing here yet.")
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.4)

            Text("Import audio from your iPhone to start your library.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GlassActionButton(
                title: "Import audio",
                systemImage: "square.and.arrow.down",
                prominent: true
            ) {
                showImporter = true
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var songs: some View {
        let rows = filteredTracks
        return VStack(alignment: .leading, spacing: 8) {
            if rows.isEmpty {
                emptyScope(
                    isSearching
                        ? "No songs match “\(searchText.trimmingCharacters(in: .whitespaces))”."
                        : "Songs will appear here once you import or add music."
                )
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 16),
                        GridItem(.flexible(), spacing: 16)
                    ],
                    alignment: .leading,
                    spacing: 20
                ) {
                    ForEach(rows) { track in
                        LibrarySongTile(track: track, player: player) {
                            playSong(track, in: rows)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var albumsGrid: some View {
        Group {
            if filteredAlbums.isEmpty {
                emptyScope(
                    isSearching
                        ? "No albums match “\(searchText.trimmingCharacters(in: .whitespaces))”."
                        : "Albums will appear here once your songs have album details."
                )
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 16),
                        GridItem(.flexible(), spacing: 16)
                    ],
                    alignment: .leading,
                    spacing: 20
                ) {
                    ForEach(filteredAlbums) { album in
                        ZStack(alignment: .topTrailing) {
                            NavigationLink {
                                LibraryAlbumDetailView(
                                    album: album,
                                    showNowPlaying: $showNowPlaying
                                )
                            } label: {
                                LibraryAlbumGridCard(album: album)
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.92))
                            .contextMenu { albumMenu(album) }

                            Menu {
                                albumMenu(album)
                            } label: {
                                tileMenuLabel("More options for \(album.title)")
                            }
                            .padding(6)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var artistsGrid: some View {
        Group {
            if filteredArtists.isEmpty {
                emptyScope(
                    isSearching
                        ? "No artists match “\(searchText.trimmingCharacters(in: .whitespaces))”."
                        : "Artists will appear here once your songs have artist details."
                )
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 16),
                        GridItem(.flexible(), spacing: 16),
                        GridItem(.flexible(), spacing: 16)
                    ],
                    alignment: .leading,
                    spacing: 20
                ) {
                    ForEach(filteredArtists) { artist in
                        ZStack(alignment: .topTrailing) {
                            NavigationLink {
                                LibraryArtistDetailView(
                                    artistName: artist.name,
                                    showNowPlaying: $showNowPlaying
                                )
                            } label: {
                                LibraryArtistGridCard(artist: artist)
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.95, opacity: 0.92))
                            .contextMenu { artistMenu(artist.name) }

                            Menu {
                                artistMenu(artist.name)
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 26, height: 26)
                                    .rowControl(Circle(), dark: true)
                                    .contentShape(Circle())
                            }
                            .padding(4)
                            .accessibilityLabel("More options for \(artist.name)")
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var playlistsGrid: some View {
        Group {
            if filteredPlaylists.isEmpty, isSearching {
                emptyScope("No playlists match “\(searchText.trimmingCharacters(in: .whitespaces))”.")
            } else if library.playlists.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.tertiary)

                    Text("No playlists yet")
                        .font(.headline)

                    Text("Create a playlist from your saved songs and it stays in your library.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    GlassActionButton(
                        title: "New Playlist",
                        systemImage: "plus",
                        prominent: true
                    ) {
                        showCreatePlaylist = true
                    }
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 16),
                        GridItem(.flexible(), spacing: 16)
                    ],
                    alignment: .leading,
                    spacing: 20
                ) {
                    ForEach(filteredPlaylists) { playlist in
                        playlistTile(playlist)
                    }

                    if !isSearching {
                        newPlaylistTile
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private func playlistTile(_ playlist: Playlist) -> some View {
        let tracks = library.tracks(in: playlist)

        return ZStack(alignment: .topTrailing) {
            NavigationLink {
                PlaylistDetailView(
                    playlistID: playlist.id,
                    showNowPlaying: $showNowPlaying
                )
            } label: {
                PlaylistTile(playlist: playlist, tracks: tracks)
            }
            .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.92))
            .contextMenu { playlistMenu(playlist, tracks: tracks) }

            Menu {
                playlistMenu(playlist, tracks: tracks)
            } label: {
                tileMenuLabel("More options for \(playlist.name)")
            }
            .padding(6)
        }
    }

    private func tileMenuLabel(_ label: String) -> some View {
        Image(systemName: "ellipsis")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .rowControl(Circle(), dark: true)
            .contentShape(Circle())
            .accessibilityLabel(label)
    }

    @ViewBuilder
    private func albumMenu(_ album: LibraryAlbumGroup) -> some View {
        let tracks = album.tracks

        Button {
            play(tracks)
        } label: {
            Label("Play", systemImage: "play.fill")
        }

        Button {
            play(tracks, shuffled: true)
        } label: {
            Label("Shuffle", systemImage: "shuffle")
        }

        Divider()

        Button {
            playNext(tracks)
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            addToQueue(tracks)
        } label: {
            Label("Add to Queue", systemImage: "text.badge.plus")
        }
    }

    @ViewBuilder
    private func artistMenu(_ name: String) -> some View {
        let tracks = artistTracks(named: name)

        Button {
            play(tracks)
        } label: {
            Label("Play", systemImage: "play.fill")
        }

        Button {
            play(tracks, shuffled: true)
        } label: {
            Label("Shuffle", systemImage: "shuffle")
        }

        Divider()

        Button {
            playNext(tracks)
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            addToQueue(tracks)
        } label: {
            Label("Add to Queue", systemImage: "text.badge.plus")
        }
    }

    @ViewBuilder
    private func playlistMenu(_ playlist: Playlist, tracks: [Track]) -> some View {
        Button {
            play(tracks)
        } label: {
            Label("Play", systemImage: "play.fill")
        }

        Button {
            play(tracks, shuffled: true)
        } label: {
            Label("Shuffle", systemImage: "shuffle")
        }

        Divider()

        Button {
            playNext(tracks)
        } label: {
            Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
        }

        Button {
            addToQueue(tracks)
        } label: {
            Label("Add to Queue", systemImage: "text.badge.plus")
        }

        Divider()

        Button(role: .destructive) {
            library.deletePlaylist(playlist)
        } label: {
            Label("Delete playlist", systemImage: "trash")
        }
    }

    private var newPlaylistTile: some View {
        Button {
            showCreatePlaylist = true
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Image(systemName: "plus")
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }

                Text("New playlist")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("Start a collection")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.92))
        .accessibilityLabel("New playlist")
    }

    private func emptyScope(_ message: String) -> some View {
        Text(message)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.vertical, 6)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func play(_ tracks: [Track], shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }

        if player.isShuffled != shuffled {
            player.toggleShuffle()
        }

        var queue = tracks
        if shuffled {
            queue.shuffle()
        }

        guard let first = queue.first else { return }
        player.play(first, queue: queue)
    }

    private func playSong(_ track: Track, in rows: [Track]) {
        player.play(track, queue: rows)
    }

    /// Puts a list right after the playing song. With nothing playing, the
    /// list starts from its own first song.
    private func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        guard player.current != nil else {
            play(tracks)
            return
        }
        for track in tracks.reversed() {
            player.playNext(track)
        }
        MotifHaptics.play(.light)
    }

    private func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        for track in tracks {
            player.addToQueue(track)
        }
        MotifHaptics.play(.light)
    }

    private func artistTracks(named name: String) -> [Track] {
        library.tracks.filter { LibraryArtistBuilder.matches($0.artist, name) }
    }
}

/// One song in the library grid: cover, title and artist. The cover plays the
/// song in place, and its menu queues it so browsing never stops.
private struct LibrarySongTile: View {
    @EnvironmentObject private var library: LibraryStore

    let track: Track
    /// A plain reference so a scrolling grid never observes the player.
    let player: PlayerManager
    let onPlay: () -> Void
    @State private var showInfo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Button(action: onPlay) {
                    Color.clear
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            ArtworkView(
                                url: track.artworkURL,
                                seed: track.title + track.artist,
                                card: true
                            )
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .motifShadow(0.85)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.92))
                .accessibilityLabel("Play \(track.title) by \(track.artist)")

                Menu {
                    songMenu
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .rowControl(Circle(), dark: true)
                        .contentShape(Circle())
                }
                .padding(6)
                .accessibilityLabel("More options for \(track.title)")
            }

            Button(action: onPlay) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.title)
                        .font(.system(size: 14, weight: .semibold))
                        .tracking(-0.1)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .motifTextShadow()

                    Text(track.artist)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.99, opacity: 0.9))
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu { songMenu }
        .sheet(isPresented: $showInfo) {
            TrackInfoView(track: track)
                .environmentObject(library)
        }
    }

    @ViewBuilder
    private var songMenu: some View {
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

        if !library.playlists.isEmpty {
            Menu {
                ForEach(library.playlists) { playlist in
                    Button(playlist.name) {
                        library.add(track, to: playlist.id)
                    }
                }
            } label: {
                Label("Add to playlist", systemImage: "text.badge.plus")
            }
        }

        Button {
            showInfo = true
        } label: {
            Label("Song Info", systemImage: "info.circle")
        }
    }
}
