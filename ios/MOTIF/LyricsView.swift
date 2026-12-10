import Foundation
import SwiftUI
import UIKit

struct LyricWord: Identifiable, Equatable {
    let id: Int
    let text: String
    let start: TimeInterval
    var end: TimeInterval?
}

struct LyricLine: Identifiable, Equatable {
    let id: Int
    let timestamp: TimeInterval?
    var end: TimeInterval?
    let text: String
    var words: [LyricWord]

    var isTimed: Bool { timestamp != nil }
    var isWordTimed: Bool { !words.isEmpty }
}

struct LyricsDocument {
    let lines: [LyricLine]
    let isSynced: Bool

    var isWordSynced: Bool {
        lines.contains { !$0.words.isEmpty }
    }

    static let empty = LyricsDocument(lines: [], isSynced: false)
}

enum LyricsParser {
    private static let lineTimestampRegex = try! NSRegularExpression(
        pattern: "\\[(\\d{1,3}):(\\d{2})(?:\\.(\\d{1,3}))?\\]"
    )
    private static let wordTimestampRegex = try! NSRegularExpression(
        pattern: "<(\\d{1,3}):(\\d{2})(?:\\.(\\d{1,3}))?>"
    )

    static func parse(_ raw: String) -> LyricsDocument {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        var timed: [LyricLine] = []
        var plain: [String] = []
        var nextID = 0

        for rawLine in rawLines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                if !plain.isEmpty { plain.append("") }
                continue
            }

            let range = NSRange(location: 0, length: (line as NSString).length)
            let lineMatches = lineTimestampRegex.matches(in: line, range: range)

            guard !lineMatches.isEmpty else {
                if !line.hasPrefix("[") {
                    plain.append(line)
                }
                continue
            }

            let text = lineTimestampRegex
                .stringByReplacingMatches(in: line, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let parsedWords = makeWords(from: text)

            for match in lineMatches {
                guard let timestamp = seconds(from: match, in: line) else { continue }
                timed.append(
                    LyricLine(
                        id: nextID,
                        timestamp: timestamp,
                        end: nil,
                        text: parsedWords.text.isEmpty ? text : parsedWords.text,
                        words: parsedWords.words
                    )
                )
                nextID += 1
            }
        }

        if !timed.isEmpty {
            timed.sort { ($0.timestamp ?? 0) < ($1.timestamp ?? 0) }
            for index in timed.indices {
                let nextStart = index + 1 < timed.count ? timed[index + 1].timestamp : nil
                timed[index].end = nextStart
                for wordIndex in timed[index].words.indices where timed[index].words[wordIndex].end == nil {
                    timed[index].words[wordIndex].end = nextStart
                        ?? (timed[index].words[wordIndex].start + 0.4)
                }
            }
            return LyricsDocument(lines: timed, isSynced: true)
        }

        while plain.first?.isEmpty == true { plain.removeFirst() }
        while plain.last?.isEmpty == true { plain.removeLast() }

        return LyricsDocument(
            lines: plain.enumerated().map { index, text in
                LyricLine(id: index, timestamp: nil, end: nil, text: text, words: [])
            },
            isSynced: false
        )
    }

    private static func makeWords(from text: String) -> (text: String, words: [LyricWord]) {
        let range = NSRange(location: 0, length: (text as NSString).length)
        let matches = wordTimestampRegex.matches(in: text, range: range)
        guard !matches.isEmpty else {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }

        struct ParsedWord {
            let start: TimeInterval
            let text: String
            var end: TimeInterval?
        }

        var parsed: [ParsedWord] = []

        for (index, match) in matches.enumerated() {
            guard let start = seconds(from: match, in: text) else { continue }

            let segmentStart = match.range.location + match.range.length
            let segmentEnd = index + 1 < matches.count
                ? matches[index + 1].range.location
                : (text as NSString).length
            guard segmentStart <= segmentEnd else { continue }

            let segment = (text as NSString).substring(
                with: NSRange(location: segmentStart, length: segmentEnd - segmentStart)
            )

            if segment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // A trailing empty word tag gives the preceding word an explicit end.
                if !parsed.isEmpty {
                    parsed[parsed.count - 1].end = start
                }
                continue
            }

            parsed.append(ParsedWord(start: start, text: segment, end: nil))
        }

        guard !parsed.isEmpty else {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }

        var words = parsed.enumerated().map { index, word in
            LyricWord(
                id: index,
                text: word.text,
                start: word.start,
                end: word.end
            )
        }

        for index in words.indices where words[index].end == nil {
            if index + 1 < words.count {
                words[index].end = words[index + 1].start
            }
        }

        let joined = words
            .map(\.text)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return (joined, words)
    }

    private static func seconds(from match: NSTextCheckingResult, in string: String) -> TimeInterval? {
        guard
            let minuteRange = Range(match.range(at: 1), in: string),
            let secondRange = Range(match.range(at: 2), in: string),
            let minutes = Double(string[minuteRange]),
            let seconds = Double(string[secondRange])
        else { return nil }

        var fraction = 0.0
        if match.range(at: 3).location != NSNotFound,
           let fractionRange = Range(match.range(at: 3), in: string) {
            fraction = Double("0.\(string[fractionRange])") ?? 0
        }

        return minutes * 60 + seconds + fraction
    }
}

private struct LyricPlayheadState: Equatable {
    var line: Int?

    static let none = LyricPlayheadState(line: nil)
}

/// One owner for how the lyric column moves, so the scroll, the stagger and
/// the settle stay in step and the feel of the page is a single edit.
private enum LyricMotion {
    /// Liner's glide curve.
    static func glide(duration: Double) -> Animation {
        .timingCurve(0.86, 0, 0.2, 1, duration: duration)
    }

    static let glideDuration: Double = 0.78
    static let shortestGlide: Double = 0.22
    /// A glide covers this share of the line's own sung duration.
    static let glideShare: Double = 0.6

    static let capsuleSpring = Animation
        .interpolatingSpring(mass: 1, stiffness: 240, damping: 18, initialVelocity: 0)

    /// One spring for the line gaps. It is wider than the row travel, so the
    /// space opens under the column and closes as the scroll lands.
    static let spreadSpring = Animation.spring(
        response: LyricSettle.gapSpring.response,
        dampingFraction: LyricSettle.gapSpring.dampingFraction
    )
}

/// One line-by-line settle. The lyric rows cancel the scroll's own move and
/// then travel to the new line on their own damped spring. Lines further along
/// the scroll direction leave later, so the column stretches into the move,
/// settles line by line and overshoots a little before it comes to rest.
private struct LyricGlide: Equatable {
    let serial: Int
    let anchor: Int
    let delta: CGFloat
    let gap: Double

    /// How many rows behind the scroll anchor this row is. The pure settle
    /// model owns the cap so the view and the tests agree on the stagger.
    func steps(for index: Int) -> Int {
        LyricSettle.steps(index: index, anchor: anchor, delta: Double(delta))
    }

    /// The same damped spring on every row, with a delay that grows for the
    /// rows further along the scroll direction.
    func settleAnimation(for index: Int) -> Animation {
        let spring = LyricSettle.spring(distance: steps(for: index), gap: gap)
        return .spring(response: spring.response, dampingFraction: spring.dampingFraction)
            .delay(spring.delay)
    }

    /// Long enough for the slowest row to finish its overshoot, so clearing the
    /// two offsets afterwards cannot snap a row that is still moving.
    var settleTime: Double {
        LyricSettle.settleTime(
            spring: LyricSettle.spring(distance: LyricSettle.maxSteps, gap: gap)
        )
    }
}

private struct LyricRowFrameKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct LyricViewportHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct LyricContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The column's top relative to the visible scroll view. While follow is off,
/// this is the only state that changes as the user scrolls.
private struct LyricScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Keeps the per-row spring scoped to this row's own travel offset. Applying
/// `.animation(_:value:)` beside the cancel offset would give the cancel
/// offset the row's spring too, so it could no longer track the scroll.
private struct LyricRowTravel: ViewModifier {
    let offset: CGFloat
    let animation: Animation?

    func body(content: Content) -> some View {
        content
            .offset(y: offset)
            .animation(animation, value: offset)
    }
}

/// The gap offset has its own spring, separate from the row travel, so the
/// spacing can open and close on a different curve.
private struct LyricRowSpread: ViewModifier {
    let offset: CGFloat
    let animation: Animation?

    func body(content: Content) -> some View {
        content
            .offset(y: offset)
            .animation(animation, value: offset)
    }
}

struct LyricsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager

    let track: Track

    /// Liner's free-scroll window before follow comes back on its own.
    private static let freeScrollWindow: Double = 6

    @State private var playhead = LyricPlayheadState.none
    @State private var followsPlayback = true
    @State private var showFinder = false
    @State private var contentRevealed = false
    @State private var backdropDrifting = false
    @State private var selectedDetent: PresentationDetent = .large
    /// A follow glide cancels the scroll's own move and puts each row on its
    /// own spring. The two offsets always sum to zero at rest.
    @State private var scrollCancel: CGFloat = 0
    @State private var rowTravel: CGFloat = 0
    /// Extra row space while the column moves. It starts at each glide and
    /// springs back to zero, so the gaps open around the sung line.
    @State private var rowSpread: CGFloat = 0
    @State private var spreadResetTask: Task<Void, Never>?
    @State private var glide: LyricGlide?
    @State private var glideSerial = 0
    @State private var glideResetTask: Task<Void, Never>?
    @State private var followResumeTask: Task<Void, Never>?
    /// The scroll position while the user is free-scrolling. A resume uses it
    /// to know how far the column must travel, even after a manual scroll.
    @State private var scrollOffset: CGFloat = 0
    @State private var followPausedByDrag = false
    /// A resume that lands in an instrumental has no line to scroll to. The
    /// measured position waits here for the next sung line.
    @State private var pendingResumeOffset: CGFloat?
    /// Row frames in the column's own space. They do not move with the scroll,
    /// so measuring them cannot feed the glide back into itself.
    @State private var rowFrames: [Int: CGRect] = [:]
    @State private var viewportHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var lastScrollLine: Int?
    /// Positive values show each line later, for lyric files that run ahead.
    @State private var timingDelay: Double = 0

    private var currentTrack: Track {
        library.tracks.first { existing in
            existing.id == track.id
                || (track.remoteID != nil && existing.remoteID == track.remoteID)
        } ?? track
    }

    private var document: LyricsDocument {
        LyricsDocumentCache.document(for: currentTrack)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                            // The header belongs to the same column, so it
                            // resists and settles with the lines instead of
                            // sliding ahead of them on the scroll's curve.
                            .modifier(
                                LyricRowTravel(
                                    offset: rowTravel,
                                    animation: glide?.settleAnimation(for: -1)
                                )
                            )
                            .modifier(
                                LyricRowSpread(
                                    offset: spreadOffset(for: -1),
                                    animation: glide == nil ? nil : LyricMotion.spreadSpring
                                )
                            )
                            .offset(y: scrollCancel)

                        if document.lines.isEmpty {
                            emptyState
                        } else if document.isSynced {
                            syncedLyrics
                        } else {
                            plainLyrics
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 120)
                    .background(
                        GeometryReader { proxy in
                            Color.clear
                                .preference(
                                    key: LyricContentHeightKey.self,
                                    value: proxy.size.height
                                )
                                .preference(
                                    key: LyricScrollOffsetKey.self,
                                    value: -proxy.frame(in: .named("lyricsViewport")).minY
                                )
                        }
                    )
                    .coordinateSpace(name: "lyricsContent")
                    .onPreferenceChange(LyricRowFrameKey.self) { frames in
                        // Offsets move the measured frame, so only trust the
                        // rows when the column is at rest.
                        guard glide == nil, scrollCancel == 0, rowTravel == 0, rowSpread == 0 else { return }
                        guard frames != rowFrames else { return }
                        rowFrames = frames
                    }
                    .onPreferenceChange(LyricContentHeightKey.self) { height in
                        guard height != contentHeight else { return }
                        contentHeight = height
                    }
                }
                .scrollIndicators(.hidden)
                .coordinateSpace(name: "lyricsViewport")
                .background(lyricsBackdrop)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: LyricViewportHeightKey.self,
                            value: proxy.size.height
                        )
                    }
                )
                .onPreferenceChange(LyricViewportHeightKey.self) { height in
                    guard height != viewportHeight else { return }
                    let hadHeight = viewportHeight > 0
                    viewportHeight = height
                    // A detent change moves the centre without moving the rows;
                    // start the next follow with a clean native glide.
                    if hadHeight {
                        resetFollowOffsets()
                        lastScrollLine = nil
                    }
                }
                .onPreferenceChange(LyricScrollOffsetKey.self) { offset in
                    // Only free scrolling needs the absolute position. Keeping
                    // this out of auto-follow avoids a state write per frame.
                    guard !followsPlayback else { return }
                    guard abs(offset - scrollOffset) > 2 else { return }
                    scrollOffset = offset
                }
                // Live outside the scrolling content so the clock keeps
                // sampling even when the active line is far from the top.
                .overlay(alignment: .topLeading) {
                    LyricsPlayhead(lines: document.lines, delay: timingDelay) { next in
                        guard next != playhead else { return }
                        playhead = next
                    }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { _ in
                            guard document.isSynced else { return }
                            if followsPlayback {
                                followsPlayback = false
                                followPausedByDrag = true
                                pendingResumeOffset = nil
                                resetFollowOffsets()
                            }
                            // Do not let an old window expire while the finger moves.
                            followResumeTask?.cancel()
                            followResumeTask = nil
                        }
                        .onEnded { _ in
                            guard !followsPlayback, followPausedByDrag else { return }
                            scheduleFollowResume()
                        }
                )
                .task {
                    // The first layout pass must exist before scrolling to a
                    // line in the middle of the song.
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    advanceLyrics(to: playhead.line, proxy: proxy, animated: false)
                }
                .onChange(of: playhead.line) { _ in
                    let fromOffset = pendingResumeOffset
                    pendingResumeOffset = nil
                    advanceLyrics(
                        to: playhead.line,
                        proxy: proxy,
                        animated: true,
                        fromOffset: fromOffset
                    )
                }
                .onChange(of: followsPlayback) { follows in
                    guard follows else { return }
                    // Resuming after a manual scroll starts from the measured
                    // free-scroll position, so the first move still settles.
                    let fromOffset = followPausedByDrag ? scrollOffset : nil
                    followPausedByDrag = false
                    guard playhead.line != nil else {
                        pendingResumeOffset = fromOffset
                        return
                    }
                    advanceLyrics(
                        to: playhead.line,
                        proxy: proxy,
                        animated: true,
                        fromOffset: fromOffset
                    )
                }
            }
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showFinder = true
                    } label: {
                        Image(systemName: "globe")
                    }
                    .accessibilityLabel("Find different lyrics")
                }

                if document.isSynced {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("0.5s Earlier") { timingDelay -= 0.5 }
                            Button("0.1s Earlier") { timingDelay -= 0.1 }
                            Button("0.1s Later") { timingDelay += 0.1 }
                            Button("0.5s Later") { timingDelay += 0.5 }
                            if timingDelay != 0 {
                                Divider()
                                Button("Reset Timing") { timingDelay = 0 }
                            }
                        } label: {
                            Image(systemName: "timer")
                        }
                        .accessibilityLabel("Lyrics timing")
                        .accessibilityIdentifier("lyrics.timing")
                        .accessibilityValue(
                            timingDelay == 0 ? "On time" : String(format: "%+.1fs", timingDelay)
                        )
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        setFollowing(!followsPlayback)
                    } label: {
                        Image(systemName: followsPlayback ? "location.fill" : "location.slash")
                    }
                    .accessibilityLabel(followsPlayback ? "Stop following lyrics" : "Follow lyrics")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDragIndicator(.visible)
        .presentationDetents([.medium, .large], selection: $selectedDetent)
        .onAppear {
            if !reduceMotion { backdropDrifting = true }
            withAnimation(.easeOut(duration: 0.55)) { contentRevealed = true }
        }
        .onDisappear {
            glideResetTask?.cancel()
            glideResetTask = nil
            followResumeTask?.cancel()
            followResumeTask = nil
            spreadResetTask?.cancel()
            spreadResetTask = nil
        }
        .task(id: currentTrack.id) {
            timingDelay = LyricsTiming.delay(for: currentTrack.id)
        }
        .onChange(of: timingDelay) { value in
            LyricsTiming.setDelay(value, for: currentTrack.id)
        }
        .sheet(isPresented: $showFinder) {
            LyricsFinderView(track: currentTrack)
                .environmentObject(library)
        }
    }

    private var lyricsBackdrop: some View {
        ZStack {
            AppBackground()

            if let url = currentTrack.artworkURL,
               let image = PlaybackBackdropCache.shared.image(for: url) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 26)
                    .scaleEffect(backdropDrifting ? 1.14 : 1.04)
                    .opacity(0.42)
                    .animation(
                        reduceMotion
                            ? nil
                            : .easeInOut(duration: 22).repeatForever(autoreverses: true),
                        value: backdropDrifting
                    )
                    .clipped()
            }

            LinearGradient(
                colors: [.black.opacity(0.18), .black.opacity(0.42), .black.opacity(0.70)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 14) {
            ArtworkView(
                url: currentTrack.artworkURL,
                seed: currentTrack.title + currentTrack.artist,
                thumbnail: true
            )
            .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.7)
                }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("LYRICS")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(.secondary)

                    if let badge = syncBadge {
                        glassBadge(badge)
                    }

                    if currentTrack.lyricsSource == .automatic {
                        glassBadge("AUTO")
                    }
                }

                Text(currentTrack.title)
                    .font(.headline)
                    .lineLimit(2)

                Text(currentTrack.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(lyricsStatus)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .nativeGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.7)
        }
        .padding(.bottom, 24)
    }

    private var syncBadge: String? {
        if document.isWordSynced { return "WORD SYNC" }
        if document.isSynced { return "SYNCED" }
        if !document.lines.isEmpty { return "PLAIN" }
        return nil
    }

    private var lyricsStatus: String {
        if document.isWordSynced {
            return "Word-synced to this recording"
        }
        if document.isSynced {
            return "Timed lyrics matched to this recording"
        }
        if !document.lines.isEmpty {
            return "Plain lyrics · timing unavailable"
        }
        return "No lyrics matched yet"
    }

    private func glassBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 8, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.80))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .nativeGlass(Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
            }
    }

    private var syncedLyrics: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                let isActive = index == playhead.line
                let settle = glide?.settleAnimation(for: index)

                HStack(alignment: .top, spacing: 12) {
                    Capsule()
                        .fill(isActive ? Color.white.opacity(0.92) : Color.clear)
                        .frame(width: 2, height: isActive ? 25 : 0)
                        .padding(.top, 4)
                        .animation(reduceMotion ? nil : LyricMotion.capsuleSpring, value: isActive)

                    lyricLineView(line, isActive: isActive)
                        // Every line keeps one size; the sung line is told apart
                        // by brightness and its karaoke fill, not by scaling,
                        // so the column never reflows or jumps.
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.vertical, 10)
                // Measured before any glide offset is applied, so the stored
                // top is the row's real place in the column.
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: LyricRowFrameKey.self,
                            value: [line.id: proxy.frame(in: .named("lyricsContent"))]
                        )
                    }
                )
                // The scroll moves the whole column; the cancel offset outside
                // the row spring removes that move, and `rowTravel` puts each
                // line back on its own spring so every line settles at its own
                // time.
                .modifier(LyricRowTravel(offset: rowTravel, animation: settle))
                .modifier(
                    LyricRowSpread(
                        offset: spreadOffset(for: index),
                        animation: glide == nil ? nil : LyricMotion.spreadSpring
                    )
                )
                .offset(y: scrollCancel)
                .opacity(contentRevealed ? 1 : 0)
                .offset(y: contentRevealed ? 0 : 9)
                .animation(
                    reduceMotion
                        ? nil
                        : .interpolatingSpring(stiffness: 150, damping: 16)
                            .delay(min(Double(index) * 0.012, 0.36)),
                    value: contentRevealed
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    seek(to: line)
                }
                .id(line.id)
            }
        }
        .padding(.top, 4)
    }

    private func seek(to line: LyricLine) {
        guard let timestamp = line.timestamp,
              player.current?.id == currentTrack.id
        else { return }
        player.seek(to: max(0, timestamp))
    }

    /// The active word-synced line is drawn one word at a time, and each word
    /// one letter at a time, so letters fill and glow as they are sung.
    /// Untimed and inactive lines stay a single Text.
    @ViewBuilder
    private func lyricLineView(_ line: LyricLine, isActive: Bool) -> some View {
        let fontSize: CGFloat = 29
        let weight: Font.Weight = .semibold

        if isActive, !line.words.isEmpty {
            KaraokeLine(
                line: line,
                delay: timingDelay,
                fontSize: fontSize,
                weight: weight,
                lineSpacing: 6
            )
        } else {
            Text(line.text)
                .font(.system(size: fontSize, weight: weight, design: .serif))
                .tracking(-0.35)
                .lineSpacing(6)
                .foregroundColor(.white.opacity(isActive ? 1 : 0.38))
        }
    }

    private var plainLyrics: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                let steps = LyricSettle.spreadSteps(index: index, anchor: 0)
                let lift = LyricSettle.plainLift
                    + LyricSettle.plainSpreadPoints * Double(steps)
                Text(line.text)
                    .font(.system(size: 25, weight: .regular, design: .serif))
                    .tracking(-0.25)
                    .lineSpacing(11)
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(y: reduceMotion || contentRevealed ? 0 : CGFloat(lift))
                    .animation(plainSettleAnimation(for: index), value: contentRevealed)
            }
        }
        .padding(20)
        .nativeGlass(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .opacity(contentRevealed ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.45), value: contentRevealed)
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
        }
        .padding(.top, 4)
    }

    /// Plain lyrics have no highlight to follow, so every row lifts in on the
    /// same spring when the sheet opens. The rows are separate views, so each
    /// one can overshoot and rest on its own.
    private func plainSettleAnimation(for index: Int) -> Animation? {
        guard !reduceMotion else { return nil }
        let spring = LyricSettle.spring(distance: index, gap: 2.5)
        return .spring(response: spring.response, dampingFraction: spring.dampingFraction)
            .delay(spring.delay)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)

            Text("Lyrics aren’t available for this track.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text("Lilt checks automatically when a track starts, preferring word-synced lyrics that fit the recording.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)

            Button {
                showFinder = true
            } label: {
                Label("Find Lyrics Online", systemImage: "globe")
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .nativeGlass(Capsule(), interactive: true)
                    .foregroundStyle(.primary)
            }
            .buttonStyle(MotifPressStyle(scale: 0.94))
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 40)
        .nativeGlass(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
        }
        .padding(.top, 4)
    }

    /// The one path that advances the highlight. It scrolls the active row to
    /// the centre and arms the row springs from the same measured distance, so
    /// no caller repeats the motion setup.
    private func advanceLyrics(
        to line: Int?,
        proxy: ScrollViewProxy,
        animated: Bool,
        fromOffset: CGFloat? = nil
    ) {
        guard followsPlayback,
              let line,
              document.lines.indices.contains(line)
        else { return }

        let id = document.lines[line].id

        guard animated, !reduceMotion else {
            resetFollowOffsets()
            proxy.scrollTo(id, anchor: .center)
            lastScrollLine = line
            return
        }

        let duration = glideDuration(for: line)
        let delta = settleDelta(to: line, fromOffset: fromOffset)

        if delta != 0 {
            glideResetTask?.cancel()
            glideSerial &+= 1
            let motion = LyricGlide(
                serial: glideSerial,
                anchor: line,
                delta: delta,
                gap: lineGap(for: line)
            )
            glide = motion
            // The row spring lives in each row's own animation modifier, so
            // changing the value here starts every line on its own settle.
            rowTravel -= delta
            armSpread(serial: motion.serial, duration: duration)
            withAnimation(LyricMotion.glide(duration: duration)) {
                // The same transaction animates the scroll and the matching
                // offset, so the rows move only by their springs while the
                // header still glides on Liner's curve.
                scrollCancel += delta
                proxy.scrollTo(id, anchor: .center)
            }
            scheduleGlideReset(for: motion)
        } else {
            resetFollowOffsets()
            withAnimation(LyricMotion.glide(duration: duration)) {
                proxy.scrollTo(id, anchor: .center)
            }
        }

        lastScrollLine = line
    }

    /// The actual scroll distance to the new line. Normal line changes use the
    /// previous target; a resume after free scrolling starts from the measured
    /// scroll position, which can be anywhere in the song.
    private func settleDelta(to line: Int, fromOffset: CGFloat?) -> CGFloat {
        guard viewportHeight > 0,
              contentHeight > 0,
              let toFrame = rowFrames[document.lines[line].id]
        else { return 0 }

        let maxOffset = max(0, contentHeight - viewportHeight)
        let center = viewportHeight / 2
        let toOffset = min(max(toFrame.midY - center, 0), maxOffset)

        let from: CGFloat
        if let fromOffset {
            from = fromOffset
        } else {
            guard let previous = lastScrollLine,
                  previous != line,
                  document.lines.indices.contains(previous),
                  let fromFrame = rowFrames[document.lines[previous].id]
            else { return 0 }
            from = min(max(fromFrame.midY - center, 0), maxOffset)
        }

        let delta = toOffset - from

        // A normal seek across the screen is a jump, not a line change; the
        // native glide is calmer there than a very fast spring. A resume after
        // a manual scroll must always settle, however far the user travelled.
        if fromOffset == nil {
            guard abs(delta) <= viewportHeight else { return 0 }
        }
        return abs(delta) > 0.5 ? delta : 0
    }

    private func setFollowing(_ follows: Bool) {
        guard follows != followsPlayback else { return }
        if follows {
            followResumeTask?.cancel()
            followResumeTask = nil
            followsPlayback = true
        } else {
            followResumeTask?.cancel()
            followResumeTask = nil
            followPausedByDrag = false
            pendingResumeOffset = nil
            followsPlayback = false
        }
    }

    /// Liner turns follow back on after a free-scroll window. The timer starts
    /// when the drag ends, so a long drag does not shorten the window.
    private func scheduleFollowResume() {
        followResumeTask?.cancel()
        followResumeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.freeScrollWindow * 1_000_000_000))
            guard !Task.isCancelled, followPausedByDrag, !followsPlayback else { return }
            // The onChange handler owns the scroll and the settle.
            followsPlayback = true
        }
    }

    private func glideDuration(for line: Int) -> Double {
        // One scroll on Liner's curve. When lines come faster than the full
        // glide, the scroll is capped to the time the line is actually sung
        // so it is never still moving as the next line arrives.
        guard let start = document.lines[line].timestamp else {
            return LyricMotion.glideDuration
        }
        let next = line + 1 < document.lines.count
            ? document.lines[line + 1].timestamp
            : nil
        guard let next, next > start else { return LyricMotion.glideDuration }
        let share = (next - start) * LyricMotion.glideShare
        return min(LyricMotion.glideDuration, max(LyricMotion.shortestGlide, share))
    }

    private func lineGap(for line: Int) -> Double {
        guard let start = document.lines[line].timestamp else { return 2.5 }
        let next = line + 1 < document.lines.count
            ? document.lines[line + 1].timestamp
            : nil
        guard let next, next > start else { return 2.5 }
        return next - start
    }

    /// Opens the gaps around the sung line on the row springs, then closes
    /// them before the settle ends. One state change opens every gap; no row
    /// gets its own timer.
    private func armSpread(serial: Int, duration: Double) {
        spreadResetTask?.cancel()
        rowSpread = CGFloat(LyricSettle.spreadPoints)
        let closeAfter = LyricSettle.gapCloseDelay(glideDuration: duration)
        spreadResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(closeAfter * 1_000_000_000))
            guard !Task.isCancelled, serial == glideSerial else { return }
            rowSpread = 0
        }
    }

    /// Extra vertical space for this row. Rows above the sung line move up and
    /// rows below move down, so the gaps between them stretch and spring back.
    private func spreadOffset(for index: Int) -> CGFloat {
        guard let anchor = glide?.anchor else { return 0 }
        let steps = LyricSettle.spreadSteps(index: index, anchor: anchor)
        return rowSpread * CGFloat(steps)
    }

    private func scheduleGlideReset(for motion: LyricGlide) {
        glideResetTask?.cancel()
        let serial = motion.serial
        let seconds = motion.settleTime
        glideResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, serial == glideSerial else { return }
            glide = nil
            spreadResetTask?.cancel()
            spreadResetTask = nil
            clearFollowOffsets()
        }
    }

    private func clearFollowOffsets() {
        var transaction = Transaction()
        transaction.animation = nil
        withTransaction(transaction) {
            scrollCancel = 0
            rowTravel = 0
            rowSpread = 0
        }
    }

    private func resetFollowOffsets() {
        glideResetTask?.cancel()
        glideResetTask = nil
        spreadResetTask?.cancel()
        spreadResetTask = nil
        glideSerial &+= 1
        glide = nil
        pendingResumeOffset = nil
        clearFollowOffsets()
    }
}

/// Small invisible observer so the large lyric list does not redraw on every
/// playback-progress tick. It samples the audio clock on the frame timeline and
/// publishes only when the active line changes; the active line animates its
/// own letters.
private struct LyricsPlayhead: View {
    @EnvironmentObject private var player: PlayerManager

    let lines: [LyricLine]
    let delay: Double
    let onChange: (LyricPlayheadState) -> Void

    var body: some View {
        // The published progress only advances four times a second, so line
        // changes would visibly trail the singing. Sampling the player's own
        // clock every frame keeps the scroll on the beat; the task only
        // restarts when the active line actually changes.
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
            let next = state(for: player.liveElapsed)
            Color.clear
                .task(id: next) {
                    onChange(next)
                }
        }
        .frame(width: 1, height: 1)
        .allowsHitTesting(false)
    }

    private func state(for elapsed: Double) -> LyricPlayheadState {
        let time = elapsed + 0.05 - delay
        guard let lineIndex = lineIndex(at: time) else { return .none }
        return LyricPlayheadState(line: lineIndex)
    }

    private func lineIndex(at time: Double) -> Int? {
        var low = 0
        var high = lines.count - 1
        var result: Int?

        while low <= high {
            let middle = (low + high) / 2
            if let timestamp = lines[middle].timestamp, timestamp <= time {
                result = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }

        return result
    }

}

/// Per-song lyric timing nudge, stored on this device. Most LRC files line up
/// as-is, so an absent value means exactly on time.
private enum LyricsTiming {
    private static let prefix = "motif.lyricsDelay."

    static func delay(for id: UUID) -> Double {
        let value = UserDefaults.standard.double(forKey: prefix + id.uuidString)
        return min(max(value, -5), 5)
    }

    static func setDelay(_ value: Double, for id: UUID) {
        let clamped = min(max(value, -5), 5)
        UserDefaults.standard.set(clamped, forKey: prefix + id.uuidString)
    }
}

private struct LyricsDocumentKey: Hashable {
    let id: UUID
    let fileLength: Int
    let textLength: Int
    let source: String
    let fileStart: String
    let fileEnd: String
    let textStart: String
    let textEnd: String

    init(track: Track) {
        let file = track.lyricsFile ?? ""
        let text = track.lyrics ?? ""
        id = track.id
        fileLength = file.utf8.count
        textLength = text.utf8.count
        source = track.lyricsSource?.rawValue ?? "-"
        fileStart = String(file.prefix(24))
        fileEnd = String(file.suffix(24))
        textStart = String(text.prefix(24))
        textEnd = String(text.suffix(24))
    }
}

@MainActor
private enum LyricsDocumentCache {
    private static var documents: [LyricsDocumentKey: LyricsDocument] = [:]
    private static var keys: [LyricsDocumentKey] = []

    static func document(for track: Track) -> LyricsDocument {
        let key = LyricsDocumentKey(track: track)

        if let cached = documents[key] { return cached }

        let fileDocument = track.lyricsFile
            .flatMap { $0.isEmpty ? nil : LyricsFileParser.parse($0) }
        let textDocument = track.lyrics.flatMap { lyrics -> LyricsDocument? in
            guard !lyrics.isEmpty else { return nil }
            return LyricsParser.parse(lyrics)
        }

        let document: LyricsDocument
        if let fileDocument, fileDocument.isWordSynced {
            document = fileDocument
        } else if let textDocument, textDocument.isWordSynced {
            document = textDocument
        } else if let fileDocument, fileDocument.isSynced {
            document = fileDocument
        } else {
            document = textDocument ?? .empty
        }

        documents[key] = document
        keys.append(key)
        if keys.count > 48 {
            documents.removeValue(forKey: keys.removeFirst())
        }
        return document
    }
}
