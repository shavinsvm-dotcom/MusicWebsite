import AVFoundation
import Foundation

/// Records a short microphone clip in exactly the format Shazam's detect
/// endpoint expects: 44.1 kHz, mono, signed 16-bit little-endian PCM.
///
/// The engine tap runs on a real-time audio thread, so conversion and
/// accumulation happen inside a small lock-protected collector. The main actor
/// only polls it for the level meter and the final bytes.
@MainActor
final class ShazamCapture: ObservableObject {
    enum CaptureError: LocalizedError {
        case microphoneDenied
        case noAudio
        case engineUnavailable

        var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                return "Microphone access is off. Turn it on for Lilt in Settings, then try again."
            case .noAudio:
                return "No audio was captured. Move closer to the sound and try again."
            case .engineUnavailable:
                return "The microphone could not start. Close other audio apps and try again."
            }
        }
    }

    /// Four seconds at 44.1 kHz mono 16-bit. The Worker rejects clips larger
    /// than 512 KB, so this keeps a healthy margin.
    static let byteLimit = 352_800

    @Published private(set) var isCapturing = false
    @Published private(set) var level: Double = 0

    private static let sampleRate = 44_100.0
    private var engine: AVAudioEngine?
    private var collector: ClipCollector?
    private var tapInstalled = false

    /// Records for at most `seconds`, or until four seconds of PCM exist.
    /// Cancellation stops the engine and throws `CancellationError`.
    func capture(seconds: Double = 6) async throws -> Data {
        stop()

        guard await Self.requestMicrophonePermission() else {
            throw CaptureError.microphoneDenied
        }

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.mixWithOthers, .defaultToSpeaker, .allowBluetooth]
            )
            try session.setActive(true, options: [])
        } catch {
            throw CaptureError.engineUnavailable
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw CaptureError.noAudio
        }
        guard
            let target = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Self.sampleRate,
                channels: 1,
                interleaved: true
            ),
            let converter = AVAudioConverter(from: format, to: target)
        else {
            throw CaptureError.noAudio
        }

        let collector = ClipCollector(
            converter: converter,
            targetFormat: target,
            byteLimit: Self.byteLimit
        )
        self.engine = engine
        self.collector = collector

        input.installTap(onBus: 0, bufferSize: 4_096, format: format) { buffer, _ in
            collector.append(buffer)
        }
        tapInstalled = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            stop()
            throw CaptureError.engineUnavailable
        }

        isCapturing = true
        level = 0

        let deadline = Date().addingTimeInterval(max(1, seconds))
        do {
            while Date() < deadline && collector.count < Self.byteLimit {
                try Task.checkCancellation()
                level = collector.level
                try await Task.sleep(nanoseconds: 70_000_000)
            }
        } catch {
            stop()
            throw error
        }

        let captured = collector.snapshot()
        stop()

        // Shazam needs more than a second of audio to have a fingerprint.
        guard captured.count >= 44_100 else { throw CaptureError.noAudio }
        return Data(captured.prefix(Self.byteLimit))
    }

    /// Cancels an in-flight capture. Safe to call when nothing is recording.
    func cancel() {
        stop()
    }

    private func stop() {
        if let engine {
            if tapInstalled {
                engine.inputNode.removeTap(onBus: 0)
            }
            if engine.isRunning {
                engine.stop()
            }
        }
        tapInstalled = false
        engine = nil
        collector = nil
        isCapturing = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(
            false,
            options: .notifyOthersOnDeactivation
        )
    }

    private static func requestMicrophonePermission() async -> Bool {
        if #available(iOS 17.0, *) {
            return await AVAudioApplication.requestRecordPermission()
        }
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}

/// Accumulates converted PCM while holding a lock, so the audio thread never
/// touches main-actor state.
private final class ClipCollector: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let targetFormat: AVAudioFormat
    private let byteLimit: Int
    private let lock = NSLock()

    private var data = Data()
    private var meter: Double = 0

    init(converter: AVAudioConverter, targetFormat: AVAudioFormat, byteLimit: Int) {
        self.converter = converter
        self.targetFormat = targetFormat
        self.byteLimit = byteLimit
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return data.count
    }

    var level: Double {
        lock.lock()
        defer { lock.unlock() }
        return meter
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let level = Self.level(of: buffer)
        lock.lock()
        defer { lock.unlock() }
        guard data.count < byteLimit else { return }
        meter = level
        guard let converted = convert(buffer) else { return }
        data.append(converted)
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.frameLength > 0 else { return nil }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(
            (Double(buffer.frameLength) * ratio).rounded(.up)
        ) + 32
        guard let output = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: max(1, capacity)
        ) else { return nil }

        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return buffer
        }

        guard status != .error,
              output.frameLength > 0,
              let channel = output.int16ChannelData?[0]
        else { return nil }

        let byteCount = Int(output.frameLength) * MemoryLayout<Int16>.size
        return Data(bytes: channel, count: byteCount)
    }

    private static func level(of buffer: AVAudioPCMBuffer) -> Double {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else {
            return 0
        }
        let frames = Int(buffer.frameLength)
        let samples = channels[0]
        var sum: Float = 0
        for frame in 0..<frames {
            let value = samples[frame]
            sum += value * value
        }
        let rms = sqrt(sum / Float(frames))
        // A quiet room sits around 0.01; speech near the phone reaches 0.1.
        // The multiplier is only for the meter's visual range.
        return min(1, Double(rms) * 9)
    }
}
