import AVFoundation
import Combine
import Foundation
import UIKit
import UniformTypeIdentifiers
import WidgetKit

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var tracks: [Track] = [] {
        didSet {
            tracksRevision &+= 1
            downloadedFileCache.removeAll(keepingCapacity: true)
            invalidateDerivedCaches()
        }
    }
    @Published private(set) var favoriteIDs: Set<UUID> = [] {
        didSet { favoritesCache = nil }
    }
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var recentTrackIDs: [UUID] = []
    @Published private(set) var playCounts: [UUID: Int] = [:] {
        didSet { sortedTracksCache.removeAll(keepingCapacity: true) }
    }
    @Published private(set) var downloadingIDs: Set<UUID> = []
    @Published private(set) var downloadJobs: [DownloadJob] = []
    @Published private(set) var enrichingIDs: Set<UUID> = []
    @Published private(set) var reloadingCoverIDs: Set<UUID> = []
    @Published private(set) var enrichmentMessage: String?
    @Published var errorMessage: String?
    /// True once the saved library has been read and applied. Views show a
    /// loading surface until then, and repairs wait for it.
    @Published private(set) var hasLoaded = false

    private let fileManager: FileManager
    private let documentsURL: URL
    private let importsURL: URL
    private let downloadsURL: URL
    private let artworkDirectory: URL
    private let libraryURL: URL
    private var loadTask: Task<Void, Never>?
    /// Rows added while the saved library is still being read. They join the
    /// snapshot when it is applied instead of being overwritten by it.
    private var pendingAdds: [[Track]] = []
    private var downloadTasks: [UUID: Task<Void, Never>] = [:]
    private var activeDownloadCount = 0
    private var isPumpingDownloads = false
    private var trackIndex: [UUID: Track] = [:]
    /// Rows ask whether their local file exists every time they redraw, and a
    /// list redraws its rows constantly. A stat per path is cached for a few
    /// seconds so scrolling never hits the disk, while a file the system
    /// removes still reads as gone soon after.
    private struct FilePresence {
        let exists: Bool
        let checkedAt: Date
    }
    private var downloadedFileCache: [String: FilePresence] = [:]
    /// Rows added during this session, so repair batches can put them first.
    private var recentlyAddedIDs: Set<UUID> = []
    private var trackByRemoteID: [String: Track] = [:]
    private var trackByProviderID: [String: Track] = [:]
    let mediaCache = MediaCache.shared
    private var cacheObserver: AnyCancellable? = nil
    private var playlistTrackCache: [UUID: [Track]] = [:]
    /// False from the moment a mutation schedules a save until the deferred
    /// writer rebuilds the indexes off the main thread. Playlist resolution
    /// reads the live array while false so a just-added song never vanishes.
    private var indexesAreCurrent = true
    private var pendingSave: LibrarySnapshot?
    private var saveTask: Task<Void, Never>?
    private var widgetArtworkTask: Task<Void, Never>?
    private var repairingAlbums = false

    /// Keeps consecutive generated covers from ever picking the same colour
    /// and pattern pair, even if the view's own counter starts over.
    private var coverGenerationCount = 0

    // Derived collections are read from SwiftUI bodies that run far more often
    // than the library changes. Each one is built once per library revision
    // instead of once per row, per scroll frame or per player state change.
    /// Bumped on every track-list change so a background merge can tell
    /// whether the library moved underneath it.
    private var tracksRevision = 0
    private var favoritesCache: [Track]?
    private var sortedTracksCache: [SongSort: [Track]] = [:]
    private var homeSnapshotCache: HomeSnapshot?
    private var albumGroupsCache: [LibraryAlbumGroup]?
    private var artistGroupsCache: [LibraryArtistGroup]?

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.importsURL = documentsURL.appendingPathComponent("Imported", isDirectory: true)
        self.downloadsURL = documentsURL.appendingPathComponent("Offline", isDirectory: true)
        self.artworkDirectory = documentsURL.appendingPathComponent("Artwork", isDirectory: true)
        self.libraryURL = documentsURL.appendingPathComponent("library.json")
        try? fileManager.createDirectory(at: importsURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: downloadsURL, withIntermediateDirectories: true)
        try? fileManager.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
        // The read starts on its own so the first frame never waits for the
        // saved library. Views read `hasLoaded` to show a loading surface.
        loadTask = Task { [weak self] in
            await self?.load()
        }
        cacheObserver = mediaCache.objectWillChange.sink { [weak self] _ in
            self?.downloadedFileCache.removeAll(keepingCapacity: true)
            self?.objectWillChange.send()
        }
    }

#if DEBUG
    /// Word-timed lyrics for the first demo track. Every line is word-timed,
    /// and the opening line spans twenty-four seconds, with a fifteen-second
    /// last word, so a screenshot capture in the first half of the song lands
    /// inside a long word that is filling and glowing with the header still on
    /// screen.
    private static let demoWordSyncedLyrics = """
    version: "1.0"
    lines:
      - text: "Neon on the windshield"
        start_ms: 0
        end_ms: 24000
        words:
          - text: "Neon "
            start_ms: 0
            end_ms: 3500
          - text: "on "
            start_ms: 3500
            end_ms: 6500
          - text: "the "
            start_ms: 6500
            end_ms: 9000
          - text: "windshield"
            start_ms: 9000
            end_ms: 24000
      - text: "City breathing slow"
        start_ms: 24000
        end_ms: 33000
        words:
          - text: "City "
            start_ms: 24000
            end_ms: 27200
          - text: "breathing "
            start_ms: 27200
            end_ms: 30500
          - text: "slow"
            start_ms: 30500
            end_ms: 33000
      - text: "We are just the headlights"
        start_ms: 33000
        end_ms: 41000
        words:
          - text: "We "
            start_ms: 33000
            end_ms: 34000
          - text: "are "
            start_ms: 34000
            end_ms: 35400
          - text: "just "
            start_ms: 35400
            end_ms: 37000
          - text: "the "
            start_ms: 37000
            end_ms: 38200
          - text: "headlights"
            start_ms: 38200
            end_ms: 41000
      - text: "Learning where to go"
        start_ms: 41000
        end_ms: 48000
        words:
          - text: "Learning "
            start_ms: 41000
            end_ms: 43400
          - text: "where "
            start_ms: 43400
            end_ms: 45300
          - text: "to "
            start_ms: 45300
            end_ms: 46600
          - text: "go"
            start_ms: 46600
            end_ms: 48000
      - text: "Every empty highway"
        start_ms: 48000
        end_ms: 55000
        words:
          - text: "Every "
            start_ms: 48000
            end_ms: 50000
          - text: "empty "
            start_ms: 50000
            end_ms: 52200
          - text: "highway"
            start_ms: 52200
            end_ms: 55000
      - text: "Turns into a song"
        start_ms: 55000
        end_ms: 60000
        words:
          - text: "Turns "
            start_ms: 55000
            end_ms: 56400
          - text: "into "
            start_ms: 56400
            end_ms: 57800
          - text: "a "
            start_ms: 57800
            end_ms: 58500
          - text: "song"
            start_ms: 58500
            end_ms: 60000
    """

    /// One local, silent, lyric-bearing track so simulator screenshots have
    /// deterministic content without network access or imports.
    private func seedDemoLibraryIfNeeded() {
        let seeds: [(title: String, artist: String, album: String)] = [
            ("Midnight Drive", "Lilt", "After Hours"),
            ("Glass Horizon", "Nova Vale", "Soft Focus"),
            ("Paper Lanterns", "The Quiet Hours", "Night Swimming"),
            ("Slow Motion", "Ember & Ash", "Static Bloom"),
            ("Golden Hour", "Lilt", "After Hours")
        ]
        let url = documentsURL.appendingPathComponent("demo-tone.wav")
        guard !tracks.contains(where: { $0.title == seeds[0].title }) else { return }

        if !fileManager.fileExists(atPath: url.path) {
            Self.writeSilentWAV(to: url, seconds: 60)
        }

        for (index, seed) in seeds.enumerated().reversed() {
            let track = Track(
                title: seed.title,
                artist: seed.artist,
                album: seed.album,
                mediaURL: url,
                duration: 60,
                source: .local,
                lyrics: index == 0 ? """
                [00:00.00]Neon on the windshield
                [00:24.00]City breathing slow
                [00:33.00]We are just the headlights
                [00:41.00]Learning where to go
                [00:48.00]Every empty highway
                [00:55.00]Turns into a song
                """ : "",
                lyricsFile: index == 0 ? Self.demoWordSyncedLyrics : nil,
                lyricsSource: index == 0 ? .manual : nil
            )
            tracks.insert(track, at: 0)
        }
        save()
    }

    /// A plain PCM WAV is written directly, avoiding an encoder on launch.
    private static func writeSilentWAV(to url: URL, seconds: Int) {
        let sampleRate = 8_000
        let channels = 1
        let bitsPerSample = 16
        let bytesPerFrame = channels * bitsPerSample / 8
        let dataBytes = sampleRate * seconds * bytesPerFrame

        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + dataBytes))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(channels))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * bytesPerFrame))
        append(UInt16(bytesPerFrame))
        append(UInt16(bitsPerSample))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(dataBytes))
        data.append(Data(count: dataBytes))
        try? data.write(to: url)
    }
#endif

    var favorites: [Track] {
        if let favoritesCache { return favoritesCache }
        let resolved = tracks.filter { favoriteIDs.contains($0.id) }
        favoritesCache = resolved
        return resolved
    }

    func sortedTracks(by sort: SongSort) -> [Track] {
        if let cached = sortedTracksCache[sort] { return cached }

        let sorted: [Track]
        switch sort {
        case .recentlyAdded:
            sorted = tracks.sorted { $0.addedAt > $1.addedAt }
        case .title:
            sorted = tracks.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .artist:
            sorted = tracks.sorted {
                let artist = $0.artist.localizedCaseInsensitiveCompare($1.artist)
                if artist == .orderedSame {
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
                return artist == .orderedAscending
            }
        case .album:
            sorted = tracks.sorted {
                let album = $0.album.localizedCaseInsensitiveCompare($1.album)
                if album == .orderedSame {
                    return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
                }
                return album == .orderedAscending
            }
        case .mostPlayed:
            sorted = tracks.sorted {
                let left = playCounts[$0.id] ?? 0
                let right = playCounts[$1.id] ?? 0
                if left != right { return left > right }
                return $0.addedAt > $1.addedAt
            }
        }

        sortedTracksCache[sort] = sorted
        return sorted
    }

    var homeSnapshot: HomeSnapshot {
        if let homeSnapshotCache { return homeSnapshotCache }
        let snapshot = HomeSnapshot(library: self)
        homeSnapshotCache = snapshot
        return snapshot
    }

    var albumGroups: [LibraryAlbumGroup] {
        if let albumGroupsCache { return albumGroupsCache }
        let groups = LibraryAlbumBuilder.albums(from: tracks)
        albumGroupsCache = groups
        return groups
    }

    var artistGroups: [LibraryArtistGroup] {
        if let artistGroupsCache { return artistGroupsCache }
        let groups = LibraryArtistBuilder.artists(from: tracks)
        artistGroupsCache = groups
        return groups
    }

    /// Resolves a player copy of a track to the library's canonical row using
    /// the existing indexes, instead of scanning every song on each pass.
    func resolve(_ track: Track) -> Track {
        canonicalTrack(for: track) ?? track
    }

    private func invalidateDerivedCaches() {
        favoritesCache = nil
        sortedTracksCache.removeAll(keepingCapacity: true)
        homeSnapshotCache = nil
        albumGroupsCache = nil
        artistGroupsCache = nil
    }

    var recentTracks: [Track] {
        recentTrackIDs.compactMap { trackIndex[$0] }
    }

    var mostPlayed: [Track] {
        tracks
            .filter { (playCounts[$0.id] ?? 0) > 0 }
            .sorted { lhs, rhs in
                let left = playCounts[lhs.id] ?? 0
                let right = playCounts[rhs.id] ?? 0
                if left != right { return left > right }
                return lhs.addedAt > rhs.addedAt
            }
    }

    func recordPlay(_ track: Track) {
        guard let existing = canonicalTrack(for: track) else { return }
        playCounts[existing.id, default: 0] += 1
        recentTrackIDs.removeAll { $0 == existing.id }
        recentTrackIDs.insert(existing.id, at: 0)
        if recentTrackIDs.count > 20 {
            recentTrackIDs = Array(recentTrackIDs.prefix(20))
        }
        save()
    }

    var artists: [String] {
        Array(Set(tracks.map(\.artist).filter { !$0.isEmpty })).sorted()
    }

    func isFavorite(_ track: Track) -> Bool {
        if favoriteIDs.contains(track.id) { return true }
        guard track.remoteID != nil,
              let existing = canonicalTrack(for: track)
        else { return false }
        return favoriteIDs.contains(existing.id)
    }

    func contains(_ track: Track) -> Bool {
        canonicalTrack(for: track) != nil
    }

    func tracks(in playlist: Playlist) -> [Track] {
        if let cached = playlistTrackCache[playlist.id] {
            return cached
        }

        let resolved: [Track]
        if indexesAreCurrent {
            resolved = playlist.trackIDs.compactMap { trackIndex[$0] }
        } else {
            // The deferred writer has not rebuilt the indexes yet; resolve
            // against the live array so new rows are not silently dropped and
            // removed rows do not linger.
            var byID: [UUID: Track] = [:]
            byID.reserveCapacity(tracks.count)
            for track in tracks {
                byID[track.id] = track
            }
            resolved = playlist.trackIDs.compactMap { byID[$0] }
        }

        playlistTrackCache[playlist.id] = resolved
        return resolved
    }

    func isDownloaded(_ track: Track) -> Bool {
        if track.isProvider {
            return mediaCache.isDownloaded(track)
        }
        guard track.mediaURL.isFileURL else { return false }
        let path = track.mediaURL.path
        let now = Date()
        if let known = downloadedFileCache[path],
           now.timeIntervalSince(known.checkedAt) < 5 {
            return known.exists
        }
        let exists = fileManager.fileExists(atPath: path)
        downloadedFileCache[path] = FilePresence(exists: exists, checkedAt: now)
        return exists
    }

    func cachedByteSize(for track: Track) -> Int64? {
        mediaCache.cachedByteSize(for: track)
    }

    func cachedCodec(for track: Track) -> String? {
        mediaCache.cachedCodec(for: track)
    }

    func cachedIsHLS(for track: Track) -> Bool {
        mediaCache.cachedIsHLS(for: track)
    }

    func isDownloading(_ track: Track) -> Bool {
        guard let existing = canonicalTrack(for: track) else { return false }
        return downloadingIDs.contains(existing.id)
    }

    func isEnriching(_ track: Track) -> Bool {
        guard let existing = canonicalTrack(for: track) else { return false }
        return enrichingIDs.contains(existing.id)
    }

    func refreshLocalMetadata() async {
        await runRepairPass(
            named: "metadata",
            cursorKey: "motif.repair.metadataCursor",
            limit: 40,
            settleNanoseconds: 0,
            pending: {
                self.tracks.filter {
                    $0.source == .local && ($0.metadataSource == "filename" || $0.artworkURL == nil)
                }
            },
            edit: { track in
                await self.metadataEdit(for: track)
            }
        )

        // Existing local imports should get the same cover treatment as new
        // ones. Covers are cosmetic, so fill a bounded number after launch
        // instead of starting a lookup for every import at once.
        let pendingCovers = tracks.filter {
            $0.source == .local && $0.artworkURL == nil && !enrichingIDs.contains($0.id)
        }
        let missingArtwork = nextRepairBatch(
            pendingCovers,
            limit: 25,
            cursorKey: "motif.repair.localCoverCursor",
            id: \.id
        )
        guard !missingArtwork.isEmpty else { return }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            let timing = LaunchTrace.begin("repair.localCovers")
            for track in missingArtwork {
                if Task.isCancelled { break }
                _ = await enrich(track)
            }
            LaunchTrace.end("repair.localCovers", since: timing)
        }
    }

    /// Reads the tags of one local file and returns only the fields that
    /// changed, so the shared repair pass can merge them safely.
    private func metadataEdit(for track: Track) async -> TrackEdit? {
        let asset = AVURLAsset(url: track.mediaURL)
        let items = (try? await asset.load(.commonMetadata)) ?? []
        let allItems = (try? await asset.load(.metadata)) ?? items
        var updated = track
        var sawTag = false

        if let title = await metadataString(in: items, key: .commonKeyTitle) {
            updated.title = title
            sawTag = true
        }
        if let artist = await metadataString(in: items, key: .commonKeyArtist) {
            updated.artist = artist
            sawTag = true
        }
        if let album = await metadataString(in: items, key: .commonKeyAlbumName) {
            updated.album = album
            sawTag = true
        }
        if sawTag, updated.metadataSource != "ai" {
            updated.metadataSource = "tags"
        }
        if updated.artist == "Imported", updated.title.contains(" - ") {
            let fallback = fallbackMetadata(from: updated.title)
            updated.title = fallback.title
            if let artist = fallback.artist { updated.artist = artist }
        }
        if updated.artworkURL == nil, let artwork = await artworkURL(in: items) {
            updated.artworkURL = artwork
        }
        if updated.lyrics == nil, let lyrics = await lyrics(in: allItems) {
            updated.lyrics = lyrics
            updated.lyricsSource = .embedded
        }

        guard updated != track else { return nil }
        return TrackEdit(
            title: updated.title != track.title ? updated.title : nil,
            artist: updated.artist != track.artist ? updated.artist : nil,
            album: updated.album != track.album ? updated.album : nil,
            artworkURL: updated.artworkURL != track.artworkURL ? updated.artworkURL : nil,
            lyrics: updated.lyrics != track.lyrics ? updated.lyrics : nil,
            lyricsSource: updated.lyricsSource != track.lyricsSource ? updated.lyricsSource : nil,
            metadataSource: updated.metadataSource != track.metadataSource ? updated.metadataSource : nil
        )
    }


    func download(_ track: Track) async {
        enqueueDownload(track)
    }

    func enqueueDownload(_ track: Track) {
        guard let existing = canonicalTrack(for: track),
              existing.isDownloadable,
              !isDownloaded(existing),
              !downloadJobs.contains(where: {
                  $0.trackID == existing.id
                      && ($0.state == .queued || $0.state == .downloading)
              })
        else { return }

        if let index = downloadJobs.firstIndex(where: {
            $0.trackID == existing.id && ($0.state == .failed || $0.state == .cancelled)
        }) {
            downloadJobs.remove(at: index)
        }

        let job = DownloadJob(
            id: UUID(),
            trackID: existing.id,
            title: existing.title,
            artist: existing.artist,
            state: .queued,
            detail: nil,
            createdAt: Date()
        )
        downloadJobs.insert(job, at: 0)
        pumpDownloads()
    }

    func downloadAll(_ candidates: [Track]) async {
        for track in candidates where track.isDownloadable {
            enqueueDownload(track)
        }
    }

    func cancelDownload(_ jobID: UUID) {
        guard let index = downloadJobs.firstIndex(where: { $0.id == jobID }) else { return }
        if downloadJobs[index].state == .downloading {
            downloadTasks[jobID]?.cancel()
            downloadJobs[index].detail = "Stopping…"
        }
        downloadJobs[index].state = .cancelled
    }

    func retryDownload(_ job: DownloadJob) {
        guard tracks.contains(where: { $0.id == job.trackID }) else {
            removeDownloadJob(job.id)
            return
        }
        if let index = downloadJobs.firstIndex(where: { $0.id == job.id }) {
            downloadJobs[index].state = .queued
            downloadJobs[index].detail = nil
        }
        pumpDownloads()
    }

    func removeDownloadJob(_ jobID: UUID) {
        if downloadJobs.first(where: { $0.id == jobID })?.state == .downloading {
            downloadTasks[jobID]?.cancel()
        }
        downloadJobs.removeAll { $0.id == jobID }
    }

    func clearFinishedDownloads() {
        downloadJobs.removeAll {
            $0.state == .completed || $0.state == .cancelled
        }
    }

    private func pumpDownloads() {
        guard !isPumpingDownloads else { return }
        isPumpingDownloads = true

        while activeDownloadCount < 2,
              let index = downloadJobs.firstIndex(where: { $0.state == .queued }) {
            let job = downloadJobs[index]
            guard let track = tracks.first(where: { $0.id == job.trackID }) else {
                downloadJobs[index].state = .failed
                downloadJobs[index].detail = "Song is no longer in the library."
                continue
            }

            activeDownloadCount += 1
            downloadJobs[index].state = .downloading
            downloadJobs[index].detail = nil

            let task = Task { [weak self] in
                guard let self else { return }
                await self.performDownload(track, jobID: job.id)
                self.activeDownloadCount = max(0, self.activeDownloadCount - 1)
                self.downloadTasks[job.id] = nil
                self.isPumpingDownloads = false
                self.pumpDownloads()
            }
            downloadTasks[job.id] = task
        }

        isPumpingDownloads = false
    }

    private func updateDownloadJob(
        _ jobID: UUID,
        state: DownloadJobState,
        detail: String? = nil
    ) {
        guard let index = downloadJobs.firstIndex(where: { $0.id == jobID }) else { return }
        downloadJobs[index].state = state
        downloadJobs[index].detail = detail
    }

    private func performDownload(_ track: Track, jobID: UUID) async {
        guard let existing = canonicalTrack(for: track) else {
            updateDownloadJob(jobID, state: .failed, detail: "Song is no longer in the library.")
            return
        }

        if existing.isProvider {
            await performProviderDownload(existing, jobID: jobID)
            return
        }

        guard let remoteURL = existing.streamURL ?? (existing.isCloud ? existing.mediaURL : nil) else {
            updateDownloadJob(jobID, state: .failed, detail: "The cloud file is unavailable.")
            return
        }

        downloadingIDs.insert(existing.id)
        defer { downloadingIDs.remove(existing.id) }

        do {
            let downloadConfiguration = URLSessionConfiguration.default
            downloadConfiguration.allowsCellularAccess = false
            let downloadSession = URLSession(configuration: downloadConfiguration)
            defer { downloadSession.finishTasksAndInvalidate() }
            let (temporaryURL, response) = try await downloadSession.download(from: remoteURL)
            guard !Task.isCancelled else { throw CancellationError() }
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else {
                throw TigrisAPI.APIError.invalidResponse
            }

            let filename = (existing.remoteID ?? existing.id.uuidString) + ".mp3"
            let destination = downloadsURL.appendingPathComponent(filename)
            if fileManager.fileExists(atPath: destination.path) {
                try? fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporaryURL, to: destination)

            var localArtwork: URL?
            if let remoteArtwork = existing.artworkURL, !remoteArtwork.isFileURL,
               let (artworkData, _) = try? await downloadSession.data(from: remoteArtwork) {
                let artworkDestination = artworkDirectory
                    .appendingPathComponent(filename + "-cover")
                if (try? artworkData.write(to: artworkDestination, options: .atomic)) != nil {
                    localArtwork = artworkDestination
                }
            }

            guard !Task.isCancelled else { throw CancellationError() }

            let downloadedAsset = AVURLAsset(url: destination)
            let downloadedItems = (try? await downloadedAsset.load(.metadata)) ?? []
            let downloadedLyrics = await lyrics(in: downloadedItems)
            let loadedDuration = try? await downloadedAsset.load(.duration)
            let downloadedDuration: TimeInterval? = {
                guard let loadedDuration else { return nil }
                let seconds = CMTimeGetSeconds(loadedDuration)
                return seconds.isFinite && seconds > 0 ? seconds : nil
            }()

            if let index = tracks.firstIndex(where: { $0.id == existing.id }) {
                tracks[index].mediaURL = destination
                if let localArtwork {
                    tracks[index].artworkURL = localArtwork
                }
                if let downloadedLyrics, tracks[index].lyrics == nil {
                    tracks[index].lyrics = downloadedLyrics
                    tracks[index].lyricsSource = .embedded
                }
            }
            save()

            // Keep lyrics with the offline copy. Embedded lyrics win; when the
            // file has none, ask LRCLIB and upgrade only when the new match is
            // better than what is already stored.
            let stored = tracks.first(where: { $0.id == existing.id })
            let storedLevel = stored.map { LyricsService.syncLevel(for: $0) } ?? .none
            if downloadedLyrics == nil,
               stored?.lyricsSource != .manual,
               storedLevel < .wordSynced,
               let record = try? await LyricsService.findLyrics(
                   for: existing,
                   audioDuration: downloadedDuration
               ),
               record.hasUsableLyrics,
               record.syncLevel > storedLevel {
                setLyrics(
                    record.lyricsText,
                    lyricsFile: record.lyricsfile,
                    source: .automatic,
                    for: existing
                )
            }

            updateDownloadJob(jobID, state: .completed)
        } catch is CancellationError {
            updateDownloadJob(jobID, state: .cancelled)
        } catch {
            updateDownloadJob(jobID, state: .failed, detail: error.localizedDescription)
            errorMessage = "Couldn’t download \(existing.title): \(error.localizedDescription)"
        }
    }

    private func performProviderDownload(_ track: Track, jobID: UUID) async {
        downloadingIDs.insert(track.id)
        defer { downloadingIDs.remove(track.id) }

        do {
            if mediaCache.isDownloaded(track),
               let local = mediaCache.localURL(for: track),
               let index = tracks.firstIndex(where: { $0.id == track.id }) {
                tracks[index].mediaURL = local
                save()
                updateDownloadJob(jobID, state: .completed)
                return
            }

            updateDownloadJob(jobID, state: .downloading, detail: "Resolving…")
            let stream = try await ProviderResolver.shared.stream(for: track)
            guard !Task.isCancelled else { throw CancellationError() }

            updateDownloadJob(jobID, state: .downloading, detail: "Downloading…")
            let temporaryURL: URL
            if stream.isHLS {
                temporaryURL = try await ProviderHLSDownloader.shared.download(
                    url: stream.url,
                    title: track.title
                )
            } else if let length = stream.contentLength, length > 0 {
                // googlevideo throttles a single long request; Liner downloads
                // its audio in ranged chunks for the same reason.
                temporaryURL = try await Self.downloadProviderFile(
                    from: stream.url,
                    contentLength: length
                )
            } else {
                temporaryURL = try await Self.downloadProviderFile(from: stream.url)
            }

            guard !Task.isCancelled else { throw CancellationError() }
            if !stream.isHLS {
                _ = await SilenceTrimmer.trimTrailingSilence(at: temporaryURL)
            }
            try mediaCache.store(
                track: track,
                fileURL: temporaryURL,
                codec: stream.codec,
                isHLS: stream.isHLS
            )

            guard let local = mediaCache.localURL(for: track),
                  let index = tracks.firstIndex(where: { $0.id == track.id })
            else {
                throw ProviderError.unavailable("The download finished but could not be stored.")
            }

            if tracks[index].streamURL == nil {
                tracks[index].streamURL = tracks[index].mediaURL
            }
            tracks[index].mediaURL = local
            save()
            updateDownloadJob(jobID, state: .completed)
        } catch is CancellationError {
            updateDownloadJob(jobID, state: .cancelled)
        } catch {
            if Task.isCancelled {
                updateDownloadJob(jobID, state: .cancelled)
            } else {
                updateDownloadJob(jobID, state: .failed, detail: error.localizedDescription)
                errorMessage = "Couldn’t download \(track.title): \(error.localizedDescription)"
            }
        }
    }

    nonisolated static func downloadProviderFile(from url: URL) async throws -> URL {
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 300

        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let (temporaryURL, response) = try await session.download(from: url)
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else {
            throw ProviderError.unavailable(
                "The provider returned HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)."
            )
        }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
        return destination
    }

    nonisolated static func downloadProviderFile(
        from url: URL,
        contentLength: Int64
    ) async throws -> URL {
        let configuration = URLSessionConfiguration.default
        configuration.allowsCellularAccess = false
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600

        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("provider-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw ProviderError.unavailable("Could not create the download file.")
        }

        let handle = try FileHandle(forWritingTo: destination)
        do {
            defer { try? handle.close() }
            let chunkSize: Int64 = 1_048_576
            var offset: Int64 = 0

            while offset < contentLength {
                let end = min(offset + chunkSize, contentLength) - 1
                let data = try await downloadProviderRange(
                    from: url,
                    start: offset,
                    end: end,
                    session: session
                )
                guard !data.isEmpty else {
                    throw ProviderError.unavailable("The provider returned an empty audio chunk.")
                }
                try handle.write(contentsOf: data)
                offset += Int64(data.count)
            }

            guard offset >= contentLength else {
                throw ProviderError.unavailable("The audio download ended early.")
            }
            return destination
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private nonisolated static func downloadProviderRange(
        from url: URL,
        start: Int64,
        end: Int64,
        session: URLSession
    ) async throws -> Data {
        var lastError: Error?

        for _ in 0..<3 {
            do {
                var request = URLRequest(url: url)
                request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      http.statusCode == 200 || http.statusCode == 206
                else {
                    throw ProviderError.unavailable(
                        "The audio chunk returned HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)."
                    )
                }
                return data
            } catch {
                lastError = error
            }
        }

        throw lastError ?? ProviderError.unavailable("The audio chunk failed.")
    }

    func enrichTrack(_ track: Track) async {
        _ = await enrich(track, forceIdentification: true)
    }

    func isReloadingCover(_ track: Track) -> Bool {
        reloadingCoverIDs.contains(track.id)
    }

    /// Finds a different cover for one song and stores it as a local artwork
    /// file. The new file has a new name, so every row and card redraws it.
    @discardableResult
    func reloadCover(for track: Track) async -> Bool {
        await ensureLoaded()
        guard let current = canonicalTrack(for: track) ?? (contains(track) ? track : nil) else {
            return false
        }
        guard !reloadingCoverIDs.contains(current.id) else { return false }
        reloadingCoverIDs.insert(current.id)
        defer { reloadingCoverIDs.remove(current.id) }

        let album = current.album
        guard let remoteURL = await CatalogArtworkStore.shared.freshArtwork(
            title: current.title,
            artist: current.artist,
            album: album
        ),
        let data = await ArtworkFinder.imageData(from: remoteURL),
        let saved = storeArtwork(data, for: current.id, versioned: true)
        else { return false }

        if let old = current.artworkURL, old.isFileURL, old != saved,
           old.path.contains("/Artwork/") {
            try? fileManager.removeItem(at: old)
        }
        ArtworkImageCache.shared.evict(remoteURL)
        if let old = current.artworkURL {
            ArtworkImageCache.shared.evict(old)
        }
        ArtworkImageCache.shared.evict(saved)
        return applyTrackChanges([current.id: TrackEdit(artworkURL: saved)])
    }

    /// Saved provider rows keep the thumbnail of the page they came from,
    /// which the artwork pipeline refuses to draw. Replace it with MOTIF's own
    /// cover so library rows, the mini player and the lock screen all have art.
    func repairProviderCovers() async {
        await runRepairPass(
            named: "covers",
            cursorKey: "motif.repair.coverCursor",
            limit: 60,
            settleNanoseconds: 1_500_000_000,
            pending: {
                self.tracks.filter { track in
                    guard track.isProvider else { return false }
                    guard let artworkURL = track.artworkURL else { return true }
                    return ArtworkImageCache.isProviderThumbnail(artworkURL)
                }
            },
            edit: { track in
                let resolved: URL?
                if let cached = await CatalogArtworkStore.shared.cachedArtwork(
                    title: track.title,
                    artist: track.artist,
                    album: track.album
                ) {
                    resolved = cached
                } else {
                    resolved = await CatalogArtworkStore.shared.artwork(
                        title: track.title,
                        artist: track.artist,
                        album: track.album
                    )
                }
                guard let resolved else { return nil }
                return TrackEdit(artworkURL: resolved)
            }
        )
    }


    /// Saved rows used to carry a provider name as their album ("YouTube
    /// Music", "SoundCloud"). Ask the catalog for the real release, then fall
    /// back to album recognition, and leave the row alone when neither knows
    /// it rather than writing another placeholder.
    func repairAlbumNames() async {
        guard !repairingAlbums else { return }
        repairingAlbums = true
        defer { repairingAlbums = false }

        let placeholders: Set<String> = [
            "", "youtube music", "youtube", "soundcloud", "unknown",
            "unknown album", "single", "album"
        ]

        await runRepairPass(
            named: "albums",
            cursorKey: "motif.repair.albumCursor",
            limit: 40,
            settleNanoseconds: 800_000_000,
            pending: {
                self.tracks.filter { track in
                    track.isProvider
                        && placeholders.contains(
                            track.album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        )
                }
            },
            edit: { track in
                guard let providerID = track.providerTrackID else { return nil }
                var album: String?

                if let fresh = try? await CatalogClient.shared.track(withID: providerID),
                   !fresh.album.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    album = fresh.album
                }
                if album == nil {
                    let row = CatalogTrack(
                        id: providerID,
                        source: track.source,
                        providerTrackID: providerID,
                        title: track.title,
                        artist: track.artist,
                        album: track.album,
                        duration: track.duration,
                        artworkURL: track.artworkURL,
                        pageURL: track.mediaURL
                    )
                    if let release = try? await CatalogClient.shared.album(for: row) {
                        album = release.title
                    }
                }

                guard let album,
                      !placeholders.contains(album.lowercased())
                else { return nil }
                return TrackEdit(album: album)
            }
        )
    }




    /// Identify an untagged local file, then find an official cover. Both steps
    /// are best effort: a failed lookup never blocks an import or an upload.
    private func enrich(
        _ track: Track,
        allowIdentification: Bool = true,
        forceIdentification: Bool = false
    ) async -> Track? {
        guard
            var current = canonicalTrack(for: track),
            current.source == .local,
            current.mediaURL.isFileURL,
            !enrichingIDs.contains(current.id)
        else { return canonicalTrack(for: track) }

        enrichingIDs.insert(current.id)
        defer {
            enrichingIDs.remove(current.id)
            if enrichingIDs.isEmpty { enrichmentMessage = nil }
        }

        var changed = false
        var identifiedCoverURL: URL?

        if allowIdentification, forceIdentification || current.needsRecognition {
            enrichmentMessage = "Identifying \(current.title)…"
            do {
                if let match = try await MusicIdentifier.identify(fileURL: current.mediaURL) {
                    current.title = match.title
                    if !match.artist.isEmpty { current.artist = match.artist }
                    if !match.album.isEmpty { current.album = match.album }
                    if let year = match.year { current.releaseYear = year }
                    current.metadataSource = "ai"
                    identifiedCoverURL = match.coverURL
                    changed = true
                }
            } catch {
                // Auto-enrichment is best effort; the upload still proceeds
                // with whatever tags the file already has.
            }
        }

        if current.artworkURL == nil {
            enrichmentMessage = "Finding artwork for \(current.title)…"
            var artworkData: Data?

            if let match = await ArtworkFinder.find(
                title: current.title,
                artist: current.artist,
                album: current.album
            ) {
                artworkData = await ArtworkFinder.imageData(from: match.artworkURL)
            }

            // Shazam often supplies a usable cover even when the catalogue
            // match is ambiguous. Prefer the iTunes artwork above, but never
            // leave a newly identified track with an empty square.
            if artworkData == nil, let identifiedCoverURL {
                artworkData = await ArtworkFinder.imageData(from: identifiedCoverURL)
            }

            if let artworkData, let saved = storeArtwork(artworkData, for: current.id) {
                current.artworkURL = saved
                changed = true
            }
        }

        if changed, let index = tracks.firstIndex(where: { $0.id == current.id }) {
            tracks[index] = current
            save()
        }
        return current
    }

    private func storeArtwork(_ data: Data, for trackID: UUID, versioned: Bool = false) -> URL? {
        guard
            let image = UIImage(data: data),
            let jpeg = image.jpegData(compressionQuality: 0.9)
        else { return nil }

        let name = versioned
            ? "track-\(trackID.uuidString)-\(Int(Date().timeIntervalSince1970)).jpg"
            : "track-\(trackID.uuidString).jpg"
        let destination = artworkDirectory
            .appendingPathComponent(name)
        do {
            try jpeg.write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
    }

    func removeDownload(_ track: Track) {
        guard let existing = canonicalTrack(for: track),
              (isDownloaded(existing) || existing.isProvider),
              let remoteURL = existing.streamURL
        else { return }

        if existing.isProvider {
            // MediaCache owns provider files; do not delete the same path twice.
            mediaCache.remove(existing)
        } else if existing.mediaURL.isFileURL {
            try? fileManager.removeItem(at: existing.mediaURL)
        }
        if let index = tracks.firstIndex(where: { $0.id == existing.id }) {
            tracks[index].mediaURL = remoteURL
        }
        save()
    }

    func removeAllDownloads() {
        mediaCache.removeAll()
        var changed = false

        for index in tracks.indices {
            guard
                tracks[index].isDownloadable,
                tracks[index].mediaURL.isFileURL,
                let remoteURL = tracks[index].streamURL
            else { continue }

            if !tracks[index].isProvider {
                try? fileManager.removeItem(at: tracks[index].mediaURL)
            }
            tracks[index].mediaURL = remoteURL
            changed = true
        }

        if changed { save() }
    }

    /// Deletes saved music, playlists, favorites, play history and every file
    /// this store owns. Callers also clear settings, podcasts, profile and the
    /// provider song cache.
    func resetAllData() {
        saveTask?.cancel()
        saveTask = nil
        pendingSave = nil

        for task in downloadTasks.values {
            task.cancel()
        }
        downloadTasks.removeAll()
        mediaCache.removeAll()

        tracks = []
        favoriteIDs = []
        playlists = []
        recentTrackIDs = []
        playCounts = [:]
        downloadingIDs = []
        downloadJobs = []
        enrichingIDs = []
        enrichmentMessage = nil
        errorMessage = nil

        trackIndex.removeAll()
        trackByRemoteID.removeAll()
        trackByProviderID.removeAll()
        playlistTrackCache.removeAll(keepingCapacity: true)
        indexesAreCurrent = true

        for directory in [importsURL, downloadsURL, artworkDirectory] {
            try? fileManager.removeItem(at: directory)
            try? fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
        }

        // Overwrite the snapshot with an empty library instead of only deleting
        // it, so a write that was already in flight cannot bring songs back.
        let empty = LibrarySnapshot(
            tracks: [],
            favoriteIDs: [],
            playlists: [],
            recentTrackIDs: [],
            playCounts: [:]
        )
        if let data = try? JSONEncoder().encode(empty) {
            try? data.write(to: libraryURL, options: .atomic)
        }

        SharedLibrarySnapshot.clear()
        SharedNowPlaying.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Imported audio and downloaded copies, measured off the main actor.
    func storageUsage() async -> (library: Int64, downloads: Int64) {
        let imports = importsURL
        let downloads = downloadsURL
        let externalDownloads = mediaCache.externalByteSize

        return await Task.detached(priority: .utility) {
            (
                Self.directoryBytes(at: imports),
                Self.directoryBytes(at: downloads) + externalDownloads
            )
        }.value
    }

    private nonisolated static func directoryBytes(at url: URL) -> Int64 {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }

    func add(_ incoming: [Track]) {
        guard hasLoaded else {
            pendingAdds.append(incoming)
            return
        }
        var knownRemoteIDs = Set(tracks.compactMap(\.remoteID))
        var knownProviderIDs = Set(tracks.compactMap(\.providerTrackID))
        var changed = false
        var added: Set<UUID> = []

        for var track in incoming {
            if let remoteID = track.remoteID, knownRemoteIDs.contains(remoteID) {
                continue
            }
            if let providerID = track.providerTrackID, knownProviderIDs.contains(providerID) {
                continue
            }
            if tracks.contains(where: { $0.id == track.id }) {
                continue
            }
            track.addedAt = Date()
            tracks.insert(track, at: 0)
            if let remoteID = track.remoteID {
                knownRemoteIDs.insert(remoteID)
            }
            if let providerID = track.providerTrackID {
                knownProviderIDs.insert(providerID)
            }
            added.insert(track.id)
            changed = true
        }

        if changed {
            recentlyAddedIDs.formUnion(added)
            if recentlyAddedIDs.count > 200 {
                recentlyAddedIDs.removeAll(keepingCapacity: true)
                recentlyAddedIDs.formUnion(added)
            }
            save()
            Task {
                await repairProviderCovers()
                await repairAlbumNames()
            }
        }
    }

    @discardableResult
    func addProviderTrack(_ providerTrack: ProviderTrack) -> Bool {
        guard !tracks.contains(where: { $0.providerTrackID == providerTrack.providerTrackID }) else {
            return false
        }
        add([providerTrack.track])
        return true
    }

    func containsProviderTrack(_ providerTrackID: String) -> Bool {
        tracks.contains { $0.providerTrackID == providerTrackID }
    }

    func setLyrics(
        _ lyrics: String?,
        lyricsFile: String? = nil,
        source: LyricsSource = .manual,
        for track: Track
    ) {
        guard let existing = canonicalTrack(for: track),
              let index = tracks.firstIndex(where: { $0.id == existing.id })
        else { return }

        let trimmedLyrics = lyrics?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedFile = lyricsFile?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmedLyrics.isEmpty || !trimmedFile.isEmpty else { return }

        tracks[index].lyrics = trimmedLyrics.isEmpty ? nil : lyrics
        tracks[index].lyricsFile = trimmedFile.isEmpty ? nil : lyricsFile
        tracks[index].lyricsSource = source
        save()
    }

    func toggleFavorite(_ track: Track) {
        if let existing = canonicalTrack(for: track) {
            if favoriteIDs.contains(existing.id) {
                favoriteIDs.remove(existing.id)
            } else {
                favoriteIDs.insert(existing.id)
            }
        } else {
            add([track])
            favoriteIDs.insert(track.id)
        }
        save()
    }

    func delete(_ track: Track) {
        guard let existing = canonicalTrack(for: track) else { return }
        if existing.isProvider {
            mediaCache.remove(existing)
        } else if existing.mediaURL.isFileURL {
            try? fileManager.removeItem(at: existing.mediaURL)
        }
        tracks.removeAll { $0.id == existing.id }
        favoriteIDs.remove(existing.id)
        playCounts.removeValue(forKey: existing.id)
        recentTrackIDs.removeAll { $0 == existing.id }
        for index in playlists.indices {
            playlists[index].trackIDs.removeAll { $0 == existing.id }
        }
        if let artworkURL = existing.artworkURL, artworkURL.isFileURL {
            try? fileManager.removeItem(at: artworkURL)
        }
        save()
    }

    /// A maintenance pass rewrote a file without its silent tail. The path can
    /// change when the cut lands in a different container.
    func applyTrimmedAudio(to trackID: UUID, mediaURL: URL, duration: Double) {
        guard let index = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        let durationChanged = abs(tracks[index].duration - duration) > 0.05
        guard tracks[index].mediaURL != mediaURL || durationChanged else { return }

        tracks[index].mediaURL = mediaURL
        if duration.isFinite, duration > 0 {
            tracks[index].duration = duration
        }
        save()
    }

    @discardableResult
    func createPlaylist(
        named name: String,
        description: String = "",
        coverData: Data? = nil
    ) -> Playlist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var playlist = Playlist(
            name: trimmed,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        playlist.customCoverURL = storePlaylistCover(coverData, for: playlist.id)
        playlists.insert(playlist, at: 0)
        save()
        return playlist
    }

    func updatePlaylistDetails(
        _ playlistID: UUID,
        name: String,
        description: String,
        coverData: Data?,
        removeCover: Bool
    ) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        playlists[index].name = trimmed
        playlists[index].description = description.trimmingCharacters(in: .whitespacesAndNewlines)

        if removeCover {
            removePlaylistCover(at: playlists[index].customCoverURL)
            playlists[index].customCoverURL = nil
        } else if let coverData {
            removePlaylistCover(at: playlists[index].customCoverURL)
            playlists[index].customCoverURL = storePlaylistCover(coverData, for: playlistID)
        }
        save()
    }

    /// Renders a prismatic ribbon cover off the main thread and points the
    /// playlist at a fresh file name, which also busts the artwork cache so
    /// the new cover appears immediately everywhere the playlist shows up.
    @discardableResult
    func generatePlaylistCover(_ playlistID: UUID) async -> Bool {
        guard let playlist = playlists.first(where: { $0.id == playlistID }) else { return false }
        let name = playlist.name
        coverGenerationCount += 1
        let seedVariant = coverGenerationCount

        let data = await Task.detached(priority: .userInitiated) {
            PlaylistCoverGenerator.jpegData(name: name, variant: seedVariant)
        }.value

        guard let data,
              let index = playlists.firstIndex(where: { $0.id == playlistID })
        else { return false }

        let destination = artworkDirectory
            .appendingPathComponent(
                "playlist-\(playlistID.uuidString)-\(UUID().uuidString.prefix(8)).jpg"
            )

        do {
            try data.write(to: destination, options: .atomic)
        } catch {
            return false
        }

        removePlaylistCover(at: playlists[index].customCoverURL)
        playlists[index].customCoverURL = destination
        save()
        return true
    }

    func clearPlaylistCover(_ playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        removePlaylistCover(at: playlists[index].customCoverURL)
        playlists[index].customCoverURL = nil
        save()
    }

    @discardableResult
    func duplicatePlaylist(_ playlist: Playlist) -> Playlist? {
        var copy = Playlist(
            name: playlist.name + " Copy",
            description: playlist.description,
            trackIDs: playlist.trackIDs
        )
        if let cover = playlist.customCoverURL,
           let data = try? Data(contentsOf: cover) {
            copy.customCoverURL = storePlaylistCover(data, for: copy.id)
        }
        playlists.insert(copy, at: 0)
        save()
        return copy
    }

    func moveTracks(in playlistID: UUID, from source: IndexSet, to destination: Int) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].trackIDs.move(fromOffsets: source, toOffset: destination)
        save()
    }



    func deletePlaylist(_ playlist: Playlist) {
        removePlaylistCover(at: playlist.customCoverURL)
        playlists.removeAll { $0.id == playlist.id }
        save()
    }

    func add(_ track: Track, to playlistID: UUID) {
        add([track], to: playlistID)
    }

    func add(_ incoming: [Track], to playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }

        let missing = incoming.filter { !contains($0) }
        if !missing.isEmpty { add(missing) }

        var known = Set(playlists[index].trackIDs)
        var changed = false

        for track in incoming {
            guard let existing = canonicalTrack(for: track),
                  known.insert(existing.id).inserted else { continue }
            playlists[index].trackIDs.append(existing.id)
            changed = true
        }

        if changed { save() }
    }

    func remove(_ track: Track, from playlistID: UUID) {
        guard let existing = canonicalTrack(for: track),
              let index = playlists.firstIndex(where: { $0.id == playlistID }) else {
            return
        }
        playlists[index].trackIDs.removeAll { $0 == existing.id }
        save()
    }

    func importFiles(_ urls: [URL]) async {
        await ensureLoaded()
        var imported: [Track] = []

        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }

            let extensionName = url.pathExtension.isEmpty ? "m4a" : url.pathExtension
            let destination = importsURL
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(extensionName)

            do {
                try fileManager.copyItem(at: url, to: destination)
                let asset = AVURLAsset(url: destination)
                let time = try? await asset.load(.duration)
                let seconds = time.map(CMTimeGetSeconds) ?? 0
                let items = (try? await asset.load(.commonMetadata)) ?? []
                let fallbackTitle = url.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "_", with: " ")
                let metaTitle = await metadataString(in: items, key: .commonKeyTitle)
                let metaArtist = await metadataString(in: items, key: .commonKeyArtist)
                let metaAlbum = await metadataString(in: items, key: .commonKeyAlbumName)
                let metaArtwork = await artworkURL(in: items)
                let fallback = fallbackMetadata(from: fallbackTitle)

                imported.append(Track(
                    title: cleaned(metaTitle) ?? fallback.title,
                    artist: cleaned(metaArtist) ?? fallback.artist ?? "Imported",
                    album: cleaned(metaAlbum) ?? "Files",
                    artworkURL: metaArtwork,
                    mediaURL: destination,
                    duration: seconds.isFinite && seconds > 0 ? seconds : 0,
                    source: .local,
                    remoteID: nil,
                    metadataSource: (metaTitle != nil || metaArtist != nil || metaAlbum != nil)
                        ? "tags"
                        : "filename"
                ))
            } catch {
                errorMessage = "Couldn’t import \(url.lastPathComponent): \(error.localizedDescription)"
            }
        }

        if !imported.isEmpty { add(imported) }

        // Imported files are usable immediately; metadata and artwork are
        // improved in the background of this import task for untagged files
        // and files that arrived without a cover.
        for track in imported where track.artworkURL == nil || track.needsRecognition {
            _ = await enrich(track)
        }
    }

    private func cleaned(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed?.isEmpty == false ? trimmed : nil
    }

    private func fallbackMetadata(from name: String) -> (title: String, artist: String?) {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = cleanedName.components(separatedBy: " - ")
        guard parts.count > 1, let artist = parts.last, !artist.isEmpty else {
            return (cleanedName.isEmpty ? "Untitled track" : cleanedName, nil)
        }
        let title = parts.dropLast().joined(separator: " - ")
        return (title.isEmpty ? cleanedName : title, artist)
    }

    private func metadataString(in items: [AVMetadataItem], key: AVMetadataKey) async -> String? {
        guard let item = items.first(where: { $0.commonKey == key }) else { return nil }
        return cleaned(try? await item.load(.stringValue))
    }

    private func artworkURL(in items: [AVMetadataItem]) async -> URL? {
        guard
            let item = items.first(where: { $0.commonKey == .commonKeyArtwork }),
            let data = try? await item.load(.dataValue),
            let image = UIImage(data: data),
            let jpeg = image.jpegData(compressionQuality: 0.9)
        else { return nil }

        let destination = artworkDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("jpg")
        do {
            try jpeg.write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
    }

    private func storePlaylistCover(_ data: Data?, for playlistID: UUID) -> URL? {
        guard
            let data,
            let image = UIImage(data: data),
            let jpeg = image.jpegData(compressionQuality: 0.9)
        else { return nil }

        let destination = artworkDirectory
            .appendingPathComponent("playlist-\(playlistID.uuidString).jpg")
        do {
            try jpeg.write(to: destination, options: .atomic)
            return destination
        } catch {
            return nil
        }
    }

    private func removePlaylistCover(at url: URL?) {
        guard let url, url.isFileURL else { return }
        try? fileManager.removeItem(at: url)
    }

    private func lyrics(in items: [AVMetadataItem]) async -> String? {
        for item in items {
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            let key = String(describing: item.key).lowercased()
            let commonKey = item.commonKey?.rawValue.lowercased() ?? ""
            let isLyrics = identifier.contains("uslt")
                || identifier.contains("lyr")
                || key.contains("lyric")
                || commonKey.contains("lyric")
            guard isLyrics else { continue }

            if let value = try? await item.load(.stringValue) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return value }
            }
        }
        return nil
    }

    private func canonicalTrack(for track: Track) -> Track? {
        if let exact = trackIndex[track.id] { return exact }
        // Provider and cloud ids are separate namespaces. A provider lookup
        // must never resolve to a cloud row that happens to share a string.
        if let providerID = track.providerTrackID,
           let indexed = trackByProviderID[providerID] {
            return indexed
        }
        // A remote-ID hit is a dictionary lookup; scanning the whole library
        // first made every cloud-row resolution walk thousands of songs.
        if let remoteID = track.remoteID,
           let indexed = trackByRemoteID[remoteID] {
            return indexed
        }
        // Last resort while a deferred save is rebuilding the indexes: a
        // just-added row is only present in the live array.
        if let scanned = tracks.first(where: { $0.id == track.id }) { return scanned }
        if let providerID = track.providerTrackID {
            return tracks.first { $0.providerTrackID == providerID }
        }
        guard let remoteID = track.remoteID else { return nil }
        return tracks.first { $0.remoteID == remoteID }
    }

    private func rebuildIndexes() {
        trackIndex.removeAll(keepingCapacity: true)
        trackByRemoteID.removeAll(keepingCapacity: true)
        trackByProviderID.removeAll(keepingCapacity: true)

        for track in tracks {
            trackIndex[track.id] = track
            if let remoteID = track.remoteID, trackByRemoteID[remoteID] == nil {
                trackByRemoteID[remoteID] = track
            }
            if let providerID = track.providerTrackID, trackByProviderID[providerID] == nil {
                trackByProviderID[providerID] = track
            }
        }

        playlistTrackCache.removeAll(keepingCapacity: true)
        indexesAreCurrent = true
    }

    /// Decodes the saved library off the main actor, then applies it on the
    /// main actor. The first frame no longer waits for the file or for the
    /// per-track path checks.
    private func load() async {
        let total = LaunchTrace.begin("library.load")
        let providerCache = mediaCache.localURLSnapshot()

        let decode = LaunchTrace.begin("library.decode")
        let libraryURL = self.libraryURL
        let importsURL = self.importsURL
        let downloadsURL = self.downloadsURL
        let artworkDirectory = self.artworkDirectory
        let decoded = await Task.detached(priority: .userInitiated) {
            Self.readSnapshot(
                at: libraryURL,
                importsURL: importsURL,
                downloadsURL: downloadsURL,
                artworkDirectory: artworkDirectory,
                providerCache: providerCache
            )
        }.value
        LaunchTrace.end("library.decode", since: decode)

        let applyStart = LaunchTrace.begin("library.apply")
        apply(decoded)
        LaunchTrace.end("library.apply", since: applyStart)
        LaunchTrace.end("library.load", since: total)
    }

    /// A decoded and path-validated library, built off the main actor.
    private struct LoadedLibrary {
        var tracks: [Track]
        var favoriteIDs: [UUID]
        var playlists: [Playlist]
        var recentTrackIDs: [UUID]
        var playCounts: [UUID: Int]
        var migrated: Bool
    }

    /// Reads and validates the saved library. Runs off the main actor, so it
    /// touches only local values, `FileManager` and a snapshot of the media
    /// cache.
    private nonisolated static func readSnapshot(
        at url: URL,
        importsURL: URL,
        downloadsURL: URL,
        artworkDirectory: URL,
        providerCache: [String: URL]
    ) -> LoadedLibrary? {
        guard
            let data = try? Data(contentsOf: url),
            let snapshot = try? JSONDecoder().decode(LibrarySnapshot.self, from: data)
        else { return nil }

        let fileManager = FileManager.default
        var migrated = false

        func isMissing(_ url: URL?) -> Bool {
            guard let url, url.isFileURL else { return false }
            return !fileManager.fileExists(atPath: url.path)
        }

        func existingFile(named name: String, in directory: URL) -> URL? {
            guard !name.isEmpty else { return nil }
            let candidate = directory.appendingPathComponent(name)
            return fileManager.fileExists(atPath: candidate.path) ? candidate : nil
        }

        let tracks: [Track] = snapshot.tracks.compactMap { stored in
            var track = stored

            // The iTunes preview catalog is gone. Drop any preview rows that
            // were saved by older builds while leaving local tracks untouched.
            if track.source == .preview {
                migrated = true
                return nil
            }

            // The Tigris cloud library is retired: Tigris now stores songs for
            // playback instead of a second copy of the library.
            if track.source == .cloud {
                migrated = true
                return nil
            }

            // iOS can change the app container path between installs. An
            // absolute file URL saved in library.json then points at the old
            // container even though the file moved with the app. Recover it
            // by filename from the current directory before giving up.
            if isMissing(track.mediaURL) {
                // The cache index is authoritative for provider files. It
                // survives container-path changes and also covers a crash
                // between storing the file and writing library.json.
                if track.isProvider, let cached = providerCache[MediaCache.cacheKey(for: track)] {
                    track.mediaURL = cached
                    migrated = true
                } else {
                    let directory = track.source == .local ? importsURL : downloadsURL
                    if let relocated = existingFile(
                        named: track.mediaURL.lastPathComponent,
                        in: directory
                    ) {
                        track.mediaURL = relocated
                        migrated = true
                    } else if track.source == .local {
                        migrated = true
                        return nil
                    } else if let streamURL = track.streamURL {
                        track.mediaURL = streamURL
                        migrated = true
                    } else {
                        migrated = true
                        return nil
                    }
                }
            }

            if isMissing(track.artworkURL) {
                if let artworkURL = track.artworkURL,
                   let relocated = existingFile(
                    named: artworkURL.lastPathComponent,
                    in: artworkDirectory
                   ) {
                    track.artworkURL = relocated
                } else {
                    track.artworkURL = nil
                }
                migrated = true
            }

            return track
        }

        return LoadedLibrary(
            tracks: tracks,
            favoriteIDs: snapshot.favoriteIDs,
            playlists: snapshot.playlists,
            recentTrackIDs: snapshot.recentTrackIDs,
            playCounts: snapshot.playCounts,
            migrated: migrated
        )
    }

    /// Applies a loaded snapshot, then lets anything queued during the read
    /// join the real library. An empty result means there was no saved file.
    private func apply(_ loaded: LoadedLibrary?) {
        let snapshot = loaded ?? LoadedLibrary(
            tracks: [],
            favoriteIDs: [],
            playlists: [],
            recentTrackIDs: [],
            playCounts: [:],
            migrated: false
        )

        tracks = snapshot.tracks
        favoriteIDs = Set(snapshot.favoriteIDs)
        playlists = snapshot.playlists
        let identifiers = Set(snapshot.tracks.map(\.id))
        recentTrackIDs = snapshot.recentTrackIDs.filter { identifiers.contains($0) }
        playCounts = snapshot.playCounts.filter { identifiers.contains($0.key) }
        rebuildIndexes()
        hasLoaded = true

        // Repairs wait for `hasLoaded`, so this is the only place a queued add
        // can run against the fresh snapshot.
        let queued = pendingAdds
        pendingAdds.removeAll(keepingCapacity: false)
        for batch in queued {
            add(batch)
        }

        if snapshot.migrated {
            save()
        }
#if DEBUG
        if DemoMode.isEnabled {
            seedDemoLibraryIfNeeded()
        }
#endif
    }

    /// Waits for the saved library to be applied. Repairs and imports call
    /// this so they never run against an empty store.
    func ensureLoaded() async {
        guard !hasLoaded else { return }
        await loadTask?.value
    }

    /// One row edit. Repairs accumulate fields rather than whole row copies:
    /// two repair passes can run at once, and a stale copy would restore the
    /// field the other pass just fixed.
    private struct TrackEdit {
        var title: String? = nil
        var artist: String? = nil
        var album: String? = nil
        var artworkURL: URL? = nil
        var lyrics: String? = nil
        var lyricsSource: LyricsSource? = nil
        var metadataSource: String? = nil
    }

    /// Applies accumulated row edits in one array write and one save. Every
    /// field is written onto the row as it stands now, never onto a snapshot.
    @discardableResult
    private func applyTrackChanges(_ edits: [UUID: TrackEdit]) -> Bool {
        guard !edits.isEmpty else { return false }
        var merged = tracks
        var changed = false
        for index in merged.indices {
            guard let edit = edits[merged[index].id] else { continue }
            var row = merged[index]
            var rowChanged = false
            if let title = edit.title, row.title != title {
                row.title = title
                rowChanged = true
            }
            if let artist = edit.artist, row.artist != artist {
                row.artist = artist
                rowChanged = true
            }
            if let album = edit.album, row.album != album {
                row.album = album
                rowChanged = true
            }
            if let artworkURL = edit.artworkURL, row.artworkURL != artworkURL {
                row.artworkURL = artworkURL
                rowChanged = true
            }
            if let lyrics = edit.lyrics, row.lyrics != lyrics {
                row.lyrics = lyrics
                rowChanged = true
            }
            if let lyricsSource = edit.lyricsSource, row.lyricsSource != lyricsSource {
                row.lyricsSource = lyricsSource
                rowChanged = true
            }
            if let metadataSource = edit.metadataSource, row.metadataSource != metadataSource {
                row.metadataSource = metadataSource
                rowChanged = true
            }
            guard rowChanged else { continue }
            merged[index] = row
            changed = true
        }
        guard changed else { return false }
        tracks = merged
        save()
        return true
    }

    /// A rotating slice of a pending repair list. A plain `prefix` cap would
    /// retry the same rows every launch, so rows past the cap would never be
    /// attempted while the first batch keeps failing to resolve. Rows added in
    /// this session jump the queue so a fresh import shows its cover at once.
    private func nextRepairBatch<T>(
        _ pending: [T],
        limit: Int,
        cursorKey: String,
        id: (T) -> UUID
    ) -> [T] {
        let priority = pending.filter { recentlyAddedIDs.contains(id($0)) }

        guard pending.count > limit else {
            UserDefaults.standard.set(0, forKey: cursorKey)
            let rest = pending.filter { !recentlyAddedIDs.contains(id($0)) }
            return Array((priority + rest).prefix(limit))
        }

        let start = UserDefaults.standard.integer(forKey: cursorKey) % pending.count
        let rotated = (0..<limit).map { pending[(start + $0) % pending.count] }
        UserDefaults.standard.set((start + limit) % pending.count, forKey: cursorKey)

        var seen = Set<UUID>()
        var batch: [T] = []
        for item in priority + rotated {
            guard seen.insert(id(item)).inserted else { continue }
            batch.append(item)
            if batch.count == limit { break }
        }
        return batch
    }

    /// The one place a repair pass is shaped: wait for the library, let the
    /// first screen settle, take a rotating batch, collect field edits and
    /// apply them in a single write. Each pass supplies only what to look for
    /// and how to repair one row.
    @discardableResult
    private func runRepairPass(
        named name: String,
        cursorKey: String,
        limit: Int,
        settleNanoseconds: UInt64,
        pending: () -> [Track],
        edit: (Track) async -> TrackEdit?
    ) async -> Int {
        await ensureLoaded()
        guard hasLoaded else { return 0 }

        let rows = pending()
        guard !rows.isEmpty else { return 0 }

        // The settle delay is not part of the measured repair work.
        if settleNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: settleNanoseconds)
        }
        guard !Task.isCancelled else { return 0 }

        let timing = LaunchTrace.begin("repair.\(name)")
        var changes: [UUID: TrackEdit] = [:]
        for track in nextRepairBatch(rows, limit: limit, cursorKey: cursorKey, id: \.id) {
            if Task.isCancelled { break }
            if let change = await edit(track) {
                changes[track.id] = change
            }
        }
        applyTrackChanges(changes)
        LaunchTrace.end("repair.\(name)", since: timing)
        return changes.count
    }

    private func save() {
        // Never write an empty store over the saved file while the read is
        // still in flight.
        guard hasLoaded else { return }
        // Index rebuilding and the shared widget snapshot live in the
        // debounced writer now: a play, favorite or playlist edit should never
        // walk the whole library or block on cfprefsd.
        indexesAreCurrent = false
        playlistTrackCache.removeAll(keepingCapacity: true)

        pendingSave = LibrarySnapshot(
            tracks: tracks,
            favoriteIDs: Array(favoriteIDs),
            playlists: playlists,
            recentTrackIDs: recentTrackIDs,
            playCounts: playCounts
        )
        scheduleSave()
    }

    /// Coalesce library writes and move JSON encoding, index rebuilding and
    /// the shared snapshot off the main thread. Play counts and favorites can
    /// fire several save requests in a burst, and each one previously rebuilt
    /// every index and wrote the widget snapshot synchronously.
    private func scheduleSave() {
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard let self else { return }

            while let snapshot = self.pendingSave {
                self.pendingSave = nil
                let outcome = await self.write(snapshot)

                // A newer mutation already queued another write; let that one
                // publish its fresher indexes instead.
                if self.pendingSave == nil {
                    self.applyIndexes(outcome.indexes)
                }

                // The shared snapshot now contains the recent and most-played
                // rows the library widget renders. Reload only after the
                // debounced write, so a burst of play-count edits coalesces.
                WidgetCenter.shared.reloadTimelines(ofKind: "MOTIFLibrary")
                self.refreshWidgetArtwork()

                if let error = outcome.error {
                    self.errorMessage = "Couldn’t save your library: \(error)"
                }
            }
            self.saveTask = nil
        }
    }

    private func applyIndexes(_ indexes: LibraryIndexes) {
        trackIndex = indexes.byID
        trackByRemoteID = indexes.byRemoteID
        trackByProviderID = indexes.byProviderID
        playlistTrackCache.removeAll(keepingCapacity: true)
        indexesAreCurrent = true
    }

    private nonisolated static func buildIndexes(_ tracks: [Track]) -> LibraryIndexes {
        var indexes = LibraryIndexes()
        indexes.byID.reserveCapacity(tracks.count)
        for track in tracks {
            indexes.byID[track.id] = track
            if let remoteID = track.remoteID, indexes.byRemoteID[remoteID] == nil {
                indexes.byRemoteID[remoteID] = track
            }
            if let providerID = track.providerTrackID, indexes.byProviderID[providerID] == nil {
                indexes.byProviderID[providerID] = track
            }
        }
        return indexes
    }

    /// The widget/app-group snapshot is built from the same indexes the write
    /// already needs, so it costs no extra pass over the library.
    private nonisolated static func sharedSnapshot(
        _ snapshot: LibrarySnapshot,
        indexes: LibraryIndexes
    ) -> SharedLibrarySnapshot {
        let recent = snapshot.recentTrackIDs.prefix(8).compactMap { indexes.byID[$0] }
        let mostPlayed = snapshot.playCounts
            .filter { $0.value > 0 }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.uuidString < rhs.key.uuidString
            }
            .prefix(4)
            .compactMap { indexes.byID[$0.key] }
        let firstPlaylist = snapshot.playlists.first

        func item(_ track: Track) -> SharedLibrarySnapshot.Item {
            // A widget cannot open a URL, so only rows whose cover already
            // reached the app-group cache get a file name here. The fill pass
            // below downloads the rest after the save completes.
            var fileName: String?
            if let url = track.artworkURL,
               let image = ArtworkImageCache.shared.thumbnail(for: url)
                   ?? ArtworkImageCache.shared.card(for: url)
                   ?? ArtworkImageCache.shared.image(for: url) {
                fileName = SharedArtwork.saveRecent(image, trackID: track.id.uuidString)
            }
            return SharedLibrarySnapshot.Item(
                id: track.id.uuidString,
                title: track.title,
                artist: track.artist,
                artworkURL: track.artworkURL?.absoluteString,
                artworkFileName: fileName
            )
        }

        return SharedLibrarySnapshot(
            trackCount: snapshot.tracks.count,
            playlistCount: snapshot.playlists.count,
            recent: recent.map(item),
            playlistName: firstPlaylist?.name,
            playlistArtworkURL: firstPlaylist?.customCoverURL?.absoluteString,
            favoriteCount: snapshot.favoriteIDs.count,
            mostPlayed: mostPlayed.map(item),
            updatedAt: Date()
        )
    }

    /// Widgets cannot fetch images, so the covers the Recently Played widget
    /// shows are downloaded here once and rewritten into the shared snapshot.
    /// Runs behind a single gate so a burst of saves cannot stack up work.
    private func refreshWidgetArtwork() {
        guard widgetArtworkTask == nil else { return }
        widgetArtworkTask = Task { [weak self] in
            await Self.cacheWidgetArtwork()
            self?.widgetArtworkTask = nil
        }
    }

    private nonisolated static func cacheWidgetArtwork() async {
        guard var snapshot = SharedLibrarySnapshot.load() else { return }
        let stamp = snapshot.updatedAt
        var names: Set<String> = []
        var changed = false

        func fill(_ items: [SharedLibrarySnapshot.Item]) async -> [SharedLibrarySnapshot.Item] {
            var output: [SharedLibrarySnapshot.Item] = []
            output.reserveCapacity(items.count)
            for var item in items {
                if let name = item.artworkFileName, SharedArtwork.fileURL(named: name) != nil {
                    names.insert(name)
                    output.append(item)
                    continue
                }
                if let value = item.artworkURL,
                   let url = URL(string: value),
                   let image = await ArtworkImageCache.shared.loadThumbnail(for: url, maxPixelSize: 240),
                   let name = SharedArtwork.saveRecent(image, trackID: item.id) {
                    item.artworkFileName = name
                    names.insert(name)
                    changed = true
                }
                output.append(item)
            }
            return output
        }

        snapshot.recent = await fill(snapshot.recent)
        if let mostPlayed = snapshot.mostPlayed {
            snapshot.mostPlayed = await fill(mostPlayed)
        }

        if !names.isEmpty {
            SharedArtwork.pruneRecent(keeping: names)
        }

        // A newer library write landed while the covers downloaded; that
        // writer will publish its own snapshot.
        guard changed, SharedLibrarySnapshot.load()?.updatedAt == stamp else { return }
        SharedLibrarySnapshot.save(snapshot)
        WidgetCenter.shared.reloadTimelines(ofKind: "MOTIFLibrary")
    }

    private nonisolated func write(_ snapshot: LibrarySnapshot) async -> SaveOutcome {
        let indexes = Self.buildIndexes(snapshot.tracks)

        // UserDefaults.set waits on a cfprefsd round trip, so the shared
        // snapshot is written here rather than in save().
        SharedLibrarySnapshot.save(Self.sharedSnapshot(snapshot, indexes: indexes))

        let url = libraryURL
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: .atomic)
            return SaveOutcome(indexes: indexes, error: nil)
        } catch {
            return SaveOutcome(indexes: indexes, error: error.localizedDescription)
        }
    }
}

/// Built off the main thread by the deferred writer and applied back on the
/// main actor once the write finishes.
private struct LibraryIndexes {
    var byID: [UUID: Track] = [:]
    var byRemoteID: [String: Track] = [:]
    var byProviderID: [String: Track] = [:]
}

private struct SaveOutcome {
    var indexes: LibraryIndexes
    var error: String?
}

/// Everything the Home screen derives from the library. Building this used to
/// happen inside `HomeView.body`; caching it in the store means a play/pause
/// change no longer rescans and re-sorts every track.
struct HomeSnapshot {
    let mixTracks: [Track]
    let mixSubtitle: String
    let topArtistName: String?
    let topArtistTracks: [Track]

    @MainActor
    init(library: LibraryStore) {
        let all = library.tracks

        guard !all.isEmpty else {
            mixTracks = []
            mixSubtitle = ""
            topArtistName = nil
            topArtistTracks = []
            return
        }

        let count = min(8, all.count)
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
        let mix = (0..<count).map { all[(day + $0 * 7) % all.count] }
        mixTracks = mix

        var seen = Set<String>()
        let artists = mix.compactMap { track -> String? in
            let name = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name).inserted else { return nil }
            return name
        }
        mixSubtitle = artists.isEmpty
            ? "Songs picked for today"
            : artists.prefix(3).joined(separator: ", ")

        var counts: [String: Int] = [:]
        for track in all {
            let name = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  name != "Imported",
                  name.caseInsensitiveCompare("Unknown artist") != .orderedSame
            else { continue }
            counts[name, default: 0] += 1
        }

        let top = counts
            .sorted {
                if $0.value == $1.value {
                    return $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending
                }
                return $0.value > $1.value
            }
            .first?
            .key

        topArtistName = top
        if let top {
            topArtistTracks = Array(
                all.filter {
                    $0.artist.caseInsensitiveCompare(top) == .orderedSame
                }
                .prefix(6)
            )
        } else {
            topArtistTracks = []
        }
    }
}
