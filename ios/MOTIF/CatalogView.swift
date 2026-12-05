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
    @EnvironmentObject private var library: LibraryStore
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
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Searching the catalog…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.top, 18)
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
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 7) {
                Text("The whole catalog.")
                    .font(.system(size: 27, weight: .semibold))
                    .tracking(-0.6)

                Text("Play anything from YouTube Music and SoundCloud without adding it to your library first. Save or download only what you want to keep.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !recentSearches.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Recent searches") {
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
                                    Text(term)
                                        .font(.system(size: 12, weight: .medium))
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

            VStack(alignment: .leading, spacing: 10) {
                SectionTitle(title: "Start somewhere")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { suggestion in
                            Button {
                                query = suggestion
                            } label: {
                                Text(suggestion)
                                    .font(.system(size: 13, weight: .medium))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .nativeGlass(Capsule(), interactive: true)
                            }
                            .buttonStyle(MotifPressStyle(scale: 0.96))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if !library.tracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "In your library") {
                        Text("\(library.tracks.count) songs")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Text("Use Search for your local songs, albums and playlists.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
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

            CarouselScroll {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(collections) { collection in
                        NavigationLink {
                            CatalogCollectionView(
                                collection: collection,
                                showNowPlaying: $showNowPlaying
                            )
                        } label: {
                            CatalogCollectionCard(collection: collection)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.97))
                        .carouselItemTransition()
                    }
                }
                .padding(.horizontal, 2)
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

                Text("\(track.artist) · \(track.album)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

            HStack(spacing: 6) {
                Text(track.durationText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 5)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(
                url: collection.artworkURL,
                seed: collection.title + collection.subtitle,
                card: true
            )
            .frame(width: 146, height: 146)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: collection.isArtist ? 73 : 16,
                    style: .continuous
                )
            )
            .overlay {
                RoundedRectangle(
                    cornerRadius: collection.isArtist ? 73 : 16,
                    style: .continuous
                )
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
            }
            .shadow(color: .black.opacity(0.15), radius: 10, y: 6)

            Text(collection.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .frame(width: 146, alignment: .leading)

            Text(collection.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 146, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(collection.title), \(collection.subtitle)")
    }
}

struct CatalogCollectionView: View {
    let collection: CatalogCollection
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var player: PlayerManager
    @StateObject private var model = CatalogCollectionModel()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                header

                if model.isLoading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading tracks…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 8)
                } else if let error = model.errorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                } else if let details = model.details {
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
                } else {
                    Text("No tracks were returned for this page.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .background(AppBackground())
        .navigationTitle(collection.title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(collection)
        }
    }

    private var header: some View {
        HStack(alignment: .bottom, spacing: 16) {
            ArtworkView(
                url: collection.artworkURL,
                seed: collection.title + collection.subtitle,
                card: true
            )
            .frame(width: 132, height: 132)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: collection.isArtist ? 66 : 14,
                    style: .continuous
                )
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(collection.kind.rawValue.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(.secondary)

                Text(collection.title)
                    .font(.system(size: 24, weight: .bold))
                    .lineLimit(2)

                Text(collection.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                if let details = model.details, !details.tracks.isEmpty {
                    Button {
                        guard let first = details.tracks.first else { return }
                        player.play(
                            first.track,
                            queue: details.tracks.map(\.track)
                        )
                        showNowPlaying = true
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .nativeGlass(Capsule(), interactive: true)
                    }
                    .buttonStyle(MotifPressStyle(scale: 0.96))
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
