import Combine
import CoreText
import QuartzCore
import SwiftUI
import UIKit

/// Owns the follow toggle for the toolbar. The canvas reports drag-driven
/// pauses and auto-resumes here, so the toolbar icon stays in step without
/// the lyric sheet redrawing on frame work.
final class LyricsRendererHandle: ObservableObject {
    @Published private(set) var isFollowing = true
    weak var renderer: LinerLyricsCanvasView?

    @MainActor
    func attach(_ renderer: LinerLyricsCanvasView) {
        self.renderer = renderer
        renderer.setFollowing(isFollowing)
    }

    @MainActor
    func setFollowing(_ value: Bool) {
        if let renderer {
            renderer.setFollowing(value)
        } else if isFollowing != value {
            isFollowing = value
        }
    }

    @MainActor
    func rendererDidChangeFollowing(_ value: Bool) {
        if isFollowing != value {
            isFollowing = value
        }
    }

    /// Wakes the canvas after a seek or a play/pause change without making
    /// the whole lyric sheet redraw.
    @MainActor
    func wake() {
        renderer?.wake(force: true)
    }
}

/// The SwiftUI wrapper around the canvas lyrics renderer. It only bridges
/// configuration and the tap-to-seek callback; the canvas reads the audio
/// clock itself so no SwiftUI view body is re-evaluated per frame.
struct LinerLyricsView: UIViewRepresentable {
    let document: LyricsDocument
    let trackID: UUID
    let delay: Double
    let reduceMotion: Bool
    let isPlaying: Bool
    let handle: LyricsRendererHandle
    let timeProvider: @MainActor () -> (time: Double, playing: Bool)
    let onSeek: @MainActor (Double) -> Void

    func makeUIView(context: Context) -> LinerLyricsCanvasView {
        let view = LinerLyricsCanvasView()
        configure(view)
        handle.attach(view)
        return view
    }

    func updateUIView(_ view: LinerLyricsCanvasView, context: Context) {
        configure(view)
    }

    func dismantleUIView(_ view: LinerLyricsCanvasView, coordinator: ()) {
        view.shutdown()
    }

    private func configure(_ view: LinerLyricsCanvasView) {
        let handle = handle
        view.configure(
            document: document,
            signature: LinerLyricsCanvasView.signature(for: document, trackID: trackID),
            delay: delay,
            reduceMotion: reduceMotion,
            isPlaying: isPlaying,
            timeProvider: timeProvider,
            onSeek: onSeek,
            onFollowingChange: { [weak handle] value in
                handle?.rendererDidChangeFollowing(value)
            }
        )
    }
}

/// The Core Graphics lyrics renderer, ported from Liner's canvas engine.
///
/// All lyric drawing lives in one `draw(_:)` pass. Lines that are not singing
/// are drawn once and cached as small images, so a steady lyric sheet is
/// mostly a handful of bitmap blits; only the live line repaints each frame.
/// A display link runs only while a sweep, glide, fling or edge-fog transition
/// is moving, and otherwise a 20 Hz timer checks for the next event.
@MainActor
final class LinerLyricsCanvasView: UIView {
    private static let bitmapPad: CGFloat = 24
    private static let freeScrollWindow: TimeInterval = 6

    /// Matches the previous SwiftUI lyrics screen: 29 pt semibold serif,
    /// -0.35 tracking, 6 pt line spacing, 10 pt row padding, a 2 pt active
    /// capsule with a 12 pt gap, and a 24 pt page margin.
    private struct Typography {
        private let spec = OldLyricsTypography.shared

        var size: CGFloat { CGFloat(spec.fontSize) }
        var lineSpacing: CGFloat { CGFloat(spec.lineSpacing) }
        var paddingY: CGFloat { CGFloat(spec.rowPaddingY) }
        var sideInset: CGFloat { CGFloat(spec.pageMargin) }
        var capsuleWidth: CGFloat { CGFloat(spec.capsuleWidth) }
        var capsuleGap: CGFloat { CGFloat(spec.capsuleGap) }
        var capsuleHeight: CGFloat { CGFloat(spec.capsuleHeight) }
        var capsuleTop: CGFloat { CGFloat(spec.capsuleTop) }
        var topInset: CGFloat { CGFloat(spec.topInset) }
        var activeScaleBoost: CGFloat { CGFloat(spec.activeScaleBoost) }
        var letterScaleBoost: CGFloat { CGFloat(spec.letterScaleBoost) }
        var wordScaleBoost: CGFloat { CGFloat(spec.wordScaleBoost) }
        var tracking: CGFloat { CGFloat(spec.tracking) }
        var wordSpacing: CGFloat { CGFloat(spec.wordSpacing) }
        var inactiveOpacity: CGFloat { CGFloat(spec.inactiveOpacity) }
        var activeOpacity: CGFloat { CGFloat(spec.activeOpacity) }
        var karaokeLead: Double { spec.karaokeLead }

        var mainKey: String { "main" }
        var frameLeft: CGFloat { sideInset }

        func fontKey(background: Bool) -> String { mainKey }

        /// SwiftUI's `.system(size: 29, weight: .semibold, design: .serif)`.
        /// Keep one UIFont object and use it for both measuring and drawing,
        /// so the canvas letters match the old Text view exactly.
        private static let mainFont: UIFont = {
            let base = UIFont.systemFont(ofSize: 29, weight: .semibold)
            guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
            return UIFont(descriptor: descriptor, size: 29)
        }()

        func uiFont(for key: String) -> UIFont {
            Self.mainFont
        }
    }

    private struct CachedTextLine {
        let line: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let font: CTFont
    }

    private struct PlacedToken {
        let token: LinerLyricToken
        let x: CGFloat
        let baseline: CGFloat
        let width: CGFloat
        let fontKey: String
    }

    private struct PlainRow {
        let line: CTLine
        let width: CGFloat
    }

    private struct KaraokeLetterBox {
        let character: String
        let width: CGFloat
        let start: Double
        let end: Double
        let scales: Bool
    }

    private struct KaraokePiece {
        let text: String
        let start: Double
        let end: Double
        let spaceAfter: Bool
        let complexScript: Bool
        let isRightToLeft: Bool
        let letters: [KaraokeLetterBox]
        let wordWidth: CGFloat
        let totalWidth: CGFloat
    }

    private struct PlacedKaraokePiece {
        let piece: KaraokePiece
        let x: CGFloat
        let row: Int
    }

    private struct KaraokeLayout {
        let pieces: [PlacedKaraokePiece]
        let rows: Int
        let height: CGFloat
    }

    private struct LayoutLine {
        let index: Int
        let line: LinerLyricLine
        let top: CGFloat
        let height: CGFloat
        let plainRows: [PlainRow]
        let karaoke: KaraokeLayout?
        let wordTimed: Bool
        let plainTextHeight: CGFloat
        let karaokeTextHeight: CGFloat?
    }

    private struct VisibleLine {
        let index: Int
        let y: CGFloat
        let live: Bool
        let stateKey: String
    }

    private struct CachedLineImage {
        let key: String
        let image: UIImage
        let width: CGFloat
        let height: CGFloat
        let scale: CGFloat
    }

    private let typography = Typography()
    private var model = LinerLyricsModel()
    private var plainTexts: [String] = []
    private var wordLines: [[LyricWord]] = []
    private var wordTimedLines: [Bool] = []
    private var sceneSignature: Int?
    private var layouts: [LayoutLine] = []
    private var boxes: [LinerLineBox] = []
    private var sceneVersion = 0

    private let motion = LinerScrollMotion()
    private let follower = LinerScrollFollower()
    private let fog = LinerEdgeFog()
    private let exitTracker = LinerExitTracker()

    private var delayMs: Double = 0
    private var reduceMotion = false
    private var wasPlaying = false
    private var timeProvider: (@MainActor () -> (time: Double, playing: Bool))?
    private var onSeek: (@MainActor (Double) -> Void)?
    private var onFollowingChange: (@MainActor (Bool) -> Void)?

    private(set) var isFollowing = true

    private var textLines: [String: CachedTextLine] = [:]
    private var ctFonts: [String: CTFont] = [:]
    private var fontMetrics: [String: (ascent: CGFloat, descent: CGFloat, lineHeight: CGFloat)] = [:]
    private var glyphPaths: [String: CGPath] = [:]
    private var bitmapCache: [Int: CachedLineImage] = [:]
    private var baseImage: UIImage?
    private var baseImageKey = ""
    private var renderMoving = false

    private var lastLayoutSize: CGSize = .zero
    private var lastDrawnSignature = ""
    private var renderTimeMs: Double = 0
    private var renderNowMs: Double = 0
    private var renderVisible: [VisibleLine] = []
    private var lastAccessibilityLine = -1

    private var displayLink: CADisplayLink?
    private var pollTimer: Timer?
    private var lastTickNow: Double?
    private var decelerationVelocity: Double = 0
    private var isDragging = false
    private var resumeWorkItem: DispatchWorkItem?

    // MARK: - Lifecycle

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        clipsToBounds = true
        isMultipleTouchEnabled = false
        isAccessibilityElement = true
        accessibilityLabel = "Lyrics"

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        addGestureRecognizer(tap)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
        pollTimer?.invalidate()
        resumeWorkItem?.cancel()
        NotificationCenter.default.removeObserver(self)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if bounds.width > 0, layouts.isEmpty { relayout() }
            snapFollow()
            wake(force: true)
        } else {
            stopEngine()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            relayout()
            snapFollow()
            wake(force: true)
        }
    }

    /// Called when the SwiftUI sheet goes away. Stops every timer and link and
    /// drops the clock so the canvas cannot keep running in the background.
    func shutdown() {
        stopEngine()
        timeProvider = nil
        onSeek = nil
        onFollowingChange = nil
        bitmapCache.removeAll()
        baseImage = nil
        baseImageKey = ""
    }

    @objc private func appDidEnterBackground() {
        stopEngine()
    }

    @objc private func appWillEnterForeground() {
        lastTickNow = nil
        wake(force: true)
    }

    private func stopEngine() {
        stopDisplayLink()
        stopPoll()
        cancelFollowResume()
        lastTickNow = nil
        decelerationVelocity = 0
        isDragging = false
    }

    // MARK: - Configuration

    func configure(
        document: LyricsDocument,
        signature: Int,
        delay: Double,
        reduceMotion: Bool,
        isPlaying: Bool,
        timeProvider: @escaping @MainActor () -> (time: Double, playing: Bool),
        onSeek: @escaping @MainActor (Double) -> Void,
        onFollowingChange: @escaping @MainActor (Bool) -> Void
    ) {
        self.timeProvider = timeProvider
        self.onSeek = onSeek
        self.onFollowingChange = onFollowingChange

        let nextDelayMs = delay * 1000
        let delayChanged = delayMs != nextDelayMs
        delayMs = nextDelayMs
        let motionChanged = self.reduceMotion != reduceMotion
        self.reduceMotion = reduceMotion
        let playingChanged = wasPlaying != isPlaying
        wasPlaying = isPlaying

        if sceneSignature != signature {
            sceneSignature = signature
            model = Self.buildModel(document)
            plainTexts = document.lines.map(\.text)
            wordLines = document.lines.map(\.words)
            wordTimedLines = document.lines.map { !$0.words.isEmpty }
            exitTracker.reset()
            cancelFollowResume()
            decelerationVelocity = 0
            isDragging = false
            let wasFollowing = isFollowing
            isFollowing = true
            if !wasFollowing { onFollowingChange(true) }
            relayout()
            snapFollow()
            wake(force: true)
            return
        }

        if delayChanged || motionChanged || playingChanged {
            if (!isPlaying || reduceMotion), isFollowing {
                follower.reset()
                snapFollow()
            }
            wake(force: true)
        }
    }

    static func signature(for document: LyricsDocument, trackID: UUID) -> Int {
        var hasher = Hasher()
        hasher.combine(trackID)
        hasher.combine(document.isSynced)
        hasher.combine(document.lines.count)
        for line in document.lines {
            hasher.combine(line.id)
            hasher.combine(line.timestamp)
            hasher.combine(line.end)
            hasher.combine(line.text)
            for word in line.words {
                hasher.combine(word.id)
                hasher.combine(word.text)
                hasher.combine(word.start)
                hasher.combine(word.end)
            }
        }
        return hasher.finalize()
    }

    private static func buildModel(_ document: LyricsDocument) -> LinerLyricsModel {
        let inputs = document.lines.map { line in
            LinerLineInput(
                text: line.text,
                startMs: line.timestamp.map { $0 * 1000 },
                endMs: line.end.map { $0 * 1000 },
                words: line.words.map { word in
                    LinerWordInput(
                        text: word.text,
                        startMs: word.start * 1000,
                        endMs: word.end.map { $0 * 1000 }
                    )
                }
            )
        }
        return LinerLyricsBuilder.build(inputs)
    }

    // MARK: - Follow control

    func setFollowing(_ value: Bool) {
        if value {
            follow()
            return
        }
        cancelFollowResume()
        decelerationVelocity = 0
        isDragging = false
        setFollowingInternal(false, notify: true)
        wake(force: true)
    }

    private func setFollowingInternal(_ value: Bool, notify: Bool) {
        guard isFollowing != value else { return }
        isFollowing = value
        if notify { onFollowingChange?(value) }
    }

    private func follow() {
        cancelFollowResume()
        decelerationVelocity = 0
        let changed = !isFollowing
        isFollowing = true
        follower.reset()
        if changed { onFollowingChange?(true) }
        wake(force: true)
    }

    private func cancelFollowResume() {
        resumeWorkItem?.cancel()
        resumeWorkItem = nil
    }

    private func scheduleFollowResume() {
        cancelFollowResume()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.resumeWorkItem = nil
                guard self.window != nil, !self.isDragging, !self.isFollowing else { return }
                self.follow()
            }
        }
        resumeWorkItem = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.freeScrollWindow,
            execute: item
        )
    }

    // MARK: - Layout

    private func relayout() {
        guard bounds.width > 0 else {
            layouts = []
            boxes = []
            motion.setMax(0)
            return
        }
        sceneVersion &+= 1
        let width = bounds.width
        let height = bounds.height
        let frameWidth = max(1, width - typography.frameLeft - typography.sideInset)
        let mainMetrics = metrics(forKey: typography.mainKey)
        let lineHeight = mainMetrics.lineHeight

        var top = typography.topInset
        var nextLayouts: [LayoutLine] = []
        nextLayouts.reserveCapacity(model.lines.count)

        for (index, line) in model.lines.enumerated() {
            let rawText: String
            if plainTexts.indices.contains(index) {
                rawText = plainTexts[index]
            } else {
                rawText = line.tokens.map(\.text).joined()
            }
            let rows = plainRows(for: rawText, width: frameWidth)
            let plainRowCount = max(rows.count, 1)
            let plainTextHeight = CGFloat(plainRowCount) * lineHeight
                + CGFloat(max(0, plainRowCount - 1)) * typography.lineSpacing

            let wordTimed = wordTimedLines.indices.contains(index) && wordTimedLines[index]
            let karaoke = wordTimed
                ? buildKaraokeLayout(index: index, maxWidth: frameWidth, lineHeight: lineHeight)
                : nil
            let karaokeTextHeight = karaoke?.height
            let textHeight = max(plainTextHeight, karaokeTextHeight ?? 0)
            let rowHeight = typography.paddingY * 2 + textHeight
            nextLayouts.append(
                LayoutLine(
                    index: index,
                    line: line,
                    top: top,
                    height: rowHeight,
                    plainRows: rows,
                    karaoke: karaoke,
                    wordTimed: wordTimed,
                    plainTextHeight: plainTextHeight,
                    karaokeTextHeight: karaokeTextHeight
                )
            )
            top += rowHeight
        }

        layouts = nextLayouts
        boxes = nextLayouts.map {
            LinerLineBox(top: Double($0.top), height: Double($0.height), line: $0.line)
        }
        motion.setMax(
            LinerScrollPlan.maxScroll(boxes: boxes, viewportHeight: Double(height))
        )
        follower.reset()
        bitmapCache.removeAll(keepingCapacity: true)
        baseImage = nil
        baseImageKey = ""
        lastDrawnSignature = ""
    }

    /// Same attributed text the old SwiftUI Text and karaoke words used, with
    /// the exact same UIFont object and tracking value.
    private func makeAttributedLine(_ text: String, tracking: CGFloat) -> NSAttributedString {
        // Use the same CTFont object for the line runs and the glyph paths.
        // Mixing a UIFont attribute with a different CTFont when building the
        // path can pair a run's glyph IDs with the wrong font.
        let font = ctFont(forKey: typography.mainKey)
        let fontAttribute = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorAttribute = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
        let kernAttribute = NSAttributedString.Key(kCTKernAttributeName as String)
        return NSAttributedString(
            string: text,
            attributes: [
                fontAttribute: font,
                colorAttribute: true,
                kernAttribute: tracking
            ]
        )
    }

    /// Wraps a plain lyric line with CoreText's word wrapping at the old text
    /// column width, so the same words break on the same rows as SwiftUI Text.
    private func plainRows(for text: String, width: CGFloat) -> [PlainRow] {
        let attributed = makeAttributedLine(text, tracking: typography.tracking)
        guard attributed.length > 0 else { return [] }
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var rows: [PlainRow] = []
        var start = 0
        while start < attributed.length {
            var count = CTTypesetterSuggestLineBreak(typesetter, start, Double(width))
            if count <= 0 { count = 1 }
            let line = CTTypesetterCreateLine(
                typesetter,
                CFRange(location: start, length: count)
            )
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            rows.append(PlainRow(line: line, width: lineWidth))
            start += count
        }
        return rows
    }

    /// Builds the active word-synced line the same way the old KaraokeLine
    /// and WordFlowLayout did: whole words wrap at the text column width,
    /// letters sit -0.35 apart, and a word with a space keeps a 7.54 pt gap.
    private func buildKaraokeLayout(
        index: Int,
        maxWidth: CGFloat,
        lineHeight: CGFloat
    ) -> KaraokeLayout? {
        guard wordLines.indices.contains(index), !wordLines[index].isEmpty else { return nil }
        let words = wordLines[index]
        var pieces: [KaraokePiece] = []
        pieces.reserveCapacity(words.count)

        for (wordIndex, word) in words.enumerated() {
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let nextStart = wordIndex + 1 < words.count ? words[wordIndex + 1].start : nil
            let end = word.end ?? nextStart ?? (word.start + 0.4)
            let spaced = word.text.last?.isWhitespace == true
                || (wordIndex + 1 < words.count
                    && words[wordIndex + 1].text.first?.isWhitespace == true)
            let text = trimmed.isEmpty ? word.text : trimmed
            let span = max(end, word.start + 0.08)

            let characters = Array(text)
            let letters: [KaraokeLetterBox]
            if characters.isEmpty {
                letters = []
            } else {
                let step = span / Double(characters.count)
                letters = characters.enumerated().map { letterIndex, character in
                    let characterText = String(character)
                    let letterWidth = cachedLine(for: characterText, tracking: 0).width
                    return KaraokeLetterBox(
                        character: characterText,
                        width: letterWidth,
                        start: word.start + step * Double(letterIndex),
                        end: word.start + step * Double(letterIndex + 1),
                        scales: character.isLetter || character.isNumber
                    )
                }
            }

            let complex = Self.isComplexScript(text)
            let wordWidth: CGFloat
            if complex {
                wordWidth = cachedLine(for: text, tracking: typography.tracking).width
            } else {
                wordWidth = letters.reduce(0) { $0 + $1.width }
                    + CGFloat(max(0, letters.count - 1)) * typography.tracking
            }
            let totalWidth = wordWidth + (spaced ? typography.wordSpacing : 0)
            pieces.append(
                KaraokePiece(
                    text: text,
                    start: word.start,
                    end: span,
                    spaceAfter: spaced,
                    complexScript: complex,
                    isRightToLeft: Self.isRightToLeftText(text),
                    letters: letters,
                    wordWidth: wordWidth,
                    totalWidth: totalWidth
                )
            )
        }

        var placed: [PlacedKaraokePiece] = []
        placed.reserveCapacity(pieces.count)
        var x: CGFloat = 0
        var row = 0
        for piece in pieces {
            if x > 0, x + piece.totalWidth > maxWidth {
                row += 1
                x = 0
            }
            placed.append(PlacedKaraokePiece(piece: piece, x: x, row: row))
            x += piece.totalWidth
        }
        let rows = row + 1
        let height = CGFloat(rows) * lineHeight
            + CGFloat(max(0, rows - 1)) * typography.lineSpacing
        return KaraokeLayout(pieces: placed, rows: rows, height: height)
    }

    private static func isComplexScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0590...0x08FF, 0x0900...0x0DFF, 0x0E00...0x0EFF,
                 0x0F00...0x0FFF, 0x1000...0x109F, 0x1780...0x17FF,
                 0x1800...0x18AF, 0x1B00...0x1B7F, 0xFB1D...0xFDFF,
                 0xFE70...0xFEFF:
                return true
            default:
                return false
            }
        }
    }

    private static func isRightToLeftText(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0590...0x05FF, 0x0600...0x08FF,
                 0xFB1D...0xFDFF, 0xFE70...0xFEFF:
                return true
            default:
                return false
            }
        }
    }

    private func ctFont(forKey key: String) -> CTFont {
        if let cached = ctFonts[key] { return cached }
        let uiFont = typography.uiFont(for: key)
        let font = CTFontCreateWithName(uiFont.fontName as CFString, uiFont.pointSize, nil)
        ctFonts[key] = font
        return font
    }

    private func metrics(forKey key: String) -> (ascent: CGFloat, descent: CGFloat, lineHeight: CGFloat) {
        if let cached = fontMetrics[key] { return cached }
        let uiFont = typography.uiFont(for: key)
        let next = (
            ascent: uiFont.ascender,
            descent: uiFont.descender,
            lineHeight: uiFont.lineHeight
        )
        fontMetrics[key] = next
        return next
    }

    /// Creates a text line with the one shared UIFont, optional tracking, and
    /// context-colour drawing so the canvas paints white text.
    private func cachedLine(for text: String, tracking: CGFloat) -> CachedTextLine {
        let key = "\(Int((tracking * 100).rounded()))|\(text)"
        if let cached = textLines[key] { return cached }
        let uiFont = typography.uiFont(for: typography.mainKey)
        let font = ctFont(forKey: typography.mainKey)
        let attributed = makeAttributedLine(text, tracking: tracking)
        let line = CTLineCreateWithAttributedString(attributed)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let cached = CachedTextLine(
            line: line,
            width: width,
            ascent: uiFont.ascender,
            descent: uiFont.descender,
            font: font
        )
        if textLines.count > 4000 {
            textLines.removeAll(keepingCapacity: true)
        }
        textLines[key] = cached
        return cached
    }

    private func textLine(for text: String, fontKey: String) -> CachedTextLine {
        cachedLine(for: text, tracking: typography.tracking)
    }

    // MARK: - Clock and frame loop

    private func currentSample() -> (timeMs: Double, playing: Bool) {
        let sample = timeProvider?() ?? (time: 0, playing: false)
        return (
            timeMs: sample.time * 1000 + model.shiftMs - delayMs,
            playing: sample.playing
        )
    }

    private func snapFollow() {
        follower.reset()
        guard isFollowing, !boxes.isEmpty, bounds.height > 0 else { return }
        let timeMs = currentSample().timeMs
        let now = CACurrentMediaTime() * 1000
        renderTimeMs = timeMs
        renderNowMs = now
        follower.apply(
            motion: motion,
            boxes: boxes,
            timeMs: timeMs,
            viewportHeight: Double(bounds.height),
            now: nil
        )
    }

    func wake(force: Bool = false) {
        guard window != nil else { return }
        if bounds.width > 0, layouts.isEmpty {
            relayout()
            snapFollow()
        }
        tick(force: force)
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(displayLinkFired(_:)))
        // 60 frames a second is smooth for text and much cheaper than driving
        // a full canvas at 120 on a ProMotion phone.
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        tick()
    }

    private func schedulePoll(playing: Bool) {
        guard pollTimer == nil, window != nil else { return }
        let interval: TimeInterval = playing ? 1.0 / 30.0 : 0.2
        let timer = Timer(
            timeInterval: interval,
            target: self,
            selector: #selector(pollFired(_:)),
            userInfo: nil,
            repeats: false
        )
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPoll() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    @objc private func pollFired(_ timer: Timer) {
        pollTimer = nil
        tick()
    }

    private func tick(force: Bool = false) {
        guard window != nil, bounds.width > 0, !boxes.isEmpty else { return }
        let now = CACurrentMediaTime() * 1000
        let sample = currentSample()
        let timeMs = sample.timeMs
        let viewportHeight = Double(bounds.height)
        renderTimeMs = timeMs
        renderNowMs = now

        if isFollowing {
            // Reduce Motion and a paused player jump to the new line instead
            // of gliding line by line.
            follower.apply(
                motion: motion,
                boxes: boxes,
                timeMs: timeMs,
                viewportHeight: viewportHeight,
                now: (reduceMotion || !sample.playing) ? nil : now
            )
        }

        if decelerationVelocity != 0 {
            let delta = lastTickNow.map { max(8, min(now - $0, 34)) } ?? 16
            let hitEdge = motion.scrollBy(decelerationVelocity * delta)
            decelerationVelocity *= exp(-delta / 500)
            if hitEdge || abs(decelerationVelocity) < 0.005 {
                decelerationVelocity = 0
            }
        }

        let elapsedMs = lastTickNow.map { max(0, min(now - $0, 100)) } ?? 16
        lastTickNow = now
        motion.step(now: now, elapsedMs: elapsedMs)

        fog.track(atTop: motion.atTop(), atBottom: motion.atBottom(), now: now)
        let visible = visibleLines(now: now, timeMs: timeMs)
        let animating = sample.playing && model.timed && visible.contains { $0.live }
        let moving = motion.isMoving() || decelerationVelocity != 0 || isDragging
        let fogMoving = fog.isMoving(now: now)
        renderMoving = moving
        let signature = renderSignature(visible: visible, now: now)
        let scale = contentScaleFactor > 0 ? contentScaleFactor : 2
        let nextBaseKey = baseKey(visible: visible, scale: scale)
        let baseChanged = nextBaseKey != baseImageKey

        if force || animating || moving || fogMoving || signature != lastDrawnSignature {
            lastDrawnSignature = signature
            renderVisible = visible
            renderTimeMs = timeMs
            renderNowMs = now
            updateAccessibility(timeMs: timeMs)
            if !moving && !fogMoving && !baseChanged,
               let liveRect = liveDirtyRect(visible: visible) {
                setNeedsDisplay(liveRect)
            } else {
                setNeedsDisplay(bounds)
            }
        }

        if moving || fogMoving || animating {
            stopPoll()
            startDisplayLink()
        } else {
            stopDisplayLink()
            if sample.playing {
                schedulePoll(playing: true)
            } else {
                // A paused sheet runs no timer. A seek wakes it through the
                // small observer in LyricsView.
                stopPoll()
            }
        }
    }

    private func updateAccessibility(timeMs: Double) {
        guard model.timed else { return }
        let line = model.lines.lastIndex { $0.startMs <= timeMs } ?? -1
        guard line != lastAccessibilityLine else { return }
        lastAccessibilityLine = line
        if line >= 0, model.lines.indices.contains(line) {
            let text = model.lines[line].tokens.map(\.text).joined()
            accessibilityValue = text.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            accessibilityValue = nil
        }
    }

    private func visibleLines(now: Double, timeMs: Double) -> [VisibleLine] {
        var result: [VisibleLine] = []
        let pad = Self.bitmapPad
        let height = bounds.height
        let scale = contentScaleFactor > 0 ? contentScaleFactor : 2
        let moving = motion.isMoving() || decelerationVelocity != 0 || isDragging
        let activeIndex = activeLineIndex(timeMs: timeMs)

        for (index, layout) in layouts.enumerated() {
            let offset = motion.offsetFor(index: index, now: now)
            let exact = CGFloat(Double(layout.top) - motion.position + offset)
            if exact + layout.height + pad < 0 || exact - pad > height { continue }

            let active = index == activeIndex
            // Only the active line changes on its own: its pop spring and, for
            // word-timed lines, the letter fill and glow. Everything else is
            // static like the old SwiftUI rows.
            let live = active
                && (activePopMoving(for: layout.line, active: true, timeMs: timeMs)
                    || (layout.wordTimed && karaokeIsAnimating(layout, timeMs: timeMs)))

            let y = (moving || offset != 0)
                ? exact
                : (exact * scale).rounded() / scale
            let state = active
                ? (layout.wordTimed ? "active-words" : "active-plain")
                : "inactive"
            result.append(
                VisibleLine(
                    index: index,
                    y: y,
                    live: live,
                    stateKey: live ? "live" : "still:\(sceneVersion):\(state)"
                )
            )
        }
        return result
    }

    private func karaokeIsAnimating(_ layout: LayoutLine, timeMs: Double) -> Bool {
        guard let karaoke = layout.karaoke else { return false }
        let time = (timeMs - model.shiftMs) / 1000 + typography.karaokeLead
        for placed in karaoke.pieces {
            let piece = placed.piece
            if piece.complexScript {
                if time > piece.start, time < piece.end + KaraokeTiming.glowTail { return true }
            } else {
                for letter in piece.letters
                where time > letter.start && time < letter.end + KaraokeTiming.glowTail {
                    return true
                }
            }
        }
        return false
    }

    private func renderSignature(visible: [VisibleLine], now: Double) -> String {
        var parts: [String] = []
        parts.reserveCapacity(visible.count + 2)
        for item in visible {
            parts.append("\(item.index)@\(Int((item.y * 4).rounded())):\(item.stateKey)")
        }
        if fog.enabled {
            let insets = fog.insets(height: Double(bounds.height), now: now)
            parts.append("f\(Int((insets.top * 4).rounded())):\(Int((insets.bottom * 4).rounded()))")
        }
        parts.append(isFollowing ? "follow" : "free")
        return parts.joined(separator: "|")
    }

    private func activeLineIndex(timeMs: Double) -> Int {
        model.lines.lastIndex { $0.startMs <= timeMs } ?? -1
    }

    private func activeScale(for line: LinerLyricLine, active: Bool, timeMs: Double) -> CGFloat {
        guard active, !reduceMotion else { return 1 }
        let elapsed = max(0, (timeMs - line.startMs) / 1000)
        let progress = LyricSettle.progress(elapsed: elapsed, spring: LyricSettle.activeSpring)
        return 1 + typography.activeScaleBoost * CGFloat(progress)
    }

    private func activePopMoving(for line: LinerLyricLine, active: Bool, timeMs: Double) -> Bool {
        guard active, !reduceMotion else { return false }
        let elapsed = (timeMs - line.startMs) / 1000
        guard elapsed >= 0, elapsed < 1.5 else { return false }
        let progress = LyricSettle.progress(elapsed: elapsed, spring: LyricSettle.activeSpring)
        return abs(progress - 1) > 0.005
    }

    // MARK: - Drawing

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        let scale = contentScaleFactor > 0 ? contentScaleFactor : 2
        context.clear(rect)

        let hasRender = renderNowMs > 0
        let now = hasRender ? renderNowMs : CACurrentMediaTime() * 1000
        let timeMs = hasRender ? renderTimeMs : currentSample().timeMs
        let visible = hasRender ? renderVisible : visibleLines(now: now, timeMs: timeMs)

        var seen = Set<Int>()
        for item in visible { seen.insert(item.index) }

        if renderMoving {
            // While the column moves every line changes place, so draw them
            // directly. A steady column uses one cached base image and only
            // repaints the live line.
            baseImage = nil
            baseImageKey = ""
            for item in visible {
                drawVisibleLine(item, in: context, timeMs: timeMs, now: now, scale: scale)
            }
        } else {
            let key = baseKey(visible: visible, scale: scale)
            if baseImage == nil || baseImageKey != key {
                baseImage = renderBaseImage(
                    visible: visible,
                    timeMs: timeMs,
                    now: now,
                    scale: scale
                )
                baseImageKey = key
            }
            baseImage?.draw(in: bounds)
            for item in visible where item.live {
                drawVisibleLine(item, in: context, timeMs: timeMs, now: now, scale: scale)
            }
        }

        drawEdgeFog(in: context, now: now)

        for key in Array(bitmapCache.keys) where !seen.contains(key) {
            bitmapCache.removeValue(forKey: key)
        }
    }

    private func drawVisibleLine(
        _ item: VisibleLine,
        in context: CGContext,
        timeMs: Double,
        now: Double,
        scale: CGFloat
    ) {
        guard layouts.indices.contains(item.index) else { return }
        let layout = layouts[item.index]
        let pad = Self.bitmapPad
        if item.live {
            drawLine(
                in: context,
                layout: layout,
                top: item.y,
                timeMs: timeMs,
                now: now,
                scale: scale
            )
        } else if let image = cachedLineImage(
            index: item.index,
            key: item.stateKey,
            layout: layout,
            timeMs: timeMs,
            now: now,
            scale: scale
        ) {
            image.draw(
                in: CGRect(
                    x: 0,
                    y: item.y - pad,
                    width: bounds.width,
                    height: layout.height + pad * 2
                )
            )
        }
    }

    private func baseKey(visible: [VisibleLine], scale: CGFloat) -> String {
        var parts = [
            "b\(sceneVersion)|\(Int(bounds.width))|\(Int(bounds.height))|\(Int(scale * 100))"
        ]
        for item in visible where !item.live {
            parts.append("\(item.index)@\(Int((item.y * 4).rounded())):\(item.stateKey)")
        }
        return parts.joined(separator: "|")
    }

    private func liveDirtyRect(visible: [VisibleLine]) -> CGRect? {
        var rect: CGRect?
        let pad = Self.bitmapPad
        for item in visible where item.live && layouts.indices.contains(item.index) {
            let layout = layouts[item.index]
            let lineRect = CGRect(
                x: 0,
                y: item.y - pad,
                width: bounds.width,
                height: layout.height + pad * 2
            )
            rect = rect.map { $0.union(lineRect) } ?? lineRect
        }
        return rect
    }

    private func renderBaseImage(
        visible: [VisibleLine],
        timeMs: Double,
        now: Double,
        scale: CGFloat
    ) -> UIImage? {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { context in
            for item in visible where !item.live {
                guard layouts.indices.contains(item.index) else { continue }
                let layout = layouts[item.index]
                let pad = Self.bitmapPad
                if let image = cachedLineImage(
                    index: item.index,
                    key: item.stateKey,
                    layout: layout,
                    timeMs: timeMs,
                    now: now,
                    scale: scale
                ) {
                    image.draw(
                        in: CGRect(
                            x: 0,
                            y: item.y - pad,
                            width: bounds.width,
                            height: layout.height + pad * 2
                        )
                    )
                }
            }
        }
    }

    private func cachedLineImage(
        index: Int,
        key: String,
        layout: LayoutLine,
        timeMs: Double,
        now: Double,
        scale: CGFloat
    ) -> UIImage? {
        let pad = Self.bitmapPad
        let width = bounds.width
        if let cached = bitmapCache[index],
           cached.key == key,
           cached.width == width,
           cached.height == layout.height,
           cached.scale == scale {
            return cached.image
        }

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: width, height: layout.height + pad * 2),
            format: format
        )
        let image = renderer.image { context in
            drawLine(
                in: context.cgContext,
                layout: layout,
                top: pad,
                timeMs: timeMs,
                now: now,
                scale: scale
            )
        }
        bitmapCache[index] = CachedLineImage(
            key: key,
            image: image,
            width: width,
            height: layout.height,
            scale: scale
        )
        return image
    }

    private func drawLine(
        in context: CGContext,
        layout: LayoutLine,
        top: CGFloat,
        timeMs: Double,
        now: Double,
        scale: CGFloat
    ) {
        let line = layout.line
        let active = layout.index == activeLineIndex(timeMs: timeMs)
        let pop = activeScale(for: line, active: active, timeMs: timeMs)
        if pop != 1 {
            let anchorX = typography.frameLeft
            let anchorY = top + layout.height / 2
            context.saveGState()
            context.translateBy(x: anchorX, y: anchorY)
            context.scaleBy(x: pop, y: pop)
            context.translateBy(x: -anchorX, y: -anchorY)
        }

        if active, layout.wordTimed, let karaoke = layout.karaoke {
            drawKaraoke(
                karaoke,
                layout: layout,
                top: top,
                timeMs: timeMs,
                in: context,
                scale: scale
            )
        } else {
            drawPlainRows(
                layout,
                top: top,
                active: active,
                in: context,
                scale: scale
            )
        }

        if pop != 1 {
            context.restoreGState()
        }
    }

    private func drawPlainRows(
        _ layout: LayoutLine,
        top: CGFloat,
        active: Bool,
        in context: CGContext,
        scale: CGFloat
    ) {
        let mainMetrics = metrics(forKey: typography.mainKey)
        let rowStep = mainMetrics.lineHeight + typography.lineSpacing
        let alpha = active ? typography.activeOpacity : typography.inactiveOpacity
        let x = typography.frameLeft
        for (rowIndex, row) in layout.plainRows.enumerated() {
            let baseline = top + typography.paddingY + mainMetrics.ascent
                + CGFloat(rowIndex) * rowStep
            let y = (baseline * scale).rounded() / scale
            drawText(row.line, x: x, y: y, alpha: alpha, in: context)
        }
    }

    private func drawKaraoke(
        _ karaoke: KaraokeLayout,
        layout: LayoutLine,
        top: CGFloat,
        timeMs: Double,
        in context: CGContext,
        scale: CGFloat
    ) {
        let mainMetrics = metrics(forKey: typography.mainKey)
        let rowStep = mainMetrics.lineHeight + typography.lineSpacing
        // Match the old KaraokeLine clock: media time plus 0.05 s lead,
        // minus the user timing delay.
        let time = (timeMs - model.shiftMs) / 1000 + typography.karaokeLead

        for placed in karaoke.pieces {
            let piece = placed.piece
            let rowTop = top + typography.paddingY + CGFloat(placed.row) * rowStep
            let baseline = ((rowTop + mainMetrics.ascent) * scale).rounded() / scale
            let x0 = typography.frameLeft + placed.x
            let phase = KaraokeTiming.phase(start: piece.start, end: piece.end, time: time)

            if piece.complexScript {
                let cached = cachedLine(for: piece.text, tracking: typography.tracking)
                let path = glyphPath(for: cached, text: piece.text, fontKey: "kt")
                let fill = wordFill(piece, phase: phase)
                let glow = wordGlow(piece, phase: phase)
                let energy = reduceMotion ? 0 : CGFloat(glow)
                let scaleFactor = 1 + typography.wordScaleBoost * energy
                let anchor = CGPoint(
                    x: x0 + cached.width / 2,
                    y: rowTop + mainMetrics.lineHeight
                )
                drawFilledLine(
                    path,
                    x: x0,
                    y: baseline,
                    width: cached.width,
                    fill: fill,
                    glow: energy,
                    scaleFactor: scaleFactor,
                    anchor: anchor,
                    in: context
                )
            } else {
                var x = x0
                for letter in piece.letters {
                    let fill = letterFill(letter, phase: phase)
                    let glow = letter.scales ? letterGlow(letter, phase: phase) : 0
                    let energy = reduceMotion ? 0 : CGFloat(glow)
                    let scaleFactor = 1 + typography.letterScaleBoost * energy
                    let anchor = CGPoint(
                        x: x + letter.width / 2,
                        y: rowTop + mainMetrics.lineHeight
                    )
                    let cached = cachedLine(for: letter.character, tracking: 0)
                    let path = glyphPath(for: cached, text: letter.character, fontKey: "k0")
                    drawFilledLine(
                        path,
                        x: x,
                        y: baseline,
                        width: letter.width,
                        fill: fill,
                        glow: energy,
                        scaleFactor: scaleFactor,
                        anchor: anchor,
                        in: context
                    )
                    // HStack(spacing: -0.35) between letters.
                    x += letter.width + typography.tracking
                }
            }
        }
    }

    /// Draws one glyph outline twice: a dim base and a bright copy clipped to
    /// the glyph and revealed from the leading edge. Clipping the outline is
    /// reliable on both UIKit and bitmap contexts.
    private func drawFilledLine(
        _ path: CGPath,
        x: CGFloat,
        y: CGFloat,
        width: CGFloat,
        fill: Double,
        glow: CGFloat,
        scaleFactor: CGFloat,
        anchor: CGPoint,
        in context: CGContext
    ) {
        guard !path.isEmpty else { return }
        context.saveGState()
        if scaleFactor != 1 {
            context.translateBy(x: anchor.x, y: anchor.y)
            context.scaleBy(x: scaleFactor, y: scaleFactor)
            context.translateBy(x: -anchor.x, y: -anchor.y)
        }
        if glow > 0.001 {
            context.setShadow(
                offset: .zero,
                blur: 9,
                color: UIColor.white.withAlphaComponent(0.58 * glow).cgColor
            )
        }
        context.saveGState()
        context.translateBy(x: x, y: y)
        context.addPath(path)
        context.setFillColor(UIColor.white.withAlphaComponent(typography.inactiveOpacity).cgColor)
        context.fillPath()
        context.restoreGState()

        if fill > 0 {
            context.saveGState()
            context.translateBy(x: x, y: y)
            context.addPath(path)
            context.clip()
            context.setFillColor(UIColor.white.withAlphaComponent(typography.activeOpacity).cgColor)
            context.fill(
                CGRect(
                    x: 0,
                    y: -80,
                    width: max(1, CGFloat(LinerKaraokeFill.sweepWidth(totalWidth: Double(width), fraction: fill))),
                    height: 160
                )
            )
            context.restoreGState()
        }
        context.restoreGState()
    }

    private func letterFill(_ letter: KaraokeLetterBox, phase: KaraokePhase) -> Double {
        switch phase {
        case .upcoming:
            return 0
        case .finished:
            return 1
        case .live(let time):
            return LinerKaraokeFill.letterFraction(
                time: time,
                start: letter.start,
                end: letter.end
            )
        }
    }

    private func letterGlow(_ letter: KaraokeLetterBox, phase: KaraokePhase) -> Double {
        guard case .live(let time) = phase, time >= letter.start else { return 0 }
        let sung = min(
            max((time - letter.start) / max(letter.end - letter.start, 0.04), 0),
            1
        )
        let singing = time <= letter.end ? 1.0 : 0.0
        let tail = max(0, min(1, 1 - (time - letter.end) / KaraokeTiming.glowTail))
        return max(singing * (0.35 + 0.65 * sung), tail)
    }

    private func wordFill(_ piece: KaraokePiece, phase: KaraokePhase) -> Double {
        switch phase {
        case .upcoming:
            return 0
        case .finished:
            return 1
        case .live(let time):
            return LinerKaraokeFill.wordFraction(
                time: time,
                start: piece.start,
                end: piece.end
            )
        }
    }

    private func wordGlow(_ piece: KaraokePiece, phase: KaraokePhase) -> Double {
        guard case .live(let time) = phase, time >= piece.start else { return 0 }
        if time <= piece.end {
            return 0.35 + 0.65 * wordFill(piece, phase: phase)
        }
        return max(0, min(1, 1 - (time - piece.end) / KaraokeTiming.glowTail))
    }

    private func drawToken(
        in context: CGContext,
        placed: PlacedToken,
        y: CGFloat,
        baseAlpha: CGFloat,
        highlight: LinerTokenHighlight?,
        rtl: Bool,
        scale: CGFloat
    ) {
        let cached = textLine(for: placed.token.text, fontKey: placed.fontKey)
        let x = (placed.x * scale).rounded() / scale
        drawText(cached.line, x: x, y: y, alpha: baseAlpha, in: context)

        guard let highlight, highlight.opacity > 0, highlight.clear > 0 else { return }

        let shadowed = highlight.glowRem > 0.001
        if shadowed {
            context.saveGState()
            context.setShadow(
                offset: .zero,
                blur: CGFloat(highlight.glowRem) * 12.0,
                color: UIColor.white.cgColor
            )
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }

        if highlight.solid >= 1 {
            drawText(
                cached.line,
                x: x,
                y: y,
                alpha: CGFloat(highlight.opacity),
                in: context
            )
        } else {
            drawGradientText(
                cached,
                placed: placed,
                x: x,
                y: y,
                highlight: highlight,
                rtl: rtl,
                in: context
            )
        }

        if shadowed {
            context.endTransparencyLayer()
            context.restoreGState()
        }
    }

    private func drawText(
        _ line: CTLine,
        x: CGFloat,
        y: CGFloat,
        alpha: CGFloat,
        in context: CGContext
    ) {
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: y)
        context.setFillColor(UIColor.white.withAlphaComponent(max(0, min(1, alpha))).cgColor)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func drawGradientText(
        _ cached: CachedTextLine,
        placed: PlacedToken,
        x: CGFloat,
        y: CGFloat,
        highlight: LinerTokenHighlight,
        rtl: Bool,
        in context: CGContext
    ) {
        let path = glyphPath(for: cached, text: placed.token.text, fontKey: placed.fontKey)
        guard !path.isEmpty else { return }

        context.saveGState()
        context.translateBy(x: x, y: y)
        context.addPath(path)
        context.clip()

        let width = max(1, placed.width)
        let solid = CGFloat(highlight.solid)
        let clear = CGFloat(highlight.clear) + 1 / width
        let opacity = CGFloat(highlight.opacity)
        func alphaAt(_ offset: CGFloat) -> CGFloat {
            opacity * max(0, min(1, (clear - offset) / max(1e-6, clear - solid)))
        }

        let space = CGColorSpaceCreateDeviceRGB()
        var locations: [CGFloat] = []
        var colors: [CGColor] = []
        func append(_ location: CGFloat, _ alpha: CGFloat) {
            guard let color = CGColor(
                colorSpace: space,
                components: [1, 1, 1, max(0, min(1, alpha))]
            ) else { return }
            locations.append(location)
            colors.append(color)
        }
        append(0, alphaAt(0))
        if solid > 0 && solid < 1 { append(solid, alphaAt(solid)) }
        if clear > 0 && clear < 1 { append(clear, 0) }
        append(1, alphaAt(1))

        let gradient = locations.withUnsafeBufferPointer { buffer in
            CGGradient(
                colorsSpace: space,
                colors: colors as CFArray,
                locations: buffer.baseAddress
            )
        }
        if let gradient {
            let startX = rtl ? placed.width : 0
            let endX = rtl ? 0 : placed.width
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: startX, y: 0),
                end: CGPoint(x: endX, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        context.restoreGState()
    }

    /// Builds the glyph outline once per word and reuses it every frame. The
    /// path is local to the token's baseline, so drawing only translates the
    /// context instead of rebuilding glyphs during a sweep.
    private func glyphPath(for cached: CachedTextLine, text: String, fontKey: String) -> CGPath {
        let fontName = CTFontCopyPostScriptName(cached.font) as String
        let key = "\(fontName)|\(CTFontGetSize(cached.font))|\(fontKey)|\(text)"
        if let cachedPath = glyphPaths[key] { return cachedPath }
        let path = CGMutablePath()
        guard let runs = CTLineGetGlyphRuns(cached.line) as? [CTRun] else { return path }
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            // A fallback run can use a different font than the base line.
            // Resolve each run's own font so glyph IDs always match.
            let runAttributes = CTRunGetAttributes(run) as NSDictionary
            let runFont: CTFont
            if let value = runAttributes[kCTFontAttributeName as String] {
                runFont = value as! CTFont
            } else {
                runFont = cached.font
            }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            for index in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(runFont, glyphs[index], nil) else {
                    continue
                }
                var transform = CGAffineTransform(
                    a: 1,
                    b: 0,
                    c: 0,
                    d: -1,
                    tx: positions[index].x,
                    ty: -positions[index].y
                )
                if let transformed = glyph.copy(using: &transform) {
                    path.addPath(transformed)
                }
            }
        }
        if glyphPaths.count > 4000 {
            glyphPaths.removeAll(keepingCapacity: true)
        }
        glyphPaths[key] = path
        return path
    }

    private func drawEdgeFog(in context: CGContext, now: Double) {
        let height = bounds.height
        let insets = fog.insets(height: Double(height), now: now)
        let top = CGFloat(insets.top)
        let bottom = CGFloat(insets.bottom)
        guard top > 0.5 || bottom > 0.5 else { return }

        let space = CGColorSpaceCreateDeviceRGB()
        guard let full = CGColor(colorSpace: space, components: [0, 0, 0, 1]),
              let clear = CGColor(colorSpace: space, components: [0, 0, 0, 0]) else { return }
        let locations: [CGFloat] = [0, 1]

        context.saveGState()
        context.setBlendMode(.destinationOut)
        if top > 0.5 {
            let gradient = locations.withUnsafeBufferPointer { buffer in
                CGGradient(
                    colorsSpace: space,
                    colors: [full, clear] as CFArray,
                    locations: buffer.baseAddress
                )
            }
            if let gradient {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: top),
                    options: []
                )
            }
        }
        if bottom > 0.5 {
            let gradient = locations.withUnsafeBufferPointer { buffer in
                CGGradient(
                    colorsSpace: space,
                    colors: [clear, full] as CFArray,
                    locations: buffer.baseAddress
                )
            }
            if let gradient {
                context.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: height - bottom),
                    end: CGPoint(x: 0, y: height),
                    options: []
                )
            }
        }
        context.restoreGState()
    }

    // MARK: - Gestures

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            isDragging = true
            decelerationVelocity = 0
            cancelFollowResume()
            setFollowingInternal(false, notify: true)
            startDisplayLink()
        case .changed:
            let translation = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            motion.scroll(to: motion.position - Double(translation.y))
            lastTickNow = CACurrentMediaTime() * 1000
            startDisplayLink()
        case .ended, .cancelled, .failed:
            isDragging = false
            let velocity = gesture.velocity(in: self)
            decelerationVelocity = -Double(velocity.y) / 1000
            if abs(decelerationVelocity) < 0.02 {
                decelerationVelocity = 0
            }
            lastTickNow = CACurrentMediaTime() * 1000
            scheduleFollowResume()
            if decelerationVelocity != 0 {
                startDisplayLink()
            }
            tick(force: true)
        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        guard model.timed, !layouts.isEmpty else { return }
        let point = gesture.location(in: self)
        let contentY = Double(point.y) + motion.position
        guard let index = layouts.firstIndex(where: { layout in
            contentY >= Double(layout.top) && contentY < Double(layout.top + layout.height)
        }) else { return }
        let line = layouts[index].line
        onSeek?(max(0, line.startMs / 1000))
        follow()
    }
}
