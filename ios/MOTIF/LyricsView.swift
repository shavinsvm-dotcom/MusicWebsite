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

struct LyricsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var player: PlayerManager

    let track: Track

    @StateObject private var lyricsHandle = LyricsRendererHandle()

    @State private var showFinder = false
    @State private var contentRevealed = false
    /// The pre-blurred cover from the player cache. It is drawn as a plain
    /// image, so the lyric sheet never runs a live full-screen blur.
    @State private var backdropImage: UIImage?
    @State private var selectedDetent: PresentationDetent = .large
    /// Positive values show each line later, for lyric files that run ahead.
    @State private var timingDelay: Double = 0
    /// The tapped row on the untimed sheet. It keeps the same pop and open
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
        // Resolve the row and its parsed lyrics once per body pass.
        let track = currentTrack
        let document = LyricsDocumentCache.document(for: track)
        let activePlayer = player

        NavigationStack {
            VStack(spacing: 0) {
                header(track: track, document: document)
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 12)

                if document.lines.isEmpty {
                    ScrollView {
                        emptyState
                            .padding(.horizontal, 24)
                            .padding(.top, 8)
                            .padding(.bottom, 100)
                    }
                    .scrollIndicators(.hidden)
                } else if document.isSynced {
                    // One Core Graphics canvas draws the whole lyric column:
                    // cached static line bitmaps, the live karaoke line,
                    // Liner's staggered scroll glides, edge fog and the drag
                    // and tap gestures. No SwiftUI row or letter views sit in
                    // the per-frame path.
                    LinerLyricsView(
                        document: document,
                        trackID: track.id,
                        delay: timingDelay,
                        reduceMotion: reduceMotion,
                        isPlaying: activePlayer.isPlaying,
                        handle: lyricsHandle,
                        timeProvider: {
                            (activePlayer.liveElapsed, activePlayer.isPlaying)
                        },
                        onSeek: { seconds in
                            guard activePlayer.current?.id == track.id else { return }
                            activePlayer.seek(to: max(0, seconds))
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lyrics.canvas")
                } else {
                    ScrollView {
                        plainLyrics(document)
                            .padding(.horizontal, 24)
                            .padding(.top, 4)
                            .padding(.bottom, 100)
                    }
                    .scrollIndicators(.hidden)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                LyricsWakeObserver(handle: lyricsHandle)
            }
            .background(lyricsBackdrop(for: track))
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
                            lyricsHandle.setFollowing(!lyricsHandle.isFollowing)
                        } label: {
                            Image(systemName: lyricsHandle.isFollowing ? "location.fill" : "location.slash")
                        }
                        .accessibilityLabel(lyricsHandle.isFollowing ? "Stop following lyrics" : "Follow lyrics")
                        .accessibilityIdentifier("lyrics.follow")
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
    }

    /// One untimed row. The tapped row pops on the active spring and the gaps
    /// around it open and close on the gap spring.
    private func plainLyricRow(_ line: LyricLine, index: Int) -> some View {
        let isFocused = plainFocus == index
        let steps = LyricSettle.spreadSteps(index: index, anchor: 0)
        let lift = LyricSettle.plainLift
            + LyricSettle.plainSpreadPoints * Double(steps)
        let entryOffset: CGFloat = reduceMotion || contentRevealed ? 0 : CGFloat(lift)
        let focusScale: CGFloat = isFocused && !reduceMotion
            ? 1 + CGFloat(LyricSettle.activeScaleBoost)
            : 1
        let activeSpring = Animation.spring(
            response: LyricSettle.activeSpring.response,
            dampingFraction: LyricSettle.activeSpring.dampingFraction
        )
        let spreadSpring = Animation.spring(
            response: LyricSettle.gapSpring.response,
            dampingFraction: LyricSettle.gapSpring.dampingFraction
        )
        let activeAnimation = reduceMotion ? nil : activeSpring
        let spreadAnimation = reduceMotion ? nil : spreadSpring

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
}

/// A tiny observer that wakes the canvas after a seek. It keeps the paused
/// sheet free of timers without making the whole lyric screen redraw.
private struct LyricsWakeObserver: View {
    @EnvironmentObject private var progress: PlaybackProgress
    let handle: LyricsRendererHandle

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .onChange(of: progress.seekSerial) { _ in
                handle.wake()
            }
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
