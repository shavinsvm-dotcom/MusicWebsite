import AVFoundation
import Foundation

struct BeatGrid: Codable, Equatable {
    let bpm: Double
    let firstBeat: TimeInterval
    /// Grid phase from `Automix.analyzeSamples`. Older caches fall back to `firstBeat`.
    let offset: TimeInterval
    let confidence: Double
    let duration: TimeInterval

    init(
        bpm: Double,
        firstBeat: TimeInterval,
        offset: TimeInterval = 0,
        confidence: Double,
        duration: TimeInterval
    ) {
        self.bpm = bpm
        self.firstBeat = firstBeat
        self.offset = offset
        self.confidence = confidence
        self.duration = duration
    }

    private enum CodingKeys: String, CodingKey {
        case bpm, firstBeat, offset, confidence, duration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bpm = try container.decode(Double.self, forKey: .bpm)
        firstBeat = try container.decode(Double.self, forKey: .firstBeat)
        offset = try container.decodeIfPresent(TimeInterval.self, forKey: .offset) ?? firstBeat
        confidence = try container.decode(Double.self, forKey: .confidence)
        duration = try container.decode(Double.self, forKey: .duration)
    }

    var beatInterval: TimeInterval {
        60 / max(bpm, 1)
    }

    func beat(atOrBefore time: TimeInterval) -> TimeInterval {
        guard time > firstBeat else { return firstBeat }
        let steps = floor((time - firstBeat) / beatInterval)
        return firstBeat + steps * beatInterval
    }

    func beat(after time: TimeInterval) -> TimeInterval {
        guard time >= firstBeat else { return firstBeat }
        let steps = ceil((time - firstBeat) / beatInterval)
        return firstBeat + steps * beatInterval
    }

    /// Start of the phrase (a group of bars) containing `time`. Two bars is a
    /// common, conservative phrase length for a short crossfade.
    func phraseStart(atOrBefore time: TimeInterval, bars: Int = 2) -> TimeInterval {
        let phrase = beatInterval * Double(max(bars, 1) * 4)
        guard time > firstBeat else { return firstBeat }
        let steps = floor((time - firstBeat) / phrase)
        return firstBeat + steps * phrase
    }
}

struct AutomixPlan {
    let nextIndex: Int
    let next: Track
    let outgoingStart: TimeInterval
    let incomingStart: TimeInterval
    let incomingRate: Float
    let duration: TimeInterval
}

final class AutomixAnalysisStore {
    static let shared = AutomixAnalysisStore()

    private let lock = NSLock()
    private var grids: [String: BeatGrid] = [:]
    private let fileURL: URL?

    private init() {
        let manager = FileManager.default
        let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        if let support {
            let folder = support.appendingPathComponent("MOTIF", isDirectory: true)
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            // Version 2 analysis (Lilt port): older grids used a different detector.
            fileURL = folder.appendingPathComponent("automix-analysis-v2.json")
        } else {
            fileURL = nil
        }

        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: BeatGrid].self, from: data) {
            grids = decoded
        }
    }

    /// Desktop cache key: `trackId|roundedDuration`. A track whose duration
    /// changes is analysed again.
    static func key(for track: Track) -> String {
        let identity = track.remoteID ?? track.id.uuidString
        let duration = track.duration.isFinite && track.duration > 0 ? track.duration : 0
        return Automix.analysisKey(trackID: identity, duration: duration)
    }

    func grid(for key: String) -> BeatGrid? {
        lock.lock()
        defer { lock.unlock() }
        return grids[key]
    }

    func store(_ grid: BeatGrid, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        grids[key] = grid
        guard let fileURL, let data = try? JSONEncoder().encode(grids) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

@MainActor
final class AutomixAnalysisService {
    static let shared = AutomixAnalysisService()

    private struct CachedGrid {
        let key: String
        let grid: BeatGrid
    }

    private static let cacheLimit = Automix.analysisCacheLimit

    private let store = AutomixAnalysisStore.shared
    private var tasks: [String: Task<BeatGrid?, Never>] = [:]
    private var memory: [UUID: CachedGrid] = [:]

    /// Desktop key: `trackId|roundedDuration`. Cheap to build, so the 10 Hz
    /// engine tick never touches the file system.
    private func key(for track: Track) -> String {
        AutomixAnalysisStore.key(for: track)
    }

    func grid(for track: Track) -> BeatGrid? {
        let gridKey = key(for: track)
        if let cached = memory[track.id], cached.key == gridKey {
            return cached.grid
        }
        guard let cached = store.grid(for: gridKey) else {
            memory.removeValue(forKey: track.id)
            return nil
        }
        if memory.count >= Self.cacheLimit, memory[track.id] == nil {
            memory.removeAll()
        }
        memory[track.id] = CachedGrid(key: gridKey, grid: cached)
        return cached
    }

    func analyze(_ track: Track) async -> BeatGrid? {
        let gridKey = key(for: track)
        if let cached = grid(for: track) {
            return cached
        }
        if let existing = tasks[gridKey] {
            return await existing.value
        }

        // Desktop resolves the stream first (stored copy, prepared stream or
        // provider resolve) and analyses any track, not only local files.
        guard let url = await analysisURL(for: track) else { return nil }
        let duration = track.duration
        let task = Task {
            await AudioBeatAnalyzer.analyze(url: url, duration: duration)
        }
        tasks[gridKey] = task

        let result = await task.value
        tasks[gridKey] = nil
        if let result {
            store.store(result, for: gridKey)
            if memory.count >= Self.cacheLimit, memory[track.id] == nil {
                memory.removeAll()
            }
            memory[track.id] = CachedGrid(key: gridKey, grid: result)
        }
        return result
    }

    /// The audio URL to decode for analysis: the local file, the stored copy
    /// in Tigris, a direct stream URL, or a freshly resolved provider stream.
    private func analysisURL(for track: Track) async -> URL? {
        if track.mediaURL.isFileURL { return track.mediaURL }
        if let stored = await TigrisCache.shared.storedURL(for: track) {
            return stored
        }
        let scheme = track.mediaURL.scheme?.lowercased() ?? ""
        if !track.needsStreamResolution, scheme == "http" || scheme == "https" {
            return track.mediaURL
        }
        if let stream = try? await ProviderResolver.shared.stream(for: track) {
            return stream.url
        }
        return nil
    }
}

/// Decodes an audio file to mono 22.05 kHz Float32 and runs the Lilt AutoMix
/// analyser (`Automix.analyzeSamples`) off the main thread.
enum AudioBeatAnalyzer {
    private static let sampleRate: Double = Automix.analysisSampleRate
    /// Analysis runs over the whole track, capped at 15 minutes of samples.
    private static let maxAnalysisSeconds: TimeInterval = 900

    static func analyze(url: URL, duration: TimeInterval) async -> BeatGrid? {
        var localURL = url
        var temporary: URL?
        if !url.isFileURL {
            guard let (downloaded, response) = try? await URLSession.shared.download(from: url) else {
                return nil
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200..<300).contains(status) else { return nil }
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("motif-beat-\(UUID().uuidString).audio")
            try? FileManager.default.removeItem(at: dest)
            guard (try? FileManager.default.moveItem(at: downloaded, to: dest)) != nil else {
                return nil
            }
            localURL = dest
            temporary = dest
        }
        defer {
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
        }
        return await Task.detached(priority: .utility) {
            analyzeSynchronously(url: localURL, duration: duration)
        }.value
    }

    private static func analyzeSynchronously(url: URL, duration: TimeInterval) -> BeatGrid? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        let asset = AVURLAsset(url: url)
        guard let audioTrack = asset.tracks(withMediaType: .audio).first else {
            return nil
        }

        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)

        let requested = duration.isFinite && duration > 0 ? duration : 600
        let analysisDuration = min(max(requested, 8), maxAnalysisSeconds)
        reader.timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: analysisDuration, preferredTimescale: 600)
        )
        guard reader.startReading() else { return nil }

        var samples: [Float] = []
        let maximumSamples = Int(sampleRate * analysisDuration)
        samples.reserveCapacity(min(maximumSamples, Int(sampleRate * 240)))

        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            guard byteCount >= MemoryLayout<Float>.size else { continue }

            let count = byteCount / MemoryLayout<Float>.size
            let start = samples.count
            samples.append(contentsOf: repeatElement(Float(0), count: count))
            samples.withUnsafeMutableBytes { raw in
                guard let destination = raw.baseAddress else { return }
                _ = CMBlockBufferCopyDataBytes(
                    block,
                    atOffset: 0,
                    dataLength: byteCount,
                    destination: destination.advanced(by: start * MemoryLayout<Float>.size)
                )
            }
            if samples.count >= maximumSamples { break }
        }
        reader.cancelReading()

        guard samples.count >= Automix.frame * 8,
              let analysis = Automix.analyzeSamples(mono: samples, sampleRate: sampleRate),
              analysis.bpm > 0
        else { return nil }

        return BeatGrid(
            bpm: analysis.bpm,
            firstBeat: analysis.firstBeat,
            offset: analysis.offset,
            confidence: min(1, max(0, analysis.confidence)),
            duration: max(duration, analysis.duration)
        )
    }
}
