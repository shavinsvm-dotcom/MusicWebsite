import AVFoundation
import CoreMedia
import Foundation

/// One pass over the library: drops duplicate rows for the same recording and
/// chops long silent tails off imported files. Both jobs are destructive, so
/// they only ever run when the user asks for them.
@MainActor
final class LibraryMaintenance: ObservableObject {
    struct Outcome: Equatable {
        var trimmed = 0
        var removedSeconds: Double = 0
        var savedBytes: Int64 = 0
        var duplicates = 0

        var isEmpty: Bool { trimmed == 0 && duplicates == 0 }
    }

    @Published private(set) var isRunning = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var statusText: String?
    @Published private(set) var lastOutcome: Outcome?

    /// Anything shorter than this is a fade or a breath, not a gap.
    nonisolated static let minimumTrailingSilence: TimeInterval = 2

    func run(library: LibraryStore, playingTrackID: UUID?) async {
        guard !isRunning else { return }
        isRunning = true
        progress = 0
        lastOutcome = nil
        defer {
            isRunning = false
            statusText = nil
            progress = 1
        }

        var outcome = Outcome()

        // Duplicates first: there is no point trimming a file that is about to
        // be deleted.
        statusText = "Looking for duplicates…"
        let redundant = DuplicateFinder.redundantTracks(
            in: library.tracks,
            playCounts: library.playCounts
        )
        for track in redundant where track.id != playingTrackID {
            library.delete(track)
            outcome.duplicates += 1
        }

        let candidates = library.tracks.filter {
            $0.source == .local && $0.mediaURL.isFileURL && $0.id != playingTrackID
        }

        for (index, track) in candidates.enumerated() {
            if Task.isCancelled { break }
            progress = Double(index) / Double(max(1, candidates.count))
            statusText = "Checking \(track.title)…"

            guard let result = await AudioTrimmer.trimTrailingSilence(in: track.mediaURL) else {
                continue
            }
            // The row can disappear while the file is being rewritten.
            guard library.tracks.contains(where: { $0.id == track.id }) else { continue }

            library.applyTrimmedAudio(
                to: track.id,
                mediaURL: result.url,
                duration: result.duration
            )
            outcome.trimmed += 1
            outcome.removedSeconds += result.removedSeconds
            outcome.savedBytes += result.savedBytes
        }

        lastOutcome = outcome
    }
}

// MARK: - Duplicates

/// Finds rows that describe the same recording. Kept separate from the store so
/// the rules stay readable and the store keeps owning deletion.
enum DuplicateFinder {
    /// Album cuts and edits of the same song are different recordings, so their
    /// lengths have to line up to count as one.
    private static let durationTolerance: Double = 3

    static func redundantTracks(in tracks: [Track], playCounts: [UUID: Int]) -> [Track] {
        // Only rows whose audio this app owns. A cloud row would simply come
        // back on the next refresh, and an uploaded row is the source copy.
        let candidates = tracks.filter {
            $0.source == .local && $0.remoteID == nil && $0.mediaURL.isFileURL
        }
        guard candidates.count > 1 else { return [] }

        var groups: [String: [Track]] = [:]
        for track in candidates {
            groups[identity(for: track), default: []].append(track)
        }

        var redundant: [Track] = []
        for group in groups.values where group.count > 1 {
            for cluster in clusters(in: group) where cluster.count > 1 {
                let ordered = cluster.sorted(by: { keeper($0, $1, playCounts: playCounts) })
                redundant.append(contentsOf: ordered.dropFirst())
            }
        }
        return redundant
    }

    /// Sorted by length so a slow drift between two copies still clusters.
    private static func clusters(in group: [Track]) -> [[Track]] {
        let ordered = group.sorted { $0.duration < $1.duration }
        var clusters: [[Track]] = []

        for track in ordered {
            if let last = clusters.last,
               let anchor = last.first,
               gap(anchor.duration, track.duration) <= durationTolerance {
                clusters[clusters.count - 1].append(track)
            } else {
                clusters.append([track])
            }
        }
        return clusters
    }

    private static func gap(_ lhs: Double, _ rhs: Double) -> Double {
        guard lhs > 0, rhs > 0 else { return 0 }
        return abs(lhs - rhs)
    }

    /// The copy worth keeping wins on every tie-break before the next one is
    /// consulted.
    private static func keeper(_ lhs: Track, _ rhs: Track, playCounts: [UUID: Int]) -> Bool {
        let leftArtwork = lhs.artworkURL != nil
        let rightArtwork = rhs.artworkURL != nil
        if leftArtwork != rightArtwork { return leftArtwork }

        let leftPlays = playCounts[lhs.id] ?? 0
        let rightPlays = playCounts[rhs.id] ?? 0
        if leftPlays != rightPlays { return leftPlays > rightPlays }

        if abs(lhs.duration - rhs.duration) > 0.01 { return lhs.duration > rhs.duration }

        return lhs.addedAt < rhs.addedAt
    }

    /// Artist, title and album with punctuation and a leading track number
    /// stripped, so "01 - Flashing Lights" still meets "Flashing Lights".
    private static func identity(for track: Track) -> String {
        [track.artist, cleanedTitle(track.title), track.album]
            .map(normalized)
            .joined(separator: "|")
    }

    private static func cleanedTitle(_ value: String) -> String {
        value.replacingOccurrences(
            of: #"^\s*\d{1,2}\s*[-._)\]]\s*"#,
            with: "",
            options: .regularExpression
        )
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(
                options: [.diacriticInsensitive, .caseInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Silent tails

/// Measures the last audible moment of a file and rewrites it without the dead
/// air that follows. Everything runs off the main actor.
enum AudioTrimmer {
    struct Trimming: Sendable {
        let url: URL
        let duration: Double
        let removedSeconds: Double
        let savedBytes: Int64
    }

    /// Roughly -50 dBFS: quiet enough to ignore codec noise, loud enough to
    /// still catch a hiss.
    private static let silenceFloor: Float = 0.0032
    private static let blockSeconds: Double = 0.05
    private static let sampleRate: Double = 8_000
    private static let scanWindow: Double = 90
    private static let maximumWindows = 8
    /// Leaves a little air after the last sound so a fade is never clipped.
    private static let tailPadding: Double = 0.35

    static func trimTrailingSilence(in url: URL) async -> Trimming? {
        await Task.detached(priority: .utility) { () -> Trimming? in
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: url.path) else { return nil }

            let asset = AVURLAsset(url: url)
            guard let durationTime = try? await asset.load(.duration) else { return nil }
            let duration = CMTimeGetSeconds(durationTime)
            guard duration.isFinite, duration > 6 else { return nil }

            guard let audibleEnd = await lastAudibleTime(in: asset, duration: duration) else {
                return nil
            }
            let trailingSilence = duration - audibleEnd
            guard trailingSilence >= LibraryMaintenance.minimumTrailingSilence else { return nil }

            let target = min(duration, audibleEnd + tailPadding)
            guard target > 5 else { return nil }

            let before = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

            guard let rewritten = await export(
                asset: asset,
                source: url,
                duration: target
            ) else { return nil }

            let newDuration = (try? await AVURLAsset(url: rewritten).load(.duration))
                .map(CMTimeGetSeconds) ?? target
            let after = (try? rewritten.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

            try? fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: rewritten.path
            )

            return Trimming(
                url: rewritten,
                duration: newDuration.isFinite && newDuration > 0 ? newDuration : target,
                removedSeconds: max(0, duration - (newDuration.isFinite ? newDuration : target)),
                savedBytes: max(0, Int64(before) - Int64(after))
            )
        }.value
    }

    /// Walks backwards in windows so a file with minutes of dead air still
    /// finds its last real sound without decoding the whole thing up front.
    private static func lastAudibleTime(in asset: AVURLAsset, duration: Double) async -> Double? {
        var end = duration
        var windows = 0

        while windows < maximumWindows {
            let start = max(0, end - scanWindow)
            if let found = await lastAudibleSample(in: asset, start: start, end: end) {
                return found
            }
            // Nothing audible anywhere in the file.
            if start <= 0 { return nil }
            end = start
            windows += 1
        }
        return nil
    }

    private static func lastAudibleSample(
        in asset: AVURLAsset,
        start: Double,
        end: Double
    ) async -> Double? {
        guard end > start else { return nil }
        guard let track = (try? await asset.loadTracks(withMediaType: .audio))?.first else {
            return nil
        }
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        reader.timeRange = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            duration: CMTime(seconds: end - start, preferredTimescale: 600)
        )
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }

        let samplesPerBlock = max(1, Int(blockSeconds * sampleRate))
        var position = start
        var lastAudible: Double?
        var blockPeak: Float = 0
        var blockCount = 0

        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled { break }
            guard let buffer = CMSampleBufferGetDataBuffer(sample) else { continue }
            let length = CMBlockBufferGetDataLength(buffer)
            guard length >= MemoryLayout<Float>.size else { continue }

            var chunk = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            chunk.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                _ = CMBlockBufferCopyDataBytes(
                    buffer,
                    atOffset: 0,
                    dataLength: length,
                    destination: base
                )
            }

            for value in chunk {
                blockPeak = max(blockPeak, abs(value))
                blockCount += 1
                if blockCount >= samplesPerBlock {
                    if blockPeak > silenceFloor {
                        lastAudible = position + Double(blockCount) / sampleRate
                    }
                    position += Double(blockCount) / sampleRate
                    blockPeak = 0
                    blockCount = 0
                }
            }
        }

        if blockCount > 0, blockPeak > silenceFloor {
            lastAudible = position + Double(blockCount) / sampleRate
        }
        return lastAudible
    }

    // MARK: Export

    /// Rewrites the file at `duration` and returns where the audio now lives.
    /// The container is kept when AVFoundation can cut it directly; otherwise
    /// the file is re-encoded to AAC in an m4a container.
    private static func export(
        asset: AVURLAsset,
        source: URL,
        duration: Double
    ) async -> URL? {
        let timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: duration, preferredTimescale: 600)
        )

        if let passthrough = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetPassthrough
        ), let type = containerType(for: source, supported: passthrough.supportedFileTypes) {
            let destination = temporaryURL(fileExtension: type.extensionName)
            if let written = await run(passthrough, to: destination, type: type.fileType, range: timeRange) {
                return install(written, over: source, fileExtension: type.extensionName)
            }
        }

        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetAppleM4A
        ) else { return nil }

        let destination = temporaryURL(fileExtension: "m4a")
        guard let written = await run(session, to: destination, type: .m4a, range: timeRange) else {
            return nil
        }
        return install(written, over: source, fileExtension: "m4a")
    }

    private static func containerType(
        for url: URL,
        supported: [AVFileType]
    ) -> (fileType: AVFileType, extensionName: String)? {
        let candidates: [(AVFileType, String)] = [
            (.m4a, "m4a"),
            (.m4b, "m4b"),
            (.aiff, "aiff"),
            (.wav, "wav"),
            (.caf, "caf")
        ]
        let extensionName = url.pathExtension.lowercased()
        guard let match = candidates.first(where: { $0.1 == extensionName }) else {
            return nil
        }
        return supported.contains(match.0) ? (match.0, match.1) : nil
    }

    private static func temporaryURL(fileExtension: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("trim-\(UUID().uuidString)")
            .appendingPathExtension(fileExtension)
    }

    private static func run(
        _ session: AVAssetExportSession,
        to destination: URL,
        type: AVFileType,
        range: CMTimeRange
    ) async -> URL? {
        try? FileManager.default.removeItem(at: destination)

        session.outputURL = destination
        session.outputFileType = type
        session.timeRange = range
        session.shouldOptimizeForNetworkUse = false

        if #available(iOS 18.0, *) {
            try? await session.export()
        } else {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }
        }

        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: destination)
            return nil
        }
        return destination
    }

    /// Moves the cut file into place under the library's own folder so the
    /// saved URL keeps surviving container moves.
    private static func install(_ temporary: URL, over source: URL, fileExtension: String) -> URL? {
        let fileManager = FileManager.default
        let destination = source
            .deletingPathExtension()
            .appendingPathExtension(fileExtension)

        do {
            // Replace in place so a failed move can never leave the library
            // pointing at a file that no longer exists.
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
            if destination != source {
                try? fileManager.removeItem(at: source)
            }
            return destination
        } catch {
            return nil
        }
    }
}
