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

struct PodcastContinueItem: Identifiable {
    let podcast: Podcast
    let episode: PodcastEpisode
    let track: Track
    let queue: [Track]
    let fraction: Double
    let remaining: String
    let lastListenedAt: Date?

    var id: String {
        track.podcastEpisodeID
            ?? "\(podcast.feedURL.absoluteString)#\(episode.id)"
    }
}

/// Builds Continue Listening from shows with in-progress entries. A persisted
/// key is shown only when its episode still exists in the loaded feed, so
/// stale keys disappear quietly.
@MainActor
final class PodcastContinueListeningModel: ObservableObject {
    @Published private(set) var items: [PodcastContinueItem] = []

    private var shows: [Podcast] = []
    private var episodesByFeed: [String: [PodcastEpisode]] = [:]
    private var failedFeeds: Set<String> = []
    private var checkedUnmatchedKeys: Set<String> = []
    private var loadTask: Task<Void, Never>?
    private var isLoading = false
    private var pendingRefresh = false
    private var generation = 0

    func load(
        shows followed: [Podcast],
        progress: PodcastProgressStore,
        force: Bool = false,
        bypassCache: Bool = false
    ) async {
        generation += 1
        let loadGeneration = generation
        isLoading = true
        defer {
            if loadGeneration == generation {
                isLoading = false
                if pendingRefresh {
                    pendingRefresh = false
                    Task {
                        await load(
                            shows: followed,
                            progress: progress,
                            force: true
                        )
                    }
                }
            }
        }

        let relevantFollowed = followed.filter {
            progress.hasInProgress(feedURL: $0.feedURL)
        }
        let candidates = Self.merged(
            followed: relevantFollowed,
            recent: progress.continueListeningShows()
        )

        if candidates != shows {
            shows = candidates
            episodesByFeed = [:]
            failedFeeds = []
            checkedUnmatchedKeys = []
            items = []
        }

        guard !shows.isEmpty else {
            items = []
            return
        }

        if !force, !episodesByFeed.isEmpty, failedFeeds.isEmpty {
            rebuild(progress: progress)
            return
        }

        let feeds = shows.map { $0.feedURL.absoluteString }
        let results = await withTaskGroup(
            of: (String, [PodcastEpisode]?).self
        ) { group in
            for show in shows {
                group.addTask {
                    let episodes = try? await PodcastStore.shared.episodes(
                        for: show,
                        bypassCache: bypassCache
                    )
                    return (show.feedURL.absoluteString, episodes)
                }
            }

            var found: [String: [PodcastEpisode]] = [:]
            for await (feed, episodes) in group {
                if let episodes {
                    found[feed] = episodes
                }
            }
            return found
        }

        guard loadGeneration == generation, !Task.isCancelled else { return }
        episodesByFeed = results
        failedFeeds = Set(feeds).subtracting(results.keys)
        rebuild(progress: progress)
        checkedUnmatchedKeys.formUnion(unmatchedInProgressKeys(progress: progress))
    }

    /// Reacts to progress saves without refetching on every tick. A new entry
    /// whose episode is missing from the loaded snapshot triggers one refresh.
    func refresh(
        shows followed: [Podcast],
        progress: PodcastProgressStore,
        retryFailures: Bool = false,
        revalidate: Bool = false
    ) {
        let relevantFollowed = followed.filter {
            progress.hasInProgress(feedURL: $0.feedURL)
        }
        let candidates = Self.merged(
            followed: relevantFollowed,
            recent: progress.continueListeningShows()
        )
        let candidateFeeds = Set(candidates.map { $0.feedURL.absoluteString })
        let currentFeeds = Set(shows.map { $0.feedURL.absoluteString })
        let newUnmatched = unmatchedInProgressKeys(progress: progress)
            .subtracting(checkedUnmatchedKeys)
        let needsRefresh = revalidate
            || candidateFeeds != currentFeeds
            || !newUnmatched.isEmpty
            || (retryFailures && !failedFeeds.isEmpty)

        guard !isLoading else {
            // Keep one coalesced follow-up for changes that arrive while a
            // slow feed request is in flight; do not cancel that request.
            if needsRefresh {
                pendingRefresh = true
            }
            rebuild(progress: progress)
            return
        }

        pendingRefresh = false
        if needsRefresh {
            loadTask?.cancel()
            loadTask = Task {
                await load(
                    shows: followed,
                    progress: progress,
                    force: true,
                    bypassCache: revalidate
                )
            }
        } else {
            rebuild(progress: progress)
        }
    }

    func rebuild(progress: PodcastProgressStore) {
        guard !shows.isEmpty else {
            items = []
            return
        }

        var next: [PodcastContinueItem] = []
        for show in shows {
            guard let episodes = episodesByFeed[show.feedURL.absoluteString] else {
                continue
            }
            let queue = episodes.map { show.episodeTrack($0) }
            for index in episodes.indices {
                let track = queue[index]
                guard progress.resumePosition(for: track) != nil,
                      let fraction = progress.fraction(for: track),
                      let remaining = progress.remainingText(for: track)
                else { continue }

                next.append(
                    PodcastContinueItem(
                        podcast: show,
                        episode: episodes[index],
                        track: track,
                        queue: queue,
                        fraction: fraction,
                        remaining: remaining,
                        lastListenedAt: progress.lastListenedAt(for: track)
                    )
                )
            }
        }

        items = next.sorted {
            ($0.lastListenedAt ?? .distantPast) > ($1.lastListenedAt ?? .distantPast)
        }
    }

    private func unmatchedInProgressKeys(
        progress: PodcastProgressStore
    ) -> Set<String> {
        var loaded = Set<String>()
        for show in shows {
            guard let episodes = episodesByFeed[show.feedURL.absoluteString] else {
                continue
            }
            for episode in episodes {
                loaded.insert(
                    PodcastProgressStore.episodeKey(
                        feedURL: show.feedURL,
                        episodeID: episode.id
                    )
                )
            }
        }

        return progress.inProgressEpisodeKeys().subtracting(loaded)
    }

    private static func merged(
        followed: [Podcast],
        recent: [Podcast]
    ) -> [Podcast] {
        var seen = Set<String>()
        var result: [Podcast] = []
        for show in followed + recent {
            let key = show.feedURL.absoluteString
            if seen.insert(key).inserted {
                result.append(show)
            }
        }
        return result
    }
}

/// A quiet podcast section: find a show, follow it if you like it, play an
/// episode through the same player as the rest of the library.
struct PodcastsView: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var podcastProgress: PodcastProgressStore
    @Environment(\.dismiss) private var dismiss

    @Binding var showNowPlaying: Bool
    var showsDoneButton = true

    @ObservedObject private var podcastLibrary = PodcastLibrary.shared
    @StateObject private var model = PodcastSearchModel()
    @StateObject private var listening = PodcastContinueListeningModel()
    @FocusState private var searchFocused: Bool
    @State private var query = ""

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
                        if !listening.items.isEmpty {
                            continueListeningSection
                        }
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
            .onAppear {
                listening.refresh(
                    shows: podcastLibrary.followed,
                    progress: podcastProgress,
                    retryFailures: true,
                    revalidate: true
                )
            }
            .onChange(of: podcastLibrary.followed) { _ in
                Task {
                    await listening.load(
                        shows: podcastLibrary.followed,
                        progress: podcastProgress
                    )
                }
            }
            .onReceive(podcastProgress.$entries) { _ in
                listening.refresh(
                    shows: podcastLibrary.followed,
                    progress: podcastProgress
                )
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

    private var continueListeningSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Continue Listening")

            VStack(spacing: 0) {
                ForEach(listening.items) { item in
                    Button {
                        playContinueListening(item)
                    } label: {
                        continueListeningRow(item)
                    }
                    .buttonStyle(MotifPressStyle(scale: 0.99, opacity: 0.9))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(
                        "Resume \(item.episode.title) from \(item.podcast.title)"
                    )
                    .accessibilityValue(item.remaining)

                    if item.id != listening.items.last?.id {
                        Divider().opacity(0.3)
                    }
                }
            }
        }
    }

    private func playContinueListening(_ item: PodcastContinueItem) {
        // Always go through play so a restored/edited up-next list is replaced
        // by this show's queue, even when the episode is already current.
        player.play(item.track, queue: item.queue)
        showNowPlaying = true
    }

    private func continueListeningRow(_ item: PodcastContinueItem) -> some View {
        HStack(alignment: .center, spacing: 12) {
            PodcastArtwork(podcast: item.podcast, size: 56, cornerRadius: 9)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.podcast.title)
                    .font(.system(size: 9, weight: .semibold))
                    .textCase(.uppercase)
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(item.episode.title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                PodcastProgressBar(fraction: item.fraction)

                Text(item.remaining)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Image(systemName: "play.fill")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(0.06)))
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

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
            podcastLibrary.toggle(podcast)
        } label: {
            Image(systemName: following ? "checkmark.circle.fill" : "plus.circle")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(following ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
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

private struct PodcastProgressBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.primary.opacity(0.62))
                    .frame(width: max(geometry.size.width * CGFloat(fraction), 2))
            }
        }
        .frame(height: 2)
        .animation(.linear(duration: 0.35), value: fraction)
    }
}

// MARK: - Detail

struct PodcastDetailView: View {
    let podcast: Podcast
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var podcastProgress: PodcastProgressStore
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
            .frame(width: 160, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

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
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

    private func episodeRow(_ episode: PodcastEpisode) -> some View {
        let episodeTrack = track(for: episode)
        let isPlayed = podcastProgress.isPlayed(episodeTrack)
        let fraction = podcastProgress.fraction(for: episodeTrack)
        let remaining = podcastProgress.remainingText(for: episodeTrack)

        return Button {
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

                    if let fraction {
                        VStack(alignment: .leading, spacing: 4) {
                            PodcastProgressBar(fraction: fraction)

                            if let remaining {
                                Text(remaining)
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.top, 1)
                    } else if isPlayed {
                        Label("Played", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.top, 1)
                    }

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
        .accessibilityLabel(
            isPlayed
                ? "Play \(episode.title) again"
                : (fraction == nil ? "Play \(episode.title)" : "Resume \(episode.title)")
        )
        .accessibilityValue(
            isPlayed ? "Played" : (remaining.map { "\($0) remaining" } ?? "")
        )
        .contextMenu {
            Button {
                if let episodeID = episodeTrack.podcastEpisodeID,
                   player.current?.podcastEpisodeID == episodeID {
                    player.pause()
                }
                podcastProgress.setPlayed(episodeTrack, played: !isPlayed)
                MotifHaptics.play(isPlayed ? .selection : .success)
            } label: {
                Label(
                    isPlayed ? "Mark as Unplayed" : "Mark as Played",
                    systemImage: isPlayed ? "arrow.uturn.backward.circle" : "checkmark.circle"
                )
            }

            if isPlayed || fraction != nil {
                Button {
                    if let episodeID = episodeTrack.podcastEpisodeID,
                       player.current?.podcastEpisodeID == episodeID {
                        player.seek(to: 0)
                    }
                    podcastProgress.clear(episodeTrack)
                    MotifHaptics.play(.light)
                } label: {
                    Label("Start Over", systemImage: "arrow.counterclockwise")
                }
            }
        }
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
        podcast.episodeTrack(episode)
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
