import AVFoundation
import Foundation

/// Persistent loudness levels: track id -> measured dB toward the -15 dB target.
final class AutomixLevelStore {
    static let shared = AutomixLevelStore()

    private let lock = NSLock()
    private var levels: [String: Double] = [:]
    private let fileURL: URL?

    private init() {
        let manager = FileManager.default
        if let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let folder = support.appendingPathComponent("MOTIF", isDirectory: true)
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            fileURL = folder.appendingPathComponent("automix-levels.json")
        } else {
            fileURL = nil
        }
        if let fileURL,
           let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Double].self, from: data) {
            levels = decoded
        }
    }

    func db(forTrackID id: UUID) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        return levels[id.uuidString]
    }

    func targetGain(forTrackID id: UUID) -> Double {
        Automix.targetGain(forDB: db(forTrackID: id))
    }

    func store(_ db: Double, forTrackID id: UUID) {
        lock.lock()
        levels[id.uuidString] = db
        if levels.count > Automix.levelCacheLimit {
            let kept = levels.sorted { $0.value > $1.value }.prefix(Automix.levelCacheLimit)
            levels = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }
        if let fileURL, let data = try? JSONEncoder().encode(levels) {
            try? data.write(to: fileURL, options: .atomic)
        }
        lock.unlock()
    }
}

/// Decoded stereo PCM for one track. Stored as Int16 to halve memory use.
final class PCMTrack {
    let left: [Int16]
    let right: [Int16]
    let sampleRate: Double

    var frameCount: Int { left.count }

    init(left: [Int16], right: [Int16], sampleRate: Double) {
        self.left = left
        self.right = right
        self.sampleRate = sampleRate
    }
}

enum PCMDecoder {
    static let sampleRate: Double = 44_100

    static func decode(url: URL, sampleRate: Double = PCMDecoder.sampleRate) async throws -> PCMTrack {
        var localURL = url
        var temporary: URL?
        if !url.isFileURL {
            let (downloaded, _) = try await URLSession.shared.download(from: url)
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent("motif-pcm-\(UUID().uuidString).audio")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: downloaded, to: dest)
            localURL = dest
            temporary = dest
        }
        defer {
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
        }
        return try await Task.detached(priority: .utility) {
            try decodeLocal(localURL, sampleRate: sampleRate)
        }.value
    }

    private static func decodeLocal(_ url: URL, sampleRate: Double) throws -> PCMTrack {
        let asset = AVURLAsset(url: url)
        guard let audioTrack = asset.tracks(withMediaType: .audio).first else {
            throw NSError(domain: "AutomixEngine", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No audio track to decode."
            ])
        }
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw NSError(domain: "AutomixEngine", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Cannot read audio."
            ])
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "AutomixEngine", code: 3)
        }

        var left: [Int16] = []
        var right: [Int16] = []
        left.reserveCapacity(Int(sampleRate * 180))
        right.reserveCapacity(Int(sampleRate * 180))

        while let sampleBuffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let byteCount = CMBlockBufferGetDataLength(block)
            let valueCount = byteCount / MemoryLayout<Int16>.size
            guard valueCount >= 2 else { continue }
            var chunk = [Int16](repeating: 0, count: valueCount)
            chunk.withUnsafeMutableBytes { raw in
                guard let destination = raw.baseAddress else { return }
                _ = CMBlockBufferCopyDataBytes(
                    block,
                    atOffset: 0,
                    dataLength: valueCount * MemoryLayout<Int16>.size,
                    destination: destination
                )
            }
            let frames = valueCount / 2
            left.reserveCapacity(left.count + frames)
            right.reserveCapacity(right.count + frames)
            for frame in 0..<frames {
                left.append(chunk[frame * 2])
                right.append(chunk[frame * 2 + 1])
            }
        }
        reader.cancelReading()

        guard left.count >= Int(sampleRate) else {
            throw NSError(domain: "AutomixEngine", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Decoded audio is empty."
            ])
        }
        return PCMTrack(left: left, right: right, sampleRate: sampleRate)
    }
}

// MARK: - Deck

private final class AutomixDeck {
    var pcm: PCMTrack?
    /// Source frame position. Playback advances it by `rate` per output frame.
    var position: Double = 0
    var rate: Double = 1
    var playing = false

    var lowPassL = AutomixBiquad()
    var lowPassR = AutomixBiquad()
    var highPassL = AutomixBiquad()
    var highPassR = AutomixBiquad()
    var sweepL = AutomixBiquad()
    var sweepR = AutomixBiquad()

    var lowGain = 1.0
    var highGain = 1.0
    var deckGain = 1.0
    var sweepHz = 20_000.0
    var appliedSweepHz = 20_000.0

    func configureFilters(sampleRate: Double) {
        lowPassL.setLowpass(fc: 250, q: 0.707, sr: sampleRate)
        lowPassR = lowPassL
        highPassL.setHighpass(fc: 250, q: 0.707, sr: sampleRate)
        highPassR = highPassL
        sweepL.setLowpass(fc: 20_000, q: 0.6, sr: sampleRate)
        sweepR = sweepL
        lowPassL.reset(); lowPassR.reset()
        highPassL.reset(); highPassR.reset()
        sweepL.reset(); sweepR.reset()
        appliedSweepHz = 20_000
        sweepHz = 20_000
        lowGain = 1
        highGain = 1
        deckGain = 1
    }

    func updateSweep(sampleRate: Double) {
        sweepL.setLowpass(fc: sweepHz, q: 0.6, sr: sampleRate)
        sweepR = sweepL
        appliedSweepHz = sweepHz
    }

    func resetBandState() {
        lowPassL.reset(); lowPassR.reset()
        highPassL.reset(); highPassR.reset()
        lowGain = 1
        highGain = 1
        sweepHz = 20_000
    }

    var ended: Bool {
        guard let pcm else { return true }
        return position >= Double(pcm.frameCount)
    }

    var sampleRate: Double {
        pcm?.sampleRate ?? PCMDecoder.sampleRate
    }

    var contentTime: Double {
        position / sampleRate
    }

    func sample() -> (Double, Double) {
        guard let pcm, position < Double(pcm.frameCount) else { return (0, 0) }
        let index = Int(position)
        let fraction = position - Double(index)
        let next = min(index + 1, pcm.frameCount - 1)
        let l0 = Double(pcm.left[index])
        let l1 = Double(pcm.left[next])
        let r0 = Double(pcm.right[index])
        let r1 = Double(pcm.right[next])
        position += rate
        let l = (l0 + (l1 - l0) * fraction) / 32768.0
        let r = (r0 + (r1 - r0) * fraction) / 32768.0
        return (l, r)
    }

    func process(_ l: Double, _ r: Double) -> (Double, Double) {
        let lowL = lowPassL.process(l)
        let lowR = lowPassR.process(r)
        let highL = highPassL.process(l)
        let highR = highPassR.process(r)
        let mixL = (lowL * lowGain + highL * highGain) * deckGain
        let mixR = (lowR * lowGain + highR * highGain) * deckGain
        return (sweepL.process(mixL), sweepR.process(mixR))
    }
}

// MARK: - Engine

/// Two-deck AVAudioEngine mixer: PCM transports, 250 Hz bass/high split,
/// low-pass sweep, blend gain curves on the sample clock, fades and loudness
/// measurement. One `AVAudioSourceNode` renders both decks.
final class AutomixEngine {
    private struct ArmedBlend {
        let plan: Automix.BlendPlan
        let nextTrackID: UUID
        let targetA: Double
        let targetB: Double
        /// Outgoing deck time when the incoming deck must start playing,
        /// early enough that its first grid beat lands on `mixStart`.
        let startAt: Double
        var started: Bool
    }

    private struct GainRamp {
        let from: Double
        let to: Double
        let startClock: Double
        let duration: Double

        func value(at clock: Double) -> (value: Double, done: Bool) {
            guard duration > 0 else { return (to, true) }
            let progress = min(1, max(0, (clock - startClock) / duration))
            return (from + (to - from) * progress, progress >= 1)
        }
    }

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var renderSampleRate: Double = PCMDecoder.sampleRate
    private var sourceNode: AVAudioSourceNode?
    private var deckA = AutomixDeck()
    private var deckB = AutomixDeck()
    private var armedBlend: ArmedBlend?
    private var prepared: [UUID: PCMTrack] = [:]
    private var preparedOrder: [UUID] = []
    private var preparing: Set<UUID> = []

    private var running = false
    private var clockFrames: Double = 0
    private var activeGain = 1.0
    private var activeTargetGain = 1.0
    private var gainRamp: GainRamp?
    private var endedNotified = false
    private var outputVolume: Float = 1

    private var loudnessSumSquares = 0.0
    private var loudnessSamples = 0

    var onEnded: (() -> Void)?
    var onBlendFinished: ((Double) -> Void)?
    var onBlendAborted: (() -> Void)?
    var onError: ((Error?) -> Void)?

    var isBlending: Bool {
        lock.lock(); defer { lock.unlock() }
        return armedBlend != nil
    }

    var hasArmedBlend: Bool {
        lock.lock(); defer { lock.unlock() }
        return armedBlend != nil
    }

    var currentTime: Double {
        lock.lock(); defer { lock.unlock() }
        return min(deckA.contentTime, durationLocked())
    }

    var duration: Double {
        lock.lock(); defer { lock.unlock() }
        return durationLocked()
    }

    private func durationLocked() -> Double {
        guard let pcm = deckA.pcm else { return 0 }
        return Double(pcm.frameCount) / pcm.sampleRate
    }

    func isPrepared(_ trackID: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return prepared[trackID] != nil
    }

    /// Decodes the incoming track ahead of the blend and keeps up to 8 entries.
    /// One decode runs per track: a second call while the first is in flight
    /// returns false instead of starting a duplicate download.
    func prepareIncoming(trackID: UUID, url: URL) async -> Bool {
        lock.lock()
        if prepared[trackID] != nil {
            lock.unlock()
            return true
        }
        if preparing.contains(trackID) {
            lock.unlock()
            return false
        }
        preparing.insert(trackID)
        let rate = renderSampleRate
        lock.unlock()

        let pcm = try? await PCMDecoder.decode(url: url, sampleRate: rate)

        lock.lock()
        preparing.remove(trackID)
        guard let pcm else {
            lock.unlock()
            return false
        }
        prepared[trackID] = pcm
        preparedOrder.removeAll { $0 == trackID }
        preparedOrder.append(trackID)
        while preparedOrder.count > 8 {
            let old = preparedOrder.removeFirst()
            prepared[old] = nil
        }
        lock.unlock()
        return true
    }

    func load(
        track: Track,
        url: URL,
        rate: Double,
        startAt: Double,
        targetGain: Double,
        fadeIn: Bool,
        autoMixEnabled: Bool
    ) async throws {
        // The session and the output format must be live before the engine
        // graph is built, and the PCM must use the hardware sample rate so the
        // source node can connect to the main mixer without an exception.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        let outputRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let sessionRate = session.sampleRate
        let sr = outputRate > 0 ? outputRate : (sessionRate > 0 ? sessionRate : PCMDecoder.sampleRate)

        let pcm = try await PCMDecoder.decode(url: url, sampleRate: sr)
        // The listener moved to another song while this one decoded. Leave the
        // deck that is playing alone.
        try Task.checkCancellation()
        let deck = AutomixDeck()
        deck.pcm = pcm
        deck.rate = rate
        deck.position = max(0, startAt) * sr
        deck.configureFilters(sampleRate: sr)
        deck.playing = true
        let nextB = AutomixDeck()
        nextB.configureFilters(sampleRate: sr)

        // Stop the render thread before swapping its decks.
        if engine.isRunning { engine.stop() }
        lock.lock()
        renderSampleRate = sr
        deckA = deck
        deckB = nextB
        armedBlend = nil
        endedNotified = false
        loudnessSumSquares = 0
        loudnessSamples = 0
        activeTargetGain = targetGain
        if fadeIn && autoMixEnabled {
            activeGain = 0
            gainRamp = GainRamp(
                from: 0,
                to: targetGain,
                startClock: clockFrames / sr,
                duration: 1.1
            )
        } else {
            activeGain = autoMixEnabled ? targetGain : 1
            gainRamp = nil
        }
        running = true
        lock.unlock()
        try ensureEngine()
    }

    func armBlend(
        plan: Automix.BlendPlan,
        nextTrackID: UUID,
        targetA: Double,
        targetB: Double
    ) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard deckA.pcm != nil,
              let incoming = prepared[nextTrackID]
        else { return false }
        let sr = renderSampleRate
        let rateB = max(plan.rateB, 0.001)
        // Desktop rule: if there is time before the entry point, start the
        // incoming track from its first grid beat; otherwise pre-roll it so
        // its first beat lands exactly on mixStart.
        let leadIn = plan.inStart / rateB
        let remaining = max(0, plan.mixStart - deckA.contentTime)
        let startPos = remaining > leadIn
            ? plan.inStart
            : max(0, plan.inStart - remaining * rateB)
        let startAt = plan.mixStart - (plan.inStart - startPos) / rateB
        let deck = AutomixDeck()
        deck.pcm = incoming
        deck.rate = plan.rateB
        deck.position = max(0, startPos) * sr
        deck.configureFilters(sampleRate: sr)
        deck.playing = false
        deck.deckGain = targetB
        deckB = deck
        armedBlend = ArmedBlend(
            plan: plan,
            nextTrackID: nextTrackID,
            targetA: targetA,
            targetB: targetB,
            startAt: startAt,
            started: false
        )
        return true
    }

    func hasPrepared(_ trackID: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return prepared[trackID] != nil
    }

    func abortBlend(restoreGain: Bool) {
        lock.lock(); defer { lock.unlock() }
        armedBlend = nil
        let sr = renderSampleRate
        deckB = AutomixDeck()
        deckB.configureFilters(sampleRate: sr)
        guard restoreGain else { return }
        deckA.resetBandState()
        let from = currentActiveGainLocked()
        gainRamp = GainRamp(
            from: from,
            to: activeTargetGain,
            startClock: clockFrames / sr,
            duration: 0.15
        )
    }

    func play() {
        lock.lock()
        guard deckA.pcm != nil else { lock.unlock(); return }
        running = true
        deckA.playing = true
        if armedBlend?.started == true {
            deckB.playing = true
        }
        lock.unlock()
        try? ensureEngine()
    }

    func pause() {
        lock.lock()
        running = false
        deckA.playing = false
        deckB.playing = false
        lock.unlock()
    }

    func stop() {
        if engine.isRunning { engine.stop() }
        lock.lock()
        running = false
        let sr = renderSampleRate
        deckA = AutomixDeck()
        deckA.configureFilters(sampleRate: sr)
        deckB = AutomixDeck()
        deckB.configureFilters(sampleRate: sr)
        armedBlend = nil
        prepared.removeAll()
        preparedOrder.removeAll()
        preparing.removeAll()
        gainRamp = nil
        endedNotified = false
        lock.unlock()
    }

    func seek(to seconds: Double) {
        lock.lock(); defer { lock.unlock() }
        let sr = renderSampleRate
        armedBlend = nil
        deckB = AutomixDeck()
        deckB.configureFilters(sampleRate: sr)
        let clamped = max(0, min(seconds, durationLocked()))
        deckA.position = clamped * sr
        deckA.lowPassL.reset(); deckA.lowPassR.reset()
        deckA.highPassL.reset(); deckA.highPassR.reset()
        deckA.sweepL.reset(); deckA.sweepR.reset()
        deckA.resetBandState()
        if running { deckA.playing = true }
        endedNotified = false
        loudnessSumSquares = 0
        loudnessSamples = 0
    }

    func setOutputVolume(_ volume: Float) {
        let clamped = max(0, min(1, volume))
        lock.lock()
        outputVolume = clamped
        lock.unlock()
        engine.mainMixerNode.outputVolume = clamped
    }

    /// The transport volume, so loudness measurement can scale it out like
    /// the desktop analyser does.
    var currentOutputVolume: Float {
        lock.lock(); defer { lock.unlock() }
        return outputVolume
    }

    func rampActiveGain(to target: Double, over duration: Double) {
        lock.lock(); defer { lock.unlock() }
        activeTargetGain = target
        let from = currentActiveGainLocked()
        if duration <= 0 {
            activeGain = target
            gainRamp = nil
            return
        }
        gainRamp = GainRamp(
            from: from,
            to: target,
            startClock: clockFrames / renderSampleRate,
            duration: duration
        )
    }

    func setActiveTargetGain(_ target: Double, ramp: Double?) {
        rampActiveGain(to: target, over: ramp ?? 0)
    }

    /// Returns the mean square of the active deck output once at least one
    /// 2048-sample window has been collected, then resets the counter.
    func consumeLoudnessWindow() -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard loudnessSamples >= 2048 else { return nil }
        let mean = loudnessSumSquares / Double(loudnessSamples)
        loudnessSumSquares = 0
        loudnessSamples = 0
        return mean
    }

    private func currentActiveGainLocked() -> Double {
        guard let ramp = gainRamp else { return activeGain }
        let clock = clockFrames / renderSampleRate
        return max(0, ramp.value(at: clock).value)
    }

    private func ensureEngine() throws {
        if sourceNode != nil {
            if !engine.isRunning {
                try engine.start()
            }
            return
        }
        let sr = renderSampleRate
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sr,
            channels: 2,
            interleaved: false
        ) else {
            throw NSError(domain: "AutomixEngine", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Cannot build the audio format."
            ])
        }
        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self else { return noErr }
            return self.render(frameCount: Int(frameCount), audioBufferList: audioBufferList)
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = outputVolume
        engine.prepare()
        try engine.start()
        sourceNode = node
    }

    private func render(
        frameCount: Int,
        audioBufferList: UnsafeMutablePointer<AudioBufferList>
    ) -> OSStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard let leftPtr = buffers.count > 0
            ? buffers[0].mData?.assumingMemoryBound(to: Float.self)
            : nil
        else { return noErr }
        let rightPtr: UnsafeMutablePointer<Float>? = buffers.count > 1
            ? buffers[1].mData?.assumingMemoryBound(to: Float.self)
            : nil
        for i in 0..<frameCount {
            leftPtr[i] = 0
            rightPtr?[i] = 0
        }
        lock.lock()
        defer { lock.unlock() }
        let sr = renderSampleRate
        guard running, deckA.pcm != nil else { return noErr }

        // Finish the blend when the outgoing deck reaches mixEnd or ends.
        if let blend = armedBlend, blend.started {
            let aTime = deckA.contentTime
            if aTime >= blend.plan.mixEnd - 0.06 || deckA.ended {
                finishBlendInRender()
            }
        }

        // Start the incoming deck on the audio clock early enough that its
        // first grid beat lands on mixStart. If an armed blend never starts
        // within 0.5 s of mixStart, abort it and let the plain fade take over
        // (desktop automixTick rule).
        if let blend = armedBlend, !blend.started {
            let aTime = deckA.contentTime
            if aTime >= blend.plan.mixStart + 0.5 {
                armedBlend = nil
                deckB = AutomixDeck()
                deckB.configureFilters(sampleRate: sr)
                deckA.resetBandState()
                let from = currentActiveGainLocked()
                gainRamp = GainRamp(
                    from: from,
                    to: activeTargetGain,
                    startClock: clockFrames / sr,
                    duration: 0.15
                )
                DispatchQueue.main.async { [weak self] in
                    self?.onBlendAborted?()
                }
            } else if aTime >= blend.startAt - 0.02 {
                deckB.playing = true
                var updated = blend
                updated.started = true
                armedBlend = updated
            }
        }

        let blending = armedBlend?.started == true
        if blending, let blend = armedBlend {
            let elapsedB = deckB.contentTime - blend.plan.inStart
            let x = max(0, min(1, elapsedB / max(0.001, blend.plan.blendSeconds)))
            let angle = x * Double.pi / 2
            let half = max(0, x - 0.5) * Double.pi
            deckA.highGain = pow(cos(angle), 4)
            deckA.lowGain = x < 0.5 ? 1 : cos(half)
            deckB.highGain = sin(angle)
            deckB.lowGain = x < 0.5 ? 0 : sin(half)
            deckA.deckGain = blend.targetA
            deckB.deckGain = blend.targetB
            let sweepElapsed = x * blend.plan.blendSeconds
            deckA.sweepHz = Automix.sweepFrequency(
                elapsed: sweepElapsed,
                curveStart: 0,
                blendSeconds: blend.plan.blendSeconds
            )
        } else {
            if let ramp = gainRamp {
                let clock = clockFrames / sr
                let result = ramp.value(at: clock)
                activeGain = result.value
                if result.done {
                    activeGain = ramp.to
                    gainRamp = nil
                }
            }
            deckA.deckGain = activeGain
            deckA.lowGain = 1
            deckA.highGain = 1
            deckA.sweepHz = 20_000
        }

        if abs(deckA.sweepHz - deckA.appliedSweepHz) > 1 {
            deckA.updateSweep(sampleRate: sr)
        }
        if abs(deckB.sweepHz - deckB.appliedSweepHz) > 1 {
            deckB.updateSweep(sampleRate: sr)
        }

        var sumSquares = 0.0
        var sampleCount = 0
        for i in 0..<frameCount {
            var outL = 0.0
            var outR = 0.0
            if deckA.playing {
                let input = deckA.sample()
                if input.0 != 0 || input.1 != 0 {
                    let processed = deckA.process(input.0, input.1)
                    outL += processed.0
                    outR += processed.1
                    sumSquares += processed.0 * processed.0 + processed.1 * processed.1
                    sampleCount += 2
                }
            }
            if deckB.playing {
                let input = deckB.sample()
                if input.0 != 0 || input.1 != 0 {
                    let processed = deckB.process(input.0, input.1)
                    outL += processed.0
                    outR += processed.1
                }
            }
            leftPtr[i] = Float(outL)
            rightPtr?[i] = Float(outR)
        }
        loudnessSumSquares += sumSquares
        loudnessSamples += sampleCount
        clockFrames += Double(frameCount)

        // Track end without a started blend. Notify the main thread once.
        let blendStarted = armedBlend?.started == true
        if !blendStarted, deckA.pcm != nil, deckA.ended, !endedNotified {
            endedNotified = true
            armedBlend = nil
            DispatchQueue.main.async { [weak self] in
                self?.onEnded?()
            }
        }
        return noErr
    }

    private func finishBlendInRender() {
        guard let blend = armedBlend else { return }
        let oldA = deckA
        let newA = deckB
        oldA.pcm = nil
        oldA.playing = false
        newA.playing = true
        newA.resetBandState()
        newA.deckGain = blend.targetB
        newA.lowGain = 1
        newA.highGain = 1
        newA.sweepHz = 20_000
        deckA = newA
        deckB = oldA
        armedBlend = nil
        activeTargetGain = blend.targetB
        activeGain = blend.targetB
        gainRamp = nil
        endedNotified = false
        loudnessSumSquares = 0
        loudnessSamples = 0
        let resumeAt = newA.contentTime
        DispatchQueue.main.async { [weak self] in
            self?.onBlendFinished?(resumeAt)
        }
    }
}
