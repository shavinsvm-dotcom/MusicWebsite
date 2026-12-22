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

    /// Desktop draws inactive lines at 38% brightness.
    static let backgroundOpacity: Double = 0.38

    static let capsuleSpring = Animation.spring(response: 0.34, dampingFraction: 0.80)

    /// The pop of the sung line. The settle tests use the same spring, so the
    /// view and the tests agree on the bounce.
    static let activeSpring = Animation.spring(
        response: LyricSettle.activeSpring.response,
        dampingFraction: LyricSettle.activeSpring.dampingFraction
    )

    /// One spring for the line gaps used by plain lyrics.
    static let spreadSpring = Animation.spring(
        response: LyricSettle.gapSpring.response,
        dampingFraction: LyricSettle.gapSpring.dampingFraction
    )
}

/// Facts owned by the drag gesture. They sit in a reference box, not SwiftUI
/// state, so a scroll frame or a finger move never redraws the lyric list.
private final class LyricGestureState {
    var lastDragTranslation: CGFloat?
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

private struct LyricContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct LyricsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager

    let track: Track

    /// Native sheet detents, as they were a week ago.
    @State private var selectedDetent: PresentationDetent = .large
    /// The pre-blurred cover from the player cache. It is drawn as a plain
    /// image, so the lyrics page never runs a live full-screen blur.
    @State private var backdropImage: UIImage?

    /// Liner's free-scroll window before follow comes back on its own.
    private static let freeScrollWindow: Double = 6

    @State private var playhead = LyricPlayheadState.none
    @State private var followsPlayback = true
    @State private var showFinder = false
    @State private var contentRevealed = false
    /// The desktop glide / pop / fling engine lives in a reference box, so the
    /// 60 fps frame loop never writes SwiftUI state for scroll positions.
    @State private var engine = DesktopLyricsMotion()
    @State private var followResumeTask: Task<Void, Never>?
    @State private var gesture = LyricGestureState()
    @State private var followPausedByDrag = false
    /// Row frames in the column's own space, without any glide offset.
    @State private var rowFrames: [Int: CGRect] = [:]
    @State private var contentHeight: CGFloat = 0
    /// Positive values show each line later, for lyric files that run ahead.
    @State private var timingDelay: Double = 0
    /// The tapped row on the untimed sheet.
    @State private var plainFocus: Int?
    /// The 60 fps lyric clock pauses when playback is stopped and no drag or
    /// fling is running, so a still lyrics sheet costs no frames.
    @State private var lyricsDragging = false
    @State private var lyricsFlinging = false
    @State private var flingTask: Task<Void, Never>?

    private var currentTrack: Track {
        library.tracks.first { existing in
            existing.id == track.id
                || (track.remoteID != nil && existing.remoteID == track.remoteID)
        } ?? track
    }

    var body: some View {
        // Resolve the row and its parsed lyrics once per body pass. The old
        // path rebuilt the cache key for every branch, badge and helper call.
        let track = currentTrack
        let document = LyricsDocumentCache.document(for: track)

        NavigationStack {
            VStack(spacing: 0) {
                header(track: track, document: document)
                    .padding(.horizontal, 24)
                    .padding(.top, 4)

                Group {
                    if document.lines.isEmpty || !document.isSynced {
                        GeometryReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    if document.lines.isEmpty {
                                        emptyState
                                    } else {
                                        plainLyrics(document)
                                    }
                                }
                                .padding(.horizontal, 24)
                                .padding(.top, 12)
                                .padding(.bottom, 120)
                            }
                            .scrollIndicators(.hidden)
                            .mask(edgeFadeMask(height: proxy.size.height))
                        }
                    } else {
                        syncedLyricsScroll(track: track, document: document)
                    }
                }
            }
            .background(lyricsBackdrop(for: track))
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.large)
            .nativeScrollHeader()
            .toolbarBackground(.hidden, for: .navigationBar)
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
        .onDisappear {
            cancelFollowResume()
            flingTask?.cancel()
            flingTask = nil
            lyricsDragging = false
            lyricsFlinging = false
            gesture.isDragging = false
            gesture.lastDragTranslation = nil
        }
        .task(id: track.id) {
            timingDelay = LyricsTiming.delay(for: track.id)
            plainFocus = nil
            contentRevealed = false
            engine.resetForNewDocument()
            // Plain and untimed lyrics have no measured rows to wait for.
            if document.lines.isEmpty || !document.isSynced {
                if reduceMotion {
                    contentRevealed = true
                } else {
                    withAnimation(.easeOut(duration: 0.35)) { contentRevealed = true }
                }
            }
        }
        .onChange(of: document.lines.count) { _ in
            if plainFocus != nil { plainFocus = nil }
            engine.resetForNewDocument()
        }
        .onChange(of: timingDelay) { value in
            LyricsTiming.setDelay(value, for: track.id)
            engine.resetFollower()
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
        .task(id: track.id) {
            await loadBackdrop(for: track)
        }
    }

    @MainActor
    private func loadBackdrop(for track: Track) async {
        backdropImage = nil
        var url = track.artworkURL
        if !DemoMode.isEnabled,
           url == nil || ArtworkImageCache.isProviderThumbnail(url!) {
            if let cached = await CatalogArtworkStore.shared.cachedArtwork(
                title: track.title,
                artist: track.artist,
                album: track.album
            ) {
                url = cached
            } else if let resolved = await CatalogArtworkStore.shared.artwork(
                title: track.title,
                artist: track.artist,
                album: track.album
            ) {
                url = resolved
            }
            guard !Task.isCancelled else { return }
        }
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
        .padding(.bottom, 12)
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

    /// The synced lyric sheet uses the desktop motion engine: the viewport
    /// jumps to the follower's target, and every line glides to its place with
    /// the per-line curve and pop spring from the guide.
    private func syncedLyricsScroll(track: Track, document: LyricsDocument) -> some View {
        GeometryReader { viewport in
            let viewportHeight = viewport.size.height
            let bottomInset = max(40, (viewportHeight * 0.5).rounded())
            let boxes = lyricBoxes(for: document)
            let clockPaused = !player.isPlaying && !lyricsDragging && !lyricsFlinging
            // The list stays hidden until every row is measured and the
            // height is known. The first visible frame is then already at the
            // current line instead of jumping up from the top of the song.
            let ready = !boxes.isEmpty
                && boxes.count == document.lines.count
                && contentHeight > 0

            TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: clockPaused)) { context in
                let nowMs = context.date.timeIntervalSinceReferenceDate * 1000
                let timeMs = (player.liveElapsed - timingDelay) * 1000
                let frame = engine.frame(
                    nowMs: nowMs,
                    timeMs: timeMs,
                    playing: player.isPlaying,
                    reduceMotion: reduceMotion,
                    following: followsPlayback,
                    boxes: boxes,
                    viewportHeight: Double(viewportHeight),
                    maxScroll: Double(max(0, contentHeight - viewportHeight)),
                    activeIndex: playhead.line,
                    lines: document.lines
                )

                ZStack(alignment: .top) {
                    contentColumn(
                        track: track,
                        document: document,
                        bottomInset: bottomInset,
                        frame: frame
                    )
                    .offset(y: CGFloat(-frame.position))
                    // Hidden until the rows are measured, so the first visible
                    // frame is already at the current line. `ready` is derived
                    // from the measurements themselves, so a missed preference
                    // callback can never leave the list hidden. No animation
                    // here: animating this branch would also slide the offset
                    // in from the top of the song.
                    .opacity(ready ? 1 : 0)
                }
                .frame(width: viewport.size.width, height: viewportHeight, alignment: .top)
                .mask(edgeFadeMask(height: viewportHeight))
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(lyricDragGesture)
            }
            .onPreferenceChange(LyricRowFrameKey.self) { frames in
                let changed = frames.count != rowFrames.count || frames.contains { key, value in
                    guard let old = rowFrames[key] else { return true }
                    return abs(old.minY - value.minY) > 0.5 || abs(old.height - value.height) > 0.5
                }
                guard changed else { return }
                rowFrames = frames
            }
            .onPreferenceChange(LyricContentHeightKey.self) { height in
                guard abs(height - contentHeight) > 0.5 else { return }
                contentHeight = height
            }
            .overlay(alignment: .topLeading) {
                LyricsPlayhead(
                    timestamps: document.lines.compactMap { $0.timestamp },
                    delay: timingDelay
                ) { next in
                    guard next != playhead else { return }
                    playhead = next
                }
            }
        }
        .onChange(of: followsPlayback) { follows in
            guard follows else { return }
            cancelFollowResume()
            gesture.isDragging = false
            gesture.lastDragTranslation = nil
            followPausedByDrag = false
            engine.beginFollowing()
        }
    }

    private func contentColumn(
        track: Track,
        document: LyricsDocument,
        bottomInset: CGFloat,
        frame: DesktopLyricsFrame
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(document.lines.enumerated()), id: \.element.id) { index, line in
                syncedRow(index: index, line: line, frame: frame)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(name: "lyricsMotionContent")
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: LyricContentHeightKey.self,
                    value: proxy.size.height
                )
            }
        )
    }

    private func syncedRow(index: Int, line: LyricLine, frame: DesktopLyricsFrame) -> some View {
        let isActive = index == playhead.line
        let offsetY = index < frame.offsets.count ? frame.offsets[index] : 0
        // Keep the pop inside the column. Word-timed lines already pop each
        // word, so a whole-line scale would double the size and clip the row.
        let activeScale: CGFloat = (isActive && !reduceMotion && line.words.isEmpty)
            ? CGFloat(min(frame.activeScale, 1.03))
            : 1

        return HStack(alignment: .top, spacing: 12) {
            Capsule()
                .fill(Color.white.opacity(0.92))
                .frame(width: 2, height: 25)
                .padding(.top, 4)
                .scaleEffect(y: isActive ? 1 : 0.001, anchor: .center)
                .opacity(isActive ? 1 : 0)
                .animation(reduceMotion ? nil : LyricMotion.capsuleSpring, value: isActive)

            lyricLineView(line, isActive: isActive)
                .opacity(isActive ? 1 : LyricMotion.backgroundOpacity)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.32),
                    value: isActive
                )
                .scaleEffect(activeScale, anchor: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
        // Measured before the glide offset, so the stored place is the row's
        // real place in the column.
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: LyricRowFrameKey.self,
                    value: [line.id: proxy.frame(in: .named("lyricsMotionContent"))]
                )
            }
        )
        .offset(y: CGFloat(offsetY))
        .contentShape(Rectangle())
        .onTapGesture {
            seek(to: line)
        }
    }

    /// Feathers the scrolling content itself to zero alpha at the edges.
    private func edgeFadeMask(height: CGFloat) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [Color.black.opacity(0), Color.black],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 38)

            Color.black

            LinearGradient(
                colors: [Color.black, Color.black.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 58)
        }
        .frame(maxWidth: .infinity)
    }

    /// Boxes for the desktop scroll plan. Empty until every row has been laid
    /// out and measured, so the follower never works with half a list.
    private func lyricBoxes(for document: LyricsDocument) -> [LinerLineBox] {
        guard !document.lines.isEmpty else { return [] }
        var boxes: [LinerLineBox] = []
        boxes.reserveCapacity(document.lines.count)
        for index in document.lines.indices {
            let line = document.lines[index]
            guard let frame = rowFrames[line.id] else { return [] }
            let startMs = (line.timestamp ?? 0) * 1000
            let nextStartMs: Double
            if index + 1 < document.lines.count,
               let next = document.lines[index + 1].timestamp {
                nextStartMs = next * 1000
            } else {
                nextStartMs = startMs + 8000
            }
            let endMs = max(startMs + 400, nextStartMs)
            let linerLine = LinerLyricLine(
                startMs: startMs,
                durationMs: max(0, endMs - startMs),
                endMs: endMs,
                nextStartMs: nextStartMs
            )
            boxes.append(
                LinerLineBox(
                    top: Double(frame.minY),
                    height: Double(frame.height),
                    line: linerLine
                )
            )
        }
        return boxes.count == document.lines.count ? boxes : []
    }

    private var lyricDragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                let now = Date()
                if followsPlayback {
                    followsPlayback = false
                    followPausedByDrag = true
                    engine.resetFollower()
                }
                let previous = gesture.lastDragTranslation ?? value.translation.height
                let deltaY = value.translation.height - previous
                gesture.lastDragTranslation = value.translation.height
                gesture.isDragging = true
                gesture.lastDragActivity = now
                flingTask?.cancel()
                lyricsFlinging = false
                lyricsDragging = true
                engine.manualScroll(
                    scrollDelta: -Double(deltaY),
                    nowMs: now.timeIntervalSinceReferenceDate * 1000
                )
                if followPausedByDrag { scheduleFollowResume() }
            }
            .onEnded { _ in
                gesture.lastDragTranslation = nil
                gesture.isDragging = false
                gesture.lastDragActivity = Date()
                lyricsDragging = false
                startFlingWindow()
                if followPausedByDrag { scheduleFollowResume() }
            }
    }

    /// Keeps the frame clock alive while the fling decays (about 1.6 s).
    private func startFlingWindow() {
        flingTask?.cancel()
        lyricsFlinging = true
        flingTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            lyricsFlinging = false
        }
    }

    private func seek(to line: LyricLine) {
        guard let timestamp = line.timestamp,
              player.current?.id == currentTrack.id
        else { return }
        player.seek(to: max(0, timestamp))
        cancelFollowResume()
        flingTask?.cancel()
        flingTask = nil
        lyricsDragging = false
        lyricsFlinging = false
        gesture.isDragging = false
        gesture.lastDragTranslation = nil
        followPausedByDrag = false
        if followsPlayback {
            engine.resetFollower()
        } else {
            followsPlayback = true
        }
    }

    /// Word-synced lines always use `KaraokeLine`, active or not. The active
    /// line fills one word at a time; inactive lines draw the same words in
    /// the same flow layout. Switching between the two states never changes
    /// where words wrap, so words stay in place after a scroll.
    /// Untimed and line-synced lines stay a single Text.
    @ViewBuilder
    private func lyricLineView(_ line: LyricLine, isActive: Bool) -> some View {
        let fontSize: CGFloat = 27
        let weight: Font.Weight = .semibold

        if !line.words.isEmpty {
            KaraokeLine(
                line: line,
                delay: timingDelay,
                fontSize: fontSize,
                weight: weight,
                lineSpacing: 5,
                isActive: isActive
            )
            .equatable()
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Text(line.text)
                .font(.system(size: fontSize, weight: weight, design: .serif))
                .tracking(-0.35)
                .lineSpacing(5)
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    private func setFollowing(_ follows: Bool) {
        guard follows != followsPlayback else { return }
        cancelFollowResume()
        gesture.isDragging = false
        gesture.lastDragTranslation = nil
        if follows {
            followPausedByDrag = false
            followsPlayback = true
        } else {
            followPausedByDrag = false
            followsPlayback = false
        }
    }

    private func cancelFollowResume() {
        gesture.followResumeToken &+= 1
        followResumeTask?.cancel()
        followResumeTask = nil
    }

    /// Desktop turns follow back on after six quiet seconds. One task watches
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
                    if Date().timeIntervalSince(gesture.lastDragActivity) >= Self.freeScrollWindow {
                        gesture.isDragging = false
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    continue
                }
                let remaining = Self.freeScrollWindow
                    - Date().timeIntervalSince(gesture.lastDragActivity)
                if remaining <= 0 {
                    // The onChange handler resets the follower, which snaps
                    // back to the current line on the next frame.
                    followsPlayback = true
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
        }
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
