import SwiftUI

/// Podcast search debounces like catalog search, so a fast typist does not
/// fire one directory request per keystroke.
@MainActor
final class PodcastSearchModel: ObservableObject {
    @Published private(set) var results: [Podcast] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var searchTask: Task<Void, Never>?

    func search(_ rawQuery: String) {
        searchTask?.cancel()
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else {
            results = []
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
                let found = try await PodcastStore.shared.search(query: query)
                guard !Task.isCancelled else { return }
                self?.results = found
                self?.isLoading = false
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.results = []
                self?.errorMessage = error.localizedDescription
                self?.isLoading = false
            }
        }
    }
}

/// A quiet podcast section: find a show, follow it if you like it, play an
/// episode through the same player as the rest of the library.
struct PodcastsView: View {
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.dismiss) private var dismiss

    @Binding var showNowPlaying: Bool
    var showsDoneButton = true

    @ObservedObject private var podcastLibrary = PodcastLibrary.shared
    @StateObject private var model = PodcastSearchModel()
    @FocusState private var searchFocused: Bool
    @State private var query = ""

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private let suggestions = ["News", "Comedy", "Music", "Technology", "Science"]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    searchField

                    if trimmedQuery.isEmpty {
                        if !podcastLibrary.followed.isEmpty {
                            followingSection
                        }
                        emptyState
                    } else if model.isLoading {
                        loading
                    } else if let error = model.errorMessage {
                        errorState(error)
                    } else if model.results.isEmpty {
                        noResults
                    } else {
                        resultsSection
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 60)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .background(AppBackground())
            .navigationTitle("Podcasts")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .onChange(of: query) { value in
                model.search(value)
            }
            .toolbar {
                if showsDoneButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { dismiss() }
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Shows, hosts, topics", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear podcast search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
        .nativeGlass(Capsule())
    }

    // MARK: - Sections

    private var followingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Following") {
                Text("\(podcastLibrary.followed.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(podcastLibrary.followed) { podcast in
                        NavigationLink {
                            PodcastDetailView(
                                podcast: podcast,
                                showNowPlaying: $showNowPlaying
                            )
                        } label: {
                            PodcastCard(podcast: podcast)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.97))
                    }
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
            }
        }
    }

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Shows") {
                Text("\(model.results.count)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            LazyVStack(spacing: 0) {
                ForEach(model.results) { podcast in
                    HStack(spacing: 12) {
                        NavigationLink {
                            PodcastDetailView(
                                podcast: podcast,
                                showNowPlaying: $showNowPlaying
                            )
                        } label: {
                            PodcastRowContent(podcast: podcast)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.98, opacity: 0.92))

                        followButton(for: podcast)
                    }

                    if podcast.id != model.results.last?.id {
                        Divider().opacity(0.35)
                    }
                }
            }
        }
    }

    private func followButton(for podcast: Podcast) -> some View {
        let following = podcastLibrary.isFollowing(podcast)
        return Button {
            podcastLibrary.toggle(podcast)
        } label: {
            Image(systemName: following ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(following ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(following ? "Unfollow \(podcast.title)" : "Follow \(podcast.title)")
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Stories worth a commute.")
                .font(.system(size: 24, weight: .semibold))
                .tracking(-0.5)

            Text("Search the public podcast directory, then play any episode through the same player as your music.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(suggestions, id: \.self) { topic in
                        Button {
                            query = topic
                            searchFocused = false
                        } label: {
                            Text(topic)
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
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No shows found for “\(trimmedQuery)”.")
                .font(.subheadline.weight(.semibold))
            Text("Try the host's name or a broader topic.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private var loading: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Looking for shows…")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 6)
    }

    private func errorState(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Podcasts are unavailable.")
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
}

// MARK: - Rows

private struct PodcastRowContent: View {
    let podcast: Podcast

    var body: some View {
        HStack(spacing: 12) {
            PodcastArtwork(podcast: podcast, size: 58, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text(podcast.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(podcast.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private struct PodcastCard: View {
    let podcast: Podcast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PodcastArtwork(podcast: podcast, size: 132, cornerRadius: 16)
                .shadow(color: .black.opacity(0.15), radius: 10, y: 6)

            Text(podcast.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .frame(width: 132, alignment: .leading)

            Text(podcast.author)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 132, alignment: .leading)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(podcast.title), \(podcast.author)")
    }
}

private struct PodcastArtwork: View {
    let podcast: Podcast
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        ArtworkView(
            url: podcast.artworkURL,
            seed: podcast.title,
            thumbnail: true,
            card: true
        )
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
        }
    }
}

// MARK: - Detail

struct PodcastDetailView: View {
    let podcast: Podcast
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var player: PlayerManager
    @ObservedObject private var podcastLibrary = PodcastLibrary.shared

    @State private var episodes: [PodcastEpisode] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header

                if isLoading {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Loading episodes…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 20)
                } else if episodes.isEmpty {
                    Text("No episodes have been published yet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(episodes) { episode in
                            episodeRow(episode)
                            if episode.id != episodes.last?.id {
                                Divider().opacity(0.35)
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }

                Spacer(minLength: 100)
            }
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(AppBackground())
        .navigationTitle(podcast.title)
        .navigationBarTitleDisplayMode(.inline)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
        .task {
            await load()
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            ArtworkView(
                url: podcast.artworkURL,
                seed: podcast.title,
                highResolution: true,
                card: true
            )
            .frame(width: 190, height: 190)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.24), radius: 24, y: 12)

            Text(podcast.title)
                .font(.system(size: 26, weight: .bold))
                .tracking(-0.6)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)

            Text(podcast.author)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 20)

            HStack(spacing: 10) {
                LiltPrimaryButton(
                    title: "Play latest",
                    systemImage: "play.fill",
                    expands: false,
                    isEnabled: !episodes.isEmpty,
                    accessibilityLabel: "Play the latest episode of \(podcast.title)"
                ) {
                    guard let latest = episodes.first else { return }
                    play(latest)
                }

                GlassActionButton(
                    title: podcastLibrary.isFollowing(podcast) ? "Following" : "Follow",
                    systemImage: podcastLibrary.isFollowing(podcast) ? "checkmark" : "plus",
                    accessibilityLabel: podcastLibrary.isFollowing(podcast)
                        ? "Unfollow \(podcast.title)"
                        : "Follow \(podcast.title)"
                ) {
                    podcastLibrary.toggle(podcast)
                }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    private func episodeRow(_ episode: PodcastEpisode) -> some View {
        Button {
            play(episode)
        } label: {
            HStack(alignment: .top, spacing: 12) {
                PodcastArtwork(podcast: podcast, size: 48, cornerRadius: 9)

                VStack(alignment: .leading, spacing: 4) {
                    Text(episode.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(metadata(for: episode))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if !episode.summary.isEmpty {
                        Text(episode.summary)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "play.circle")
                    .font(.system(size: 21, weight: .regular))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(MotifPressStyle(scale: 0.99, opacity: 0.9))
        .accessibilityLabel("Play \(episode.title)")
    }

    private func metadata(for episode: PodcastEpisode) -> String {
        var parts: [String] = []
        if let published = episode.publishedAt {
            parts.append(published.formatted(date: .abbreviated, time: .omitted))
        }
        if !episode.durationText.isEmpty {
            parts.append(episode.durationText)
        }
        return parts.joined(separator: " · ")
    }

    private func play(_ episode: PodcastEpisode) {
        guard let index = episodes.firstIndex(where: { $0.id == episode.id }) else { return }
        let queue = episodes.map(track(for:))
        player.play(queue[index], queue: queue)
        showNowPlaying = true
    }

    private func track(for episode: PodcastEpisode) -> Track {
        Track(
            title: episode.title,
            artist: podcast.author,
            album: podcast.title,
            artworkURL: podcast.artworkURL,
            mediaURL: episode.audioURL,
            duration: episode.duration,
            source: .local
        )
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            episodes = try await PodcastStore.shared.episodes(for: podcast)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
