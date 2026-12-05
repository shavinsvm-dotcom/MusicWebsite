import SwiftUI
import UIKit

/// Shelves sit inside the page's 20 pt margin, so a card can work out where
/// the middle of the visible shelf is without measuring its parent.
enum MotifShelf {
    static let pageMargin: CGFloat = 20

    static var contentWidth: CGFloat {
        max(screenWidth - pageMargin * 2, 0)
    }

    private static var screenWidth: CGFloat {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?
            .bounds.width ?? 390
    }
}

/// The coordinate space every shelf shares, so a card can tell how close to
/// the middle of the screen it sits.
let motifShelfSpace = "motif.carousel.shelf"

private struct CarouselShelfKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var isInCarouselShelf: Bool {
        get { self[CarouselShelfKey.self] }
        set { self[CarouselShelfKey.self] = newValue }
    }
}

/// A horizontal shelf that lets card shadows and glass edges breathe past the
/// scroll view. On iOS 17+ it also snaps to card boundaries, so a shelf never
/// comes to rest half-clipped at the screen edge.
struct CarouselScroll<Content: View>: View {
    private let content: Content
    private let itemWidth: CGFloat?

    /// `itemWidth` is the width of one card. Supplying it centres the card in
    /// focus instead of leaving it snapped to the leading edge of the shelf.
    init(itemWidth: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.itemWidth = itemWidth
        self.content = content()
    }

    private var sideInset: CGFloat {
        guard let itemWidth else { return 0 }
        return max((MotifShelf.contentWidth - itemWidth) / 2, 0)
    }

    var body: some View {
        Group {
            if #available(iOS 17.0, *) {
                ScrollView(.horizontal, showsIndicators: false) {
                    content
                        .scrollTargetLayout()
                }
                .contentMargins(.horizontal, sideInset, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollClipDisabled()
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    content
                }
            }
        }
        .coordinateSpace(name: motifShelfSpace)
        .environment(\.isInCarouselShelf, true)
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.035),
                    .init(color: .black, location: 0.965),
                    .init(color: .clear, location: 1)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        )
        .padding(.vertical, 6)
    }
}

extension View {
    /// Cards ease in and out of the shelf instead of being cut off by the
    /// scroll view's edge. Motion is disabled when Reduce Motion is on.
    func carouselItemTransition() -> some View {
        modifier(CarouselItemTransition())
    }
}

private struct CarouselItemTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *), !reduceMotion {
            content.scrollTransition(.interactive, axis: .horizontal) { view, phase in
                // Apple's shelf treatment: the resting card is full size, and
                // cards leaving the shelf shrink, dim, soften and tip slightly
                // away. Keeping the rotation under 8° stops it feeling like a
                // custom cover-flow carousel.
                view
                    .scaleEffect(1 - min(abs(phase.value), 1) * 0.08)
                    .opacity(1 - min(abs(phase.value), 1) * 0.35)
                    .blur(radius: min(abs(phase.value), 1) * 3)
                    .rotation3DEffect(
                        .degrees(Double(phase.value) * 6),
                        axis: (x: 0, y: 1, z: 0),
                        perspective: 0.55
                    )
            }
        } else {
            content
        }
    }
}

/// A compact four-bar indicator for the row that is currently playing.
/// Core Animation handles the motion, so a paused row is completely still
/// and the bars stay smooth without a timer or a timeline.
struct PlayingWaveform: View {
    var isPlaying: Bool = true
    var color: Color = .primary

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var active = false

    private let heights: [CGFloat] = [0.55, 1.0, 0.72, 0.9]

    private var animating: Bool { isPlaying && !reduceMotion }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(heights.enumerated()), id: \.offset) { index, height in
                Capsule()
                    .fill(color)
                    .frame(width: 2, height: 11 * height)
                    .scaleEffect(
                        y: active && animating ? 1 : (isPlaying ? 0.72 : 0.45),
                        anchor: .bottom
                    )
                    .animation(
                        animating
                            ? .easeInOut(duration: 0.46)
                                .repeatForever(autoreverses: true)
                                .delay(Double(index) * 0.07)
                            : .easeOut(duration: 0.20),
                        value: active
                    )
            }
        }
        .frame(width: 14, height: 12)
        .onAppear { active = isPlaying }
        .onDisappear { active = false }
        .onChange(of: isPlaying) { playing in
            active = playing
        }
        .accessibilityHidden(true)
    }
}
