import CoreImage
import SwiftUI
import UIKit

/// Loads and caches the pre-blurred cover for the ambient background.
///
/// CSS: `filter: blur(48px) saturate(1.3); transform: scale(1.3)` with a 0.7 s
/// opacity fade. The blur runs once on a small copy, never live per frame.
@MainActor
final class AmbientModel: ObservableObject {
    @Published private(set) var cover: UIImage?
    @Published private(set) var coverKey = ""
    /// The song whose cover is active. Nil restores the normal app canvas.
    @Published private(set) var artworkURL: URL?

    private var loadTask: Task<Void, Never>?
    /// One cache and one Core Image context for the whole app. The lyrics
    /// sheet used to build its own model, so the same cover was downloaded
    /// and blurred again every time the sheet opened.
    private static let sharedCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()
    private static let sharedContext = CIContext()
    private let cache = AmbientModel.sharedCache
    private let ciContext = AmbientModel.sharedContext

    init() {}

    /// Sets the blurred cover for a track. Provider thumbnails are never
    /// shown, so resolve the same MOTIF artwork the player uses first.
    func setTrackArtwork(_ track: Track) async {
        if DemoMode.isEnabled {
            setArtwork(url: track.artworkURL)
            return
        }
        if let url = track.artworkURL, !ArtworkImageCache.isProviderThumbnail(url) {
            setArtwork(url: url)
            return
        }
        if let cached = await CatalogArtworkStore.shared.cachedArtwork(
            title: track.title,
            artist: track.artist,
            album: track.album
        ) {
            guard !Task.isCancelled else { return }
            setArtwork(url: cached)
            return
        }
        // Clear the previous song's cover while the new one resolves.
        setArtwork(url: nil)
        let resolved = await CatalogArtworkStore.shared.artwork(
            title: track.title,
            artist: track.artist,
            album: track.album
        )
        guard !Task.isCancelled else { return }
        // Fall back to the track's own artwork so the page still has a blurred
        // background when no MOTIF cover is found.
        setArtwork(url: resolved ?? track.artworkURL)
    }

    func setArtwork(url: URL?) {
        artworkURL = url
        if url == nil { cover = nil; coverKey = "" }
        loadTask?.cancel()
        loadTask = nil

        guard let url else {
            setCover(nil, key: "")
            return
        }

        let key = url.absoluteString
        if let cached = cache.object(forKey: key as NSString) {
            setCover(cached, key: key)
            return
        }

        loadTask = Task { [weak self] in
            guard let self else { return }
            let data = try? await URLSession.shared.data(from: url).0
            guard !Task.isCancelled,
                  let data,
                  let image = UIImage(data: data)
            else { return }

            let context = self.ciContext
            let processed = await Task.detached(priority: .utility) {
                Self.blurredCover(image, ciContext: context)
            }.value
            guard !Task.isCancelled else { return }

            if let processed {
                let cost = Int(processed.size.width * processed.size.height * processed.scale * processed.scale * 4)
                self.cache.setObject(processed, forKey: key as NSString, cost: cost)
            }
            self.setCover(processed, key: key)
        }
    }

    private func setCover(_ image: UIImage?, key: String) {
        if UIAccessibility.isReduceMotionEnabled {
            cover = image
            coverKey = key
        } else {
            withAnimation(.easeInOut(duration: 0.7)) {
                cover = image
                coverKey = key
            }
        }
    }

    /// Blurs a small copy (cheap), then the view scales it up to fill.
    nonisolated static func blurredCover(_ image: UIImage, ciContext: CIContext) -> UIImage? {
        let size = image.size
        guard size.width > 0, size.height > 0,
              size.width.isFinite, size.height.isFinite
        else { return nil }

        let target: CGFloat = 96
        let scale = min(1, target / max(size.width, size.height))
        let small = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let tiny = UIGraphicsImageRenderer(size: small, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: small))
        }

        // Use the actual downscale ratio so the blur matches 38.4 px at full size
        // (20% softer than the original 48 px desktop blur).
        let actualScale = Double(min(small.width / size.width, small.height / size.height))
        guard let ci = CIImage(image: tiny) else { return nil }
        let extent = ci.extent
        guard extent.width > 1, extent.height > 1 else { return nil }
        let blurred = ci
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 38.4 * actualScale)
            .cropped(to: extent)
        let saturated = blurred.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1.3
        ])
        guard let cg = ciContext.createCGImage(saturated, from: extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// Full-screen blurred cover with the desktop shade: 40% black plus a radial
/// vignette that is clear to 50% and 50% black at the corners.
struct AmbientBackground: View {
    @EnvironmentObject private var ambient: AmbientModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// 0.4 is the desktop lyrics shade; app screens use a lighter shade.
    var shade: Double = 0.4

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Color.black

                if let cover = ambient.cover, !reduceTransparency {
                    Image(uiImage: cover)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(1.3)
                        .frame(width: size.width, height: size.height)
                        .clipped()
                        .id(ambient.coverKey)
                        .transition(.opacity)
                }

                Color.black.opacity(shade)
                    .allowsHitTesting(false)

                RadialGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .clear, location: 0.5),
                        .init(color: .black.opacity(0.5), location: 1)
                    ],
                    center: UnitPoint(x: 0.5, y: 0.45),
                    startRadius: 0,
                    endRadius: max(size.width, size.height) * 0.68
                )
                .allowsHitTesting(false)

                // Film grain over the blurred cover, on top of the shade and
                // vignette, so the background has texture instead of flat blur.
                if !reduceTransparency {
                    FilmGrainTexture()
                        .opacity(0.22)
                        .blendMode(.overlay)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.7), value: ambient.coverKey)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
