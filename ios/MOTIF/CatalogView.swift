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
    @EnvironmentObject private var player: PlayerManager
    @Binding var showNowPlaying: Bool

    @StateObject private var model = CatalogSearchModel()
    @State private var query = ""
    @State private var recentSearches: [String] =
        UserDefaults.standard.stringArray(forKey: "motif.catalog.recentSearches") ?? []

    private let suggestions = [
        "Daft Punk", "Frank Ocean", "lo-fi", "jazz",
        "afrobeats", "classical", "2000s", "workout"
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        browse
                    } else if model.isLoading {
                        CatalogLoadingView()
                    } else if let error = model.errorMessage {
                        catalogError(error)
                    } else if model.results.isEmpty {
                        emptyResults
                    } else {
                        results
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 120)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .background(AppBackground())
            .navigationTitle("Browse")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .searchable(
                text: $query,
                prompt: "Songs, artists, albums, playlists"
            )
            .minimizedSearch()
            .onSubmit(of: .search) {
                remember(query)
            }
            .onChange(of: query) { value in
                model.search(value)
            }
        }
    }

    private var browse: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Find something to play")
                    .font(.system(size: 22, weight: .semibold))
                    .tracking(-0.4)

                Text("The full YouTube Music and SoundCloud catalog. Play a song without adding it to your library, or save it for later.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Recent") {
                        GlassActionButton(
                            title: "Clear",
                            systemImage: "xmark",
                            accessibilityLabel: "Clear catalog searches"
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
                                    HStack(spacing: 6) {
                                        Image(systemName: "clock.arrow.circlepath")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(term)
                                            .lineLimit(1)
                                    }
                                    .font(.system(size: 12, weight: .medium))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .nativeGlass(Capsule(), interactive: true)
                                }
                                .buttonStyle(MotifPressStyle(scale: 0.95))
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionTitle(title: "Start somewhere")

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 10),
                        GridItem(.flexible(), spacing: 10)
                    ],
                    spacing: 10
                ) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button {
                            query = suggestion
                        } label: {
                            HStack(spacing: 10) {
                                Text(suggestion)
                                    .font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                            .nativeGlass(
                                RoundedRectangle(cornerRadius: 14, style: .continuous),
                                interactive: true
                            )
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.97))
                    }
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Streaming only plays this track. Save or download it from the ••• menu to keep it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
        }
    }

    private var results: some View {
        VStack(alignment: .leading, spacing: 24) {
            if !model.results.tracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Songs") {
                        Text("\(model.results.tracks.count)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    LazyVStack(spacing: 0) {
                        ForEach(model.results.tracks) { track in
                            CatalogTrackRow(
                                track: track,
                                queue: model.results.tracks,
                                player: player,
                                showNowPlaying: $showNowPlaying
                            )
                            if track.id != model.results.tracks.last?.id {
                                Divider().opacity(0.35)
                            }
                        }
                    }
                }
            }

            let artists = model.results.collections.filter { $0.kind == .artist }
            let albums = model.results.collections.filter { $0.kind == .album }
            let playlists = model.results.collections.filter { $0.kind == .playlist }

            if !artists.isEmpty {
                collectionSection(title: "Artists", collections: artists)
            }
            if !albums.isEmpty {
                collectionSection(title: "Albums", collections: albums)
            }
            if !playlists.isEmpty {
                collectionSection(title: "Playlists", collections: playlists)
            }
        }
    }

    private func collectionSection(
        title: String,
        collections: [CatalogCollection]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title) {
                Text("\(collections.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 14),
                    GridItem(.flexible(), spacing: 14)
                ],
                alignment: .leading,
                spacing: 18
            ) {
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
            Text("Nothing found for “\(query)”.")
                .font(.subheadline.weight(.semibold))
            Text("Try a different spelling, artist, album or playlist.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 8)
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
        .padding(.top, 8)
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
                        .frame(width: 52, height: 52)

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
                .padding(.vertical, 7)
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
    @State private var saveMessage: String?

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
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                    Image(systemName: "play.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 18, height: 18)
                        .rowControl(Circle(), dark: true)
                        .padding(3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.9))
            .accessibilityLabel("Play \(track.title)")

            VStack(alignment: .leading, spacing: 3) {
                Button {
                    play()
                } label: {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MotifPressStyle(scale: 0.99, opacity: 0.9))

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if !track.durationText.isEmpty {
                Text(track.durationText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            if let saveMessage {
                Text(saveMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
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

                    Button {
                        saveAndDownload()
                    } label: {
                        Label("Save and download", systemImage: "arrow.down.circle")
                    }

                    Button {
                        save()
                    } label: {
                        Label("Save to library", systemImage: "plus")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MotifPressStyle(scale: 0.88))
            }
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

    private func save() {
        if library.addProviderTrack(track.providerTrack) {
            saveMessage = "Saved"
        } else {
            saveMessage = "In library"
        }
    }

    private func saveAndDownload() {
        let added = library.addProviderTrack(track.providerTrack)
        if added || library.containsProviderTrack(track.providerTrackID) {
            library.enqueueDownload(track.track)
            saveMessage = "Downloading"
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
                            .padding(.top, 8)
                    } else if let details = model.details {
                        if details.tracks.isEmpty {
                            Text("No songs were returned for this page.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 20)
                                .padding(.top, 8)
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
                    } else {
                        Text("No tracks were returned for this page.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 20)
                            .padding(.top, 8)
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
        VStack(spacing: 13) {
            ArtworkView(
                url: collection.artworkURL,
                seed: collection.title + collection.subtitle,
                card: true
            )
            .frame(width: 220, height: 220)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: collection.isArtist ? 110 : 20,
                    style: .continuous
                )
            )
            .overlay {
                RoundedRectangle(
                    cornerRadius: collection.isArtist ? 110 : 20,
                    style: .continuous
                )
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.24), radius: 24, y: 12)

            Text(collection.kind.rawValue.uppercased())
                .font(.system(size: 9, weight: .bold))
                .tracking(1.6)
                .foregroundStyle(.tertiary)
                .padding(.top, 3)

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
                GlassActionButton(
                    title: "Play",
                    prominent: true,
                    accessibilityLabel: "Play \(collection.title)"
                ) {
                    guard let first = details.tracks.first else { return }
                    player.play(
                        first.track,
                        queue: details.tracks.map(\.track)
                    )
                    showNowPlaying = true
                }
                .padding(.top, 5)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 24)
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
