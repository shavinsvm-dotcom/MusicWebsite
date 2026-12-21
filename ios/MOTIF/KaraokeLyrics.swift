import Foundation
import SwiftUI

/// A word-timed lyric line. Every word-timed line uses the same
/// `WordFlowLayout` whether it is active or not, so the active line moving
/// after a scroll never changes where words wrap or sit.
///
/// The outer view is `Equatable` and does not observe the player, so the
/// master lyric clock rebuilding the column each frame skips every inactive
/// line. Only the one active line (`ActiveKaraokeLine`) runs the word clock.
struct KaraokeLine: View, Equatable {
    let line: LyricLine
    let delay: Double
    let fontSize: CGFloat
    let weight: Font.Weight
    /// Row gap for wrapped lines, matched to the plain lyric text so becoming
    /// the active line never changes the row's height.
    let lineSpacing: CGFloat
    let isActive: Bool

    static func == (lhs: KaraokeLine, rhs: KaraokeLine) -> Bool {
        lhs.isActive == rhs.isActive
            && lhs.line.id == rhs.line.id
            && lhs.line.text == rhs.line.text
            && lhs.line.words.count == rhs.line.words.count
            && lhs.delay == rhs.delay
            && lhs.fontSize == rhs.fontSize
            && lhs.weight == rhs.weight
            && lhs.lineSpacing == rhs.lineSpacing
    }

    var body: some View {
        Group {
            if isActive {
                ActiveKaraokeLine(
                    line: line,
                    delay: delay,
                    fontSize: fontSize,
                    weight: weight,
                    lineSpacing: lineSpacing
                )
            } else {
                // Inactive lines draw the same words in the same flow, with
                // no fill, no glow and no clock.
                let space = fontSize * 0.26
                WordFlowLayout(verticalSpacing: lineSpacing) {
                    ForEach(Self.makePieces(for: line)) { piece in
                        Text(piece.text)
                            .font(.system(size: fontSize, weight: weight, design: .serif))
                            .tracking(-0.35)
                            .foregroundColor(.white)
                            .fixedSize()
                            .padding(.trailing, piece.spaceAfter ? space : 0)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }

    fileprivate struct Piece: Identifiable {
        let id: Int
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let spaceAfter: Bool
    }

    fileprivate static func makePieces(for line: LyricLine) -> [Piece] {
        line.words.enumerated().map { index, word in
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let nextStart = index + 1 < line.words.count ? line.words[index + 1].start : nil
            let end = word.end ?? nextStart ?? (word.start + 0.4)
            let spaced = word.text.last?.isWhitespace == true
                || (index + 1 < line.words.count
                    && line.words[index + 1].text.first?.isWhitespace == true)

            return Piece(
                id: word.id,
                text: trimmed.isEmpty ? word.text : trimmed,
                start: word.start,
                end: max(end, word.start + 0.08),
                spaceAfter: spaced
            )
        }
    }
}

/// The active word-timed line. Each word is one pair of identical Text views:
/// a dim base and a bright copy clipped from the leading edge by the word's
/// progress. The letters in both layers are the same Text, so the fill can
/// never change the shape or width of a word.
private struct ActiveKaraokeLine: View {
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let line: LyricLine
    let delay: Double
    let fontSize: CGFloat
    let weight: Font.Weight
    let lineSpacing: CGFloat

    /// A small head start makes the word light as its syllable begins.
    static let lead: Double = 0.05

    private typealias Piece = KaraokeLine.Piece
    private let pieces: [Piece]

    init(
        line: LyricLine,
        delay: Double,
        fontSize: CGFloat,
        weight: Font.Weight,
        lineSpacing: CGFloat
    ) {
        self.line = line
        self.delay = delay
        self.fontSize = fontSize
        self.weight = weight
        self.lineSpacing = lineSpacing
        self.pieces = KaraokeLine.makePieces(for: line)
    }

    var body: some View {
        // Sixty frames a second while a word is being sung, and no timeline
        // updates at all while paused.
        TimelineView(
            .animation(minimumInterval: 1.0 / 60.0, paused: !player.isPlaying)
        ) { _ in
            let time = player.liveElapsed + Self.lead - delay
            let space = fontSize * 0.26
            WordFlowLayout(verticalSpacing: lineSpacing) {
                ForEach(pieces) { piece in
                    KaraokeWordFill(
                        text: piece.text,
                        progress: Self.progress(for: piece, time: time),
                        glow: reduceMotion ? 0 : Self.glow(for: piece, time: time),
                        fontSize: fontSize,
                        weight: weight
                    )
                    .equatable()
                    .padding(.trailing, piece.spaceAfter ? space : 0)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }

    private static func progress(for piece: Piece, time: Double) -> Double {
        LinerKaraokeFill.wordFraction(
            time: time,
            start: piece.start,
            end: piece.end
        )
    }

    /// Liner's word glow: brightest while the word is sung, then a short
    /// fade after it ends. Upcoming and long-finished words stay dark.
    private static func glow(for piece: Piece, time: Double) -> Double {
        switch KaraokeTiming.phase(start: piece.start, end: piece.end, time: time) {
        case .upcoming, .finished:
            return 0
        case .live(let liveTime):
            if liveTime <= piece.end {
                return 0.35 + 0.65 * progress(for: piece, time: liveTime)
            }
            return max(0, min(1, 1 - (liveTime - piece.end) / KaraokeTiming.glowTail))
        }
    }
}

/// One word drawn as a dim base and a bright copy clipped to the sung part.
/// Upcoming and finished words keep identical inputs from frame to frame, so
/// the equatable wrapper skips their bodies.
private struct KaraokeWordFill: View, Equatable {
    let text: String
    let progress: Double
    let glow: Double
    let fontSize: CGFloat
    let weight: Font.Weight

    /// Liner's word pop and halo around the part that is being sung.
    private static let scaleBoost: Double = 0.05
    private static let glowAlpha: Double = 0.58
    private static let glowRadius: CGFloat = 9

    var body: some View {
        let clamped = min(max(progress, 0), 1)
        let energy = min(max(glow, 0), 1)

        ZStack(alignment: .leading) {
            word
                .foregroundStyle(.white.opacity(0.38))
            word
                .foregroundStyle(.white)
                .mask(alignment: .leading) {
                    Rectangle()
                        .scaleEffect(x: max(clamped, 0.001), anchor: .leading)
                }
                .shadow(
                    color: .white.opacity(Self.glowAlpha * energy),
                    radius: Self.glowRadius
                )
                .opacity(clamped > 0 ? 1 : 0)
                .scaleEffect(
                    CGFloat(1 + Self.scaleBoost * energy),
                    anchor: .center
                )
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private var word: some View {
        Text(text)
            .font(.system(size: fontSize, weight: weight, design: .serif))
            .tracking(-0.35)
    }

    static func == (lhs: KaraokeWordFill, rhs: KaraokeWordFill) -> Bool {
        lhs.text == rhs.text
            && lhs.progress == rhs.progress
            && lhs.glow == rhs.glow
            && lhs.fontSize == rhs.fontSize
            && lhs.weight == rhs.weight
    }
}

/// Wraps word views like text: words stay whole, rows break at the container
/// width, and rows keep the same extra leading as the rest of the lyric list.
struct WordFlowLayout: Layout {
    var verticalSpacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            x += size.width
            widest = max(widest, x)
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(
            width: proposal.width ?? widest,
            height: subviews.isEmpty ? 0 : y + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + verticalSpacing
                x = bounds.minX
                rowHeight = 0
            }

            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )

            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}
