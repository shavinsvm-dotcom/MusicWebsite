import Foundation

// MARK: - Easing

/// Cubic-bezier curves shared with Liner's canvas lyrics renderer.
public enum LinerEasing {
    public static func clamp01(_ value: Double) -> Double {
        value < 0 ? 0 : value > 1 ? 1 : value
    }

    public static func cubicBezier(
        _ x1: Double,
        _ y1: Double,
        _ x2: Double,
        _ y2: Double
    ) -> (Double) -> Double {
        let ax = 3 * x1 - 3 * x2 + 1
        let bx = 3 * x2 - 6 * x1
        let cx = 3 * x1
        let ay = 3 * y1 - 3 * y2 + 1
        let by = 3 * y2 - 6 * y1
        let cy = 3 * y1

        func sampleX(_ t: Double) -> Double { ((ax * t + bx) * t + cx) * t }
        func sampleY(_ t: Double) -> Double { ((ay * t + by) * t + cy) * t }
        func slopeX(_ t: Double) -> Double { (3 * ax * t + 2 * bx) * t + cx }

        func solve(_ x: Double) -> Double {
            var t = x
            for _ in 0..<6 {
                let error = sampleX(t) - x
                let slope = slopeX(t)
                if abs(error) < 1e-5 || abs(slope) < 1e-6 { break }
                t -= error / slope
            }
            if t >= 0 && t <= 1 && abs(sampleX(t) - x) < 1e-4 { return t }
            var low = 0.0
            var high = 1.0
            t = x
            for _ in 0..<20 {
                if sampleX(t) < x { low = t } else { high = t }
                t = (low + high) / 2
            }
            return t
        }

        return { progress in
            let x = clamp01(progress)
            if x == 0 || x == 1 { return x }
            return sampleY(solve(x))
        }
    }

    /// Liner's long, weighty scroll curve: leaves fast, lands slowly.
    public static let scroll = cubicBezier(0.86, 0, 0.2, 1)
    /// The edge fog fade curve.
    public static let fog = cubicBezier(0.22, 1, 0.36, 1)
    /// Standard CSS ease used by token fades and glow falloff.
    public static let css = cubicBezier(0.25, 0.1, 0.25, 1)
}

// MARK: - Model

public struct LinerLyricToken: Equatable {
    public var text: String
    public var startMs: Double
    public var durationMs: Double
    public var background: Bool
    public var space: Bool

    public init(
        text: String,
        startMs: Double,
        durationMs: Double,
        background: Bool = false,
        space: Bool = false
    ) {
        self.text = text
        self.startMs = startMs
        self.durationMs = durationMs
        self.background = background
        self.space = space
    }
}

public enum LinerLineAlign: Equatable {
    case start
    case end
    case center
}

public struct LinerLyricLine: Equatable {
    public var startMs: Double
    public var durationMs: Double
    public var endMs: Double
    public var nextStartMs: Double
    public var align: LinerLineAlign
    public var rtl: Bool
    public var instrumental: Bool
    public var tokens: [LinerLyricToken]
    public var subtitle: String?

    public init(
        startMs: Double = 0,
        durationMs: Double = 0,
        endMs: Double = 0,
        nextStartMs: Double = .infinity,
        align: LinerLineAlign = .start,
        rtl: Bool = false,
        instrumental: Bool = false,
        tokens: [LinerLyricToken] = [],
        subtitle: String? = nil
    ) {
        self.startMs = startMs
        self.durationMs = durationMs
        self.endMs = endMs
        self.nextStartMs = nextStartMs
        self.align = align
        self.rtl = rtl
        self.instrumental = instrumental
        self.tokens = tokens
        self.subtitle = subtitle
    }
}

/// Exact typography of the SwiftUI lyrics screen that came before the canvas
/// port. Both the canvas and its tests read these values, so the font, size,
/// tracking, spacing and margins stay tied to the old view.
public struct OldLyricsTypography: Equatable, Sendable {
    public static let shared = OldLyricsTypography()

    /// SwiftUI `.font(.system(size: 29, weight: .semibold, design: .serif))`.
    public let fontDesign: String = "serif"
    public let fontWeight: String = "semibold"
    public let fontSize: Double = 29
    /// SwiftUI `.tracking(-0.35)`.
    public let tracking: Double = -0.35
    /// SwiftUI `.lineSpacing(6)`.
    public let lineSpacing: Double = 6
    /// Row `.padding(.vertical, 10)`.
    public let rowPaddingY: Double = 10
    /// Scroll column `.padding(.horizontal, 24)`.
    public let pageMargin: Double = 24
    /// `HStack(spacing: 12)` around the 2 pt leading capsule.
    public let capsuleWidth: Double = 2
    public let capsuleGap: Double = 12
    public let capsuleHeight: Double = 25
    public let capsuleTop: Double = 4
    /// `syncedLyrics` `.padding(.top, 4)` below the header.
    public let topInset: Double = 4
    /// Inactive lines `.foregroundColor(.white.opacity(0.38))`.
    public let inactiveOpacity: Double = 0.38
    public let activeOpacity: Double = 1
    /// Active line `.scaleEffect(1 + 0.05, anchor: .leading)`.
    public let activeScaleBoost: Double = 0.05
    /// Old karaoke letters grew by up to 8% and whole words by 5%.
    public let letterScaleBoost: Double = 0.08
    public let wordScaleBoost: Double = 0.05
    /// Old `KaraokeLine.lead`.
    public let karaokeLead: Double = 0.05
    /// Old word gap `.padding(.trailing, fontSize * 0.26)`.
    public let wordSpaceRatio: Double = 0.26

    public var wordSpacing: Double { fontSize * wordSpaceRatio }
    public var frameLeft: Double { pageMargin + capsuleWidth + capsuleGap }

    /// Width of the text column after the page margin, capsule and gap.
    public func textColumnWidth(containerWidth: Double) -> Double {
        containerWidth - pageMargin * 2 - capsuleWidth - capsuleGap
    }

    public init() {}
}

public struct LinerLyricsModel: Equatable {
    public var lines: [LinerLyricLine]
    public var shiftMs: Double
    public var timed: Bool

    public init(lines: [LinerLyricLine] = [], shiftMs: Double = 0, timed: Bool = false) {
        self.lines = lines
        self.shiftMs = shiftMs
        self.timed = timed
    }
}

public struct LinerWordInput: Equatable {
    public var text: String
    public var startMs: Double
    public var endMs: Double?

    public init(text: String, startMs: Double, endMs: Double? = nil) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
    }
}

public struct LinerLineInput: Equatable {
    public var text: String
    public var startMs: Double?
    public var endMs: Double?
    public var words: [LinerWordInput]
    public var subtitle: String?

    public init(
        text: String,
        startMs: Double? = nil,
        endMs: Double? = nil,
        words: [LinerWordInput] = [],
        subtitle: String? = nil
    ) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.words = words
        self.subtitle = subtitle
    }
}

// MARK: - Builder

/// Port of Liner's `buildLines` and `tokens`: every line becomes timed tokens.
/// Word-synced input splits each word into timed chunks with spaces separated;
/// line-synced input marks each word 50 ms after the last, with a 330 ms fade.
public enum LinerLyricsBuilder {
    public static let richSyncShiftMs: Double = 150
    public static let lineSyncShiftMs: Double = 115
    public static let lineSyncedDelayMs: Double = 50

    public static func build(_ inputs: [LinerLineInput]) -> LinerLyricsModel {
        let timed = inputs.contains { $0.startMs != nil || $0.endMs != nil }
        let hasTimedParts = inputs.contains { input in
            input.words.contains { word in
                guard let end = word.endMs else { return false }
                return end - word.startMs != 0
            }
        }

        let lines = inputs.enumerated().map { index, input -> LinerLyricLine in
            let nextStart = index + 1 < inputs.count ? inputs[index + 1].startMs : nil
            let start = input.startMs ?? input.words.first?.startMs ?? 0
            let lastWordEnd = input.words.last.flatMap { word -> Double? in
                if let end = word.endMs { return end }
                return word.startMs + 400
            }
            let end = input.endMs ?? nextStart ?? lastWordEnd ?? (start + 4000)
            let tokens: [LinerLyricToken]
            if !input.words.isEmpty {
                tokens = wordTokens(input.words, lineStart: start, lineEnd: end, nextStart: nextStart)
            } else {
                tokens = lineSyncedTokens(text: input.text, startMs: start)
            }
            let subtitle = input.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            return LinerLyricLine(
                startMs: start,
                durationMs: max(0, end - start),
                endMs: max(start, end),
                nextStartMs: nextStart ?? .infinity,
                align: .start,
                rtl: isRTL(input.text),
                instrumental: false,
                tokens: tokens,
                subtitle: subtitle?.isEmpty == true ? nil : subtitle
            )
        }

        return LinerLyricsModel(
            lines: lines,
            shiftMs: hasTimedParts ? richSyncShiftMs : lineSyncShiftMs,
            timed: timed
        )
    }

    /// Splits text into alternating whitespace and non-whitespace chunks.
    public static func chunks(of text: String) -> [String] {
        var result: [String] = []
        var current = ""
        var currentIsSpace: Bool?
        for character in text {
            let space = character.isWhitespace
            if let existing = currentIsSpace, existing != space {
                result.append(current)
                current = ""
            }
            current.append(character)
            currentIsSpace = space
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static func wordTokens(
        _ words: [LinerWordInput],
        lineStart: Double,
        lineEnd: Double,
        nextStart: Double?
    ) -> [LinerLyricToken] {
        var tokens: [LinerLyricToken] = []
        for (index, word) in words.enumerated() {
            let nextWordStart = index + 1 < words.count ? words[index + 1].startMs : nil
            let fallbackEnd = nextWordStart ?? lineEnd ?? nextStart ?? (word.startMs + 400)
            let end = word.endMs ?? fallbackEnd
            tokens.append(contentsOf: splitPart(
                text: word.text,
                startMs: word.startMs,
                endMs: max(word.startMs, end)
            ))
        }
        if tokens.allSatisfy({ $0.space }), !tokens.isEmpty {
            return lineSyncedTokens(
                text: tokens.map(\.text).joined(),
                startMs: lineStart
            )
        }
        return tokens
    }

    /// Port of `splitPart`: a word's duration is shared over its letters, so
    /// a sweep crosses long syllables smoothly instead of jumping per letter.
    static func splitPart(text: String, startMs: Double, endMs: Double) -> [LinerLyricToken] {
        let parts = chunks(of: text)
        let letters = parts
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .reduce(0) { $0 + $1.count }
        guard letters > 0 else {
            // A whitespace-only word still contributes its spacing.
            return parts.map {
                LinerLyricToken(text: $0, startMs: 0, durationMs: 0, space: true)
            }
        }
        let duration = max(0, endMs - startMs)
        var cursor = 0
        return parts.map { chunk in
            if chunk.allSatisfy(\.isWhitespace) {
                return LinerLyricToken(text: chunk, startMs: 0, durationMs: 0, space: true)
            }
            let at: (Int) -> Double = { offset in
                startMs + (duration * Double(offset) / Double(letters)).rounded()
            }
            let tokenStart = at(cursor)
            cursor += chunk.count
            let tokenEnd = at(cursor)
            return LinerLyricToken(
                text: chunk,
                startMs: tokenStart,
                durationMs: tokenEnd - tokenStart,
                space: false
            )
        }
    }

    /// Port of `lineSyncedParts` + `splitPart`: untimed words inside a timed
    /// line light up 50 ms apart and fade in over 330 ms.
    static func lineSyncedTokens(text: String, startMs: Double) -> [LinerLyricToken] {
        var wordIndex = 0
        var tokens: [LinerLyricToken] = []
        for chunk in chunks(of: text) {
            if chunk.allSatisfy(\.isWhitespace) {
                tokens.append(LinerLyricToken(text: chunk, startMs: 0, durationMs: 0, space: true))
                continue
            }
            let at = startMs + Double(wordIndex) * lineSyncedDelayMs
            wordIndex += 1
            tokens.append(LinerLyricToken(text: chunk, startMs: at, durationMs: 0, space: false))
        }
        return tokens
    }

    static func isRTL(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF:
                return true
            case 0x0041...0x024F, 0x0370...0x052F, 0x2E80...0x9FFF, 0xAC00...0xD7AF:
                return false
            default:
                continue
            }
        }
        return false
    }
}

// MARK: - Token highlight and line exit timing

public struct LinerTokenHighlight: Equatable {
    public var opacity: Double
    public var solid: Double
    public var clear: Double
    public var glowRem: Double

    public init(opacity: Double, solid: Double, clear: Double, glowRem: Double) {
        self.opacity = opacity
        self.solid = solid
        self.clear = clear
        self.glowRem = glowRem
    }
}

/// Port of Liner's `timing.ts` and `exitClock.ts`. One instance lives per
/// lyrics view and tracks when each leaving line was first seen exiting.
public final class LinerExitTracker {
    public static let swipeLeadRatio: Double = 0.1
    public static let swipeDurationRatio: Double = 1.6
    public static let swipeStartFrom: Double = -0.2
    public static let swipeStartTo: Double = 1.4
    public static let swipeWidth: Double = 0.1
    public static let fadeInMs: Double = 330
    public static let setupEarlyMs: Double = 2000
    public static let longWordMs: Double = 1500
    public static let glowRatio: Double = 1.2
    public static let glowMinMs: Double = 1200
    public static let glowRadiusRem: Double = 0.8
    public static let fadeOutMs: Double = 500
    public static let lineEndPadMs: Double = 50
    public static let rewindMs: Double = 200

    private var seenAt: [Int: Double] = [:]

    public init() {}

    public func reset() {
        seenAt.removeAll(keepingCapacity: true)
    }

    /// A line leaves when the next line starts or just after its own end.
    public static func exitMs(for line: LinerLyricLine) -> Double {
        max(line.nextStartMs, line.endMs + lineEndPadMs)
    }

    public static func isLineSelected(_ line: LinerLyricLine, timeMs: Double) -> Bool {
        timeMs + setupEarlyMs >= line.startMs && timeMs < exitMs(for: line)
    }

    public func exitElapsedMs(
        lineIndex: Int,
        line: LinerLyricLine,
        timeMs: Double,
        now: Double
    ) -> Double? {
        let exit = Self.exitMs(for: line)
        if timeMs < exit {
            if timeMs < exit - Self.rewindMs {
                seenAt[lineIndex] = nil
            }
            return nil
        }
        let mediaElapsed = timeMs - exit
        let seen = seenAt[lineIndex] ?? (now - mediaElapsed)
        seenAt[lineIndex] = seen
        return max(mediaElapsed, now - seen)
    }

    public func exitFade(
        lineIndex: Int,
        line: LinerLyricLine,
        timeMs: Double,
        now: Double
    ) -> Double {
        guard let elapsed = exitElapsedMs(
            lineIndex: lineIndex,
            line: line,
            timeMs: timeMs,
            now: now
        ) else { return 1 }
        return 1 - LinerEasing.css(LinerEasing.clamp01(elapsed / Self.fadeOutMs))
    }

    public func isExiting(
        lineIndex: Int,
        line: LinerLyricLine,
        timeMs: Double,
        now: Double
    ) -> Bool {
        guard let elapsed = exitElapsedMs(
            lineIndex: lineIndex,
            line: line,
            timeMs: timeMs,
            now: now
        ) else { return false }
        return elapsed < Self.fadeOutMs + 50
    }

    private static func sweepAt(token: LinerLyricToken, elapsedMs: Double) -> Double {
        let swipeMs = token.durationMs * swipeDurationRatio
        guard swipeMs > 0 else { return swipeStartTo }
        let swipeTime = min(elapsedMs + token.durationMs * swipeLeadRatio, swipeMs)
        return swipeStartFrom + ((swipeStartTo - swipeStartFrom) * swipeTime) / swipeMs
    }

    private static func glowAt(token: LinerLyricToken, elapsedMs: Double) -> Double {
        guard token.durationMs > longWordMs else { return 0 }
        let glowMs = max(token.durationMs * glowRatio, glowMinMs)
        guard elapsedMs < glowMs else { return 0 }
        return glowRadiusRem * (1 - LinerEasing.css(elapsedMs / glowMs))
    }

    /// Returns the fill gradient and glow for a token at `timeMs`, or nil
    /// when the token has not started or its line has fully faded out.
    public func tokenHighlight(
        token: LinerLyricToken,
        lineIndex: Int,
        line: LinerLyricLine,
        timeMs: Double,
        now: Double
    ) -> LinerTokenHighlight? {
        let exit = Self.exitMs(for: line)
        guard timeMs >= token.startMs, token.startMs <= exit else { return nil }
        if timeMs >= exit {
            let opacity = exitFade(lineIndex: lineIndex, line: line, timeMs: timeMs, now: now)
            guard opacity > 0 else { return nil }
            return LinerTokenHighlight(
                opacity: opacity,
                solid: Self.swipeStartTo,
                clear: Self.swipeStartTo,
                glowRem: 0
            )
        }
        let elapsed = timeMs - token.startMs
        if token.durationMs <= 0 {
            let opacity = LinerEasing.css(LinerEasing.clamp01(elapsed / Self.fadeInMs))
            return LinerTokenHighlight(
                opacity: opacity,
                solid: Self.swipeStartTo,
                clear: Self.swipeStartTo,
                glowRem: 0
            )
        }
        let solid = Self.sweepAt(token: token, elapsedMs: elapsed)
        return LinerTokenHighlight(
            opacity: 1,
            solid: solid,
            clear: solid + Self.swipeWidth,
            glowRem: Self.glowAt(token: token, elapsedMs: elapsed)
        )
    }

    private static func tokenSettleMs(token: LinerLyricToken) -> Double {
        if token.durationMs <= 0 { return fadeInMs }
        let sweep = token.durationMs * swipeDurationRatio
        if token.durationMs <= longWordMs { return sweep }
        return max(sweep, token.durationMs * glowRatio, glowMinMs)
    }

    /// True while any token on the line is sweeping, fading or glowing, or
    /// while the line is fading out after its end.
    public func isLineAnimating(
        lineIndex: Int,
        line: LinerLyricLine,
        timeMs: Double,
        now: Double
    ) -> Bool {
        let exiting = isExiting(lineIndex: lineIndex, line: line, timeMs: timeMs, now: now)
        if timeMs >= Self.exitMs(for: line) { return exiting }
        guard Self.isLineSelected(line, timeMs: timeMs) else { return false }
        if line.instrumental { return true }
        return line.tokens.contains { token in
            guard !token.space else { return false }
            return timeMs >= token.startMs - 50
                && timeMs <= token.startMs + Self.tokenSettleMs(token: token) + 50
        }
    }
}

// MARK: - Scroll plan and follower

public struct LinerLineBox: Equatable {
    public var top: Double
    public var height: Double
    public var line: LinerLyricLine

    public init(top: Double, height: Double, line: LinerLyricLine) {
        self.top = top
        self.height = height
        self.line = line
    }
}

public struct LinerScrollTarget: Equatable {
    public var active: [Int]
    public var scrollTop: Double
    public var anchor: Int
    public var overflows: Bool

    public init(active: [Int] = [], scrollTop: Double = 0, anchor: Int = 0, overflows: Bool = false) {
        self.active = active
        self.scrollTop = scrollTop
        self.anchor = anchor
        self.overflows = overflows
    }
}

/// Port of Liner's `scrollPlan.ts`: chooses which lines form the moving group
/// and where the viewport must sit so the sung line lands at 37% from the top.
public enum LinerScrollPlan {
    public static let timeOffsetMs: Double = 500
    /// The active line sits in the middle of the viewport, matching the
    /// previous SwiftUI lyrics screen's centred scroll.
    public static let targetRatio: Double = 0.5
    public static let earlyConsiderMs: Double = 540
    public static let endingThresholdMs: Double = 500

    public static func activeLineIndices(
        boxes: [LinerLineBox],
        scrollTime: Double
    ) -> [Int] {
        var active: [Int] = []
        for (index, box) in boxes.enumerated() {
            let line = box.line
            if scrollTime >= line.startMs - earlyConsiderMs
                && (scrollTime < line.nextStartMs || scrollTime < line.endMs) {
                active.append(index)
            }
        }
        if active.isEmpty && !boxes.isEmpty { return [0] }
        return active
    }

    private static func findAnchor(
        boxes: [LinerLineBox],
        sung: [Int],
        scrollTime: Double
    ) -> Int {
        let running = sung.filter { index in
            let line = boxes[index].line
            return line.startMs <= scrollTime && scrollTime < line.endMs
        }
        if let last = running.last { return last }
        let started = sung.filter { boxes[$0].line.startMs <= scrollTime }
        if let last = started.last { return last }
        return sung.first ?? 0
    }

    public static func scrollTarget(
        boxes: [LinerLineBox],
        scrollTime: Double,
        viewportHeight: Double
    ) -> LinerScrollTarget {
        guard !boxes.isEmpty else { return LinerScrollTarget() }
        let active = activeLineIndices(boxes: boxes, scrollTime: scrollTime)
        let sung = active.enumerated().filter { position, index in
            scrollTime < boxes[index].line.endMs - endingThresholdMs
                || position == active.count - 1
        }.map(\.element)
        let anchorIndex = findAnchor(boxes: boxes, sung: sung, scrollTime: scrollTime)
        guard let firstIndex = sung.first,
              let lastIndex = sung.last else {
            return LinerScrollTarget(active: active, scrollTop: 0, anchor: anchorIndex, overflows: false)
        }
        let first = boxes[firstIndex]
        let last = boxes[lastIndex]
        let anchor = boxes[anchorIndex]
        let centre = sung.reduce(0.0) { total, index in
            total + boxes[index].top + boxes[index].height / 2
        } / Double(sung.count)
        var scrollTop = centre - viewportHeight * targetRatio
        scrollTop = max(scrollTop, last.top + last.height - viewportHeight)
        scrollTop = min(scrollTop, last.top)
        scrollTop = min(scrollTop, first.top)
        scrollTop = max(scrollTop, anchor.top + anchor.height - viewportHeight)
        scrollTop = min(scrollTop, anchor.top)
        return LinerScrollTarget(
            active: active,
            scrollTop: scrollTop,
            anchor: anchorIndex,
            overflows: last.top + last.height - first.top > viewportHeight
        )
    }

    public static func maxScroll(
        boxes: [LinerLineBox],
        viewportHeight: Double
    ) -> Double {
        guard let last = boxes.last else { return 0 }
        let content = last.top + last.height
        let tail = 1 - targetRatio
        let bottom = max(
            last.top + last.height / 2 + viewportHeight * tail - content,
            viewportHeight - content,
            viewportHeight * tail - last.height / 2,
            0
        )
        return max(0, content + ceil(bottom) - viewportHeight)
    }
}

/// Port of Liner's `ScrollFollower`: only asks for a new scroll when a line
/// enters, an overflowing group ends, the clock jumps, or follow is reset.
public final class LinerScrollFollower {
    public struct Decision: Equatable {
        public var scrollTop: Double
        public var anchor: Int

        public init(scrollTop: Double, anchor: Int) {
            self.scrollTop = scrollTop
            self.anchor = anchor
        }
    }

    private var committed: [Int] = []
    private var pinned: Int?
    private var lastTimeMs: Double?
    private var forced = true

    public init() {}

    public func reset() {
        committed = []
        pinned = nil
        lastTimeMs = nil
        forced = true
    }

    public func decide(
        boxes: [LinerLineBox],
        timeMs: Double,
        viewportHeight: Double
    ) -> Decision? {
        guard !boxes.isEmpty else { return nil }
        let scrollTime = timeMs + LinerScrollPlan.timeOffsetMs
        let jumped: Bool
        if let last = lastTimeMs {
            jumped = abs(timeMs - last) > 500
        } else {
            jumped = true
        }
        lastTimeMs = timeMs
        let target = LinerScrollPlan.scrollTarget(
            boxes: boxes,
            scrollTime: scrollTime,
            viewportHeight: viewportHeight
        )
        let entered = target.active.contains { index in
            !committed.contains(index) && scrollTime >= boxes[index].line.startMs
        }
        let pinnedEnded: Bool
        if let pinned {
            pinnedEnded = pinned != target.anchor
                && (!target.active.contains(pinned) || scrollTime >= boxes[pinned].line.endMs)
        } else {
            pinnedEnded = false
        }
        if !forced && !jumped && !entered && !pinnedEnded { return nil }
        forced = false
        committed = target.active
        pinned = target.overflows ? target.anchor : nil
        return Decision(
            scrollTop: target.scrollTop,
            anchor: target.active.last ?? 0
        )
    }

    /// `now == nil` snaps (initial layout, reduce motion); otherwise a glide
    /// starts from the current position and settles line by line.
    public func apply(
        motion: LinerScrollMotion,
        boxes: [LinerLineBox],
        timeMs: Double,
        viewportHeight: Double,
        now: Double?,
        pinnedTop: Bool = false
    ) {
        guard let decision = decide(
            boxes: boxes,
            timeMs: timeMs,
            viewportHeight: viewportHeight
        ) else { return }
        let target = pinnedTop ? 0 : decision.scrollTop
        if let now {
            motion.glideTo(target, anchor: decision.anchor, now: now)
        } else {
            motion.jumpTo(target)
        }
    }
}

// MARK: - Scroll motion

/// Port of Liner's `ScrollMotion`: a glide jumps the scroll position to the
/// target and gives each line a decaying offset. Lines further along the
/// scroll direction take longer to close their offset, so the column stretches
/// into the move and lands with weight instead of sliding as one block.
public final class LinerScrollMotion {
    private struct Glide {
        var delta: Double
        var startedAt: Double
        var anchor: Int
    }

    public static let baseDurationMs: Double = 750
    public static let maxDurationMs: Double = 1900
    public static let minGlidePx: Double = 2

    public private(set) var position: Double = 0
    private var maxValue: Double = 0
    private var glides: [Glide] = []

    public init() {}

    public var maxScroll: Double { maxValue }

    public func setMax(_ max: Double) {
        maxValue = Swift.max(0, max)
        position = clamp(position)
    }

    public func jumpTo(_ value: Double) {
        position = clamp(value)
        glides.removeAll()
    }

    /// Immediate scroll position change (finger drag or fling).
    public func scroll(to value: Double) {
        position = clamp(value)
    }

    /// Returns a clamp for a fling: position is already clamped.
    public func scrollBy(_ delta: Double) -> Bool {
        let next = clamp(position + delta)
        let hitEdge = (next == position) && abs(delta) > 0.01
        position = next
        return hitEdge
    }

    public func glideTo(_ value: Double, anchor: Int, now: Double) {
        let target = clamp(value)
        let delta = target - position
        guard abs(delta) > Self.minGlidePx else {
            position = target
            return
        }
        glides.append(Glide(delta: delta, startedAt: now, anchor: anchor))
        position = target
    }

    public static func glideDuration(relativeIndex: Int, delta: Double) -> Double {
        let distance = Double(abs(relativeIndex))
        let above = (relativeIndex < 0 && delta >= 0) || (relativeIndex > 0 && delta < 0)
        if above {
            return baseDurationMs + min(distance, 6) * 20
        }
        return baseDurationMs + log(distance + 2) * 80 + (distance + 1) * 20
    }

    public func step(now: Double, elapsedMs: Double) {
        glides.removeAll { now - $0.startedAt >= Self.maxDurationMs }
    }

    public func offsetFor(index: Int, now: Double) -> Double {
        var offset = 0.0
        for glide in glides {
            let duration = Self.glideDuration(
                relativeIndex: index - glide.anchor,
                delta: glide.delta
            )
            let progress = LinerEasing.clamp01((now - glide.startedAt) / duration)
            offset += glide.delta * (1 - LinerEasing.scroll(progress))
        }
        return offset
    }

    public func isMoving() -> Bool {
        !glides.isEmpty
    }

    public func atTop() -> Bool {
        position <= 4
    }

    public func atBottom() -> Bool {
        maxValue - position <= 4
    }

    private func clamp(_ value: Double) -> Double {
        Swift.min(maxValue, Swift.max(0, value))
    }
}

// MARK: - Edge fog

/// Port of Liner's `EdgeFog`: fades the text out at the top and bottom edges
/// while the list can still scroll that way, and brings it back over 450 ms
/// when an edge is reached.
public final class LinerEdgeFog {
    private struct Tween {
        var from: Double
        var to: Double
        var startedAt: Double
    }

    public static let topRatio: Double = 0.22
    public static let bottomRatio: Double = 0.26
    public static let transitionMs: Double = 450

    public var enabled = true
    private var topTween = Tween(from: 0, to: 0, startedAt: 0)
    private var bottomTween = Tween(from: bottomRatio, to: bottomRatio, startedAt: 0)
    private var edges = ""

    public init() {}

    private func tweenValue(_ tween: Tween, now: Double) -> Double {
        let progress = LinerEasing.clamp01((now - tween.startedAt) / Self.transitionMs)
        return tween.from + (tween.to - tween.from) * LinerEasing.fog(progress)
    }

    private func retarget(_ tween: Tween, to: Double, now: Double) -> Tween {
        if tween.to == to { return tween }
        return Tween(from: tweenValue(tween, now: now), to: to, startedAt: now)
    }

    public func update(atTop: Bool, atBottom: Bool, now: Double) {
        guard enabled else { return }
        topTween = retarget(topTween, to: atTop ? 0 : Self.topRatio, now: now)
        bottomTween = retarget(bottomTween, to: atBottom ? 0 : Self.bottomRatio, now: now)
    }

    /// Returns true when the top/bottom edge state changed.
    @discardableResult
    public func track(atTop: Bool, atBottom: Bool, now: Double) -> Bool {
        update(atTop: atTop, atBottom: atBottom, now: now)
        let next = "\(atTop):\(atBottom)"
        if next == edges { return false }
        edges = next
        return true
    }

    public func insets(height: Double, now: Double) -> (top: Double, bottom: Double) {
        guard enabled else { return (0, 0) }
        return (
            tweenValue(topTween, now: now) * height,
            tweenValue(bottomTween, now: now) * height
        )
    }

    public func isMoving(now: Double) -> Bool {
        guard enabled else { return false }
        return now - topTween.startedAt < Self.transitionMs
            || now - bottomTween.startedAt < Self.transitionMs
    }
}

// MARK: - Line wrapping

public struct LinerRun: Equatable {
    public var width: Double
    public var inkWidth: Double
    public var breakAfter: Bool
    public var tokenIndices: [Int]

    public init(width: Double, inkWidth: Double, breakAfter: Bool, tokenIndices: [Int]) {
        self.width = width
        self.inkWidth = inkWidth
        self.breakAfter = breakAfter
        self.tokenIndices = tokenIndices
    }
}

public struct LinerPlacedRun: Equatable {
    public var runIndex: Int
    public var row: Int
    public var x: Double

    public init(runIndex: Int, row: Int, x: Double) {
        self.runIndex = runIndex
        self.row = row
        self.x = x
    }
}

/// Port of Liner's `tokens.ts`, `layoutBlock.ts` and `wrapRuns.ts`, kept free
/// of CoreText so the wrapping rules can be tested on any machine.
/// Karaoke fill sweep. A word or letter moves from zero at its start time to
/// one at its end time, and the bright part covers that fraction of the word.
public enum LinerKaraokeFill {
    public static func letterFraction(time: Double, start: Double, end: Double) -> Double {
        if time >= end { return 1 }
        if time <= start { return 0 }
        return LinerEasing.clamp01((time - start) / max(end - start, 0.04))
    }

    public static func wordFraction(time: Double, start: Double, end: Double) -> Double {
        if time >= end { return 1 }
        if time <= start { return 0 }
        return LinerEasing.clamp01((time - start) / max(end - start, 0.08))
    }

    public static func sweepWidth(totalWidth: Double, fraction: Double) -> Double {
        max(0, totalWidth * LinerEasing.clamp01(fraction))
    }
}

public enum LinerTextLayout {
    /// Groups consecutive non-space tokens into runs separated by breakable
    /// spaces. Space tokens are never drawn; they only separate word runs.
    public static func blockRuns(
        tokens: [LinerLyricToken],
        measure: (String) -> Double
    ) -> [LinerRun] {
        var runs: [LinerRun] = []
        var pendingSpace = false
        var current: [Int] = []
        var currentWidth = 0.0

        func flush() {
            guard !current.isEmpty else { return }
            runs.append(
                LinerRun(
                    width: currentWidth,
                    inkWidth: currentWidth,
                    breakAfter: false,
                    tokenIndices: current
                )
            )
            current = []
            currentWidth = 0
        }

        for (index, token) in tokens.enumerated() {
            if token.space {
                flush()
                pendingSpace = true
                continue
            }
            if current.isEmpty {
                if !runs.isEmpty && pendingSpace {
                    runs.append(
                        LinerRun(
                            width: measure(" "),
                            inkWidth: 0,
                            breakAfter: true,
                            tokenIndices: []
                        )
                    )
                }
                pendingSpace = false
            }
            current.append(index)
            currentWidth += measure(token.text)
        }
        flush()
        return runs
    }

    public static func wrap(runs: [LinerRun], maxWidth: Double) -> [LinerPlacedRun] {
        var chunks: [[Int]] = []
        var chunk: [Int] = []
        for (index, run) in runs.enumerated() {
            chunk.append(index)
            if run.breakAfter {
                chunks.append(chunk)
                chunk = []
            }
        }
        if !chunk.isEmpty { chunks.append(chunk) }

        func chunkInk(_ indices: [Int]) -> Double {
            var width = 0.0
            for (position, index) in indices.enumerated() {
                width += position == indices.count - 1 ? runs[index].inkWidth : runs[index].width
            }
            return width
        }

        var placed: [LinerPlacedRun] = []
        var row = 0
        var x = 0.0
        for indices in chunks {
            if x > 0 && x + chunkInk(indices) > maxWidth {
                row += 1
                x = 0
            }
            for index in indices {
                if x > 0 && x + runs[index].inkWidth > maxWidth {
                    row += 1
                    x = 0
                }
                placed.append(LinerPlacedRun(runIndex: index, row: row, x: x))
                x += runs[index].width
            }
        }
        return placed
    }

    public static func rowExtents(runs: [LinerRun], placed: [LinerPlacedRun]) -> [Double] {
        var extents: [Double] = []
        for item in placed {
            guard item.runIndex < runs.count else { continue }
            let end = item.x + runs[item.runIndex].inkWidth
            if item.row < extents.count {
                extents[item.row] = max(extents[item.row], end)
            } else {
                while extents.count < item.row { extents.append(0) }
                extents.append(end)
            }
        }
        return extents
    }

    public static func alignOffset(
        align: LinerLineAlign,
        rowWidth: Double,
        maxWidth: Double
    ) -> Double {
        if align == .start { return 0 }
        if rowWidth > maxWidth { return (maxWidth - rowWidth) / 2 }
        if align == .end { return maxWidth - rowWidth }
        return (maxWidth - rowWidth) / 2
    }
}
