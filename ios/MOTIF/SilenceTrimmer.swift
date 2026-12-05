import AVFoundation
import AudioToolbox
import Foundation

/// Some uploads carry a long silent tail after the music. Trim it before a
/// song is stored, so playback ends where the song does instead of sitting in
/// silence.
enum SilenceTrimmer {
    /// About -38 dBFS: quiet enough for a real fade, loud enough to ignore
    /// the noise floor of a lossy encode.
    private static let threshold: Int16 = 420
    /// A normal fade is a couple of seconds; anything longer is dead air.
    private static let minimumTail: Double = 3
    private static let keepAfterAudio: Double = 0.5

    static func trimTrailingSilence(at url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              duration.isNumeric,
              duration.seconds > minimumTail + 2,
              let track = try? await asset.loadTracks(withMediaType: .audio).first
        else { return false }

        guard let lastAudible = await lastAudibleSecond(asset: asset, track: track) else {
            return false
        }

        let tail = duration.seconds - lastAudible
        guard tail > minimumTail else { return false }

        guard let format = await preferredFormat(asset: asset, track: track, url: url),
              let session = AVAssetExportSession(
                  asset: asset,
                  presetName: AVAssetExportPresetPassthrough
              )
        else { return false }

        let outputURL = url.deletingLastPathComponent()
            .appendingPathComponent("trim-\(UUID().uuidString).\(format.extensionName)")
        session.outputURL = outputURL
        session.outputFileType = format.fileType
        session.timeRange = CMTimeRange(
            start: .zero,
            end: CMTime(
                seconds: min(duration.seconds, lastAudible + keepAfterAudio),
                preferredTimescale: 600
            )
        )

        let finished = await withCheckedContinuation { continuation in
            session.exportAsynchronously {
                continuation.resume(returning: session.status == .completed)
            }
        }

        guard finished else {
            try? FileManager.default.removeItem(at: outputURL)
            return false
        }

        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: outputURL)
            return true
        } catch {
            try? FileManager.default.removeItem(at: outputURL)
            return false
        }
    }

    /// Reads the decoded samples once and reports when the audio last rose
    /// above the threshold.
    private static func lastAudibleSecond(
        asset: AVURLAsset,
        track: AVAssetTrack
    ) async -> Double? {
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }

        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ]
        )
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }

        var lastAudible: Double = 0

        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 1 else { continue }

            var samples = [Int16](repeating: 0, count: length / 2)
            let copied = samples.withUnsafeMutableBytes { raw -> OSStatus in
                guard let base = raw.baseAddress else { return -1 }
                return CMBlockBufferCopyDataBytes(
                    block,
                    atOffset: 0,
                    dataLength: length,
                    destination: base
                )
            }
            guard copied == noErr else { continue }

            let peak = samples.reduce(Int16(0)) { current, sample in
                max(current, sample == Int16.min ? Int16.max : abs(sample))
            }
            guard peak > threshold else { continue }

            let start = CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(buffer))
            let span = CMTimeGetSeconds(CMSampleBufferGetDuration(buffer))
            guard start.isFinite else { continue }
            lastAudible = max(lastAudible, start + (span.isFinite ? span : 0))
        }

        reader.cancelReading()
        return lastAudible > 0 ? lastAudible : nil
    }

    /// Provider downloads arrive as `provider-<uuid>` with no path extension.
    /// Read the audio format description instead of giving up on those files.
    private static func preferredFormat(
        asset: AVURLAsset,
        track: AVAssetTrack,
        url: URL
    ) async -> (fileType: AVFileType, extensionName: String)? {
        if let explicit = fileType(for: url.pathExtension) {
            let ext = url.pathExtension.lowercased()
            return (explicit, ext == "aac" ? "m4a" : ext)
        }

        let descriptions = (try? await track.load(.formatDescriptions)) ?? []
        for description in descriptions {
            switch CMFormatDescriptionGetMediaSubType(description) {
            case kAudioFormatMPEG4AAC,
                 kAudioFormatMPEG4AAC_HE,
                 kAudioFormatMPEG4AAC_HE_V2,
                 kAudioFormatMPEG4AAC_LD,
                 kAudioFormatMPEG4AAC_ELD:
                return (.m4a, "m4a")
            case kAudioFormatMPEGLayer3:
                return (.mp3, "mp3")
            default:
                continue
            }
        }
        return nil
    }

    private static func fileType(for pathExtension: String) -> AVFileType? {
        switch pathExtension.lowercased() {
        case "m4a", "aac":
            return .m4a
        case "mp3":
            return .mp3
        case "caf":
            return .caf
        case "wav":
            return .wav
        default:
            return nil
        }
    }
}
