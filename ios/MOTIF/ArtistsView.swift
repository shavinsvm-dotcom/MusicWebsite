import SwiftUI
import UIKit

struct LibraryArtistGridCard: View {
    let artist: LibraryArtistGroup

    var body: some View {
        VStack(spacing: 7) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    // Real artist photo first, with the saved cover as fallback.
                    MotifCover(
                        title: artist.name,
                        artist: artist.name,
                        card: true,
                        artistPhoto: true,
                        suppliedArtwork: artist.artworkURL
                    )
                }
                .clipShape(Circle())
                .motifShadow(0.85)
                .motifZoomSource("artist:\(artist.name)", clip: .circle)
                .accessibilityHidden(true)

            Text(artist.name)
                .font(.system(size: 14, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .motifTextShadow()

            Text(artist.count == 1 ? "1 song" : "\(artist.count) songs")
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }
}

struct LibraryArtistDetailView: View {
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager

    let artistName: String
    @Binding var showNowPlaying: Bool
    @State private var landed = false
    @State private var photoURL: URL?

    private var tracks: [Track] {
        library.tracks.filter {
            LibraryArtistBuilder.matches($0.artist, artistName)
        }
    }

    private var fallbackArtworkURL: URL? {
        tracks.compactMap(\.artworkURL).first
    }

    private var cloudCount: Int {
        tracks.filter(\.isCloud).count
    }

    private var albums: [LibraryAlbumGroup] {
        LibraryAlbumBuilder.albums(from: tracks)
    }

    var body: some View {
        let artistTracks = tracks
        ZStack {
            DetailBackdrop(artworkURL: photoURL ?? fallbackArtworkURL)

            ScrollView {
                VStack(spacing: 0) {
                    heroPhoto

                    if landed {
                        header

                        if artistTracks.isEmpty {
                            Text("No songs by this artist.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20)
                        } else {
                            if !albums.isEmpty {
                                albumSection
                            }

                            HStack(alignment: .firstTextBaseline) {
                                SectionTitle(title: "All songs")
                                Spacer()
                                Text("\(artistTracks.count)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)

                            LazyVStack(spacing: 0) {
                                ForEach(Array(artistTracks.enumerated()), id: \.element.id) { index, track in
                                    TrackRow(track: track, queue: artistTracks, player: player, showNowPlaying: $showNowPlaying)

                                    if index < artistTracks.count - 1 {
                                        Divider().opacity(0.35)
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                        }
                    }

                    Spacer(minLength: 120)
                }
            }
            .scrollIndicators(.hidden)
            .background(Color.clear)
        }
        .motifZoomDestination("artist:\(artistName)")
        .motifLandingReveal($landed)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
        .task(id: artistName) {
            photoURL = await ArtistPhotoStore.shared.cachedPhoto(name: artistName)
            if photoURL == nil {
                photoURL = await ArtistPhotoStore.shared.photo(name: artistName)
            }
        }
    }

    /// Edge-to-edge artist photo that fades into the page. It fills the whole
    /// width, so the zoom from a round card lands on a full-frame photo
    /// instead of a small circle floating over empty background.
    private var heroPhoto: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: 380)
            .overlay {
                MotifCover(
                    title: artistName,
                    artist: artistName,
                    highResolution: true,
                    artistPhoto: true,
                    suppliedArtwork: fallbackArtworkURL
                )
            }
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black, location: 0.64),
                        .init(color: .black.opacity(0.35), location: 0.84),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(spacing: 10) {
            Text(artistName)
                .font(.system(size: 30, weight: .bold))
                .tracking(-0.8)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.primary)
                .motifTextShadow()

            Text(metadataText)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if !tracks.isEmpty {
                HStack(spacing: 10) {
                    GlassActionButton(
                        title: "Play",
                        prominent: true,
                        accessibilityLabel: "Play artist"
                    ) {
                        play(shuffled: false)
                    }

                    GlassIconButton(
                        systemImage: "shuffle",
                        label: "Shuffle artist",
                        size: 42
                    ) {
                        play(shuffled: true)
                    }
                }
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, -24)
        .padding(.bottom, 26)
    }

    private var albumSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(title: "Albums")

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
                .padding(.bottom, 4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 24)
    }

    private var metadataText: String {
        let countText = tracks.count == 1 ? "1 song" : "\(tracks.count) songs"
        let duration = Int(tracks.reduce(0) { $0 + $1.duration }.rounded())
        let minutes = max(1, duration / 60)
        var parts = [countText, "\(minutes) min"]
        if cloudCount > 0 {
            parts.append("\(cloudCount) in cloud")
        }
        return parts.joined(separator: " · ")
    }

    private func play(shuffled: Bool) {
        guard let first = tracks.first else { return }
        if player.isShuffled != shuffled {
            player.toggleShuffle()
        }
        player.play(first, queue: tracks)
    }
}

struct LibraryArtistGroup: Identifiable {
    let id: String
    let name: String
    let artworkURL: URL?
    let count: Int
}

enum LibraryArtistBuilder {
    static func artists(from tracks: [Track]) -> [LibraryArtistGroup] {
        var order: [String] = []
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        var artwork: [String: URL] = [:]

        // A collaboration is grouped under the primary artist only when that
        // primary artist already exists as a row, or when the credit uses an
        // explicit feature marker. This keeps "Tyler, The Creator" intact.
        let exactKeys = Set(tracks.map {
            artistKey($0.artist.trimmingCharacters(in: .whitespacesAndNewlines))
        })

        for track in tracks {
            let name = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  name != "Imported",
                  name.caseInsensitiveCompare("Unknown artist") != .orderedSame
            else { continue }

            let resolved = resolvedName(name, exactKeys: exactKeys)
            let key = artistKey(resolved)
            guard !key.isEmpty else { continue }

            if counts[key] == nil {
                order.append(key)
                names[key] = resolved
            } else if let existing = names[key],
                      existing.count > resolved.count,
                      resolved.count >= 2 {
                names[key] = resolved
            }
            counts[key, default: 0] += 1
            if artwork[key] == nil, let url = track.artworkURL {
                artwork[key] = url
            }
        }

        return order
            .map { key in
                LibraryArtistGroup(
                    id: key,
                    name: names[key] ?? key,
                    artworkURL: artwork[key],
                    count: counts[key] ?? 0
                )
            }
            .sorted {
                if $0.count == $1.count {
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return $0.count > $1.count
            }
    }

    /// Used by the artist detail page so featured credits still land on the
    /// grouped artist row.
    static func matches(_ credit: String, _ groupName: String) -> Bool {
        let target = artistKey(groupName)
        guard !target.isEmpty else { return false }
        if artistKey(credit) == target { return true }
        if let base = featuredBase(credit), artistKey(base) == target { return true }
        if let prefix = collaborationPrefix(credit), artistKey(prefix) == target {
            return true
        }
        return false
    }

    private static func resolvedName(
        _ full: String,
        exactKeys: Set<String>
    ) -> String {
        if let base = featuredBase(full), !base.isEmpty {
            return base
        }
        if let prefix = collaborationPrefix(full),
           exactKeys.contains(artistKey(prefix)) {
            return prefix
        }
        return full
    }

    private static func artistKey(_ value: String) -> String {
        normalized(featuredBase(value) ?? value)
    }

    private static func featuredBase(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var earliest: String.Index?
        for separator in [" feat. ", " feat ", " ft. ", " ft ", " featuring ", " with "] {
            guard let range = trimmed.range(of: separator, options: .caseInsensitive) else {
                continue
            }
            if earliest == nil || range.lowerBound < earliest! {
                earliest = range.lowerBound
            }
        }
        guard let earliest else { return nil }
        let base = String(trimmed[..<earliest])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return base.isEmpty ? nil : base
    }

    private static func collaborationPrefix(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var earliest: String.Index?
        for separator in [" & ", ", "] {
            guard let range = trimmed.range(of: separator, options: .caseInsensitive) else {
                continue
            }
            if earliest == nil || range.lowerBound < earliest! {
                earliest = range.lowerBound
            }
        }
        guard let earliest else { return nil }
        let base = String(trimmed[..<earliest])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return base.count >= 2 ? base : nil
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: .current
            )
            .replacingOccurrences(of: "&", with: "and")
            .replacingOccurrences(
                of: #"[^a-z0-9]+"#,
                with: "",
                options: .regularExpression
            )
    }
}

struct LibraryAlbumGroup: Identifiable {
    let id: String
    let title: String
    let artist: String
    let year: Int?
    let artworkURL: URL?
    let tracks: [Track]
}

enum LibraryAlbumBuilder {
    private struct Bucket {
        var title: String
        var artists: [String: Int] = [:]
        var year: Int?
        var artworkURL: URL?
        var tracks: [Track] = []
    }

    static func albums(from tracks: [Track]) -> [LibraryAlbumGroup] {
        var buckets: [String: Bucket] = [:]
        var order: [String] = []

        for track in tracks {
            let title = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = albumKey(title: title, artist: artist)

            var bucket = buckets[key] ?? Bucket(title: title)
            if buckets[key] == nil { order.append(key) }
            bucket.tracks.append(track)
            if !artist.isEmpty {
                bucket.artists[artist, default: 0] += 1
            }
            if bucket.year == nil, let year = track.releaseYear {
                bucket.year = year
            }
            if bucket.artworkURL == nil, let url = track.artworkURL {
                bucket.artworkURL = url
            }
            buckets[key] = bucket
        }

        return order.compactMap { key in
            guard let bucket = buckets[key] else { return nil }
            return LibraryAlbumGroup(
                id: key,
                title: bucket.title,
                artist: bucket.artists.max { $0.value < $1.value }?.key ?? "",
                year: bucket.year,
                artworkURL: bucket.artworkURL,
                tracks: bucket.tracks
            )
        }
        .sorted {
            if $0.year != $1.year {
                return ($0.year ?? 0) > ($1.year ?? 0)
            }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    /// One saved release should stay one album even when individual tracks
    /// credit featured artists. Key on the normalized album title and the
    /// primary artist, not each row's full artist string.
    private static func albumKey(title: String, artist: String) -> String {
        let titleKey = normalized(title)
        let artistKey = normalized(primaryArtist(artist))
        return "\(titleKey)|\(artistKey)"
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: .current
            )
            .replacingOccurrences(of: "&", with: "and")
            .replacingOccurrences(
                of: #"[^a-z0-9]+"#,
                with: "",
                options: .regularExpression
            )
    }

    private static func primaryArtist(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var result = trimmed
        for separator in [" feat. ", " feat ", " ft. ", " ft ", " featuring ", " with ", " & ", ","] {
            guard let range = result.range(of: separator, options: .caseInsensitive) else {
                continue
            }
            let candidate = String(result[..<range.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                result = candidate
            }
            break
        }
        return result
    }
}

struct LibraryAlbumCard: View {
    let album: LibraryAlbumGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(url: album.artworkURL, seed: album.title + album.artist, card: true)
                .frame(width: MotifShelf.threeUpWidth, height: MotifShelf.threeUpWidth)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .motifShadow(0.85)
                .motifZoomSource("album:\(album.id)", clip: .rounded(12))

            Text(album.title)
                .font(.system(size: 14, weight: .semibold))
                .tracking(-0.1)
                .lineLimit(1)
                .truncationMode(.tail)
                .motifTextShadow()

            Text(albumSubtitle)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: MotifShelf.threeUpWidth, alignment: .leading)
        .contentShape(Rectangle())
        .task(id: album.artworkURL) {
            guard let url = album.artworkURL, !DemoMode.isEnabled else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            _ = await PlaybackBackdropCache.shared.prepareGradient(for: url)
        }
    }

    private var albumSubtitle: String {
        let count = album.tracks.count
        let trackText = count == 1 ? "1 song" : "\(count) songs"
        if let year = album.year {
            return "\(year) · \(trackText)"
        }
        return trackText
    }
}

struct LibraryAlbumGridCard: View {
    let album: LibraryAlbumGroup

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    ArtworkView(url: album.artworkURL, seed: album.title + album.artist, card: true)
                }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .motifShadow(0.85)
                .motifZoomSource("album:\(album.id)", clip: .rounded(12))

            Text(album.title)
                .font(.system(size: 14, weight: .semibold))
                .tracking(-0.1)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .motifTextShadow()

            Text(album.artist)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .contentShape(Rectangle())
        .task(id: album.artworkURL) {
            guard let url = album.artworkURL, !DemoMode.isEnabled else { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            _ = await PlaybackBackdropCache.shared.prepareGradient(for: url)
        }
    }
}

struct LibraryAlbumDetailView: View {
    @EnvironmentObject private var player: PlayerManager
    let album: LibraryAlbumGroup
    @Binding var showNowPlaying: Bool
    @State private var landed = false

    private var tracks: [Track] { album.tracks }

    var body: some View {
        ZStack {
            DetailBackdrop(artworkURL: album.artworkURL)

            ScrollView {
                VStack(spacing: 0) {
                    header

                    if landed {
                        LazyVStack(spacing: 0) {
                            ForEach(tracks) { track in
                                TrackRow(track: track, queue: tracks, player: player, showNowPlaying: $showNowPlaying)

                                if track.id != tracks.last?.id {
                                    Divider().opacity(0.35)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }

                    Spacer(minLength: 120)
                }
            }
            .scrollIndicators(.hidden)
            .background(Color.clear)
        }
        .motifZoomDestination("album:\(album.id)")
        .motifLandingReveal($landed)
        .navigationTitle(album.title)
        .navigationBarTitleDisplayMode(.large)
        .nativeScrollHeader()
        .toolbar(.visible, for: .navigationBar)
    }

    private var header: some View {
        VStack(spacing: 16) {
            ArtworkView(
                url: album.artworkURL,
                seed: album.title + album.artist
            )
                .frame(width: 236, height: 236)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.24), radius: 14, y: 8)

            if landed {
                Text(albumSubtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)

                if !tracks.isEmpty {
                    GlassActionButton(
                        title: "Play",
                        prominent: true,
                        accessibilityLabel: "Play album"
                    ) {
                        play(shuffled: false)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 28)
    }

    private var albumSubtitle: String {
        let count = tracks.count
        let countText = count == 1 ? "1 song" : "\(count) songs"
        var parts = [album.artist, countText]
        if let year = album.year { parts.insert(String(year), at: 1) }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func play(shuffled: Bool) {
        guard let first = tracks.first else { return }
        if player.isShuffled != shuffled {
            player.toggleShuffle()
        }
        player.play(first, queue: tracks)
    }
}
