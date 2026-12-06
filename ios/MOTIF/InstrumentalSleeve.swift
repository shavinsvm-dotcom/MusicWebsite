import Foundation
import SwiftUI

/// The instrumental sleeve: a vector record whose inner disc fills like liquid
/// with playback progress, ringed by a progress arc, above a waveform that
/// fills left to right. Every part is drawn with SwiftUI shapes, so it stays
/// sharp at any size and needs no image assets.
struct InstrumentalSleeve: View {
    @EnvironmentObject private var progress: PlaybackProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let duration: Double
    let seed: Int

    private var fraction: Double {
        guard duration.isFinite, duration > 1 else { return 0 }
        return min(max(progress.elapsed / duration, 0), 1)
    }

    var body: some View {
        VStack(spacing: 18) {
            disc
            waveform

            HStack {
                Text(Self.time(progress.elapsed))
                Spacer(minLength: 8)
                Text(Self.time(duration))
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 18)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Instrumental artwork")
        .accessibilityValue("\(Int(fraction * 100)) percent played")
    }

    private var disc: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.035))

            ForEach(0..<6, id: \.self) { ring in
                Circle()
                    .stroke(Color.white.opacity(0.055), lineWidth: 0.7)
                    .padding(CGFloat(ring) * 16 + 22)
            }

            InstrumentalFill(level: fraction)
                .fill(
                    LinearGradient(
                        colors: [.white.opacity(0.22), .white.opacity(0.07)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(Circle().inset(by: 7))
                .animation(reduceMotion ? nil : .linear(duration: 0.26), value: fraction)

            Circle()
                .fill(Color.black.opacity(0.30))
                .frame(width: 88, height: 88)
                .overlay {
                    VStack(spacing: 4) {
                        Image(systemName: "waveform")
                            .font(.system(size: 17, weight: .semibold))
                        Text("NO LYRICS")
                            .font(.system(size: 7, weight: .bold))
                            .tracking(1.1)
                    }
                    .foregroundStyle(.white.opacity(0.92))
                }

            Circle()
                .trim(from: 0, to: max(fraction, 0.002))
                .stroke(
                    Color.white.opacity(0.85),
                    style: StrokeStyle(lineWidth: 2.4, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .padding(3)
                .shadow(color: .white.opacity(0.25), radius: 6)
                .animation(reduceMotion ? nil : .linear(duration: 0.26), value: fraction)
        }
        .frame(width: 236, height: 236)
    }

    /// The waveform fills left to right with the song. Two Canvas passes draw
    /// the bars, so the forty-four columns are not eighty-eight live views that
    /// would recompose on every progress tick.
    private var waveform: some View {
        ZStack {
            Canvas { context, size in
                drawBars(
                    in: &context,
                    size: size,
                    opacity: 0.16
                )
            }
            .frame(height: 42)

            Canvas { context, size in
                drawBars(
                    in: &context,
                    size: size,
                    opacity: 0.88
                )
            }
            .frame(height: 42)
            .mask(alignment: .leading) {
                Rectangle()
                    .scaleEffect(x: max(fraction, 0.001), anchor: .leading)
                    .animation(
                        reduceMotion ? nil : .linear(duration: 0.26),
                        value: fraction
                    )
            }
        }
        .frame(height: 42)
    }

    private func drawBars(
        in context: inout GraphicsContext,
        size: CGSize,
        opacity: Double
    ) {
        let count = 44
        let gap: CGFloat = 2
        let barWidth = max(1, (size.width - CGFloat(count - 1) * gap) / CGFloat(count))

        for index in 0..<count {
            let height = min(barHeight(index), size.height)
            let rect = CGRect(
                x: CGFloat(index) * (barWidth + gap),
                y: (size.height - height) / 2,
                width: barWidth,
                height: height
            )
            context.fill(
                Path(roundedRect: rect, cornerRadius: barWidth / 2),
                with: .color(.white.opacity(opacity))
            )
        }
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let t = Double(index)
        let wobble = abs(
            sin(t * 0.55 + Double(seed % 17)) * 0.72
                + sin(t * 0.19 + 1.3) * 0.28
        )
        return 6 + CGFloat(wobble) * 34
    }

    private static func time(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0:00" }
        let total = Int(value.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// A rising liquid fill with a gentle wave at the surface. The level is the
/// song's progress, so the record visibly fills as the instrumental plays.
/// `animatableData` lets SwiftUI sweep the surface between the player's
/// quarter-second progress ticks instead of jumping in four steps a second.
struct InstrumentalFill: Shape {
    var level: Double

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let clamped = min(max(level, 0), 1)
        guard clamped > 0 else { return path }

        let top = rect.maxY - rect.height * clamped
        let amplitude = max(2, rect.height * 0.02)
        let wavelength = max(40, rect.width / 2.4)

        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: top))

        var x = rect.minX
        while x <= rect.maxX {
            let y = top + sin(((x - rect.minX) / wavelength) * .pi * 2) * amplitude
            path.addLine(to: CGPoint(x: x, y: y))
            x += 3
        }

        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
