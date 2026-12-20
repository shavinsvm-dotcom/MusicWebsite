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

    static func key(for track: Track) -> String {
        let attributes = try? FileManager.default.attributesOfItem(atPath: track.mediaURL.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let identity = track.remoteID ?? track.id.uuidString
        return "\(identity):\(size):\(Int(modified))"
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

    private struct CachedKey {
        let path: String
        let remoteID: String?
        let value: String
        let checkedAt: Date
    }

    private struct CachedGrid {
        let key: String
        let grid: BeatGrid
    }

    /// A rewritten download or trim can reuse the same path, so a cached file
    /// identity is trusted for only a short time before it is checked again.
    private static let keyLifetime: TimeInterval = 2
    private static let cacheLimit = Automix.analysisCacheLimit

    private let store = AutomixAnalysisStore.shared
    private var tasks: [String: Task<BeatGrid?, Never>] = [:]
    private var memory: [UUID: CachedGrid] = [:]
    private var keys: [UUID: CachedKey] = [:]

    /// Building the file identity key stats the audio file. That stat is
    /// cached per row and file path for a couple of seconds. The 0.25 s
    /// crossfade check runs on the main actor, and a missing grid used to
    /// repeat the stat four times a second for both the current song and the
    /// next one.
    private func key(for track: Track) -> String {
        let path = track.mediaURL.path
        let now = Date()
        if let cached = keys[track.id],
           cached.path == path,
           cached.remoteID == track.remoteID,
           now.timeIntervalSince(cached.checkedAt) < Self.keyLifetime {
            return cached.value
        }
        let value = AutomixAnalysisStore.key(for: track)
        if keys.count >= Self.cacheLimit, keys[track.id] == nil {
            keys.removeAll()
        }
        keys[track.id] = CachedKey(
            path: path,
            remoteID: track.remoteID,
            value: value,
            checkedAt: now
        )
        return value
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
        guard track.mediaURL.isFileURL else { return nil }

        let gridKey = key(for: track)
        if let cached = grid(for: track) {
            return cached
        }
        if let existing = tasks[gridKey] {
            return await existing.value
        }

        let url = track.mediaURL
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
}

/// Decodes an audio file to mono 22.05 kHz Float32 and runs the Lilt AutoMix
/// analyser (`Automix.analyzeSamples`) off the main thread.
enum AudioBeatAnalyzer {
    private static let sampleRate: Double = Automix.analysisSampleRate
    /// Analysis runs over the whole track, capped at 15 minutes of samples.
    private static let maxAnalysisSeconds: TimeInterval = 900

    static func analyze(url: URL, duration: TimeInterval) async -> BeatGrid? {
        await Task.detached(priority: .utility) {
            analyzeSynchronously(url: url, duration: duration)
        }.value
    }

    private static func analyzeSynchronously(url: URL, duration: TimeInterval) -> BeatGrid? {
        guard duration >= 8,
              FileManager.default.fileExists(atPath: url.path)
        else { return nil }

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
