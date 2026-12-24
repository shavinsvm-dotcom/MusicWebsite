import Foundation
import SwiftUI

/// Podcast search debounces like catalog search, so a fast typist does not
/// fire one directory request per keystroke.
@MainActor
final class PodcastSearchModel: ObservableObject {
    @Published private(set) var results: [Podcast] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private var searchTask: Task<Void, Never>?

    func search(_ rawQuery: String, immediate: Bool = false) {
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
            if !immediate {
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            guard !Task.isCancelled else { return }

            do {
                let found = try await PodcastStore.shared.search(query: query)
                guard !Task.isCancelled else { return }
                self?.results = found
                self?.isLoading = false
            } catch is CancellationError {
                return
            } catch let error as URLError where error.code == .cancelled {
                // A superseded request is not a service failure.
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
    @Namespace private var pageTransition

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private let topics: [(String, String)] = [
        ("News", "newspaper"),
        ("Comedy", "theatermasks"),
        ("Music", "music.note"),
        ("Technology", "cpu"),
        ("Science", "atom"),
        ("Business", "briefcase")
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    searchField

                    if trimmedQuery.isEmpty {
                        if !podcastLibrary.followed.isEmpty {
                            followingSection
                        }
                        browseSection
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
                .padding(.top, 8)
                .padding(.bottom, 60)
                .motifPageEntrance()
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
        .motifPageNamespace(pageTransition)
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(.secondary)

            TextField("Shows, hosts, topics", text: $query)
                .font(.system(size: 16))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear podcast search")
            }
        }
        .padding(.horizontal, 15)
        .frame(height: 42)
        .nativeGlass(Capsule(), interactive: true)
    }

    // MARK: - Sections

    private var followingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Following")

            CarouselScroll {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(podcastLibrary.followed) { podcast in
                        NavigationLink {
                            PodcastDetailView(
                                podcast: podcast,
                                showNowPlaying: $showNowPlaying
                            )
                        } label: {
                            PodcastCard(podcast: podcast, size: MotifShelf.threeUpWidth)
                        }
                        .buttonStyle(MotifPressStyle(scale: 0.97))
                        .carouselItemTransition()
                        .motifZoomSource("podcast:\(podcast.id)")
                    }
                }
                .padding(.horizontal, 2)
            }
        }
    }

    private var browseSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: "Browse")

            VStack(spacing: 0) {
                ForEach(topics.indices, id: \.self) { index in
                    let topic = topics[index]
                    Button {
                        searchFocused = false
                        query = topic.0
                        // Browse does not rely on the text field's change
                        // notification alone; run the topic request directly
                        // so a dismissed keyboard cannot swallow it.
                        model.search(topic.0, immediate: true)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: topic.1)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.secondary)
                                .frame(width: 30, height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                )

                            Text(topic.0)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.primary)

                            Spacer(minLength: 8)

                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if index != topics.count - 1 {
                        Divider()
                            .opacity(0.3)
                            .padding(.leading, 42)
                    }
                }
            }
        }
    }

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SectionTitle(title: "Shows")
                Spacer(minLength: 0)
                Text("\(model.results.count)")
                    .font(.footnote)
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
                        .motifZoomSource("podcast:\(podcast.id)")

                        followButton(for: podcast)
                    }

                    if podcast.id != model.results.last?.id {
                        Divider().opacity(0.3)
                    }
                }
            }
        }
    }

    private func followButton(for podcast: Podcast) -> some View {
        let following = podcastLibrary.isFollowing(podcast)
        return Button {
            withAnimation(LiltMotion.quick) {
                podcastLibrary.toggle(podcast)
            }
        } label: {
            Image(systemName: following ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(following ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .motifReplace()
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(following ? "Unfollow \(podcast.title)" : "Follow \(podcast.title)")
    }

    private var noResults: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No shows found for “\(trimmedQuery)”.")
                .font(.subheadline.weight(.semibold))
            Text("Try the host's name or a broader topic.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 2)
    }

    private var loading: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
            Text("Looking for shows…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    private func errorState(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Podcasts are unavailable.")
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Try Again") {
                model.search(query)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(.top, 2)
        }
        .padding(.top, 2)
    }
}

// MARK: - Rows

private struct PodcastRowContent: View {
    let podcast: Podcast

    var body: some View {
        HStack(spacing: 12) {
            PodcastArtwork(podcast: podcast, size: 52, cornerRadius: 8)

            VStack(alignment: .leading, spacing: 3) {
                Text(podcast.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(podcast.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

private struct PodcastCard: View {
    let podcast: Podcast
    var size: CGFloat = 104

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            PodcastArtwork(podcast: podcast, size: size, cornerRadius: 10)

            Text(podcast.title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: size, alignment: .leading)

            Text(podcast.author)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: size, alignment: .leading)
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
    @State private var landed = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                header

                if landed {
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
                }

                Spacer(minLength: 100)
            }
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(AppBackground())
        .motifZoomDestination("podcast:\(podcast.id)")
        .motifLandingReveal($landed)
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
            .frame(width: 160, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            if landed {
                Text(podcast.title)
                    .font(.system(size: 24, weight: .bold))
                    .tracking(-0.5)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)

                Text(podcast.author)
                    .font(.system(size: 13))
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
            source: .local,
            isPodcast: true,
            episodeSummary: episode.summary.isEmpty ? nil : episode.summary,
            episodePublishedAt: episode.publishedAt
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
