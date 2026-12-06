import AVFoundation
import Combine
import Foundation
import MediaPlayer
import UIKit
import WidgetKit

@MainActor
final class PlaybackProgress: ObservableObject {
    @Published var elapsed: Double = 0 {
        didSet {
            if elapsed != oldValue {
                sampledAt = Date()
                hasFreshSample = true
            }
        }
    }

    /// Wall-clock moment the current `elapsed` value arrived. The lyrics view
    /// extrapolates from this between the player's quarter-second updates so
    /// the karaoke fill and glow run at display rate instead of stepping.
    private(set) var sampledAt = Date()

    /// False until the player reports a time since playback started, so a
    /// stream that is still opening cannot run the lyrics ahead of the audio.
    private var hasFreshSample = false

    fileprivate static let lyricLead: Double = 0.06
    fileprivate static let maxExtrapolation: Double = 0.28
    fileprivate static let maxSampleAge: Double = 0.5

    /// Playback starts from a time that was not advancing while paused, so
    /// extrapolation must not count the paused interval as music.
    func resetSampleClock() {
        sampledAt = Date()
        hasFreshSample = false
    }

    /// Playback resumed at a known position. Keep the sample fresh so the
    /// lyrics move at once instead of waiting for the next player tick.
    func restartSampleClock() {
        sampledAt = Date()
    }
}

extension PlaybackProgress {
    /// Extrapolates from the last player sample, capped so a stalled stream
    /// cannot run away from the music. Seeks reset the sample immediately.
    func interpolatedElapsed(at date: Date, isPlaying: Bool) -> Double {
        guard isPlaying, hasFreshSample else { return elapsed }
        let age = date.timeIntervalSince(sampledAt)
        // A sample older than half a second means the player or the view was
        // stopped; wait for the next real sample instead of guessing.
        guard age >= 0, age <= Self.maxSampleAge else { return elapsed }
        return elapsed + min(age, Self.maxExtrapolation)
    }

    /// The complete lyric clock: extrapolated playback time plus the lyric
    /// lead and the listener's per-song nudge.
    func lyricTime(at date: Date, isPlaying: Bool, delay: Double) -> Double {
        interpolatedElapsed(at: date, isPlaying: isPlaying) + Self.lyricLead - delay
    }

    /// Same lyric clock for a raw player sample.
    func lyricTime(for elapsed: Double, delay: Double) -> Double {
        elapsed + Self.lyricLead - delay
    }
}

/// The only playback facts a song row draws from. Rows observe this small
/// object instead of `PlayerManager`, so queue edits, duration updates, sleep
/// timer changes and playback errors never invalidate a long list.
@MainActor
final class NowPlayingMarker: ObservableObject {
    @Published fileprivate(set) var trackID: UUID?
    @Published fileprivate(set) var remoteID: String?
    @Published fileprivate(set) var isPlaying = false
}

/// How much bandwidth and buffering streaming playback may spend. Cloud songs
/// are stored once at their uploaded quality, so these modes change network
/// behaviour rather than the fidelity of the stored file.
enum PlaybackQuality: String, CaseIterable, Identifiable {
    case dataSaver
    case balanced
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dataSaver: return "Data Saver"
        case .balanced: return "Balanced"
        case .high: return "High Quality"
        }
    }

    /// Adaptive streams honour this cap; progressive files play as stored.
    var peakBitRate: Double {
        switch self {
        case .dataSaver: return 128_000
        case .balanced: return 256_000
        case .high: return 0
        }
    }

    var forwardBufferDuration: TimeInterval {
        switch self {
        case .dataSaver: return 2
        case .balanced: return 6
        case .high: return 15
        }
    }

    var waitsToMinimizeStalling: Bool {
        self != .dataSaver
    }
}

/// Spoken-word playback speeds. Podcasts keep their own remembered pace;
/// songs always play at 1x.
enum PodcastSpeed: Double, CaseIterable, Identifiable {
    case slow = 0.8
    case normal = 1
    case quick = 1.25
    case fast = 1.5
    case faster = 1.75
    case fastest = 2

    var id: Double { rawValue }

    var title: String {
        String(format: "%g×", rawValue)
    }

    static func resolved(_ value: Double) -> PodcastSpeed {
        allCases.min(by: { abs($0.rawValue - value) < abs($1.rawValue - value) }) ?? .normal
    }
}

@MainActor
final class PlayerManager: ObservableObject {
    enum RepeatMode {
        case off
        case all
        case one
    }

    @Published private(set) var current: Track? {
        didSet { syncMarker() }
    }
    /// One-shot hint for the scrubber while a saved podcast position is being
    /// restored, before the time observer publishes the first tick.
    private(set) var pendingPodcastResume: Double?
    @Published private(set) var queue: [Track] = []
    @Published private(set) var isPlaying = false {
        didSet {
            if isPlaying && !oldValue {
                progress.restartSampleClock()
            }
            syncMarker()
        }
    }
    @Published private(set) var duration: Double = 0
    /// True once the current item reports its own duration, rather than the
    /// metadata duration copied from the track when loading began.
    @Published private(set) var isDurationLoaded = false
    @Published private(set) var isShuffled = false
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var crossfadeDuration: TimeInterval = UserDefaults.standard.double(forKey: "motif.crossfadeDuration")
    @Published private(set) var playbackQuality: PlaybackQuality = PlaybackQuality(
        rawValue: UserDefaults.standard.string(forKey: "motif.playbackQuality") ?? ""
    ) ?? .balanced
    @Published private(set) var automixEnabled: Bool = {
        // Automix is on for new installs and for anyone who never made an
        // explicit choice. A stored `false` is still respected.
        if let stored = UserDefaults.standard.object(forKey: "motif.automixEnabled") as? Bool {
            return stored
        }
        return true
    }()
    @Published private(set) var podcastSpeed: PodcastSpeed = {
        let stored = UserDefaults.standard.object(forKey: "motif.podcast.speed") as? Double ?? 1
        return PodcastSpeed.resolved(stored)
    }()
    @Published private(set) var sleepTimerEnd: Date?
    @Published private(set) var playbackError: String?

    var onTrackStarted: ((Track) -> Void)?
    var automixContinuationProvider: ((Track, Set<UUID>) -> Track?)?

    let progress = PlaybackProgress()
    let nowPlaying = NowPlayingMarker()
    let podcastProgress = PodcastProgressStore()

    var elapsed: Double { progress.elapsed }

    private func syncMarker() {
        if nowPlaying.trackID != current?.id {
            nowPlaying.trackID = current?.id
        }
        if nowPlaying.remoteID != current?.remoteID {
            nowPlaying.remoteID = current?.remoteID
        }
        if nowPlaying.isPlaying != isPlaying {
            nowPlaying.isPlaying = isPlaying
        }
    }

    var upNext: Track? { upNextTracks.first }

    var upNextTracks: [Track] {
        guard let current else { return [] }
        // Shuffle plays a fixed order for the whole cycle, so the queue panel
        // can show exactly what is coming instead of a fresh guess.
        if isShuffled {
            return shuffleBag.compactMap { id in queue.first { $0.id == id } }
        }
        guard let index = queue.firstIndex(where: { $0.id == current.id }) else { return [] }
        return Array(queue.dropFirst(index + 1))
    }

    var isSleepTimerActive: Bool { sleepTimerEnd != nil }

    var automixBPM: Int? {
        guard automixEnabled, let current,
              let grid = automixAnalysis.grid(for: current),
              grid.confidence >= 0.18
        else { return nil }
        return Int(grid.bpm.rounded())
    }

    var sleepTimerRemainingText: String? {
        guard let sleepTimerEnd else { return nil }
        let remaining = max(0, sleepTimerEnd.timeIntervalSinceNow)
        let minutes = max(1, Int(ceil(remaining / 60)))
        return "\(minutes) min"
    }

    private var player = AVPlayer()
    private var fadePlayer = AVPlayer()
    private var currentIndex = 0
    /// True once the AVPlayer holds the current song's resolved item, so a
    /// pause/resume does not resolve and restart it from zero.
    private var hasLoadedCurrentItem = false
    private var artworkResolutionID: UUID?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var itemStatusObservation: NSKeyValueObservation?
    private var wasPlayingBeforeInterruption = false
    private var navigationHistory: [Int] = []
    /// Track IDs left in the current shuffle cycle. IDs survive the queue being
    /// reordered or appended to, which indices do not.
    private var shuffleBag: [UUID] = []
    private var lastWidgetTrackID: UUID?
    private var lastWidgetIsPlaying: Bool?
    private var lastWidgetElapsed: Double?
    private var nowPlayingArtworkLoadingURL: URL?
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingArtworkImage: UIImage?
    private var nowPlayingArtworkFileName: String?
    private var nowPlayingArtworkURL: URL?
    private var nowPlayingAnimatedArtwork: [String: Any] = [:]
    private var nowPlayingAnimatedArtworkIDs: [String: String] = [:]
    private var artworkCacheObserver: NSObjectProtocol?
    private var artworkPrefetchTask: Task<Void, Never>?
    private var crossfadeTask: Task<Void, Never>?
    private var streamResolutionTask: Task<Void, Never>?
    private var tempoRestoreTask: Task<Void, Never>?
    private var automixNextIndex: Int?
    private var preloadedNextID: UUID?
    private var preloadedItem: AVPlayerItem?
    private var isCrossfading = false
    private(set) var isRestoringPodcastResume = false
    private var podcastResumeGeneration = 0
    private var lastPodcastProgressSave = Date.distantPast
    private var sleepTask: Task<Void, Never>?
    private let automixAnalysis = AutomixAnalysisService.shared

    init() {
        configureAudioSession()
        configureRemoteCommands()
        installSystemObservers()
        installTimeObserver()
        player.automaticallyWaitsToMinimizeStalling = playbackQuality.waitsToMinimizeStalling

        artworkCacheObserver = NotificationCenter.default.addObserver(
            forName: .motionArtworkCacheChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.updateNowPlaying()
            }
        }
    }

    deinit {
        if let artworkCacheObserver {
            NotificationCenter.default.removeObserver(artworkCacheObserver)
        }
    }

    func setPlaybackQuality(_ quality: PlaybackQuality) {
        guard quality != playbackQuality else { return }
        playbackQuality = quality
        UserDefaults.standard.set(quality.rawValue, forKey: "motif.playbackQuality")
        applyPlaybackQuality()
    }

    /// Applies the streaming profile to the item already playing and drops the
    /// preloaded item, which was configured with the previous profile.
    private func applyPlaybackQuality() {
        player.automaticallyWaitsToMinimizeStalling = playbackQuality.waitsToMinimizeStalling
        if let item = player.currentItem {
            item.preferredForwardBufferDuration = playbackQuality.forwardBufferDuration
            if let mediaURL = current?.mediaURL, !mediaURL.isFileURL {
                item.preferredPeakBitRate = playbackQuality.peakBitRate
            }
        }
        preloadedNextID = nil
        preloadedItem = nil
    }

    /// Consumes the restored podcast position for the scrubber, if any.
    func consumePendingPodcastResume() -> Double? {
        let resume = pendingPodcastResume
        pendingPodcastResume = nil
        return resume
    }

    func play(_ track: Track, queue newQueue: [Track]? = nil) {
        if let newQueue, !newQueue.isEmpty {
            queue = newQueue
            navigationHistory.removeAll()
            if !queue.contains(where: { $0.id == track.id }) {
                queue.insert(track, at: 0)
            }
        } else if !queue.contains(where: { $0.id == track.id }) {
            queue = [track]
            navigationHistory.removeAll()
        }
        resetShuffleBag()

        // Re-selecting the current song from another playlist should still
        // adopt that playlist's queue instead of silently keeping the old one.
        if current?.id == track.id {
            currentIndex = queue.firstIndex(where: { $0.id == track.id }) ?? currentIndex
            if current?.mediaURL != track.mediaURL || (track.isProvider && !track.mediaURL.isFileURL) {
                load(track)
                return
            }
            prepareAutomixAnalysis()
            prepareNextTrack()
            if !isPlaying { resume() }
            return
        }

        currentIndex = queue.firstIndex(where: { $0.id == track.id }) ?? 0
        navigationHistory.removeAll()
        playbackError = nil
        load(track)
    }

    func playNext(_ track: Track) {
        if current == nil {
            play(track)
            return
        }
        guard let currentIndex = queue.firstIndex(where: { $0.id == current?.id }) else {
            queue.insert(track, at: 0)
            return
        }
        queue.removeAll { $0.id == track.id }
        let insertIndex = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertIndex)
        navigationHistory.removeAll()
        automixNextIndex = nil
        prepareAutomixAnalysis()
        prepareNextTrack()
    }

    func addToQueue(_ track: Track) {
        if current == nil {
            play(track)
            return
        }
        guard !queue.contains(where: { $0.id == track.id }) else { return }
        queue.append(track)
        navigationHistory.removeAll()
        automixNextIndex = nil
        prepareAutomixAnalysis()
        prepareNextTrack()
    }

    func removeFromUpNext(at offsets: IndexSet) {
        let upcoming = upNextTracks
        let ids = Set(offsets.compactMap { upcoming.indices.contains($0) ? upcoming[$0].id : nil })
        queue.removeAll { ids.contains($0.id) && $0.id != current?.id }
        navigationHistory.removeAll()
        automixNextIndex = nil
        prepareAutomixAnalysis()
        prepareNextTrack()
    }

    /// Plays a song that is already in the queue without disturbing the rest
    /// of the upcoming order.
    func jumpTo(_ track: Track) {
        guard let index = queue.firstIndex(where: { $0.id == track.id }),
              index != currentIndex
        else { return }

        navigationHistory.removeAll()
        currentIndex = index
        playbackError = nil
        load(track)
    }

    func clearUpNext() {
        guard let current,
              queue.contains(where: { $0.id == current.id })
        else { return }

        cancelCrossfade()
        queue = [current]
        currentIndex = 0
        navigationHistory.removeAll()
        automixNextIndex = nil
        prepareAutomixAnalysis()
        prepareNextTrack()
    }

    func moveUpNext(from source: IndexSet, to destination: Int) {
        guard let current,
              let currentIndex = queue.firstIndex(where: { $0.id == current.id }),
              currentIndex + 1 < queue.count
        else { return }
        var upcoming = Array(queue.dropFirst(currentIndex + 1))
        upcoming.move(fromOffsets: source, toOffset: destination)
        queue = Array(queue.prefix(currentIndex + 1)) + upcoming
        navigationHistory.removeAll()
        automixNextIndex = nil
        prepareAutomixAnalysis()
        prepareNextTrack()
    }

    func setCrossfade(_ seconds: TimeInterval) {
        let clamped = max(0, min(seconds, 12))
        crossfadeDuration = clamped
        UserDefaults.standard.set(clamped, forKey: "motif.crossfadeDuration")
        if clamped == 0 && !automixEnabled { cancelCrossfade() }
    }

    func setAutomix(_ enabled: Bool) {
        automixEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "motif.automixEnabled")
        if enabled {
            prepareAutomixAnalysis()
        } else {
            cancelCrossfade()
        }
    }

    func setPodcastSpeed(_ speed: PodcastSpeed) {
        guard speed != podcastSpeed else { return }
        podcastSpeed = speed
        UserDefaults.standard.set(speed.rawValue, forKey: "motif.podcast.speed")
        applyPlaybackRate()
        updateNowPlaying()
    }

    /// Songs always play at 1x; spoken-word episodes follow their saved pace.
    private func playbackRate(for track: Track?) -> Float {
        track?.isPodcastEpisode == true ? Float(podcastSpeed.rawValue) : 1
    }

    /// AVPlayer.play() always starts at 1x, so every path that begins or
    /// resumes playback reapplies the episode pace. Crossfades own the rate
    /// until they hand the new player over.
    private func applyPlaybackRate() {
        guard isPlaying, !isCrossfading else { return }
        player.rate = playbackRate(for: current)
    }

    /// Persists spoken-word position every few seconds and on deliberate
    /// pauses/seeks. Songs never enter this store.
    private func savePodcastProgress(at seconds: Double? = nil, markPlayed: Bool = false) {
        guard let current, current.isPodcastEpisode else { return }
        guard !isRestoringPodcastResume || markPlayed else { return }
        // A finished episode stays finished until playback deliberately
        // restarts. Pauses, loads, and auto-advance must not undo the mark.
        guard markPlayed || !podcastProgress.isPlayed(current) else { return }
        let length = duration > 1 ? duration : current.duration
        guard length.isFinite, length > 1 else { return }
        podcastProgress.record(
            track: current,
            position: seconds ?? progress.elapsed,
            duration: length,
            markPlayed: markPlayed
        )
        lastPodcastProgressSave = Date()
    }

    private var effectiveTransitionDuration: TimeInterval {
        automixEnabled ? max(crossfadeDuration, 6) : crossfadeDuration
    }

    func setSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        sleepTask = nil
        cancelCrossfade()
        player.volume = 1
        guard minutes > 0 else {
            sleepTimerEnd = nil
            return
        }

        let totalSeconds = Double(minutes * 60)
        let fadeSeconds = min(10, max(1, totalSeconds - 1))
        sleepTimerEnd = Date().addingTimeInterval(totalSeconds)
        sleepTask = Task { [weak self] in
            let fadeStart = max(0, totalSeconds - fadeSeconds)
            if fadeStart > 0 {
                try? await Task.sleep(nanoseconds: UInt64(fadeStart * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }

            let steps = 20
            for step in 1...steps {
                try? await Task.sleep(
                    nanoseconds: UInt64((fadeSeconds / Double(steps)) * 1_000_000_000)
                )
                guard !Task.isCancelled else { return }
                let progress = Double(step) / Double(steps)
                self.player.volume = Float(1 - progress)
            }

            guard !Task.isCancelled else { return }
            self.pause()
            self.player.volume = 1
            self.sleepTimerEnd = nil
            self.sleepTask = nil
        }
    }

    func cancelSleepTimer() {
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEnd = nil
        player.volume = 1
    }

    func toggle() {
        if isPlaying {
            pause()
        } else {
            resume()
        }
    }

    func resume() {
        guard let current else {
            if let first = queue.first { play(first) }
            return
        }
        // Starting a finished episode again should begin at the top, not sit
        // at the end. Seeking also clears the completed mark.
        if current.isPodcastEpisode {
            let finished = duration > 1 && progress.elapsed >= duration - 1
            if podcastProgress.isPlayed(current) || finished {
                seek(to: 0)
            }
        }
        // A provider row still holds its page URL when it was paused during
        // stream resolution. Resolve it again rather than resuming whatever
        // item the AVPlayer happened to have loaded before.
        if current.isProvider, !current.mediaURL.isFileURL, !hasLoadedCurrentItem {
            // Paused while the stream was still resolving: there is nothing
            // loaded to resume, so resolve once more.
            load(current)
            return
        }
        playbackError = nil
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        applyPlaybackRate()
        updateNowPlaying()
    }

    func clearPlaybackError() {
        playbackError = nil
    }

    func pause() {
        streamResolutionTask?.cancel()
        streamResolutionTask = nil
        cancelCrossfade()
        player.pause()
        let seconds = CMTimeGetSeconds(player.currentTime())
        if seconds.isFinite {
            let position = max(0, seconds)
            progress.elapsed = position
            savePodcastProgress(at: position)
        }
        isPlaying = false
        updateNowPlaying()
    }

    /// Stops playback and forgets the current song and queue. Used when the
    /// listener resets all app data, so no row points at a deleted library.
    func resetPlayback() {
        pause()
        podcastResumeGeneration &+= 1
        isRestoringPodcastResume = false
        pendingPodcastResume = nil
        streamResolutionTask?.cancel()
        streamResolutionTask = nil
        crossfadeTask?.cancel()
        crossfadeTask = nil
        tempoRestoreTask?.cancel()
        tempoRestoreTask = nil
        artworkPrefetchTask?.cancel()
        artworkPrefetchTask = nil
        sleepTask?.cancel()
        sleepTask = nil
        sleepTimerEnd = nil

        player.replaceCurrentItem(with: nil)
        fadePlayer.replaceCurrentItem(with: nil)
        current = nil
        queue = []
        currentIndex = 0
        navigationHistory.removeAll()
        shuffleBag.removeAll()
        preloadedNextID = nil
        preloadedItem = nil
        automixNextIndex = nil
        isShuffled = false
        repeatMode = .off
        isDurationLoaded = false
        duration = 0
        progress.elapsed = 0
        playbackError = nil

        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
        SharedNowPlaying.clear()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func next() {
        advance(by: 1)
    }

    func previous() {
        if elapsed > 3 {
            seek(to: 0)
            return
        }

        if let previousIndex = navigationHistory.popLast(),
           queue.indices.contains(previousIndex),
           previousIndex != currentIndex {
            currentIndex = previousIndex
            load(queue[previousIndex])
            return
        }

        if currentIndex == 0 {
            if repeatMode == .all, queue.count > 1 {
                currentIndex = queue.count - 1
                load(queue[currentIndex])
            } else {
                seek(to: 0)
            }
            return
        }

        advance(by: -1)
    }

    func toggleShuffle() {
        isShuffled.toggle()
        navigationHistory.removeAll()
        automixNextIndex = nil
        resetShuffleBag()
        prepareAutomixAnalysis()
        prepareNextTrack()
    }

    /// Rebuilds the play order for a new shuffle cycle: every song in the queue
    /// once, never the one already playing.
    private func resetShuffleBag() {
        guard isShuffled else {
            shuffleBag.removeAll(keepingCapacity: true)
            return
        }
        var identifiers = queue.map(\.id)
        if let current {
            identifiers.removeAll { $0 == current.id }
        }
        identifiers.shuffle()
        shuffleBag = identifiers
    }

    /// Pops the next song of the cycle. A cycle only repeats when repeat is on,
    /// which is what makes shuffle end instead of looping forever.
    private func nextShuffledTrack() -> Track? {
        guard isShuffled, queue.count > 1 else { return nil }

        while let identifier = shuffleBag.first {
            shuffleBag.removeFirst()
            if identifier == current?.id { continue }
            if let track = queue.first(where: { $0.id == identifier }) { return track }
        }

        guard repeatMode == .all else { return nil }
        resetShuffleBag()
        while let identifier = shuffleBag.first {
            shuffleBag.removeFirst()
            if identifier == current?.id { continue }
            if let track = queue.first(where: { $0.id == identifier }) { return track }
        }
        return nil
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off:
            repeatMode = .all
        case .all:
            repeatMode = .one
        case .one:
            repeatMode = .off
        }
        automixNextIndex = nil
        prepareAutomixAnalysis()
        prepareNextTrack()
    }

    func seek(to seconds: Double) {
        seek(to: seconds, recordPodcastProgress: true)
    }

    /// Internal rewind to the start of the current item must not erase a
    /// finished episode's played state. Only user seeks and deliberate replays
    /// reset saved podcast progress.
    private func seek(to seconds: Double, recordPodcastProgress: Bool) {
        guard duration > 0 || seconds == 0 else { return }
        cancelCrossfade()
        podcastResumeGeneration &+= 1
        isRestoringPodcastResume = false
        pendingPodcastResume = nil
        if recordPodcastProgress, let current, current.isPodcastEpisode {
            podcastProgress.clear(current)
        }
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
        progress.elapsed = clamped
        if recordPodcastProgress {
            savePodcastProgress(at: clamped)
        }
        updateNowPlaying()
    }

    private func load(_ track: Track) {
        savePodcastProgress()
        streamResolutionTask?.cancel()
        streamResolutionTask = nil
        hasLoadedCurrentItem = false

        // Catalog and provider rows carry their page URL until the stream is
        // resolved. Resolve it here so a global search result can be played
        // immediately, without adding it to the library or downloading it.
        if track.isProvider && !track.mediaURL.isFileURL {
            resolveAndLoad(track)
            return
        }

        loadResolved(track)
    }

    private func resolveAndLoad(_ track: Track) {
        cancelCrossfade()
        player.pause()
        hasLoadedCurrentItem = false
        playbackError = nil
        current = track
        shuffleBag.removeAll { $0 == track.id }
        progress.elapsed = 0
        progress.resetSampleClock()
        duration = max(track.duration, 0)
        isDurationLoaded = false
        isPlaying = false

        streamResolutionTask = Task { [weak self] in
            guard let self else { return }
            do {
                // A song already copied into Tigris plays from storage, so no
                // SoundCloud or YouTube stream has to be resolved again.
                if let stored = await TigrisCache.shared.storedURL(for: track) {
                    try Task.checkCancellation()
                    guard self.current?.id == track.id else { return }
                    var resolved = track
                    resolved.mediaURL = stored
                    self.loadResolved(resolved)
                    return
                }

                let stream = try await ProviderResolver.shared.stream(for: track)
                try Task.checkCancellation()
                guard self.current?.id == track.id else { return }

                var resolved = track
                resolved.mediaURL = stream.url
                self.loadResolved(resolved)
                Task {
                    await TigrisCache.shared.store(track, stream: stream)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.current?.id == track.id else { return }
                self.playbackError = error.localizedDescription
                self.isPlaying = false
                self.updateNowPlaying()
            }
        }
    }

    private func loadResolved(_ track: Track) {
        cancelCrossfade()
        podcastResumeGeneration &+= 1
        let resumeGeneration = podcastResumeGeneration
        isRestoringPodcastResume = false
        let resumeAt = track.isPodcastEpisode
            ? podcastProgress.resumePosition(for: track)
            : nil
        pendingPodcastResume = resumeAt
        automixNextIndex = nil
        playbackError = nil
        if track.isPodcastEpisode, podcastProgress.isPlayed(track) {
            podcastProgress.clear(track)
        }
        current = track
        shuffleBag.removeAll { $0 == track.id }
        progress.elapsed = 0
        progress.resetSampleClock()
        lastPodcastProgressSave = Date()
        duration = max(track.duration, 0)
        isDurationLoaded = false
        isPlaying = false

        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }

        let item = makePlayerItem(for: track)
        player.replaceCurrentItem(with: item)
        hasLoadedCurrentItem = true
        installEndObserver(for: item)
        observeItemStatus(item)

        if let resumeAt {
            isRestoringPodcastResume = true
            player.seek(
                to: CMTime(seconds: resumeAt, preferredTimescale: 600),
                toleranceBefore: .zero,
                toleranceAfter: .zero
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self,
                          self.podcastResumeGeneration == resumeGeneration
                    else { return }
                    self.isRestoringPodcastResume = false
                    self.pendingPodcastResume = nil
                    self.lastPodcastProgressSave = Date()
                }
            }
            progress.elapsed = resumeAt
        }

        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        isPlaying = true
        applyPlaybackRate()
        onTrackStarted?(track)
        prepareAutomixAnalysis()
        prepareNextTrack()
        updateNowPlaying()
        prefetchMotionArtwork(for: track)
    }

    private func prefetchMotionArtwork(for track: Track) {
        let defaults = UserDefaults.standard
        let offline = defaults.object(forKey: "motif.offlineAnimatedCovers") as? Bool ?? true
        guard offline else { return }

        artworkPrefetchTask?.cancel()
        artworkPrefetchTask = Task {
            await MotionArtworkStore.shared.prepareForPlayback(track)
        }
    }

    private func handleTrackEnded() {
        if isCrossfading { return }
        if repeatMode != .one {
            savePodcastProgress(at: duration, markPlayed: true)
        }
        if repeatMode == .one {
            seek(to: 0)
            resume()
            return
        }
        advance(by: 1)
    }

    private func advance(by offset: Int) {
        guard !queue.isEmpty else { return }
        cancelCrossfade()

        if offset > 0 {
            navigationHistory.append(currentIndex)
        }

        if isShuffled, offset > 0 {
            if let shuffled = nextShuffledTrack() {
                currentIndex = queue.firstIndex(where: { $0.id == shuffled.id }) ?? currentIndex
                load(shuffled)
                return
            }
            // Every song in the queue has played once and repeat is off.
            if repeatMode != .all {
                pause()
                seek(to: 0, recordPodcastProgress: false)
                return
            }
        }

        let nextIndex = currentIndex + offset

        if nextIndex >= queue.count {
            if repeatMode == .all {
                currentIndex = 0
                load(queue[0])
            } else if automixEnabled,
                      let current,
                      !current.isPodcastEpisode,
                      let next = automixContinuationProvider?(
                          current,
                          Set(queue.map(\.id))
                      ) {
                queue.append(next)
                currentIndex = queue.count - 1
                load(next)
            } else {
                pause()
                seek(to: 0, recordPodcastProgress: false)
            }
            return
        }
        if nextIndex < 0 {
            seek(to: 0)
            return
        }

        currentIndex = nextIndex
        load(queue[nextIndex])
    }

    private func installTimeObserver() {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let seconds = CMTimeGetSeconds(time)
                if seconds.isFinite {
                    let next = max(0, seconds)
                    if abs(next - self.progress.elapsed) > 0.04 {
                        self.progress.elapsed = next
                    }
                }

                if let itemDuration = self.player.currentItem?.duration {
                    let loadedDuration = CMTimeGetSeconds(itemDuration)
                    if loadedDuration.isFinite, loadedDuration > 0 {
                        // Provider files sometimes carry minutes of silent
                        // tail. Keep the progress bar and seek range on the
                        // catalog's official length even before the stored
                        // copy has been trimmed.
                        let displayDuration: Double
                        if let official = self.current.flatMap(Self.officialDuration),
                           official < loadedDuration {
                            displayDuration = official
                        } else {
                            displayDuration = loadedDuration
                        }
                        if abs(displayDuration - self.duration) > 0.5 {
                            self.duration = displayDuration
                        }
                        if !self.isDurationLoaded {
                            self.isDurationLoaded = true
                        }
                    }
                }

                if self.current?.isPodcastEpisode == true,
                   self.isPlaying,
                   !self.isRestoringPodcastResume,
                   self.duration > 1,
                   Date().timeIntervalSince(self.lastPodcastProgressSave) >= 5 {
                    self.savePodcastProgress(at: self.progress.elapsed)
                }

                self.maybeBeginCrossfade()
            }
        }
    }

    private func installEndObserver(for item: AVPlayerItem) {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleTrackEnded() }
        }
    }

    private func observeItemStatus(_ item: AVPlayerItem) {
        itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self, weak item] _, _ in
            guard let self, let item else { return }
            Task { @MainActor in
                guard self.player.currentItem === item,
                      item.status == .failed
                else { return }
                self.handlePlaybackFailure(item.error)
            }
        }
    }

    private func handlePlaybackFailure(_ error: Error?) {
        cancelCrossfade()
        player.pause()
        isPlaying = false
        playbackError = error?.localizedDescription ?? "This track couldn’t be played."
        updateNowPlaying()
    }

    private func maybeBeginCrossfade() {
        guard isPlaying,
              !isCrossfading,
              sleepTimerEnd == nil,
              repeatMode != .one,
              current?.isPodcastEpisode != true,
              duration > 0
        else { return }

        if automixEnabled,
           let plan = automixPlan() {
            if elapsed >= plan.outgoingStart,
               elapsed < plan.outgoingStart + 0.75 {
                beginAutomix(plan)
                return
            }
            if elapsed < plan.outgoingStart {
                return
            }
        }

        let transitionDuration = effectiveTransitionDuration
        guard transitionDuration > 0,
              let nextIndex = automixNextIndex ?? upcomingIndex()
        else { return }

        let remaining = duration - elapsed
        guard remaining > 0, remaining <= transitionDuration else { return }
        beginCrossfade(to: nextIndex)
    }

    private func automixPlan() -> AutomixPlan? {
        guard automixEnabled,
              let current,
              !current.isPodcastEpisode,
              let currentGrid = automixAnalysis.grid(for: current),
              currentGrid.confidence >= 0.18,
              let nextIndex = automixNextIndex ?? upcomingIndex(),
              queue.indices.contains(nextIndex)
        else { return nil }

        let next = queue[nextIndex]
        guard next.id != current.id,
              !next.isPodcastEpisode,
              !next.isProvider,
              !current.isProvider,
              next.mediaURL.isFileURL,
              current.mediaURL.isFileURL,
              let nextGrid = automixAnalysis.grid(for: next),
              nextGrid.confidence >= 0.18
        else { return nil }

        let rate = currentGrid.bpm / nextGrid.bpm
        guard rate.isFinite, rate >= 0.85, rate <= 1.18 else { return nil }

        let currentDuration = max(duration, currentGrid.duration)
        // Four bars is the shortest transition that still lands on a real
        // phrase boundary in most dance/pop arrangements.
        let beats = 16
        let transitionDuration = (60 / currentGrid.bpm) * Double(beats)
        guard currentDuration > transitionDuration + 1 else { return nil }

        let targetStart = currentDuration - transitionDuration
        let outgoingStart = currentGrid.phraseStart(atOrBefore: targetStart, bars: 4)
        guard outgoingStart > 0,
              currentDuration - outgoingStart > 0.5
        else { return nil }

        // Cue the incoming track on a phrase boundary too, so both sides of
        // the blend stay on the same musical grid.
        let incomingStart = nextGrid.phraseStart(atOrBefore: nextGrid.firstBeat, bars: 4)
        let nextDuration = max(next.duration, nextGrid.duration)
        let incomingAdvance = transitionDuration * Double(rate)
        guard incomingStart >= 0,
              nextDuration > incomingStart + incomingAdvance + 1
        else { return nil }

        return AutomixPlan(
            nextIndex: nextIndex,
            next: next,
            outgoingStart: outgoingStart,
            incomingStart: incomingStart,
            incomingRate: Float(rate),
            duration: transitionDuration
        )
    }

    private func prepareAutomixAnalysis() {
        guard automixEnabled, let current, !current.isPodcastEpisode else { return }

        var tracks = [current]
        let nextIndex = automixNextIndex ?? upcomingIndex()
        automixNextIndex = nextIndex
        if let nextIndex, queue.indices.contains(nextIndex) {
            tracks.append(queue[nextIndex])
        }

        for track in tracks where track.mediaURL.isFileURL && !track.isProvider {
            Task {
                _ = await automixAnalysis.analyze(track)
            }
        }
    }

    private func prepareNextTrack() {
        guard !isCrossfading,
              let nextIndex = automixNextIndex ?? upcomingIndex(),
              queue.indices.contains(nextIndex)
        else {
            preloadedNextID = nil
            preloadedItem = nil
            return
        }

        let next = queue[nextIndex]
        guard next.id != current?.id else { return }
        guard !next.isProvider else {
            preloadedNextID = nil
            preloadedItem = nil
            return
        }

        if preloadedNextID != next.id {
            let item = makeFreshPlayerItem(for: next)
            preloadedNextID = next.id
            preloadedItem = item
        }

        if let artworkURL = next.artworkURL {
            Task {
                _ = await PlaybackBackdropCache.shared.prepare(for: artworkURL)
            }
        }
    }

    private func makePlayerItem(for track: Track) -> AVPlayerItem {
        if preloadedNextID == track.id, let preloadedItem {
            preloadedNextID = nil
            self.preloadedItem = nil
            return preloadedItem
        }

        return makeFreshPlayerItem(for: track)
    }

    private func makeFreshPlayerItem(for track: Track) -> AVPlayerItem {
        let item: AVPlayerItem
        if track.mediaURL.pathExtension.lowercased() == "movpkg" {
            item = AVPlayerItem(asset: AVURLAsset(url: track.mediaURL))
        } else {
            item = AVPlayerItem(url: track.mediaURL)
        }
        item.preferredForwardBufferDuration = playbackQuality.forwardBufferDuration
        if !track.mediaURL.isFileURL {
            item.preferredPeakBitRate = playbackQuality.peakBitRate
        }
        // Stop at the catalog's official length. This matters most for files
        // downloaded before the silent-tail trimmer could read their format.
        if let official = Self.officialDuration(track) {
            item.forwardPlaybackEndTime = CMTime(
                seconds: official + 0.5,
                preferredTimescale: 600
            )
        }
        Equalizer.shared.attach(to: item)
        return item
    }

    /// Only provider rows have a duration from the catalog rather than from
    /// the audio file itself. Local and cloud imports keep their file length.
    private static func officialDuration(_ track: Track) -> Double? {
        guard track.isProvider,
              track.duration.isFinite,
              track.duration > 1
        else { return nil }
        return track.duration
    }

    private func upcomingIndex() -> Int? {
        guard !queue.isEmpty else { return nil }

        if isShuffled, queue.count > 1 {
            return shuffleBag.lazy
                .compactMap { id in self.queue.firstIndex { $0.id == id } }
                .first
        }

        let next = currentIndex + 1
        if next < queue.count { return next }
        if repeatMode == .all { return 0 }
        return nil
    }

    private func beginCrossfade(to nextIndex: Int) {
        guard nextIndex >= 0, nextIndex < queue.count else { return }
        let next = queue[nextIndex]
        guard next.id != current?.id else { return }
        guard current?.isPodcastEpisode != true else { return }
        guard !next.isProvider, !next.isPodcastEpisode else { return }

        resetPlaybackTempo()
        isCrossfading = true
        let item = makePlayerItem(for: next)
        fadePlayer.replaceCurrentItem(with: item)
        fadePlayer.volume = 0
        fadePlayer.play()
        fadePlayer.rate = playbackRate(for: next)

        // The trigger window is measured in media time, but the fade runs on
        // the wall clock. A 2x episode reaches that window twice as fast, so
        // the fade must run for half as long (and longer at 0.8x).
        let outgoingRate = max(Double(playbackRate(for: current)), 0.1)
        let total = max(effectiveTransitionDuration / outgoingRate, 0.5)
        let steps = max(Int(total * 12), 1)
        let stepSeconds = total / Double(steps)

        crossfadeTask = Task { [weak self] in
            for step in 1...steps {
                try? await Task.sleep(
                    nanoseconds: UInt64(stepSeconds * 1_000_000_000)
                )
                guard !Task.isCancelled, let self else { return }
                let progress = Float(step) / Float(steps)
                self.player.volume = 1 - progress
                self.fadePlayer.volume = progress
            }

            guard !Task.isCancelled, let self else { return }
            self.finishCrossfade(to: nextIndex)
        }
    }

    private func finishCrossfade(to nextIndex: Int) {
        guard nextIndex >= 0, nextIndex < queue.count else {
            cancelCrossfade()
            return
        }
        let next = queue[nextIndex]

        // Keep the already-playing fade player as the new main player. Pausing
        // it and copying the item to the old player was the source of the tiny
        // silence between songs.
        let time = fadePlayer.currentTime()
        let resumeAt = time.isValid ? max(0, CMTimeGetSeconds(time)) : 0
        fadePlayer.volume = 1
        promoteFadePlayer()

        navigationHistory.append(currentIndex)
        currentIndex = nextIndex
        pendingPodcastResume = nil
        current = next
        shuffleBag.removeAll { $0 == next.id }
        playbackError = nil
        duration = max(next.duration, 0)
        isDurationLoaded = false
        progress.elapsed = resumeAt
        isCrossfading = false
        isPlaying = true
        crossfadeTask = nil
        automixNextIndex = nil

        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        applyPlaybackRate()
        onTrackStarted?(next)
        prepareAutomixAnalysis()
        prepareNextTrack()
        updateNowPlaying()
    }

    private func beginAutomix(_ plan: AutomixPlan) {
        guard plan.nextIndex >= 0,
              plan.nextIndex < queue.count,
              queue[plan.nextIndex].id == plan.next.id
        else { return }

        resetPlaybackTempo()
        isCrossfading = true

        let item = makePlayerItem(for: plan.next)
        item.audioTimePitchAlgorithm = .spectral
        fadePlayer.replaceCurrentItem(with: item)
        fadePlayer.volume = 0

        let start = CMTime(seconds: plan.incomingStart, preferredTimescale: 600)
        fadePlayer.seek(
            to: start,
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            Task { @MainActor in
                guard let self, self.isCrossfading else { return }
                guard finished else {
                    self.cancelCrossfade()
                    return
                }
                self.fadePlayer.play()
                self.fadePlayer.rate = plan.incomingRate
                self.startAutomixFade(plan)
            }
        }
    }

    private func startAutomixFade(_ plan: AutomixPlan) {
        let total = max(plan.duration, 0.5)
        let steps = max(Int(total * 20), 1)
        let stepSeconds = total / Double(steps)

        crossfadeTask = Task { [weak self] in
            for step in 1...steps {
                try? await Task.sleep(
                    nanoseconds: UInt64(stepSeconds * 1_000_000_000)
                )
                guard !Task.isCancelled, let self else { return }
                let progress = Double(step) / Double(steps)
                let angle = progress * .pi / 2
                self.player.volume = Float(cos(angle))
                self.fadePlayer.volume = Float(sin(angle))
            }

            guard !Task.isCancelled, let self else { return }
            self.finishAutomix(plan)
        }
    }

    private func finishAutomix(_ plan: AutomixPlan) {
        guard plan.nextIndex >= 0,
              plan.nextIndex < queue.count,
              queue[plan.nextIndex].id == plan.next.id
        else {
            cancelCrossfade()
            return
        }

        let next = queue[plan.nextIndex]
        let time = fadePlayer.currentTime()
        let fallbackResume = plan.incomingStart + plan.duration * Double(plan.incomingRate)
        let resumeAt = time.isValid ? max(0, CMTimeGetSeconds(time)) : fallbackResume

        fadePlayer.volume = 1
        promoteFadePlayer()

        navigationHistory.append(currentIndex)
        currentIndex = plan.nextIndex
        pendingPodcastResume = nil
        current = next
        shuffleBag.removeAll { $0 == next.id }
        playbackError = nil
        duration = max(next.duration, 0)
        isDurationLoaded = false
        progress.elapsed = resumeAt
        isCrossfading = false
        isPlaying = true
        crossfadeTask = nil
        automixNextIndex = nil

        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
        player.rate = plan.incomingRate
        scheduleTempoRestore()
        onTrackStarted?(next)
        prepareAutomixAnalysis()
        prepareNextTrack()
        updateNowPlaying()
    }

    /// The fade player is already at the right position and playing, so make
    /// it the main player instead of stopping and re-seeking a new item.
    private func promoteFadePlayer() {
        let oldPlayer = player
        if let timeObserver {
            oldPlayer.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        player = fadePlayer
        fadePlayer = oldPlayer

        oldPlayer.pause()
        oldPlayer.replaceCurrentItem(with: nil)
        oldPlayer.volume = 0

        if let item = player.currentItem {
            installEndObserver(for: item)
            observeItemStatus(item)
        }
        installTimeObserver()
    }

    private func scheduleTempoRestore() {
        tempoRestoreTask?.cancel()
        tempoRestoreTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, let self,
                  self.isPlaying, !self.isCrossfading
            else { return }
            self.applyPlaybackRate()
            self.tempoRestoreTask = nil
        }
    }

    private func resetPlaybackTempo() {
        tempoRestoreTask?.cancel()
        tempoRestoreTask = nil
        applyPlaybackRate()
    }

    private func cancelCrossfade() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        tempoRestoreTask?.cancel()
        tempoRestoreTask = nil
        isCrossfading = false
        fadePlayer.pause()
        fadePlayer.replaceCurrentItem(with: nil)
        player.volume = 1
        applyPlaybackRate()
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
    }

    private func installSystemObservers() {
        let session = AVAudioSession.sharedInstance()

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleAudioInterruption(notification)
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor in
                self?.handleAudioRouteChange(notification)
            }
        }
    }

    private func handleAudioInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }

        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            pause()
        case .ended:
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            if wasPlayingBeforeInterruption, options.contains(.shouldResume) {
                resume()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    private func handleAudioRouteChange(_ notification: Notification) {
        guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
              reason == .oldDeviceUnavailable
        else { return }

        if isPlaying { pause() }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in self?.seek(to: event.positionTime) }
            return .success
        }

        center.skipForwardCommand.preferredIntervals = [15]
        center.skipForwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seek(to: self.elapsed + 15)
            }
            return .success
        }

        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seek(to: max(0, self.elapsed - 15))
            }
            return .success
        }
    }

    /// The lock screen used to show the YouTube or SoundCloud thumbnail.
    /// Swap in the catalog's own cover once it resolves.
    private func resolveNowPlayingArtwork(for track: Track) async {
        guard current?.id == track.id else { return }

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

        guard let resolved, current?.id == track.id else {
            if artworkResolutionID == track.id { artworkResolutionID = nil }
            return
        }
        current?.artworkURL = resolved
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        guard let track = current else {
            nowPlayingArtwork = nil
            nowPlayingArtworkImage = nil
            nowPlayingArtworkFileName = nil
            nowPlayingArtworkURL = nil
            nowPlayingArtworkLoadingURL = nil
            lastWidgetElapsed = nil
            nowPlayingAnimatedArtwork.removeAll()
            nowPlayingAnimatedArtworkIDs.removeAll()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            SharedNowPlaying.clear()
            WidgetCenter.shared.reloadTimelines(ofKind: "MOTIFNowPlaying")
            return
        }

        defer { updatePlaybackSurfaces(for: track) }

        if track.isProvider,
           track.artworkURL == nil
               || ArtworkImageCache.isProviderThumbnail(track.artworkURL!),
           artworkResolutionID != track.id {
            artworkResolutionID = track.id
            Task { await resolveNowPlayingArtwork(for: track) }
        }

        let nowPlayingRate = Double(playbackRate(for: track))
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyAlbumArtist: track.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? nowPlayingRate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: nowPlayingRate,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyExternalContentIdentifier: "motif:\(track.id.uuidString)",
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]

        if #available(iOS 26.0, *) {
            let previewSource: UIImage?
            if nowPlayingArtworkURL == track.artworkURL, let artwork = nowPlayingArtworkImage {
                previewSource = artwork
            } else if let artworkURL = track.artworkURL {
                previewSource = ArtworkImageCache.shared.heroImage(for: artworkURL)
                    ?? ArtworkImageCache.shared.image(for: artworkURL)
            } else {
                previewSource = nil
            }
            attachAnimatedArtwork(
                to: &info,
                track: track,
                previewSource: previewSource
            )
        }

        guard let artworkURL = track.artworkURL else {
            nowPlayingArtwork = nil
            nowPlayingArtworkImage = nil
            nowPlayingArtworkFileName = nil
            nowPlayingArtworkURL = nil
            nowPlayingArtworkLoadingURL = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            return
        }

        if nowPlayingArtworkURL == artworkURL, let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            return
        }

        nowPlayingArtworkURL = artworkURL
        nowPlayingArtwork = nil
        nowPlayingArtworkImage = nil
        nowPlayingArtworkFileName = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        // Hand the widget a cover immediately from the decoded cache instead
        // of leaving it empty until the network round trip finishes.
        if let cached = ArtworkImageCache.shared.image(for: artworkURL)
            ?? ArtworkImageCache.shared.card(for: artworkURL)
            ?? ArtworkImageCache.shared.thumbnail(for: artworkURL) {
            nowPlayingArtworkFileName = SharedArtwork.saveNowPlaying(cached)
        }

        if nowPlayingArtworkLoadingURL == artworkURL { return }
        nowPlayingArtworkLoadingURL = artworkURL

        URLSession.shared.dataTask(with: artworkURL) { [weak self] data, _, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.nowPlayingArtworkLoadingURL == artworkURL {
                    self.nowPlayingArtworkLoadingURL = nil
                }
                guard let data,
                      let image = UIImage(data: data),
                      self.current?.artworkURL == artworkURL
                else { return }
                self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.nowPlayingArtworkImage = image
                self.nowPlayingArtworkFileName = SharedArtwork.saveNowPlaying(image)
                self.updateNowPlaying()
                // A fresh cover file needs its own reload; elapsed-time
                // gating would otherwise keep the old image on screen.
                WidgetCenter.shared.reloadTimelines(ofKind: "MOTIFNowPlaying")
            }
        }.resume()
    }

    @available(iOS 26.0, *)
    private func attachAnimatedArtwork(
        to info: inout [String: Any],
        track: Track,
        previewSource: UIImage?
    ) {
        let supported = MPNowPlayingInfoCenter.supportedAnimatedArtworkKeys
        let albumID = MotionArtworkStore.albumKey(for: track)
        let store = MotionArtworkStore.shared

        attachAnimatedVariant(
            key: MPNowPlayingInfoProperty1x1AnimatedArtwork,
            artworkID: "\(albumID)#1x1",
            fileURL: store.cachedArtworkFileURL(for: track),
            preview: {
                previewSource.flatMap { Self.animatedPreview(from: $0, aspectRatio: 1) }
            },
            supported: supported.contains(MPNowPlayingInfoProperty1x1AnimatedArtwork),
            info: &info
        )

        attachAnimatedVariant(
            key: MPNowPlayingInfoProperty3x4AnimatedArtwork,
            artworkID: "\(albumID)#3x4",
            fileURL: store.cachedTallArtworkFileURL(for: track),
            preview: {
                previewSource.flatMap {
                    Self.animatedPreview(from: $0, aspectRatio: 3.0 / 4.0)
                }
            },
            supported: supported.contains(MPNowPlayingInfoProperty3x4AnimatedArtwork),
            info: &info
        )
    }

    @available(iOS 26.0, *)
    private func attachAnimatedVariant(
        key: String,
        artworkID: String,
        fileURL: URL?,
        preview: () -> UIImage?,
        supported: Bool,
        info: inout [String: Any]
    ) {
        guard supported, let fileURL else {
            nowPlayingAnimatedArtwork[key] = nil
            nowPlayingAnimatedArtworkIDs[key] = nil
            return
        }

        if nowPlayingAnimatedArtworkIDs[key] == artworkID,
           let existing = nowPlayingAnimatedArtwork[key] {
            info[key] = existing
            return
        }

        guard let preview = preview() else {
            nowPlayingAnimatedArtwork[key] = nil
            nowPlayingAnimatedArtworkIDs[key] = nil
            return
        }

        let artwork = MPMediaItemAnimatedArtwork(
            artworkID: artworkID,
            previewImageRequestHandler: { _ in preview },
            videoAssetFileURLRequestHandler: { _ in
                FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
            }
        )
        nowPlayingAnimatedArtwork[key] = artwork
        nowPlayingAnimatedArtworkIDs[key] = artworkID
        info[key] = artwork
    }

    private static func animatedPreview(from image: UIImage, aspectRatio: CGFloat) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        guard width > 0, height > 0 else { return nil }

        var crop = CGRect(x: 0, y: 0, width: width, height: height)
        if width / height > aspectRatio {
            crop.size.width = height * aspectRatio
            crop.origin.x = (width - crop.size.width) / 2
        } else {
            crop.size.height = width / aspectRatio
            crop.origin.y = (height - crop.size.height) / 2
        }

        guard let cropped = cgImage.cropping(to: crop) else { return nil }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    private func updatePlaybackSurfaces(for track: Track) {
        let upcoming = upNextTracks.prefix(3).map {
            SharedNowPlaying.NextItem(
                id: $0.id.uuidString,
                title: $0.title,
                artist: $0.artist
            )
        }
        let snapshot = SharedNowPlaying(
            title: track.title,
            artist: track.artist,
            album: track.album,
            artworkURL: track.artworkURL?.absoluteString,
            isPlaying: isPlaying,
            elapsed: elapsed,
            duration: duration,
            updatedAt: Date(),
            trackID: track.id.uuidString,
            artworkFileName: nowPlayingArtworkFileName,
            next: upcoming.isEmpty ? nil : Array(upcoming)
        )
        let trackChanged = lastWidgetTrackID != track.id
        let playbackChanged = lastWidgetIsPlaying != isPlaying
        let elapsedChanged = lastWidgetElapsed.map { abs($0 - snapshot.elapsed) > 0.49 } ?? true

        // Always persist the latest anchor. A seek should never be hidden by a
        // 15-second refresh gate; only the WidgetKit reload is throttled.
        SharedNowPlaying.save(snapshot)
        if trackChanged || playbackChanged || elapsedChanged {
            WidgetCenter.shared.reloadTimelines(ofKind: "MOTIFNowPlaying")
        }
        lastWidgetTrackID = track.id
        lastWidgetIsPlaying = isPlaying
        lastWidgetElapsed = snapshot.elapsed
    }
}
