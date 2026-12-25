import CoreImage
import ImageIO
import SwiftUI
import UIKit

enum AppCanvasStyle: String, CaseIterable, Identifiable {
    case paper
    case gradient
    case grain
    case whiteToBlack
    case ember
    case aurora

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paper: return "Paper"
        case .gradient: return "Gradient"
        case .grain: return "Grain"
        case .whiteToBlack: return "White to Black"
        case .ember: return "Ember"
        case .aurora: return "Aurora"
        }
    }
}

struct AppBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // One quiet background everywhere: plain white in light mode and plain
        // black in dark mode. No cover, canvas or grain changes it.
        (colorScheme == .dark ? Color.black : Color.white)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// A quiet warm canvas in light, graphite in dark. No visible texture: the
/// artwork should be the only thing in the app with detail.
private struct PaperBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                Color(red: 0.035, green: 0.035, blue: 0.043)

                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.105, green: 0.105, blue: 0.122), location: 0),
                        .init(color: Color(red: 0.045, green: 0.045, blue: 0.055), location: 0.52),
                        .init(color: .clear, location: 0.90)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                Color(red: 0.972, green: 0.965, blue: 0.945)

                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.42), location: 0),
                        .init(color: .clear, location: 0.45)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.82),
                    .init(color: .black.opacity(colorScheme == .dark ? 0.26 : 0.025), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

private struct GradientCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    colors: [
                        Color(red: 0.105, green: 0.070, blue: 0.125),
                        Color(red: 0.035, green: 0.040, blue: 0.070),
                        Color(red: 0.075, green: 0.050, blue: 0.095)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RadialGradient(
                    colors: [Color(red: 0.36, green: 0.18, blue: 0.32).opacity(0.42), .clear],
                    center: .topTrailing,
                    startRadius: 0,
                    endRadius: 520
                )

                RadialGradient(
                    colors: [Color(red: 0.13, green: 0.22, blue: 0.38).opacity(0.32), .clear],
                    center: .bottomLeading,
                    startRadius: 0,
                    endRadius: 560
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.985, green: 0.955, blue: 0.900),
                        Color(red: 0.955, green: 0.935, blue: 0.950),
                        Color(red: 0.915, green: 0.945, blue: 0.975)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                RadialGradient(
                    colors: [Color(red: 1.0, green: 0.86, blue: 0.73).opacity(0.55), .clear],
                    center: .topTrailing,
                    startRadius: 0,
                    endRadius: 500
                )

                RadialGradient(
                    colors: [Color(red: 0.78, green: 0.87, blue: 1.0).opacity(0.34), .clear],
                    center: .bottomLeading,
                    startRadius: 0,
                    endRadius: 520
                )
            }

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.78),
                    .init(color: .black.opacity(colorScheme == .dark ? 0.20 : 0.03), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

private struct GrainCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                Color(red: 0.065, green: 0.062, blue: 0.072)

                LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.12, green: 0.115, blue: 0.135), location: 0),
                        .init(color: .clear, location: 0.55)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                Color(red: 0.965, green: 0.955, blue: 0.935)

                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.36), location: 0),
                        .init(color: .clear, location: 0.52)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }

            FilmGrainTexture()
                .opacity(colorScheme == .dark ? 0.30 : 0.15)
                .blendMode(.overlay)

            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.80),
                    .init(color: .black.opacity(colorScheme == .dark ? 0.22 : 0.025), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

/// A bright top edge falling all the way to black, like light from above a
/// stage. The scrim keeps the large title and first rows readable while the
/// gradient itself stays genuinely white at the top.
private struct WhiteToBlackCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                LinearGradient(
                    stops: [
                        .init(color: Color(white: 0.93), location: 0),
                        .init(color: Color(white: 0.80), location: 0.05),
                        .init(color: Color(white: 0.34), location: 0.18),
                        .init(color: Color(white: 0.07), location: 0.36),
                        .init(color: .black, location: 0.55)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.50), location: 0),
                        .init(color: .black.opacity(0.20), location: 0.10),
                        .init(color: .clear, location: 0.24)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(white: 0.99),
                        Color(white: 0.94),
                        Color(white: 0.86)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}

/// A warm low sun over black, with the heat sitting at the top edge.
private struct EmberCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                Color.black

                RadialGradient(
                    colors: [
                        Color(red: 1.0, green: 0.68, blue: 0.36).opacity(0.50),
                        .clear
                    ],
                    center: .top,
                    startRadius: 0,
                    endRadius: 620
                )

                RadialGradient(
                    colors: [
                        Color(red: 0.40, green: 0.09, blue: 0.02).opacity(0.42),
                        .clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 0,
                    endRadius: 540
                )

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.42), location: 0),
                        .init(color: .clear, location: 0.22)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.995, green: 0.955, blue: 0.905),
                        Color(red: 0.975, green: 0.900, blue: 0.840),
                        Color(red: 0.950, green: 0.930, blue: 0.915)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
    }
}

/// Cool light over near-black, mint above and violet below.
private struct AuroraCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if colorScheme == .dark {
                Color(red: 0.020, green: 0.030, blue: 0.050)

                RadialGradient(
                    colors: [
                        Color(red: 0.24, green: 0.78, blue: 0.66).opacity(0.34),
                        .clear
                    ],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: 640
                )

                RadialGradient(
                    colors: [
                        Color(red: 0.48, green: 0.36, blue: 0.92).opacity(0.32),
                        .clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 0,
                    endRadius: 680
                )

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.30), location: 0),
                        .init(color: .clear, location: 0.20)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.930, green: 0.975, blue: 0.970),
                        Color(red: 0.945, green: 0.950, blue: 0.990),
                        Color(red: 0.975, green: 0.955, blue: 0.985)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }
}

/// A tiny tiled film grain, generated once and repeated as a texture.
struct FilmGrainTexture: View {
    var body: some View {
        Image(uiImage: Self.texture)
            .resizable(resizingMode: .tile)
            .accessibilityHidden(true)
    }

    private static let texture: UIImage = {
        let side: CGFloat = 160
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: side, height: side),
            format: format
        )

        return renderer.image { context in
            context.cgContext.setFillColor(UIColor.black.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: side, height: side))

            var generator = FilmGrainGenerator(seed: 0x9E37_79B9_7F4A_7C15)
            for _ in 0..<5_200 {
                let x = CGFloat.random(in: 0..<side, using: &generator)
                let y = CGFloat.random(in: 0..<side, using: &generator)
                let alpha = CGFloat.random(in: 0.02...0.20, using: &generator)
                context.cgContext.setFillColor(
                    UIColor(white: 1, alpha: alpha).cgColor
                )
                context.cgContext.fill(
                    CGRect(x: x, y: y, width: 1, height: 1)
                )
            }
        }
    }()
}

private struct FilmGrainGenerator: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// Groups sibling Liquid Glass controls so they share one offscreen blur
/// pass instead of each starting its own every frame. This matters most while
/// a large cover is scaling and the whole surface is being recomposited.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat
    private let content: () -> Content

    init(spacing: CGFloat = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

extension View {
    /// Uses Apple's Liquid Glass on iOS 26 and falls back to a thin system
    /// material on earlier versions. The only hand-built glass in MOTIF is
    /// the closed mini player, which needs its own compact pill treatment.
    @ViewBuilder
    func nativeGlass<S: Shape>(_ shape: S, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if interactive {
                glassEffect(.regular.interactive(), in: shape)
            } else {
                glassEffect(.regular, in: shape)
            }
        } else {
            glassFallback(shape)
        }
        #else
        glassFallback(shape)
        #endif
    }

    @ViewBuilder
    private func glassFallback<S: Shape>(_ shape: S) -> some View {
        background(.ultraThinMaterial, in: shape)
    }

    /// Blur-free control surface for dense, per-row overlays. Live glass in
    /// every list row is expensive while scrolling; these badges only need a
    /// translucent fill and a hairline edge.
    func rowControl<S: Shape>(_ shape: S, dark: Bool = false) -> some View {
        background {
            shape
                .fill(dark ? Color.black.opacity(0.42) : Color.primary.opacity(0.06))
                .overlay {
                    shape.stroke(
                        dark ? Color.white.opacity(0.16) : Color.primary.opacity(0.08),
                        lineWidth: 0.5
                    )
                }
        }
    }

    /// Player chrome opts out of repeated material blur passes on older iOS.
    /// A flat translucent fill keeps the same layering without recompositing
    /// ten live blurs while a full-screen cover is scaling.
    @ViewBuilder
    func playerGlass<S: Shape>(_ shape: S, interactive: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if interactive {
                glassEffect(.regular.interactive(), in: shape)
            } else {
                glassEffect(.regular, in: shape)
            }
        } else {
            playerGlassFallback(shape)
        }
        #else
        playerGlassFallback(shape)
        #endif
    }

    @ViewBuilder
    private func playerGlassFallback<S: Shape>(_ shape: S) -> some View {
        background {
            shape
                .fill(Color.white.opacity(0.09))
                .overlay {
                    shape.stroke(Color.white.opacity(0.14), lineWidth: 0.7)
                }
        }
    }
}

extension View {
    @ViewBuilder
    func motifBounce(_ trigger: Bool) -> some View {
        if #available(iOS 17.0, *) {
            symbolEffect(.bounce, value: trigger)
        } else {
            self
        }
    }

    @ViewBuilder
    func motifBounce(tick: Int) -> some View {
        if #available(iOS 17.0, *) {
            symbolEffect(.bounce, options: .speed(1.6), value: tick)
        } else {
            self
        }
    }



    @ViewBuilder
    func motifReplace() -> some View {
        if #available(iOS 17.0, *) {
            contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }
}

/// Keeps the native navigation bar in charge of page headers: the large title
/// collapses into an inline header while scrolling, with the system's own
/// scroll-edge treatment underneath.
extension View {
    func nativeScrollHeader() -> some View {
        modifier(NativeScrollEdge())
    }


}



private struct NativeScrollEdge: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            content
        }
        #else
        content
        #endif
    }
}



/// Motion tokens shared by the player and controls. Apple's spring presets
/// settle predictably without the visible overshoot that makes a control feel
/// jerky; the hand-tuned springs are only a fallback for iOS 16.
/// Motion tokens from the Lilt desktop motion layers (port guide 5.6).
/// Bounce lives only on release; press is short and critically damped.
enum LiltMotion {
    /// Pages, sheets and rise-in content. No overshoot.
    static let smooth = Animation.spring(response: 0.5, dampingFraction: 1.0)
    /// Card lift, dialog in, capsule and knob.
    static let snappy = Animation.spring(response: 0.5, dampingFraction: 0.85)
    /// Like heart, badges and confirmations.
    static let bouncy = Animation.spring(response: 0.5, dampingFraction: 0.70)
    /// Popovers, menus, text changes.
    static let quick = Animation.spring(response: 0.32, dampingFraction: 1.0)
    /// Touch-down. Tight, no bounce.
    static let press = Animation.spring(response: 0.14, dampingFraction: 1.0)
    /// Release bounce and play/pause replace.
    static let release = Animation.spring(response: 0.35, dampingFraction: 0.65)
    /// Fades.
    static let fade = Animation.easeInOut(duration: 0.24)
    static let appleEase = Animation.timingCurve(0.25, 0.1, 0.3, 1)
    static let fadeCurve = Animation.timingCurve(0.4, 0.0, 0.6, 1)
}

/// Soft drop shadow that lifts an element off the blurred cover background.
/// The shadow is stronger in dark mode, where the backdrop is a dark artwork.
private struct MotifShadowModifier: ViewModifier {
    var strength: CGFloat = 1
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        // One shadow pass per element: a second inner shadow doubled the
        // offscreen rendering cost on every card in a scrolling shelf.
        content.shadow(
            color: .black.opacity(colorScheme == .dark ? 0.44 * strength : 0.18 * strength),
            radius: 11 * strength,
            x: 0,
            y: 6 * strength
        )
    }
}

/// A soft text shadow for headings and labels on the blurred backdrop.
private struct MotifTextShadowModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.shadow(
            color: .black.opacity(colorScheme == .dark ? 0.42 : 0.14),
            radius: 6,
            y: 2
        )
    }
}

/// Page entrance from the guide: fade in and rise 7 pt on the smooth spring.
private struct MotifPageEntranceModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 7)
            .onAppear {
                guard !shown else { return }
                if reduceMotion {
                    shown = true
                } else {
                    withAnimation(.easeOut(duration: 0.28)) { shown = true }
                }
            }
    }
}

/// Staggered rise-in for the children of the full-screen player.
private struct MotifRiseModifier: ViewModifier {
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear {
                guard !shown else { return }
                if reduceMotion {
                    shown = true
                } else {
                    withAnimation(LiltMotion.smooth.delay(delay)) { shown = true }
                }
            }
    }
}

extension View {
    /// Lifts a card or control off the blurred cover background.
    func motifShadow(_ strength: CGFloat = 1) -> some View {
        modifier(MotifShadowModifier(strength: strength))
    }

    /// Keeps headings readable over the blurred cover background.
    func motifTextShadow() -> some View {
        modifier(MotifTextShadowModifier())
    }

    /// Page content fades in and rises 7 pt on the smooth spring.
    func motifPageEntrance() -> some View {
        modifier(MotifPageEntranceModifier())
    }

    /// Staggered rise-in for the full-screen player sections.
    func motifRise(delay: Double = 0) -> some View {
        modifier(MotifRiseModifier(delay: delay))
    }
}

// MARK: - Page transitions

private struct MotifPageNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

extension EnvironmentValues {
    var motifPageNamespace: Namespace.ID? {
        get { self[MotifPageNamespaceKey.self] }
        set { self[MotifPageNamespaceKey.self] = newValue }
    }
}

extension View {
    /// Shares one zoom namespace with every pushed page in a navigation stack.
    func motifPageNamespace(_ namespace: Namespace.ID) -> some View {
        environment(\.motifPageNamespace, namespace)
    }

    /// Marks a view as the source of a zoom page transition on iOS 18+.
    /// Mark only the cover or photo itself, never a whole card, so the
    /// snapshot carries no background around the artwork. `clip` interpolates
    /// a rounded cover's corners into the destination page.
    func motifZoomSource(_ id: String, clip: MotifZoomClip = .none) -> some View {
        modifier(MotifZoomSourceModifier(id: id, clip: clip))
    }

    /// Zooms the pushed page out of the card that opened it on iOS 18+.
    func motifZoomDestination(_ id: String) -> some View {
        modifier(MotifZoomDestinationModifier(id: id))
    }

    /// Holds a page's heavy content back until a zoom push has landed. The
    /// scaled destination then draws only its backdrop and cover, which keeps
    /// the zoom at display rate; the content fades in right after.
    func motifLandingReveal(_ landed: Binding<Bool>) -> some View {
        modifier(MotifLandingRevealModifier(landed: landed))
    }
}

/// The outline a zoom source keeps while it grows into the next page.
/// SwiftUI's transition configuration only accepts a `RoundedRectangle`, so a
/// circle source keeps the clip that its own view already applies.
enum MotifZoomClip {
    case none
    case circle
    case rounded(CGFloat)

    var cornerRadius: CGFloat? {
        if case .rounded(let radius) = self { return radius }
        return nil
    }
}

private struct MotifZoomSourceModifier: ViewModifier {
    @Environment(\.motifPageNamespace) private var namespace
    let id: String
    let clip: MotifZoomClip

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace {
            if let radius = clip.cornerRadius {
                content.matchedTransitionSource(id: id, in: namespace) { source in
                    source.clipShape(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                    )
                }
            } else {
                content.matchedTransitionSource(id: id, in: namespace)
            }
        } else {
            content
        }
    }
}

private struct MotifZoomDestinationModifier: ViewModifier {
    @Environment(\.motifPageNamespace) private var namespace
    let id: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let namespace {
            content.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            content
        }
    }
}

private struct MotifLandingRevealModifier: ViewModifier {
    @Binding var landed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.onAppear {
            guard !landed else { return }
            if reduceMotion {
                landed = true
                return
            }
            Task { @MainActor in
                // Let the zoom land first, then fade the page in.
                try? await Task.sleep(nanoseconds: 190_000_000)
                withAnimation(.easeOut(duration: 0.24)) {
                    landed = true
                }
            }
        }
    }
}

enum MotifMotion {
    static var control: Animation {
        if #available(iOS 17.0, *) {
            return .snappy(duration: 0.24, extraBounce: 0)
        } else {
            return .spring(response: 0.28, dampingFraction: 0.88)
        }
    }

    static var settle: Animation {
        if #available(iOS 17.0, *) {
            return .smooth(duration: 0.32)
        } else {
            return .easeInOut(duration: 0.28)
        }
    }

    static var artwork: Animation {
        if #available(iOS 17.0, *) {
            return .smooth(duration: 0.34)
        } else {
            return .easeInOut(duration: 0.30)
        }
    }

    static var overlay: Animation {
        .easeOut(duration: 0.28)
    }
}

/// The app-wide press treatment. Touch-down is a short, damped compression;
/// release is one smooth spring back to rest. Only scale and a whisper of
/// dimming move, so a tap never looks like the button is shaking or flashing.
struct MotifPressStyle: ButtonStyle {
    var scale: CGFloat = 0.975
    var opacity: Double = 0.90
    var haptic: MotifHaptics.Event? = .light

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let animation: Animation = pressed ? LiltMotion.press : LiltMotion.release

        return configuration.label
            .scaleEffect(reduceMotion ? 1 : (pressed ? scale : 1))
            .opacity(pressed ? opacity : 1)
            .animation(reduceMotion ? nil : animation, value: pressed)
            .onChange(of: pressed) { isPressed in
                guard isPressed, let haptic else { return }
                MotifHaptics.play(haptic)
            }
    }
}

/// Transport controls follow the system's own feel rather than adding motion
/// for its own sake: the glass stays put, the label dims under the finger and
/// springs back, and only play/pause scales. The heart keeps the player's one
/// celebratory flourish; everything else leans on tint, opacity and haptics,
/// which is how Apple Music and Spotify keep their transport rows calm.
struct PlayerControlPressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    var pressedOpacity: Double = 0.72
    var haptic: MotifHaptics.Event? = .light

    func makeBody(configuration: Configuration) -> some View {
        PlayerControlPressLabel(
            content: configuration.label,
            isPressed: configuration.isPressed,
            scale: scale,
            pressedOpacity: pressedOpacity,
            haptic: haptic
        )
    }
}

private struct PlayerControlPressLabel<Content: View>: View {
    let content: Content
    let isPressed: Bool
    let scale: CGFloat
    let pressedOpacity: Double
    let haptic: MotifHaptics.Event?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? scale : 1)
            .opacity(isPressed ? pressedOpacity : 1)
            .animation(pressAnimation, value: isPressed)
            .onChange(of: isPressed) { pressed in
                guard pressed, let haptic else { return }
                MotifHaptics.play(haptic)
            }
    }

    private var pressAnimation: Animation {
        isPressed ? LiltMotion.press : LiltMotion.release
    }
}

/// Play/pause is the one control that earns a real glyph transition. iOS 17
/// gets the system's symbol replace; iOS 16 crossfades with a small scale. The
/// play triangle is nudged 1pt so its optical centre matches pause.
struct PlayPauseGlyph: View {
    let isPlaying: Bool
    let size: CGFloat
    let weight: Font.Weight

    init(isPlaying: Bool, size: CGFloat = 18, weight: Font.Weight = .semibold) {
        self.isPlaying = isPlaying
        self.size = size
        self.weight = weight
    }

    var body: some View {
        Group {
            if #available(iOS 17.0, *) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace.downUp))
            } else {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .id(isPlaying)
                    .transition(.opacity.combined(with: .scale(scale: 0.86)))
            }
        }
        .font(.system(size: size, weight: weight))
        .offset(x: isPlaying ? 0 : 1)
        .animation(LiltMotion.release, value: isPlaying)
    }
}

struct ArtworkView: View {
    let url: URL?
    let seed: String
    let onImageLoaded: ((UIImage) -> Void)?
    let highResolution: Bool
    let thumbnail: Bool
    let card: Bool
    let lookupTitle: String?
    let lookupArtist: String?
    let lookupAlbum: String?

    @State private var image: UIImage?
    @State private var failed = false
    @State private var resolvedURL: URL?

    init(
        url: URL?,
        seed: String,
        onImageLoaded: ((UIImage) -> Void)? = nil,
        highResolution: Bool = false,
        thumbnail: Bool = false,
        card: Bool = false,
        lookupTitle: String? = nil,
        lookupArtist: String? = nil,
        lookupAlbum: String? = nil
    ) {
        let url = ArtworkView.sanitized(url)
        self.url = url
        self.seed = seed
        self.onImageLoaded = onImageLoaded
        self.highResolution = highResolution
        self.thumbnail = thumbnail
        self.card = card
        self.lookupTitle = lookupTitle
        self.lookupArtist = lookupArtist
        self.lookupAlbum = lookupAlbum

        let cached: UIImage?
        if highResolution, let url {
            // Start from the best smaller rendition already cached so a hero
            // never shows a spinner during a zoom. The 1200 px decode replaces
            // it as soon as it is ready.
            cached = ArtworkImageCache.shared.heroImage(for: url)
                ?? ArtworkImageCache.shared.card(for: url)
                ?? ArtworkImageCache.shared.thumbnail(for: url)
                ?? ArtworkImageCache.shared.image(for: url)
        } else if card, let url {
            cached = ArtworkImageCache.shared.card(for: url)
                ?? ArtworkImageCache.shared.image(for: url)
        } else if thumbnail, let url {
            cached = ArtworkImageCache.shared.thumbnail(for: url)
                ?? ArtworkImageCache.shared.image(for: url)
        } else {
            cached = url.flatMap { ArtworkImageCache.shared.image(for: $0) }
        }
        _image = State(initialValue: cached)
    }

    /// MOTIF resolves a cover for any row that only carries a provider
    /// thumbnail, so every list draws the same artwork as the catalog.
    private var effectiveURL: URL? { resolvedURL ?? url }

    private var resolvedImage: UIImage? {
        if let image { return image }
        guard let url = effectiveURL else { return nil }
        if highResolution {
            return ArtworkImageCache.shared.heroImage(for: url)
                ?? ArtworkImageCache.shared.card(for: url)
                ?? ArtworkImageCache.shared.thumbnail(for: url)
                ?? ArtworkImageCache.shared.image(for: url)
        }
        if card {
            return ArtworkImageCache.shared.card(for: url)
                ?? ArtworkImageCache.shared.image(for: url)
        }
        if thumbnail {
            return ArtworkImageCache.shared.thumbnail(for: url)
                ?? ArtworkImageCache.shared.image(for: url)
        }
        return ArtworkImageCache.shared.image(for: url)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: palette,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let image = resolvedImage {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(thumbnail || card ? .medium : .high)
                    .antialiased(true)
                    .scaledToFill()
            } else if effectiveURL != nil, !failed {
                // The seeded gradient already stands in for the cover while it
                // loads. Showing a spinner in every loading cell keeps many
                // animations alive during scroll and zoom.
                Color.clear
            } else {
                fallback
            }

        }
        .clipped()
        .task(id: "\(url?.absoluteString ?? "")|\(seed)") {
            if resolvedURL == nil,
               url == nil || ArtworkImageCache.isProviderThumbnail(url!) {
                await resolveArtwork()
            }

            if let url = effectiveURL {
                let cached: UIImage?
                if highResolution {
                    cached = ArtworkImageCache.shared.heroImage(for: url)
                        ?? ArtworkImageCache.shared.card(for: url)
                        ?? ArtworkImageCache.shared.thumbnail(for: url)
                        ?? ArtworkImageCache.shared.image(for: url)
                } else if card {
                    cached = ArtworkImageCache.shared.card(for: url)
                } else if thumbnail {
                    cached = ArtworkImageCache.shared.thumbnail(for: url)
                } else {
                    cached = ArtworkImageCache.shared.image(for: url)
                }

                if let cached {
                    if image !== cached {
                        image = cached
                    }
                    failed = false
                    onImageLoaded?(cached)

                    // Cached row and card sizes paint immediately; only the
                    // player upgrades itself to the 1200 px hero decode.
                    if thumbnail || card {
                        return
                    }
                    if !highResolution || ArtworkImageCache.shared.heroImage(for: url) != nil {
                        return
                    }
                }
            }
            await loadImage()
        }
    }

    private func resolveArtwork() async {
        // Demo screenshots use the seeded gradient and letter, never the
        // network, so captures stay fast and identical on every run.
        guard !DemoMode.isEnabled else { return }
        let title = lookupTitle ?? seed
        let artist = lookupArtist ?? ""
        let album = lookupAlbum ?? title

        if let cached = await CatalogArtworkStore.shared.cachedArtwork(
            title: title,
            artist: artist,
            album: album
        ) {
            resolvedURL = cached
            return
        }

        resolvedURL = await CatalogArtworkStore.shared.artwork(
            title: title,
            artist: artist,
            album: album
        )
    }

    @MainActor
    private func loadImage() async {
        guard let url = effectiveURL else {
            image = nil
            failed = false
            return
        }

        if highResolution {
            if let cached = ArtworkImageCache.shared.heroImage(for: url) {
                image = cached
                failed = false
                onImageLoaded?(cached)
                return
            }
        } else if card {
            if let cached = ArtworkImageCache.shared.card(for: url) {
                image = cached
                failed = false
                onImageLoaded?(cached)
                return
            }
        } else if thumbnail {
            if let cached = ArtworkImageCache.shared.thumbnail(for: url) {
                image = cached
                failed = false
                onImageLoaded?(cached)
                return
            }
        } else if let cached = ArtworkImageCache.shared.image(for: url) {
            image = cached
            failed = false
            onImageLoaded?(cached)
            return
        }

        if !highResolution && !thumbnail && !card {
            image = nil
        }
        failed = false

        let loaded: UIImage?
        if highResolution {
            loaded = await ArtworkImageCache.shared.loadHeroImage(for: url)
        } else if card {
            loaded = await ArtworkImageCache.shared.loadCard(for: url)
        } else if thumbnail {
            loaded = await ArtworkImageCache.shared.loadThumbnail(for: url)
        } else {
            loaded = await ArtworkImageCache.shared.loadImage(for: url)
        }

        guard let loaded,
              !Task.isCancelled
        else {
            if !Task.isCancelled { failed = true }
            return
        }

        image = loaded
        onImageLoaded?(loaded)
    }

    /// MOTIF draws its own covers. Provider thumbnails (YouTube, SoundCloud)
    /// are never rendered, even when an older saved row still points at one.
    private static func sanitized(_ url: URL?) -> URL? {
        guard let url else { return nil }
        return ArtworkImageCache.isProviderThumbnail(url) ? nil : url
    }

    private var fallback: some View {
        ZStack {
            RadialGradient(
                colors: [.white.opacity(0.22), .clear],
                center: .topLeading,
                startRadius: 2,
                endRadius: 180
            )

            Text(String(seed.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased())
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.94))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        }
    }

    /// MOTIF's own cover art: a two-tone cover drawn from the row's title, so
    /// a song without stored artwork still looks like an intentional cover
    /// instead of an empty square.
    private var palette: [Color] {
        let hue = stableHue
        return [
            Color(hue: hue, saturation: 0.46, brightness: 0.46),
            Color(
                hue: (hue + 0.09).truncatingRemainder(dividingBy: 1),
                saturation: 0.58,
                brightness: 0.20
            )
        ]
    }

    private var stableHue: Double {
        var hash: UInt64 = 5381
        for scalar in seed.unicodeScalars {
            hash = (hash &* 33) &+ UInt64(scalar.value)
        }
        return Double(hash % 360) / 360
    }
}

final class ArtworkImageCache {
    static let shared = ArtworkImageCache()

    private let cache = NSCache<NSURL, UIImage>()
    private let heroCache = NSCache<NSURL, UIImage>()
    private let cardCache = NSCache<NSURL, UIImage>()
    private let thumbnailCache = NSCache<NSURL, UIImage>()
    private let taskLock = NSLock()
    private var loadingTasks: [NSURL: Task<UIImage?, Never>] = [:]
    private var heroLoadingTasks: [NSURL: Task<UIImage?, Never>] = [:]
    private var cardLoadingTasks: [NSURL: Task<UIImage?, Never>] = [:]
    private var thumbnailLoadingTasks: [NSURL: Task<UIImage?, Never>] = [:]

    private init() {
        cache.countLimit = 160
        cache.totalCostLimit = 96 * 1024 * 1024
        heroCache.countLimit = 20
        heroCache.totalCostLimit = 72 * 1024 * 1024
        cardCache.countLimit = 120
        cardCache.totalCostLimit = 72 * 1024 * 1024
        thumbnailCache.countLimit = 220
        thumbnailCache.totalCostLimit = 40 * 1024 * 1024
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    func store(_ image: UIImage, for url: URL) {
        // Never let a full-resolution cover enter the shared 720 px cache.
        // The player and blur prep use this cache too, and a multi-megapixel
        // image there turns every row into a large texture upload.
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide <= 900 else { return }
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: url as NSURL, cost: cost)
    }

    func heroImage(for url: URL) -> UIImage? {
        heroCache.object(forKey: url as NSURL)
    }

    func card(for url: URL) -> UIImage? {
        cardCache.object(forKey: url as NSURL)
    }

    func thumbnail(for url: URL) -> UIImage? {
        thumbnailCache.object(forKey: url as NSURL)
    }

    /// Drops every size of one URL so a reloaded cover draws the new image.
    func evict(_ url: URL) {
        let key = url as NSURL
        taskLock.lock()
        loadingTasks[key]?.cancel()
        heroLoadingTasks[key]?.cancel()
        cardLoadingTasks[key]?.cancel()
        thumbnailLoadingTasks[key]?.cancel()
        loadingTasks[key] = nil
        heroLoadingTasks[key] = nil
        cardLoadingTasks[key] = nil
        thumbnailLoadingTasks[key] = nil
        taskLock.unlock()
        cache.removeObject(forKey: key)
        heroCache.removeObject(forKey: key)
        cardCache.removeObject(forKey: key)
        thumbnailCache.removeObject(forKey: key)
    }

    func loadHeroImage(for url: URL, maxPixelSize: Int = 1200) async -> UIImage? {
        if let cached = heroImage(for: url) { return cached }

        let key = url as NSURL
        taskLock.lock()
        if let existing = heroLoadingTasks[key] {
            taskLock.unlock()
            return await existing.value
        }

        let task = Task.detached(priority: .userInitiated) {
            await Self.downsample(url: url, maxPixelSize: maxPixelSize)
        }
        heroLoadingTasks[key] = task
        taskLock.unlock()

        let image = await task.value

        taskLock.lock()
        heroLoadingTasks[key] = nil
        taskLock.unlock()

        if let image {
            let cost = Int(image.size.width * image.size.height * 4)
            heroCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    /// Loads and downsamples artwork once per URL. Playlist mosaics often ask
    /// for the same covers several times in one frame; sharing the task keeps
    /// those cells from starting duplicate network and decode work.
    func loadImage(for url: URL, maxPixelSize: Int = 720) async -> UIImage? {
        if let cached = image(for: url) { return cached }

        let key = url as NSURL
        taskLock.lock()
        if let existing = loadingTasks[key] {
            taskLock.unlock()
            return await existing.value
        }

        let task = Task.detached(priority: .utility) {
            await Self.downsample(url: url, maxPixelSize: maxPixelSize)
        }
        loadingTasks[key] = task
        taskLock.unlock()

        let image = await task.value

        taskLock.lock()
        loadingTasks[key] = nil
        taskLock.unlock()

        if let image {
            store(image, for: url)
        }
        return image
    }

    /// Card-sized covers feed the 100–170 pt Home, album, artist and playlist
    /// tiles. They sit between the 720 px detail decode and the 220 px row
    /// thumbnail so a grid never pays for four large textures per playlist.
    func loadCard(for url: URL, maxPixelSize: Int = 480) async -> UIImage? {
        if let cached = card(for: url) { return cached }

        let key = url as NSURL
        taskLock.lock()
        if let existing = cardLoadingTasks[key] {
            taskLock.unlock()
            return await existing.value
        }

        let task = Task.detached(priority: .utility) {
            await Self.downsample(url: url, maxPixelSize: maxPixelSize)
        }
        cardLoadingTasks[key] = task
        taskLock.unlock()

        let image = await task.value

        taskLock.lock()
        cardLoadingTasks[key] = nil
        taskLock.unlock()

        if let image {
            let cost = Int(image.size.width * image.size.height * 4)
            cardCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    /// Row-sized covers stay in a smaller cache so a long song list never
    /// forces the full 720 px decode for every 44–64 pt thumbnail.
    func loadThumbnail(for url: URL, maxPixelSize: Int = 220) async -> UIImage? {
        if let cached = thumbnail(for: url) { return cached }

        let key = url as NSURL
        taskLock.lock()
        if let existing = thumbnailLoadingTasks[key] {
            taskLock.unlock()
            return await existing.value
        }

        let task = Task.detached(priority: .utility) {
            await Self.downsample(url: url, maxPixelSize: maxPixelSize)
        }
        thumbnailLoadingTasks[key] = task
        taskLock.unlock()

        let image = await task.value

        taskLock.lock()
        thumbnailLoadingTasks[key] = nil
        taskLock.unlock()

        if let image {
            let cost = Int(image.size.width * image.size.height * 4)
            thumbnailCache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    /// True for a thumbnail served by a streaming provider. MOTIF draws its
    /// own cover artwork instead of showing these.
    nonisolated static func isProviderThumbnail(_ url: URL) -> Bool {
        guard !url.isFileURL else { return false }
        let host = url.host?.lowercased() ?? ""
        let providerHosts = [
            "ytimg.com", "ggpht.com", "googleusercontent.com",
            "sndcdn.com", "scdn.co"
        ]
        return providerHosts.contains(where: host.hasSuffix)
    }

    private static func downsample(url: URL, maxPixelSize: Int) async -> UIImage? {
        guard !isProviderThumbnail(url) else { return nil }
        let data: Data?
        if url.isFileURL {
            data = try? Data(contentsOf: url, options: .mappedIfSafe)
        } else {
            data = try? await URLSession.shared.data(from: url).0
        }

        guard let data else { return nil }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else {
            return UIImage(data: data)
        }

        return UIImage(cgImage: cgImage)
    }
}

struct PlayerGradient {
    let colors: [Color]

    static let fallback = PlayerGradient(colors: [
        Color(red: 0.035, green: 0.038, blue: 0.052),
        Color(red: 0.070, green: 0.075, blue: 0.095),
        Color(red: 0.025, green: 0.027, blue: 0.038),
        Color(red: 0.060, green: 0.055, blue: 0.080),
        Color(red: 0.095, green: 0.090, blue: 0.120),
        Color(red: 0.040, green: 0.040, blue: 0.060),
        Color(red: 0.022, green: 0.024, blue: 0.034),
        Color(red: 0.055, green: 0.050, blue: 0.072),
        Color(red: 0.020, green: 0.022, blue: 0.032)
    ])
}

struct PlayerGradientView: View {
    let gradient: PlayerGradient

    var body: some View {
        // Two plain gradients cost far less per frame than a 3×3 mesh, so the
        // player and detail pages stay smooth while they scale.
        ZStack {
            LinearGradient(
                colors: [
                    gradient.colors[0],
                    gradient.colors[4],
                    gradient.colors[8]
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            RadialGradient(
                colors: [
                    gradient.colors[4].opacity(0.55),
                    .clear
                ],
                center: .center,
                startRadius: 0,
                endRadius: 420
            )
        }
    }
}

/// A full-screen, cover-derived wash for detail pages. It intentionally has
/// no mask or fixed-height artwork, so it cannot end in a visible cut line.
struct DetailBackdrop: View {
    let artworkURL: URL?

    @Environment(\.colorScheme) private var colorScheme
    @State private var gradient = PlayerGradient.fallback
    @State private var hasSample = false

    private var base: Color {
        Color(uiColor: .systemBackground)
    }

    /// A sampled cover gives the page the full-screen artwork wash Apple
    /// Music uses. Until it lands, the plain background stays quiet instead
    /// of showing the dark fallback gradient.
    private var gradientOpacity: Double {
        if hasSample {
            return colorScheme == .dark ? 0.86 : 0.46
        }
        return colorScheme == .dark ? 0.42 : 0.10
    }

    var body: some View {
        ZStack {
            base

            PlayerGradientView(gradient: gradient)
                .opacity(gradientOpacity)
                .overlay {
                    // Keep white text readable in dark mode when the cover is
                    // light: the wash stays deep instead of turning pastel.
                    if colorScheme == .dark, hasSample {
                        Color.black.opacity(0.28)
                    }
                }
                .animation(.easeOut(duration: 0.35), value: hasSample)

            LinearGradient(
                stops: [
                    .init(color: base.opacity(0.40), location: 0),
                    .init(color: .clear, location: 0.20),
                    .init(color: .clear, location: 0.52),
                    .init(color: base.opacity(0.34), location: 0.80),
                    .init(color: base.opacity(0.90), location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .task(id: artworkURL) {
            guard let artworkURL else {
                gradient = .fallback
                hasSample = false
                return
            }

            if let cached = PlaybackBackdropCache.shared.gradient(for: artworkURL) {
                gradient = cached
                hasSample = true
                return
            }
            // Let the push transition finish before sampling a new cover.
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            let next = await PlaybackBackdropCache.shared.prepareGradient(for: artworkURL)
            guard !Task.isCancelled else { return }
            gradient = next
            hasSample = ArtworkImageCache.shared.thumbnail(for: artworkURL) != nil
                || ArtworkImageCache.shared.image(for: artworkURL) != nil
                || ArtworkImageCache.shared.card(for: artworkURL) != nil
        }
    }
}

private final class PlayerGradientBox {
    let gradient: PlayerGradient

    init(_ gradient: PlayerGradient) {
        self.gradient = gradient
    }
}

/// Pre-blurs the player backdrop once, so opening the player never pays for
/// a full-screen live blur while the zoom transition is running.
final class PlaybackBackdropCache {
    static let shared = PlaybackBackdropCache()

    private let cache = NSCache<NSURL, UIImage>()
    private let gradientCache = NSCache<NSURL, PlayerGradientBox>()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var renders: [NSURL: Task<UIImage?, Never>] = [:]

    /// Matches the aspect of modern iPhones closely enough that the backdrop
    /// needs almost no cropping, so the cover is never magnified to fill.
    private let renderSize = CGSize(width: 720, height: 1560)

    private init() {
        cache.countLimit = 24
        cache.totalCostLimit = 48 * 1024 * 1024
        gradientCache.countLimit = 48
    }

    func gradient(for url: URL) -> PlayerGradient? {
        gradientCache.object(forKey: url as NSURL)?.gradient
    }

    /// A 3×3 colour sample of the cover. The player uses this as a mesh
    /// gradient, so the background never stretches or crops the artwork.
    func prepareGradient(for url: URL) async -> PlayerGradient {
        if let cached = gradient(for: url) { return cached }

        // A 3×3 colour sample only needs a tiny decode. Loading the original
        // file here used to put a full-resolution cover back into the row
        // cache, so every list item that reused the artwork rendered a huge
        // texture. A card rendition that is already cached is enough and
        // saves a second download when a grid warms the page wash.
        let artwork: UIImage?
        if let ready = ArtworkImageCache.shared.card(for: url)
            ?? ArtworkImageCache.shared.image(for: url) {
            artwork = ready
        } else {
            artwork = await ArtworkImageCache.shared.loadThumbnail(for: url)
        }
        guard let artwork else {
            return .fallback
        }

        let sampled = await Task.detached(priority: .utility) {
            Self.makeGradient(from: artwork)
        }.value
        gradientCache.setObject(PlayerGradientBox(sampled), forKey: url as NSURL)
        return sampled
    }

    private static func makeGradient(from image: UIImage) -> PlayerGradient {
        guard let cgImage = image.cgImage else { return .fallback }

        let side = 3
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return .fallback }

        context.interpolationQuality = .medium
        context.translateBy(x: 0, y: CGFloat(side))
        context.scaleBy(x: 1, y: -1)
        context.draw(
            cgImage,
            in: CGRect(x: 0, y: 0, width: side, height: side)
        )

        guard let data = context.data else { return .fallback }
        let buffer = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var colors: [Color] = []
        colors.reserveCapacity(side * side)

        for row in 0..<side {
            let sourceRow = side - 1 - row
            for column in 0..<side {
                let offset = (sourceRow * side + column) * 4
                colors.append(
                    Color(
                        red: Double(buffer[offset]) / 255,
                        green: Double(buffer[offset + 1]) / 255,
                        blue: Double(buffer[offset + 2]) / 255
                    )
                )
            }
        }

        return PlayerGradient(colors: colors)
    }

    func image(for url: URL) -> UIImage? {
        cache.object(forKey: url as NSURL)
    }

    @discardableResult
    func prepare(for url: URL) async -> UIImage? {
        if let cached = image(for: url) { return cached }

        let key = url as NSURL
        lock.lock()
        if let existing = renders[key] {
            lock.unlock()
            return await existing.value
        }

        let size = renderSize
        let ciContext = context
        let task = Task.detached(priority: .utility) { () -> UIImage? in
            guard let artwork = await ArtworkImageCache.shared.loadImage(for: url) else {
                return nil
            }
            return Self.render(artwork, size: size, context: ciContext)
        }
        renders[key] = task
        lock.unlock()

        let rendered = await task.value

        lock.lock()
        renders[key] = nil
        lock.unlock()

        guard let rendered else { return nil }
        cache.setObject(
            rendered,
            forKey: key,
            cost: Int(size.width * size.height * 4)
        )
        return rendered
    }

    private static func render(_ image: UIImage, size: CGSize, context: CIContext) -> UIImage? {
        guard image.size.width > 0,
              image.size.height > 0,
              image.size.height.isFinite,
              image.size.width.isFinite
        else { return nil }

        // Draw the full cover once at the screen's width, upright. Filling
        // the height with a crop would only show half the artwork and read as
        // zoomed in, so the cover keeps its whole frame instead.
        let coverSize = CGSize(
            width: size.width,
            height: size.width * image.size.height / image.size.width
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let cover = UIGraphicsImageRenderer(size: coverSize, format: format)
            .image { _ in
                image.draw(in: CGRect(origin: .zero, size: coverSize))
            }

        guard let cgImage = cover.cgImage else { return nil }

        let canvas = CGRect(origin: .zero, size: size)
        let originY = (size.height - coverSize.height) / 2
        let placed = CIImage(cgImage: cgImage)
            .transformed(by: CGAffineTransform(translationX: 0, y: originY))
            .clampedToExtent()

        // A smooth colour wash fills the whole screen behind everything.
        let wash = placed
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 20])
            .cropped(to: canvas)

        // The band below the cover is the cover's lower edge smeared into a
        // soft, streaky refraction. Mirror it above the cover so the top of
        // the player gets that same band instead of a darker wash derived
        // from the cover's top edge.
        let base = mirroredTopBand(wash, canvas: canvas, bandHeight: originY)

        // The cover itself stays lightly frosted so it reads as artwork rather
        // than a featureless smear.
        let detail = placed
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 4])
            .cropped(to: canvas)

        // Fade the detailed cover into the wash toward the top and bottom.
        // This is what removes the hard edge where a fill-crop used to cut the
        // artwork, and leaves a soft fold-like falloff instead.
        guard let mask = verticalDetailMask(canvas: canvas),
              let blended = CIFilter(name: "CIBlendWithMask", parameters: [
                  kCIInputImageKey: detail,
                  kCIInputBackgroundImageKey: base,
                  "inputMaskImage": mask
              ])?.outputImage
        else { return nil }

        let graded = blended
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 1.04,
                kCIInputBrightnessKey: -0.01,
                kCIInputContrastKey: 1.0
            ])
            .cropped(to: canvas)

        guard let output = context.createCGImage(graded, from: canvas) else {
            return nil
        }
        return UIImage(cgImage: output, scale: 1, orientation: .up)
    }

    /// Flips the band below the cover into the band above it. The copy is
    /// solid at the screen edge and feathered into the original wash where it
    /// meets the artwork, so the two bands read as one mirrored surface.
    private static func mirroredTopBand(
        _ wash: CIImage,
        canvas: CGRect,
        bandHeight: CGFloat
    ) -> CIImage {
        guard bandHeight > 1, bandHeight < canvas.height * 0.5 else {
            return wash
        }

        let band = CGRect(
            x: canvas.minX,
            y: canvas.minY,
            width: canvas.width,
            height: bandHeight
        )
        let mirrored = wash
            .cropped(to: band)
            .transformed(by: CGAffineTransform(scaleX: 1, y: -1))
            .transformed(by: CGAffineTransform(translationX: 0, y: canvas.maxY))

        let seamY = canvas.maxY - bandHeight
        let feather = min(bandHeight * 0.35, 170)
        guard let mask = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: canvas.midX, y: seamY),
            "inputPoint1": CIVector(x: canvas.midX, y: seamY + feather),
            "inputColor0": CIColor.black,
            "inputColor1": CIColor.white
        ])?.outputImage?
            .clampedToExtent()
            .cropped(to: canvas),
        let banded = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: mirrored,
            kCIInputBackgroundImageKey: wash,
            "inputMaskImage": mask
        ])?.outputImage
        else { return wash }

        // Composite over the untouched wash so the result always covers the
        // full canvas, even if the mask filter reports only the band extent.
        return banded
            .composited(over: wash)
            .cropped(to: canvas)
    }

    /// White through the middle of the screen, fading to black at the top and
    /// bottom. Used as the detail layer's alpha mask.
    private static func verticalDetailMask(canvas: CGRect) -> CIImage? {
        let center = CIVector(x: canvas.midX, y: canvas.midY)
        let top = CIVector(x: canvas.midX, y: canvas.maxY)
        let bottom = CIVector(x: canvas.midX, y: canvas.minY)

        guard let upper = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": center,
            "inputPoint1": top,
            "inputColor0": CIColor.white,
            "inputColor1": CIColor.black
        ])?.outputImage?.clampedToExtent().cropped(to: canvas),
        let lower = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": center,
            "inputPoint1": bottom,
            "inputColor0": CIColor.white,
            "inputColor1": CIColor.black
        ])?.outputImage?.clampedToExtent().cropped(to: canvas)
        else { return nil }

        return upper
            .applyingFilter("CIMultiplyCompositing", parameters: [
                kCIInputBackgroundImageKey: lower
            ])
            .cropped(to: canvas)
    }
}

/// The glass lilypad mark. The asset catalog carries light and dark
/// appearances, and the PNGs are transparent so the mark can sit on paper,
/// obsidian, or artwork without a plate.
struct LiltMark: View {
    var height: CGFloat = 28

    var body: some View {
        Image("LiltMark")
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .accessibilityLabel("Lilt")
    }
}

struct LiltWordmark: View {
    var height: CGFloat = 18

    var body: some View {
        Image("LiltWordmark")
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .accessibilityLabel("Lilt")
    }
}

struct SectionTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.system(size: 19, weight: .semibold))
            .tracking(-0.3)
            .lineLimit(1)
            .truncationMode(.tail)
            .motifTextShadow()
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    private let trailing: () -> Trailing

    init(title: String, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 10) {
            SectionTitle(title: title)
            Spacer(minLength: 8)
            GlassGroup(spacing: 8) {
                trailing()
            }
        }
    }
}

/// One glass language for every discrete control: capsules carry words,
/// circles carry icons, and each group is wrapped in a GlassGroup at the call
/// site when several controls sit together.
struct GlassActionButton: View {
    let title: String
    var systemImage: String = "play.fill"
    var prominent = false
    var accessibilityLabel: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.system(size: prominent ? 12 : 10, weight: .semibold))
                Text(title)
                    .font(.system(size: prominent ? 15 : 12, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, prominent ? 16 : 11)
            .padding(.vertical, prominent ? 11 : 7)
            .background {
                if prominent {
                    Capsule().fill(Color.primary.opacity(0.12))
                }
            }
            .nativeGlass(Capsule(), interactive: true)
            .motifShadow(0.55)
            .contentShape(Capsule())
        }
        .buttonStyle(MotifPressStyle(scale: 0.96, opacity: 0.90))
        .accessibilityLabel(accessibilityLabel ?? title)
    }
}

/// The single loud control on a page. Primary actions get an ink-on-paper
/// capsule; everything else stays glass so a screen has one obvious next step.
struct LiltPrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var height: CGFloat = 44
    var expands = true
    var isEnabled = true
    var accessibilityLabel: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .bold))
                }

                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(Color(uiColor: .systemBackground))
            .padding(.horizontal, 18)
            .frame(maxWidth: expands ? CGFloat.infinity : nil)
            .frame(height: height)
            .background(Color.primary, in: Capsule())
            .motifShadow(0.75)
            .contentShape(Capsule())
        }
        .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.94))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.35)
        .accessibilityLabel(accessibilityLabel ?? title)
    }
}

struct GlassIconButton: View {
    let systemImage: String
    let label: String
    var size: CGFloat = 30
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size >= 40 ? 15 : 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .nativeGlass(Circle(), interactive: true)
                .motifShadow(0.6)
                .contentShape(Circle())
        }
        .buttonStyle(MotifPressStyle(scale: 0.92))
        .accessibilityLabel(label)
    }
}

extension View {

}

/// The mini player's progress ring, shared with the Home listening strip.
struct ArtworkProgressRing: View {
    var size: CGFloat = 38
    var cornerRadius: CGFloat = 12.5
    var tint: Color = .white

    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var progress: PlaybackProgress

    private var fraction: CGFloat {
        guard player.duration > 0 else { return 0 }
        return CGFloat(min(max(progress.elapsed / player.duration, 0), 1))
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(tint.opacity(0.16), lineWidth: 1.5)

            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .trim(from: 0, to: max(fraction, 0.001))
                .stroke(
                    tint.opacity(0.94),
                    style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .animation(.linear(duration: 0.24), value: fraction)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct TrackRow: View {
    let track: Track
    var queue: [Track]? = nil
    /// A plain reference, not an environment object: a song row needs the
    /// player to start playback, never to observe it.
    let player: PlayerManager
    @Binding var showNowPlaying: Bool

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var nowPlaying: NowPlayingMarker
    @State private var downloadPulse = 0
    @State private var showInfo = false

    private var isCurrent: Bool {
        guard let currentID = nowPlaying.trackID else { return false }
        if currentID == track.id { return true }
        guard let remoteID = nowPlaying.remoteID,
              let trackRemoteID = track.remoteID
        else { return false }
        return remoteID == trackRemoteID
    }

    var body: some View {
        let isDownloaded = track.isDownloadable && library.isDownloaded(track)
        let isDownloading = track.isDownloadable && library.isDownloading(track)
        let isFavorite = library.isFavorite(track)
        let isEnriching = library.isEnriching(track)

        HStack(spacing: 12) {
            Button {
                player.play(track, queue: queue ?? [track])
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    ArtworkView(
                        url: track.artworkURL,
                        seed: track.title + track.artist,
                        thumbnail: true,
                        lookupTitle: track.title,
                        lookupArtist: track.artist,
                        lookupAlbum: track.album
                    )
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .motifShadow(0.55)

                    Image(systemName: "play.fill")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 18, height: 18)
                        .rowControl(Circle(), dark: true)
                        .padding(3)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(MotifPressStyle(scale: 0.97, opacity: 0.9))
            .accessibilityLabel("Play \(track.title)")

            VStack(alignment: .leading, spacing: 3) {
                Button {
                    player.play(track, queue: queue ?? [track])
                } label: {
                    Text(track.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MotifPressStyle(scale: 0.99, opacity: 0.9))
                .accessibilityLabel("Play \(track.title)")

                if track.artist.isEmpty {
                    Text("Unknown artist")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    NavigationLink {
                        LibraryArtistDetailView(
                            artistName: track.artist,
                            showNowPlaying: $showNowPlaying
                        )
                    } label: {
                        Text(track.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(track.artist), artist")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isFavorite {
                Image(systemName: "heart.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isEnriching {
                ProgressView()
                    .controlSize(.small)
                    .tint(.secondary)
            }

            HStack(spacing: 6) {
                if isCurrent {
                    PlayingWaveform(isPlaying: nowPlaying.isPlaying)
                        .frame(width: 14, height: 12)
                }

                Text(track.durationText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            HStack(spacing: 2) {
            if track.isDownloadable {
                Button {
                    guard !isDownloaded, !isDownloading else { return }
                    downloadPulse += 1
                    Task { await library.download(track) }
                } label: {
                    Group {
                        if isDownloading {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.secondary)
                        } else {
                            Image(systemName: isDownloaded ? "checkmark.circle.fill" : "arrow.down.circle")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.primary)
                                .motifReplace()
                                .motifBounce(tick: downloadPulse)
                                .animation(.spring(response: 0.30, dampingFraction: 0.70), value: isDownloaded)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .frame(width: 30, height: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(MotifPressStyle(scale: 0.86))
                .disabled(isDownloaded || isDownloading)
                .accessibilityLabel(isDownloaded ? "Available offline" : "Download for offline")
            }

            Menu {
                Button {
                    player.play(track, queue: queue ?? [track])
                } label: {
                    Label("Play", systemImage: "play.fill")
                }

                Button {
                    player.playNext(track)
                } label: {
                    Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward")
                }

                Button {
                    player.addToQueue(track)
                } label: {
                    Label("Add to Queue", systemImage: "text.badge.plus")
                }

                Button {
                    showInfo = true
                } label: {
                    Label("Song Info", systemImage: "info.circle")
                }

                Button {
                    Task { await library.reloadCover(for: track) }
                } label: {
                    Label(
                        library.isReloadingCover(track) ? "Reloading cover…" : "Reload cover",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .disabled(library.isReloadingCover(track))

                Button {
                    library.toggleFavorite(track)
                } label: {
                    Label(
                        library.isFavorite(track) ? "Remove favorite" : "Favorite",
                        systemImage: library.isFavorite(track) ? "heart.slash" : "heart"
                    )
                }

                if !library.playlists.isEmpty {
                    Menu {
                        ForEach(library.playlists) { playlist in
                            Button(playlist.name) {
                                library.add(track, to: playlist.id)
                            }
                        }
                    } label: {
                        Label("Add to playlist", systemImage: "text.badge.plus")
                    }
                }

                if track.isDownloadable {
                    if library.isDownloaded(track) {
                        Button(role: .destructive) {
                            library.removeDownload(track)
                        } label: {
                            Label("Remove download", systemImage: "icloud.slash")
                        }
                    } else {
                        Button {
                            Task { await library.download(track) }
                        } label: {
                            Label("Download for offline", systemImage: "arrow.down.circle")
                        }
                        .disabled(library.isDownloading(track))
                    }
                }

                if track.source == .local && track.mediaURL.isFileURL {
                    if isEnriching {
                        Button {} label: {
                            Label("Identifying & finding cover…", systemImage: "sparkles")
                        }
                        .disabled(true)
                    } else {
                        Button {
                            Task { await library.enrichTrack(track) }
                        } label: {
                            Label("Identify & find cover", systemImage: "wand.and.stars")
                        }
                    }
                }

                if library.contains(track) {
                    Button(role: .destructive) {
                        library.delete(track)
                    } label: {
                        Label("Delete from library", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            }
            .accessibilityLabel("More")
            .accessibilityIdentifier("track.more")
            .padding(.horizontal, 3)
            .padding(.vertical, 3)
            // One live glass capsule per row is the most expensive thing in a
            // long song list while it scrolls. The menu is a dense overlay, so
            // use the blur-free row treatment the theme already provides.
            .rowControl(Capsule())
        }
        .padding(.vertical, 6)
        .sheet(isPresented: $showInfo) {
            TrackInfoView(track: track)
                .environmentObject(library)
        }
    }
}
