import Foundation
import SwiftUI

/// The active line built from one view per timed word, and one view per letter
/// inside each word. Letters fill, grow and glow as they are sung, so the line
/// moves like Apple Music's karaoke instead of switching whole words on.
struct KaraokeLine: View {
    /// The player clock is frame-accurate, so letters fill on the audio rather
    /// than on the quarter-second progress samples.
    @EnvironmentObject private var player: PlayerManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let line: LyricLine
    let delay: Double
    let fontSize: CGFloat
    let weight: Font.Weight
    /// Row gap for wrapped lines, matched to the plain lyric text so becoming
    /// the active line never changes the row's height.
    let lineSpacing: CGFloat

    /// A small head start makes the letter light as its syllable begins.
    static let lead: Double = 0.05

    private struct Piece: Identifiable {
        let id: Int
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let spaceAfter: Bool
        let letters: [KaraokeGlyph]
        let complexScript: Bool
        let isRightToLeft: Bool
    }

    /// Built once per line instead of on every frame of the karaoke clock.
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
        self.pieces = Self.makePieces(for: line)
    }

    var body: some View {
        // Thirty frames a second while the song plays; six a second while it
        // is paused, which keeps a paused seek in sync. The equatable word and
        // letter wrappers skip unchanged bodies, so a still screen does no
        // letter drawing even while the paused clock ticks.
        TimelineView(.animation(minimumInterval: player.isPlaying ? 1.0 / 30.0 : 1.0 / 6.0)) { _ in
            let time = player.liveElapsed + Self.lead - delay
            let space = fontSize * 0.26

            WordFlowLayout(verticalSpacing: lineSpacing) {
                ForEach(pieces) { piece in
                    KaraokeWord(
                        text: piece.text,
                        start: piece.start,
                        end: piece.end,
                        // Words outside the sung window keep the same phase
                        // for every frame. The equatable wrapper lets SwiftUI
                        // skip their bodies instead of rebuilding every letter
                        // on all 30 ticks.
                        phase: KaraokeTiming.phase(
                            start: piece.start,
                            end: piece.end,
                            time: time
                        ),
                        fontSize: fontSize,
                        weight: weight,
                        reducesMotion: reduceMotion,
                        letters: piece.letters,
                        complexScript: piece.complexScript,
                        isRightToLeft: piece.isRightToLeft
                    )
                    .equatable()
                    .padding(.trailing, piece.spaceAfter ? space : 0)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }

    private static func makePieces(for line: LyricLine) -> [Piece] {
        line.words.enumerated().map { index, word in
            let trimmed = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let nextStart = index + 1 < line.words.count ? line.words[index + 1].start : nil
            let end = word.end ?? nextStart ?? (word.start + 0.4)
            let spaced = word.text.last?.isWhitespace == true
                || (index + 1 < line.words.count
                    && line.words[index + 1].text.first?.isWhitespace == true)

            let text = trimmed.isEmpty ? word.text : trimmed
            let span = max(end, word.start + 0.08)

            return Piece(
                id: word.id,
                text: text,
                start: word.start,
                end: span,
                spaceAfter: spaced,
                letters: KaraokeWord.glyphs(in: text, start: word.start, end: span),
                complexScript: KaraokeWord.isComplexScript(text),
                isRightToLeft: KaraokeWord.isRightToLeft(text)
            )
        }
    }
}

/// One letter of a karaoke word with its slice of the word's timeline. The
/// split is built once per line with the line's pieces, not on every frame of
/// the karaoke clock.
struct KaraokeGlyph: Identifiable, Equatable {
    let id: Int
    let character: String
    let start: TimeInterval
    let end: TimeInterval
    /// Punctuation fills with the word but never grows or glows.
    let scales: Bool
}

/// One word split into letters. Every letter owns a slice of the word's
/// timing, so a long syllable fills across its letters instead of jumping at
/// the word boundary. Letters being sung, or sung a moment ago, grow and glow;
/// the tail keeps several letters lit through fast passages.
struct KaraokeWord: View, Equatable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval
    /// Upcoming and finished words hold identical inputs from frame to frame,
    /// which lets SwiftUI skip their letter bodies while only the live word
    /// redraws. The phase rule lives in LyricSettleCore so it is tested.
    let phase: KaraokePhase
    let fontSize: CGFloat
    let weight: Font.Weight
    let reducesMotion: Bool
    let letters: [KaraokeGlyph]
    let complexScript: Bool
    let isRightToLeft: Bool

    var body: some View {
        if complexScript {
            KaraokeWholeWord(
                text: text,
                fill: wordFill,
                glow: wordGlow,
                fontSize: fontSize,
                weight: weight,
                reducesMotion: reducesMotion,
                isRightToLeft: isRightToLeft
            )
        } else {
            HStack(alignment: .firstTextBaseline, spacing: -0.35) {
                ForEach(letters) { letter in
                    KaraokeLetter(
                        character: letter.character,
                        fill: fill(for: letter),
                        glow: letter.scales ? glow(for: letter) : 0,
                        fontSize: fontSize,
                        weight: weight,
                        reducesMotion: reducesMotion
                    )
                    .equatable()
                }
            }
            .fixedSize()
        }
    }

    static func glyphs(in text: String, start: TimeInterval, end: TimeInterval) -> [KaraokeGlyph] {
        let characters = Array(text)
        guard !characters.isEmpty else { return [] }

        let span = max(end - start, 0.08)
        let step = span / Double(characters.count)

        return characters.enumerated().map { index, character in
            KaraokeGlyph(
                id: index,
                character: String(character),
                start: start + step * Double(index),
                end: start + step * Double(index + 1),
                scales: character.isLetter || character.isNumber
            )
        }
    }

    private func fill(for letter: KaraokeGlyph) -> Double {
        switch phase {
        case .upcoming:
            return 0
        case .finished:
            return 1
        case .live(let time):
            if time >= letter.end { return 1 }
            if time <= letter.start { return 0 }
            return min(max((time - letter.start) / max(letter.end - letter.start, 0.04), 0), 1)
        }
    }

    private func glow(for letter: KaraokeGlyph) -> Double {
        guard case .live(let time) = phase, time >= letter.start else { return 0 }

        let sung = min(
            max((time - letter.start) / max(letter.end - letter.start, 0.04), 0),
            1
        )
        let singing = time <= letter.end ? 1.0 : 0.0
        let tail = max(0, min(1, 1 - (time - letter.end) / KaraokeTiming.glowTail))
        return max(singing * (0.35 + 0.65 * sung), tail)
    }

    /// Splitting scripts that join or reorder glyphs into one Text per letter
    /// breaks their shaping. Those words keep the whole-word sweep instead.
    static func isComplexScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0590...0x08FF,   // Hebrew, Arabic, Syriac, Thaana, NKo
                 0x0900...0x0DFF,   // Devanagari through Sinhala
                 0x0E00...0x0EFF,   // Thai and Lao
                 0x0F00...0x0FFF,   // Tibetan
                 0x1000...0x109F,   // Myanmar
                 0x1780...0x17FF,   // Khmer
                 0x1800...0x18AF,   // Mongolian
                 0x1B00...0x1B7F,   // Balinese
                 0xFB1D...0xFDFF,   // Hebrew and Arabic presentation forms
                 0xFE70...0xFEFF:   // Arabic presentation forms
                return true
            default:
                return false
            }
        }
    }

    static func isRightToLeft(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x0590...0x05FF,
                 0x0600...0x08FF,
                 0xFB1D...0xFDFF,
                 0xFE70...0xFEFF:
                return true
            default:
                return false
            }
        }
    }

    private var wordFill: Double {
        switch phase {
        case .upcoming:
            return 0
        case .finished:
            return 1
        case .live(let time):
            if time >= end { return 1 }
            if time <= start { return 0 }
            return min(max((time - start) / max(end - start, 0.08), 0), 1)
        }
    }

    private var wordGlow: Double {
        guard case .live(let time) = phase, time >= start else { return 0 }
        if time <= end {
            return 0.35 + 0.65 * wordFill
        }
        return max(0, min(1, 1 - (time - end) / KaraokeTiming.glowTail))
    }

    static func == (lhs: KaraokeWord, rhs: KaraokeWord) -> Bool {
        lhs.phase == rhs.phase
            && lhs.text == rhs.text
            && lhs.start == rhs.start
            && lhs.end == rhs.end
            && lhs.fontSize == rhs.fontSize
            && lhs.weight == rhs.weight
            && lhs.reducesMotion == rhs.reducesMotion
            && lhs.letters == rhs.letters
            && lhs.complexScript == rhs.complexScript
            && lhs.isRightToLeft == rhs.isRightToLeft
    }
}

/// One letter drawn twice: a dim base and a bright copy revealed by a leading
/// mask. The active letter also scales up and carries one soft shadow, which
/// is the glow that travels along the line.
struct KaraokeLetter: View, Equatable {
    let character: String
    let fill: Double
    let glow: Double
    let fontSize: CGFloat
    let weight: Font.Weight
    let reducesMotion: Bool

    var body: some View {
        let energy = reducesMotion ? 0 : CGFloat(glow)

        ZStack(alignment: .leading) {
            glyph.opacity(0.38)
            glyph.mask(alignment: .leading) {
                Rectangle()
                    .scaleEffect(x: max(fill, 0.001), anchor: .leading)
            }
        }
        .scaleEffect(1 + 0.08 * energy, anchor: .bottom)
        .modifier(KaraokeGlow(intensity: reducesMotion ? 0 : glow))
        .fixedSize()
    }

    private var glyph: some View {
        Text(character)
            .font(.system(size: fontSize, weight: weight, design: .serif))
            .foregroundStyle(.white)
    }

    static func == (lhs: KaraokeLetter, rhs: KaraokeLetter) -> Bool {
        lhs.character == rhs.character
            && lhs.fill == rhs.fill
            && lhs.glow == rhs.glow
            && lhs.fontSize == rhs.fontSize
            && lhs.weight == rhs.weight
            && lhs.reducesMotion == rhs.reducesMotion
    }
}

/// A word that must stay one Text so the system can shape and join its glyphs.
/// It keeps a word-level fill and glow instead of the per-letter effects.
private struct KaraokeWholeWord: View {
    let text: String
    let fill: Double
    let glow: Double
    let fontSize: CGFloat
    let weight: Font.Weight
    let reducesMotion: Bool
    let isRightToLeft: Bool

    var body: some View {
        let alignment: Alignment = isRightToLeft ? .trailing : .leading
        let anchor: UnitPoint = isRightToLeft ? .trailing : .leading
        let energy = reducesMotion ? 0 : CGFloat(glow)

        ZStack(alignment: alignment) {
            word.opacity(0.38)
            word.mask(alignment: alignment) {
                Rectangle()
                    .scaleEffect(x: max(fill, 0.001), anchor: anchor)
            }
        }
        .scaleEffect(1 + 0.05 * energy, anchor: .bottom)
        .modifier(KaraokeGlow(intensity: reducesMotion ? 0 : glow))
        .fixedSize()
    }

    private var word: some View {
        Text(text)
            .font(.system(size: fontSize, weight: weight, design: .serif))
            .tracking(-0.35)
            .foregroundStyle(.white)
    }
}

/// Shadows are only attached while a glyph is actually glowing. Dozens of
/// letter views sit on the active line, and dark glyphs must not pay for a
/// blur pass they cannot show. The shadow uses one fixed radius and changes
/// only its opacity: a radius that changes every tick forces the blur to be
/// rebuilt at a new size on every frame.
private struct KaraokeGlow: ViewModifier {
    let intensity: Double

    @ViewBuilder
    func body(content: Content) -> some View {
        if intensity > 0.001 {
            content.shadow(
                color: .white.opacity(0.58 * intensity),
                radius: 9
            )
        } else {
            content
        }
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
