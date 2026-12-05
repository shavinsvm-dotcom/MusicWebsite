import SwiftUI

@MainActor
final class CatalogSearchModel: ObservableObject {
    @Published private(set) var results = CatalogSearchResults()
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var searchTask: Task<Void, Never>?

    func search(_ rawQuery: String) {
        searchTask?.cancel()
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            results = CatalogSearchResults()
            isLoading = false
            errorMessage = nil
            return
        }

        isLoading = true
        errorMessage = nil
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            do {
                let next = try await CatalogClient.shared.search(query)
                guard !Task.isCancelled else { return }
                self?.results = next
                self?.isLoading = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.results = CatalogSearchResults()
                self?.errorMessage = error.localizedDescription
                self?.isLoading = false
            }
        }
    }
}

/// The artist pages shown before a search. They come from the catalog itself,
/// so the landing page only ever lists real artist channels.
@MainActor
final class CatalogFeaturedModel: ObservableObject {
    @Published private(set) var highlights = CatalogHighlights()
    @Published private(set) var isLoading = false
    @Published private(set) var didFail = false

    var artists: [CatalogCollection] { highlights.artists }
    var albums: [CatalogCollection] { highlights.albums }

    private var hasLoaded = false

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        await reload()
    }

    func reload() async {
        isLoading = true
        let next = await CatalogClient.shared.featured()
        highlights = next
        didFail = next.artists.isEmpty && next.albums.isEmpty
        isLoading = false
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

    @StateObject private var model = CatalogSearchModel()
    @StateObject private var featured = CatalogFeaturedModel()
    @State private var query = ""
    @State private var recentSearches: [String] =
        UserDefaults.standard.stringArray(forKey: "motif.catalog.recentSearches") ?? []

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var columns: [GridItem] {
        [
            GridItem(.flexible(), spacing: 14),
            GridItem(.flexible(), spacing: 14)
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    if trimmedQuery.isEmpty {
                        landing
                    } else if model.isLoading {
                        CatalogLoadingView()
                    } else if let error = model.errorMessage {
                        catalogError(error)
                    } else {
                        results
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 120)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .background(AppBackground())
            .refreshable {
                await featured.reload()
            }
            .navigationTitle("Browse")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .searchable(
                text: $query,
                prompt: "Artists, songs, albums, playlists"
            )
            .minimizedSearch()
            .onSubmit(of: .search) {
                remember(trimmedQuery)
            }
            .onChange(of: query) { value in
                model.search(value)
            }
            .task {
                await featured.loadIfNeeded()
            }
        }
    }

    // MARK: - Landing

    private var landing: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !recentSearches.isEmpty {
                recentSection
            }

            topAlbums
            artistSection
            listeningNow
            jumpBackIn
            mostSaved

            if featured.didFail {
                Text("The catalog is unavailable right now. Pull to refresh, or search by name.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Recent") {
                GlassActionButton(
                    title: "Clear",
                    systemImage: "xmark",
                    accessibilityLabel: "Clear recent searches"
                ) {
                    recentSearches = []
                    UserDefaults.standard.removeObject(
                        forKey: "motif.catalog.recentSearches"
                    )
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(recentSearches, id: \.self) { term in
                        Button {
                            query = term
                        } label: {
                            Text(term)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .nativeGlass(Capsule(), interactive: true)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.95))
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private var topAlbums: some View {
        if featured.isLoading && featured.albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Top albums")
                albumSkeletonRow
            }
        } else if !featured.albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Top albums")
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
                                CatalogCollectionCard(collection: artist, size: 112)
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
    private var listeningNow: some View {
        let recent = Array(library.recentTracks.prefix(5))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Listening right now") {
                    GlassActionButton(
                        title: "Play",
                        accessibilityLabel: "Play recently played songs"
                    ) {
                        guard let first = recent.first else { return }
                        player.play(first, queue: recent)
                        showNowPlaying = true
                    }
                }

                LazyVStack(spacing: 0) {
                    ForEach(Array(recent.enumerated()), id: \.element.id) { index, track in
                        TrackRow(
                            track: track,
                            queue: recent,
                            player: player,
                            showNowPlaying: $showNowPlaying
                        )
                        if index < recent.count - 1 {
                            Divider().opacity(0.35)
                        }
                    }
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
                SectionTitle(title: "Jump back in")
                libraryCarousel(albums)
            }
        }
    }

    @ViewBuilder
    private var mostSaved: some View {
        let albums = Array(
            LibraryAlbumBuilder.albums(from: library.favorites).prefix(10)
        )
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Most saved")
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
                        CatalogCollectionCard(collection: album, size: 146)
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
                        LibraryAlbumCard(album: album)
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
                            .frame(width: 112, height: 112)

                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 84, height: 8)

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
                            .frame(width: 146, height: 146)

                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 104, height: 8)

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

    // MARK: - Results

    private var libraryMatches: [Track] {
        let tokens = LibrarySearch.tokens(in: trimmedQuery)
        guard !tokens.isEmpty else { return [] }
        return library.tracks
            .filter {
                LibrarySearch.matches(
                    tokens,
                    in: [$0.title, $0.artist, $0.album]
                )
            }
            .prefix(8)
            .map { $0 }
    }

    private var results: some View {
        let saved = libraryMatches
        let artists = model.results.collections.filter { $0.kind == .artist }
        let albums = model.results.collections.filter { $0.kind == .album }
        let playlists = model.results.collections.filter { $0.kind == .playlist }

        return VStack(alignment: .leading, spacing: 26) {
            if !saved.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Your library") {
                        Text("\(saved.count)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    rows(saved)
                }
            }

            if !model.results.tracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Songs") {
                        Text("\(model.results.tracks.count)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    rows(model.results.tracks)
                }
            }

            if !artists.isEmpty {
                collectionSection(title: "Artists", collections: artists)
            }
            if !albums.isEmpty {
                collectionSection(title: "Albums", collections: albums)
            }
            if !playlists.isEmpty {
                collectionSection(title: "Playlists", collections: playlists)
            }

            if saved.isEmpty && model.results.isEmpty {
                emptyResults
            }
        }
    }

    @ViewBuilder
    private func rows(_ tracks: [Track]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(tracks) { track in
                TrackRow(
                    track: track,
                    queue: tracks,
                    player: player,
                    showNowPlaying: $showNowPlaying
                )
                if track.id != tracks.last?.id {
                    Divider().opacity(0.35)
                }
            }
        }
    }

    @ViewBuilder
    private func rows(_ tracks: [CatalogTrack]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(tracks) { track in
                CatalogTrackRow(
                    track: track,
                    queue: tracks,
                    player: player,
                    showNowPlaying: $showNowPlaying
                )
                if track.id != tracks.last?.id {
                    Divider().opacity(0.35)
                }
            }
        }
    }

    private func collectionSection(
        title: String,
        collections: [CatalogCollection]
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title) {
                Text("\(collections.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(collections) { collection in
                    NavigationLink {
                        CatalogCollectionView(
                            collection: collection,
                            showNowPlaying: $showNowPlaying
                        )
                    } label: {
                        CatalogCollectionCard(collection: collection, size: nil)
                    }
                    .buttonStyle(MotifPressStyle(scale: 0.97))
                }
            }
        }
    }

    private var emptyResults: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nothing found for “\(trimmedQuery)”.")
                .font(.subheadline.weight(.semibold))
            Text("Try a different spelling, artist, album or playlist.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func catalogError(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The catalog is unavailable.")
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Try again") {
                model.search(query)
            }
            .buttonStyle(.bordered)
            .padding(.top, 2)
        }
        .padding(.top, 4)
    }

    private func remember(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return }
        var next = recentSearches.filter {
            $0.caseInsensitiveCompare(trimmed) != .orderedSame
        }
        next.insert(trimmed, at: 0)
        recentSearches = Array(next.prefix(8))
        UserDefaults.standard.set(
            recentSearches,
            forKey: "motif.catalog.recentSearches"
        )
    }
}

private struct CatalogLoadingView: View {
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

    @EnvironmentObject private var library: LibraryStore

    private var isSaved: Bool {
        library.containsProviderTrack(track.providerTrackID)
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                play()
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkView(
                        url: track.artworkURL,
                        seed: track.title + track.artist,
                        thumbnail: true
                    )
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                    Image(systemName: "play.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 17, height: 17)
                        .rowControl(Circle(), dark: true)
                        .padding(3)
                }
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
        .padding(.vertical, 8)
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

struct CatalogCollectionCard: View {
    let collection: CatalogCollection
    var size: CGFloat? = 146

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            artwork
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: collection.isArtist ? 80 : 16,
                        style: .continuous
                    )
                )
                .overlay {
                    RoundedRectangle(
                        cornerRadius: collection.isArtist ? 80 : 16,
                        style: .continuous
                    )
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                }
                .shadow(color: .black.opacity(0.15), radius: 10, y: 6)

            Text(collection.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: size ?? .infinity, alignment: .leading)

            Text(collection.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: size ?? .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(collection.title), \(collection.subtitle)")
    }

    @ViewBuilder
    private var artwork: some View {
        let view = ArtworkView(
            url: collection.artworkURL,
            seed: collection.title + collection.subtitle,
            card: true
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
    @StateObject private var model = CatalogCollectionModel()

    private var cornerRadius: CGFloat {
        collection.isArtist ? 110 : 20
    }

    var body: some View {
        ZStack {
            DetailBackdrop(artworkURL: collection.artworkURL)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header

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
                                        showNowPlaying: $showNowPlaying
                                    )
                                    if track.id != details.tracks.last?.id {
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
        }
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
        .task {
            await model.load(collection)
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            ArtworkView(
                url: collection.artworkURL,
                seed: collection.title + collection.subtitle,
                card: true
            )
            .frame(width: 220, height: 220)
            .clipShape(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.24), radius: 24, y: 12)

            Text(collection.kind.rawValue.uppercased())
                .font(.system(size: 9, weight: .bold))
                .tracking(1.6)
                .foregroundStyle(.tertiary)
                .padding(.top, 4)

            Text(collection.title)
                .font(.system(size: 28, weight: .bold))
                .tracking(-0.7)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)

            Text(headerSubtitle)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 20)

            if let details = model.details, !details.tracks.isEmpty {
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
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 22)
    }

    private var headerSubtitle: String {
        var parts = [collection.subtitle]
        if let count = model.details?.tracks.count, count > 0 {
            parts.append(count == 1 ? "1 song" : "\(count) songs")
        } else if let count = collection.trackCount, count > 0 {
            parts.append(count == 1 ? "1 song" : "\(count) songs")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
