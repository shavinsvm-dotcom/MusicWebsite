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
    /// Liner's weighty scroll landing, on a spring instead of a linear slide.
    static func glide(duration: Double) -> Animation {
        .spring(
            response: min(max(duration, 0.42), 0.68),
            dampingFraction: 0.86
        )
    }

    /// Background rows shrink and dim on their own spring when a line ends
    /// or becomes current.
    static let backgroundSpring = Animation.spring(response: 0.42, dampingFraction: 0.82)

    /// Liner draws inactive lines at 75% size and about 30% brightness.
    static let backgroundScale: CGFloat = 0.75
    static let backgroundOpacity: Double = 0.30

    static let glideDuration: Double = 0.78
    static let shortestGlide: Double = 0.22
    /// A glide covers this share of the line's own sung duration.
    static let glideShare: Double = 0.6

    static let capsuleSpring = Animation
        .interpolatingSpring(mass: 1, stiffness: 240, damping: 18, initialVelocity: 0)

    /// The pop of the sung line. The settle tests use the same spring, so the
    /// view and the tests agree on the bounce.
    static let activeSpring = Animation.spring(
        response: LyricSettle.activeSpring.response,
        dampingFraction: LyricSettle.activeSpring.dampingFraction
    )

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

/// Facts owned by the drag gesture. They sit in a reference box, not SwiftUI
/// state, so a scroll frame or a finger move never redraws the lyric list.
private final class LyricGestureState {
    var freeScrollOffset: CGFloat?
    var lastDragActivity = Date.distantPast
    var isDragging = false
    /// Identifies the one follow-resume timer. A cancelled timer that wakes
    /// late must not clear the reference to a newer timer.
    var followResumeToken = 0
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
    /// The pre-blurred cover from the player cache. It is drawn as a plain
    /// image, so the lyric sheet never runs a live full-screen blur.
    @State private var backdropImage: UIImage?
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
    /// Free scroll position, drag activity and finger state live in a
    /// reference box, so scrolling or dragging never writes SwiftUI state and
    /// never redraws the whole sheet.
    @State private var gesture = LyricGestureState()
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
    /// The tapped row on the untimed sheet. It gets the same pop and open
    /// gaps as a sung line, but there is no playback time to seek to.
    @State private var plainFocus: Int?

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
        // Resolve the row and its parsed lyrics once per body pass. The old
        // path rebuilt the cache key for every branch, badge and helper call.
        let track = currentTrack
        let document = LyricsDocumentCache.document(for: track)

        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header(track: track, document: document)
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
                            syncedLyrics(document)
                        } else {
                            plainLyrics(document)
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
                .background(lyricsBackdrop(for: track))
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
                    // The position is recorded in the gesture box, not in
                    // SwiftUI state, so free scrolling does not redraw the sheet.
                    guard !followsPlayback else { return }
                    gesture.freeScrollOffset = offset
                }
                // Live outside the scrolling content so the clock keeps
                // working when the active line is far from the top.
                .overlay(alignment: .topLeading) {
                    LyricsPlayhead(
                        timestamps: document.lines.compactMap { $0.timestamp },
                        delay: timingDelay
                    ) { next in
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
                            guard followPausedByDrag else { return }
                            gesture.isDragging = true
                            gesture.lastDragActivity = Date()
                            scheduleFollowResume()
                        }
                        .onEnded { _ in
                            guard followPausedByDrag, !followsPlayback else { return }
                            gesture.isDragging = false
                            gesture.lastDragActivity = Date()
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
                    cancelFollowResume()
                    gesture.isDragging = false
                    // Resuming after any free scroll (a drag or the toolbar
                    // toggle) starts from the measured scroll position, so the
                    // first move still settles on the row springs.
                    let fromOffset = gesture.freeScrollOffset
                    gesture.freeScrollOffset = nil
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

                if document.isSynced {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            setFollowing(!followsPlayback)
                        } label: {
                            Image(systemName: followsPlayback ? "location.fill" : "location.slash")
                        }
                        .accessibilityLabel(followsPlayback ? "Stop following lyrics" : "Follow lyrics")
                    }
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
            withAnimation(.easeOut(duration: 0.55)) { contentRevealed = true }
        }
        .onDisappear {
            glideResetTask?.cancel()
            glideResetTask = nil
            cancelFollowResume()
            spreadResetTask?.cancel()
            spreadResetTask = nil
            gesture.isDragging = false
        }
        .task(id: track.id) {
            timingDelay = LyricsTiming.delay(for: track.id)
            plainFocus = nil
        }
        .onChange(of: document.lines.count) { _ in
            if plainFocus != nil { plainFocus = nil }
        }
        .onChange(of: timingDelay) { value in
            LyricsTiming.setDelay(value, for: track.id)
        }
        .sheet(isPresented: $showFinder) {
            LyricsFinderView(track: currentTrack)
                .environmentObject(library)
        }
    }

    /// The cover comes from the player's backdrop cache already blurred and
    /// colour graded. Drawing it without a blur modifier or an endless scale
    /// animation removes a full-screen offscreen pass on every frame.
    private func lyricsBackdrop(for track: Track) -> some View {
        ZStack {
            AppBackground()

            if let image = backdropImage {
                GeometryReader { proxy in
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .opacity(0.42)
                }
            }

            LinearGradient(
                colors: [.black.opacity(0.18), .black.opacity(0.42), .black.opacity(0.70)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .task(id: track.artworkURL) {
            await loadBackdrop(for: track.artworkURL)
        }
    }

    @MainActor
    private func loadBackdrop(for url: URL?) async {
        guard let url else {
            backdropImage = nil
            return
        }
        let cached = PlaybackBackdropCache.shared.image(for: url)
        if backdropImage !== cached {
            backdropImage = cached
        }
        guard cached == nil else { return }
        let prepared = await PlaybackBackdropCache.shared.prepare(for: url)
        guard !Task.isCancelled else { return }
        backdropImage = prepared
    }

    private func header(track: Track, document: LyricsDocument) -> some View {
        HStack(spacing: 14) {
            ArtworkView(
                url: track.artworkURL,
                seed: track.title + track.artist,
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

                    if let badge = syncBadge(document) {
                        glassBadge(badge)
                    }

                    if track.lyricsSource == .automatic {
                        glassBadge("AUTO")
                    }
                }

                Text(track.title)
                    .font(.headline)
                    .lineLimit(2)

                Text(track.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text(lyricsStatus(document))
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

    private func syncBadge(_ document: LyricsDocument) -> String? {
        if document.isWordSynced { return "WORD SYNC" }
        if document.isSynced { return "SYNCED" }
        if !document.lines.isEmpty { return "PLAIN" }
        return nil
    }

    private func lyricsStatus(_ document: LyricsDocument) -> String {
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

    private func syncedLyrics(_ document: LyricsDocument) -> some View {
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
                        // Inactive lines are smaller and darker like Liner's
                        // canvas. This is a drawing transform, so the exact
                        // old text typography and row layout never change.
                        .scaleEffect(
                            isActive ? 1 : LyricMotion.backgroundScale,
                            anchor: .leading
                        )
                        .opacity(isActive ? 1 : LyricMotion.backgroundOpacity)
                        .animation(
                            reduceMotion ? nil : LyricMotion.backgroundSpring,
                            value: isActive
                        )
                        // The sung line pops through a drawing transform, so
                        // the bounce never changes the row's layout size and
                        // the column never reflows or jumps.
                        .scaleEffect(
                            isActive && !reduceMotion
                                ? 1 + CGFloat(LyricSettle.activeScaleBoost)
                                : 1,
                            anchor: .leading
                        )
                        .animation(
                            reduceMotion ? nil : LyricMotion.activeSpring,
                            value: isActive
                        )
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
                .foregroundColor(.white)
        }
    }

    private func plainLyrics(_ document: LyricsDocument) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                plainLyricRow(line, index: index)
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

    /// One untimed row. The tapped row pops on the active spring and the gaps
    /// around it open and close on the gap spring, so plain lyrics get the
    /// same weight as a sung line without a playback clock.
    private func plainLyricRow(_ line: LyricLine, index: Int) -> some View {
        let isFocused = plainFocus == index
        let steps = LyricSettle.spreadSteps(index: index, anchor: 0)
        let lift = LyricSettle.plainLift
            + LyricSettle.plainSpreadPoints * Double(steps)
        let entryOffset: CGFloat = reduceMotion || contentRevealed ? 0 : CGFloat(lift)
        let focusScale: CGFloat = isFocused && !reduceMotion
            ? 1 + CGFloat(LyricSettle.activeScaleBoost)
            : 1
        let activeAnimation = reduceMotion ? nil : LyricMotion.activeSpring
        let spreadAnimation = reduceMotion ? nil : LyricMotion.spreadSpring

        return Text(line.text)
            .font(.system(size: 25, weight: .regular, design: .serif))
            .tracking(-0.25)
            .lineSpacing(11)
            .foregroundStyle(.white.opacity(isFocused ? 1 : 0.92))
            .scaleEffect(focusScale, anchor: .leading)
            .animation(activeAnimation, value: isFocused)
            .frame(maxWidth: .infinity, alignment: .leading)
            .offset(y: entryOffset)
            .animation(plainSettleAnimation(for: index), value: contentRevealed)
            .offset(y: plainSpreadOffset(index))
            .animation(spreadAnimation, value: plainFocus)
            .contentShape(Rectangle())
            .onTapGesture {
                plainFocus = isFocused ? nil : index
            }
    }

    /// Opens the gaps around the focused plain row. Rows above move up and
    /// rows below move down, capped at the same three steps as a timed line.
    private func plainSpreadOffset(_ index: Int) -> CGFloat {
        guard let anchor = plainFocus else { return 0 }
        let steps = LyricSettle.spreadSteps(index: index, anchor: anchor)
        return CGFloat(steps) * CGFloat(LyricSettle.spreadPoints)
    }

    /// Plain lyrics have no clock to follow, so every row lifts in on the
    /// same spring when the sheet opens and the tapped row pops afterwards.
    /// The rows are separate views, so each one can overshoot and rest alone.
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
            // The scroll may not move (the last lines clamp at the bottom, a
            // seek jumps, or the target is already centred). The gaps still
            // open and close around the new sung line.
            resetFollowOffsets()
            glideSerial &+= 1
            let motion = LyricGlide(
                serial: glideSerial,
                anchor: line,
                delta: 0,
                gap: lineGap(for: line)
            )
            glide = motion
            armSpread(serial: motion.serial, duration: duration)
            withAnimation(LyricMotion.glide(duration: duration)) {
                proxy.scrollTo(id, anchor: .center)
            }
            scheduleGlideReset(for: motion)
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
        cancelFollowResume()
        if follows {
            gesture.isDragging = false
            followsPlayback = true
        } else {
            gesture.isDragging = false
            gesture.freeScrollOffset = nil
            followPausedByDrag = false
            pendingResumeOffset = nil
            followsPlayback = false
        }
    }

    private func cancelFollowResume() {
        gesture.followResumeToken &+= 1
        followResumeTask?.cancel()
        followResumeTask = nil
    }

    /// Liner turns follow back on after six quiet seconds. One task watches
    /// the last finger movement, so holding the finger down cannot resume
    /// follow early and a cancelled gesture still recovers. The end of a
    /// normal drag starts the six seconds from that moment.
    private func scheduleFollowResume() {
        guard followResumeTask == nil else { return }
        gesture.followResumeToken &+= 1
        let token = gesture.followResumeToken
        followResumeTask = Task { @MainActor in
            defer {
                if gesture.followResumeToken == token { followResumeTask = nil }
            }
            while !Task.isCancelled {
                guard followPausedByDrag, !followsPlayback else { return }
                if gesture.isDragging {
                    // A drag that never sends its end event releases after the
                    // same quiet window. Waking four times a second here costs
                    // nothing visible and never touches SwiftUI state.
                    if Date().timeIntervalSince(gesture.lastDragActivity) >= Self.freeScrollWindow {
                        gesture.isDragging = false
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    continue
                }
                let remaining = Self.freeScrollWindow
                    - Date().timeIntervalSince(gesture.lastDragActivity)
                if remaining <= 0 {
                    // The onChange handler owns the scroll and the settle.
                    followsPlayback = true
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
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
/// playback tick. It sleeps until the next line start, publishes only when the
/// active line changes, and wakes again when playback pauses, seeks or shifts
/// timing. No frame-by-frame polling while the text is steady.
private struct LyricsPlayhead: View {
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var progress: PlaybackProgress

    let timestamps: [Double]
    let delay: Double
    let onChange: (LyricPlayheadState) -> Void

    @State private var nudge = 0
    @State private var delivered = LyricPlayheadState.none
    @State private var sample = LyricPlayheadSample()

    /// A small head start, matched to the karaoke fill.
    private static let lead: Double = 0.05
    /// A forward jump bigger than normal 4 Hz tick lag is a seek.
    private static let seekThreshold: Double = 0.6

    private struct TaskKey: Equatable {
        let timestamps: [Double]
        let delay: Double
        let nudge: Int
        let seekSerial: Int
    }

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .task(id: TaskKey(
                timestamps: timestamps,
                delay: delay,
                nudge: nudge,
                seekSerial: progress.seekSerial
            )) {
                await followLines()
            }
            .onChange(of: player.isPlaying) { _ in
                nudge &+= 1
            }
            .onChange(of: progress.elapsed) { elapsed in
                // Explicit seeks bump `seekSerial` and restart the wake loop
                // exactly. Track loops and crossfades can also move the clock
                // without a seek, so catch a backward move or a large forward
                // jump here. The ordinary four samples a second are ignored
                // without touching view state.
                let previous = sample.elapsed
                sample.elapsed = elapsed
                guard let previous else {
                    nudge &+= 1
                    return
                }
                if !player.isPlaying
                    || elapsed < previous - 0.01
                    || elapsed - previous > Self.seekThreshold {
                    nudge &+= 1
                }
            }
    }

    @MainActor
    private func followLines() async {
        while !Task.isCancelled {
            let audioTime = player.liveElapsed
            let time = audioTime + Self.lead - delay
            let step = LyricLineClock.step(
                timestamps: timestamps,
                time: time,
                isPlaying: player.isPlaying
            )
            let next = LyricPlayheadState(line: step.line)
            if next != delivered {
                delivered = next
                onChange(next)
            }
            guard let wait = step.wait else { return }
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }
}

/// Last published progress sample. It is a reference box so a 4 Hz progress
/// tick can be compared with the previous one without redrawing the sheet.
private final class LyricPlayheadSample {
    var elapsed: Double?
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
