import SwiftUI
import UIKit

/// Which slice of the catalog a search shows. The tabs sit in one row so a
/// query never has to be retyped to look at another kind of result.
enum SearchCategory: String, CaseIterable, Identifiable {
    case all
    case artists
    case albums
    case songs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .artists: return "Artists"
        case .albums: return "Albums"
        case .songs: return "Songs"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .artists: return "music.mic"
        case .albums: return "square.stack"
        case .songs: return "music.note"
        }
    }

    var emptyNoun: String {
        switch self {
        case .artists: return "artists"
        case .albums: return "albums"
        case .songs: return "songs"
        case .all: return "results"
        }
    }

    var showsArtists: Bool { self == .all || self == .artists }
    var showsAlbums: Bool { self == .all || self == .albums }
    var showsSongs: Bool { self == .all || self == .songs }
    var showsPlaylists: Bool { self == .all }
}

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

    private struct CacheEntry {
        let results: CatalogSearchResults
        let verifiedArtists: Set<String>
        let storedAt: Date
    }

    private var searchTask: Task<Void, Never>?
    private var cache: [String: CacheEntry] = [:]
    private var cacheOrder: [String] = []
    private let cacheLifetime: TimeInterval = 300
    private let cacheLimit = 24

    /// The catalog fans out to both providers at once, so the wait is already
    /// one round trip. A shorter debounce makes typing feel immediate, and the
    /// result cache resolves backspacing, re-typing and recent terms without
    /// touching the network again.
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

        let key = query.lowercased()
        if let cached = cache[key],
           Date().timeIntervalSince(cached.storedAt) < cacheLifetime {
            results = cached.results
            verifiedArtists = cached.verifiedArtists
            isLoading = false
            errorMessage = nil
            touchCache(key)
            return
        }

        isLoading = true
        errorMessage = nil

        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard !Task.isCancelled else { return }

            do {
                let next = try await CatalogClient.shared.search(query)
                guard !Task.isCancelled else { return }
                self?.results = next
                self?.isLoading = false

                let names = next.collections
                    .filter { $0.kind == .artist }
                    .map(\.title)
                let verified: Set<String>
                if names.isEmpty {
                    verified = []
                } else {
                    verified = await ArtistVerifier.shared.verifiedArtists(names)
                }
                guard !Task.isCancelled else { return }
                self?.verifiedArtists = verified
                self?.store(next, verifiedArtists: verified, for: key)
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

    private func store(
        _ results: CatalogSearchResults,
        verifiedArtists: Set<String>,
        for key: String
    ) {
        cache[key] = CacheEntry(
            results: results,
            verifiedArtists: verifiedArtists,
            storedAt: Date()
        )
        touchCache(key)

        while cacheOrder.count > cacheLimit {
            cache.removeValue(forKey: cacheOrder.removeFirst())
        }
    }

    private func touchCache(_ key: String) {
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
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
    @State private var query = ""
    @AppStorage("motif.search.verifiedOnly.v2") private var verifiedOnly = true
    @AppStorage("motif.search.category.v1") private var categoryRaw = SearchCategory.all.rawValue
    @State private var recentSearches: [String] =
        UserDefaults.standard.stringArray(forKey: "motif.catalog.recentSearches") ?? []

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var category: SearchCategory {
        SearchCategory(rawValue: categoryRaw) ?? .all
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
                LazyVStack(alignment: .leading, spacing: 20) {
                    if !trimmedQuery.isEmpty {
                        filterBar
                    }

                    if trimmedQuery.isEmpty {
                        recentSection
                        hint
                    } else if trimmedQuery.count < 2 {
                        keepTyping
                    } else if let error = model.errorMessage {
                        catalogError(error)
                    } else if model.isLoading && model.results.isEmpty {
                        loading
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
        // The search tab's own stack owns the field. On iOS 26 the isolated
        // search circle expands into this field and the tab bar collapses;
        // earlier versions keep the field pinned to the navigation drawer.
        .modifier(CatalogSearchField(query: $query))
        .onSubmit(of: .search) {
            remember(trimmedQuery)
        }
    }

    /// "New releases" hands its album to the search tab, which opens with the
    /// query already typed.
    private func applyPendingSearch() {
        guard let pending = pendingQuery, !pending.isEmpty else { return }
        pendingQuery = nil
        query = pending
    }

    /// A quiet, Podcasts-style filter row: a small glyph over each word, with
    /// an underline for the selected kind instead of a row of glass pills.
    private var filterBar: some View {
        HStack(alignment: .bottom, spacing: 16) {
            ForEach(SearchCategory.allCases) { option in
                categoryTab(option)
            }

            Spacer(minLength: 4)

            Button {
                MotifHaptics.play(.selection)
                withAnimation(MotifMotion.control) {
                    verifiedOnly.toggle()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: verifiedOnly ? "checkmark.seal.fill" : "checkmark.seal")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Verified")
                        .font(.system(size: 13, weight: verifiedOnly ? .semibold : .regular))
                }
                .foregroundStyle(verifiedOnly ? Color.primary : Color.secondary)
                .padding(.bottom, 7)
                .frame(minHeight: 44, alignment: .bottom)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Verified only")
            .accessibilityValue(verifiedOnly ? "On" : "Off")
            .accessibilityHint("Shows official music and established artists only")
        }
        .padding(.bottom, 3)
        .overlay(alignment: .bottom) {
            ZStack(alignment: .bottom) {
                Divider().opacity(0.35)
                if model.isLoading {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(.primary)
                        .accessibilityLabel("Updating results")
                }
            }
        }
    }

    private func categoryTab(_ option: SearchCategory) -> some View {
        let isActive = category == option

        return Button {
            guard !isActive else { return }
            MotifHaptics.play(.selection)
            withAnimation(MotifMotion.control) {
                categoryRaw = option.rawValue
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: option.systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isActive ? Color.primary : Color.secondary)

                Text(option.title)
                    .font(.system(size: 14, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(isActive ? Color.primary : Color.secondary)

                Capsule()
                    .fill(isActive ? Color.primary : Color.clear)
                    .frame(height: 2)
                    .padding(.top, 1)
            }
            .frame(minHeight: 44, alignment: .bottom)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.title)
        .accessibilityValue(isActive ? "Selected" : "Not selected")
    }

    @ViewBuilder
    private var recentSection: some View {
        if !recentSearches.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SectionTitle(title: "Recent")
                    Spacer(minLength: 0)
                    Button("Clear") {
                        recentSearches = []
                        UserDefaults.standard.removeObject(
                            forKey: "motif.catalog.recentSearches"
                        )
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .buttonStyle(.plain)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Clear recent searches")
                }

                VStack(spacing: 0) {
                    ForEach(recentSearches, id: \.self) { term in
                        Button {
                            query = term
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "clock")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 30, height: 30)
                                    .background(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(Color.primary.opacity(0.06))
                                    )

                                Text(term)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Spacer(minLength: 8)

                                Image(systemName: "arrow.up.left")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if term != recentSearches.last {
                            Divider()
                                .opacity(0.3)
                                .padding(.leading, 42)
                        }
                    }
                }
            }
        }
    }

    private var hint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Search Lilt")
                .font(.system(size: 17, weight: .semibold))

            Text("Artists, albums, songs and playlists from YouTube Music and SoundCloud, plus your saved tracks.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, recentSearches.isEmpty ? 12 : 4)
    }

    private var keepTyping: some View {
        Text("Keep typing to search the catalog.")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
    }

    private var loading: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Searching the catalog…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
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
        let saved: [Track] = category.showsSongs ? libraryMatches : []
        let artists: [CatalogCollection] = category.showsArtists ? model.results.collections.filter {
            $0.kind == .artist && (!verifiedOnly || isVerifiedArtist($0))
        } : []
        let albums: [CatalogCollection] = category.showsAlbums ? model.results.collections.filter {
            $0.kind == .album && (!verifiedOnly || $0.isVerified)
        } : []
        let playlists: [CatalogCollection] = category.showsPlaylists ? model.results.collections.filter {
            $0.kind == .playlist && (!verifiedOnly || $0.isVerified)
        } : []
        let catalogTracks: [CatalogTrack] = category.showsSongs ? model.results.tracks.filter {
            !verifiedOnly || $0.verified
        } : []

        let hasVisibleResults = !saved.isEmpty
            || !artists.isEmpty
            || !albums.isEmpty
            || !playlists.isEmpty
            || !catalogTracks.isEmpty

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

            if !hasVisibleResults {
                if model.results.isEmpty {
                    emptyResults
                } else {
                    filteredEmptyResults
                }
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

    /// The catalog answered, but the active filter leaves nothing to show.
    /// Offer the one tap that brings the other matches back.
    private var filteredEmptyResults: some View {
        let onlyVerifiedHidEverything = category == .all && verifiedOnly

        let title: String
        let detail: String
        if onlyVerifiedHidEverything {
            title = "No verified matches for “\(trimmedQuery)”."
            detail = "Turn off Verified to include every upload."
        } else if category == .all {
            title = "Nothing to show for “\(trimmedQuery)”."
            detail = "Try another filter."
        } else {
            title = "No \(category.emptyNoun) for “\(trimmedQuery)”."
            detail = "Try another filter, or turn off Verified."
        }

        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline.weight(.semibold))

            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)

            if onlyVerifiedHidEverything {
                Button("Show everything") {
                    withAnimation(MotifMotion.control) {
                        verifiedOnly = false
                    }
                }
                .buttonStyle(.bordered)
                .padding(.top, 2)
            } else if category != .all {
                Button("Show all results") {
                    withAnimation(MotifMotion.control) {
                        categoryRaw = SearchCategory.all.rawValue
                    }
                }
                .buttonStyle(.bordered)
                .padding(.top, 2)
            }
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

/// Before iOS 26 the field belongs in the navigation drawer, where it is
/// visible as soon as the tab opens. On iOS 26 the search tab owns the field so
/// selecting the isolated search circle morphs the tab bar into it and the
/// other tabs collapse, then restoring them when search is dismissed.
private struct CatalogSearchField: ViewModifier {
    @Binding var query: String

    private static let prompt = "Artists, songs, albums, playlists"

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.searchable(text: $query, prompt: Self.prompt)
        } else {
            content.searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Self.prompt
            )
        }
        #else
        content.searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Self.prompt
        )
        #endif
    }
}
