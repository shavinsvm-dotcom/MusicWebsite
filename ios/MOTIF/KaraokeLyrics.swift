import Foundation
import SwiftUI

/// The active line built from one view per timed word. Each word's bright copy
/// is revealed left to right as its own start/end window passes, so held
/// syllables sweep instead of snapping from grey to white.
struct KaraokeLine: View {
    @EnvironmentObject private var progress: PlaybackProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let line: LyricLine
    let delay: Double
    let fontSize: CGFloat
    let weight: Font.Weight

    private struct Piece: Identifiable {
        let id: Int
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let spaceAfter: Bool
    }

    var body: some View {
        let time = progress.elapsed + 0.06 - delay
        let space = fontSize * 0.26
        let pieces = makePieces()

        WordFlowLayout(verticalSpacing: 8) {
            ForEach(pieces) { piece in
                KaraokeWord(
                    text: piece.text,
                    fill: fill(for: piece, at: time),
                    fontSize: fontSize,
                    weight: weight,
                    reducesMotion: reduceMotion
                )
                .padding(.trailing, piece.spaceAfter ? space : 0)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }

    private func makePieces() -> [Piece] {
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

    private func fill(for piece: Piece, at time: TimeInterval) -> Double {
        if time >= piece.end { return 1 }
        if time <= piece.start { return 0 }
        return min(max((time - piece.start) / max(piece.end - piece.start, 0.08), 0), 1)
    }
}

/// One word drawn twice: a dim base and a bright copy revealed by a leading
/// mask. The mask is the only thing that moves, so the fill reads like ink
/// being painted into the letters.
struct KaraokeWord: View {
    let text: String
    let fill: Double
    let fontSize: CGFloat
    let weight: Font.Weight
    let reducesMotion: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            word.opacity(0.38)
            word.mask(alignment: .leading) {
                Rectangle()
                    .scaleEffect(x: max(fill, 0.001), anchor: .leading)
                    .animation(
                        reducesMotion ? nil : .linear(duration: 0.24),
                        value: fill
                    )
            }
        }
        .fixedSize()
    }

    private var word: some View {
        Text(text)
            .font(.system(size: fontSize, weight: weight, design: .serif))
            .tracking(-0.35)
            .foregroundStyle(.white)
            .fixedSize()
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
