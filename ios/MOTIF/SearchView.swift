import SwiftUI
import UIKit

/// YouTube search rows do not carry a verified badge, so artist names are
/// cross-checked against Deezer's public artist directory. A cached exact-name
/// match is the only thing that lets a YouTube artist through the filter.
actor ArtistVerifier {
    static let shared = ArtistVerifier()

    private var cache: [String: Bool] = [:]

    func verifiedArtists(_ names: [String]) async -> Set<String> {
        var result = Set<String>()
        await withTaskGroup(of: (String, Bool).self) { group in
            for name in Array(Set(names)).prefix(8) {
                group.addTask { (name, await self.isKnown(name)) }
            }
            for await (name, known) in group where known {
                result.insert(Self.key(name))
            }
        }
        return result
    }

    static func key(_ value: String) -> String {
        value
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: .current
            )
            .replacingOccurrences(
                of: #"[^a-z0-9]+"#,
                with: "",
                options: .regularExpression
            )
    }

    private func isKnown(_ raw: String) async -> Bool {
        let key = Self.key(raw)
        guard !key.isEmpty else { return false }
        if let cached = cache[key] { return cached }

        guard var components = URLComponents(
            string: "https://api.deezer.com/search/artist"
        ) else { return false }
        components.queryItems = [
            URLQueryItem(name: "q", value: raw),
            URLQueryItem(name: "limit", value: "5")
        ]
        guard let url = components.url else { return false }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let payload = try? JSONDecoder().decode(Response.self, from: data)
        else { return false }

        let known = payload.data.contains { Self.key($0.name) == key }
        cache[key] = known
        return known
    }

    private struct Response: Decodable {
        let data: [Item]
    }

    private struct Item: Decodable {
        let name: String
    }
}

@MainActor
final class CatalogSearchModel: ObservableObject {
    @Published private(set) var results = CatalogSearchResults()
    @Published private(set) var verifiedArtists: Set<String> = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var searchTask: Task<Void, Never>?

    func search(_ rawQuery: String) {
        searchTask?.cancel()
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            results = CatalogSearchResults()
            verifiedArtists = []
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

                let names = next.collections
                    .filter { $0.kind == .artist }
                    .map(\.title)
                if !names.isEmpty {
                    let verified = await ArtistVerifier.shared.verifiedArtists(names)
                    guard !Task.isCancelled else { return }
                    self?.verifiedArtists = verified
                }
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

/// Search is its own tab: one field finds saved songs in your library and the
/// whole YouTube Music and SoundCloud catalog.
struct SearchView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager
    @Binding var showNowPlaying: Bool
    @Binding var pendingQuery: String?

    @StateObject private var model = CatalogSearchModel()
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @AppStorage("motif.search.verifiedOnly.v2") private var verifiedOnly = true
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
                LazyVStack(alignment: .leading, spacing: 22) {
                    searchField

                    if trimmedQuery.isEmpty {
                        recentSection
                        hint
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
            .background(AppBackground(usesAmbient: false))
            .navigationTitle("Search")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .onChange(of: query) { value in
                model.search(value)
            }
            .onChange(of: pendingQuery) { _ in
                applyPendingSearch()
            }
            .onAppear {
                applyPendingSearch()
            }
        }
    }

    /// "New releases" hands its album to the search tab, which opens with the
    /// query already typed.
    private func applyPendingSearch() {
        guard let pending = pendingQuery, !pending.isEmpty else { return }
        pendingQuery = nil
        query = pending
        model.search(pending)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Artists, songs, albums, playlists", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit {
                    remember(trimmedQuery)
                }

            Button {
                verifiedOnly.toggle()
            } label: {
                Image(systemName: verifiedOnly ? "checkmark.seal.fill" : "checkmark.seal")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(verifiedOnly ? .primary : .tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Verified only")
            .accessibilityValue(verifiedOnly ? "On" : "Off")
            .accessibilityHint("Shows official music and established artists only")

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .nativeGlass(Capsule())
    }

    @ViewBuilder
    private var recentSection: some View {
        if !recentSearches.isEmpty {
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
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Find anything.")
                .font(.system(size: 24, weight: .semibold))
                .tracking(-0.5)

            Text("Your saved songs, and the whole catalog.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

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
        let artists = model.results.collections.filter {
            $0.kind == .artist && (!verifiedOnly || isVerifiedArtist($0))
        }
        let albums = model.results.collections.filter {
            $0.kind == .album && (!verifiedOnly || $0.isVerified)
        }
        let playlists = model.results.collections.filter {
            $0.kind == .playlist && (!verifiedOnly || $0.isVerified)
        }
        let catalogTracks = model.results.tracks.filter {
            !verifiedOnly || $0.verified
        }

        return VStack(alignment: .leading, spacing: 26) {
            if !saved.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Your library") {
                        Text("\(saved.count)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    LazyVStack(spacing: 0) {
                        ForEach(saved) { track in
                            TrackRow(
                                track: track,
                                queue: saved,
                                player: player,
                                showNowPlaying: $showNowPlaying
                            )
                            if track.id != saved.last?.id {
                                Divider().opacity(0.35)
                            }
                        }
                    }
                }
            }

            if !catalogTracks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "Songs") {
                        Text("\(catalogTracks.count)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    LazyVStack(spacing: 0) {
                        ForEach(catalogTracks) { track in
                            CatalogTrackRow(
                                track: track,
                                queue: catalogTracks,
                                player: player,
                                showNowPlaying: $showNowPlaying
                            )
                            if track.id != catalogTracks.last?.id {
                                Divider().opacity(0.35)
                            }
                        }
                    }
                }
            }

            if !artists.isEmpty {
                artistSection(artists)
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

    private func isVerifiedArtist(_ artist: CatalogCollection) -> Bool {
        if artist.isVerifiedArtist { return true }
        // SoundCloud's own badge is authoritative. YouTube needs the external
        // directory check because its search rows carry no badge.
        guard artist.source == .youtube else { return false }
        return model.verifiedArtists.contains(ArtistVerifier.key(artist.title))
    }

    private func artistSection(_ artists: [CatalogCollection]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Artists") {
                Text("\(artists.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            CarouselScroll {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(artists) { artist in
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
                .padding(.bottom, 2)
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
