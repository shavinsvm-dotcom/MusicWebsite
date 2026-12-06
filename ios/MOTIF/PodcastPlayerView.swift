import Foundation
import SwiftUI
import UIKit

enum PodcastPlayerBackground: String, CaseIterable, Identifiable {
    case gradient
    case grain

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gradient: return "Gradient"
        case .grain: return "Grain"
        }
    }

    var icon: String {
        switch self {
        case .gradient: return "circle.lefthalf.filled"
        case .grain: return "circle.dotted"
        }
    }
}

/// Podcast episodes share the audio engine with songs but not the song player's
/// layout. This surface keeps the episode and show notes in front, with the
/// controls a spoken-word listener reaches for most: back 15, play, forward 30.
struct PodcastNowPlayingView: View {
    @EnvironmentObject private var player: PlayerManager

    let backdropImage: UIImage?
    let onClose: () -> Void

    @AppStorage("motif.podcast.background") private var backgroundRaw =
        PodcastPlayerBackground.gradient.rawValue
    @State private var showQueue = false
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 28

    private var currentTrack: Track? {
        player.current
    }

    private var background: PodcastPlayerBackground {
        PodcastPlayerBackground(rawValue: backgroundRaw) ?? .gradient
    }

    var body: some View {
        ZStack {
            PodcastBackdrop(
                track: currentTrack,
                style: background,
                cachedImage: backdropImage
            )

            if let track = currentTrack {
                GeometryReader { geometry in
                    let compactHeight = geometry.size.height < 760
                    let artSide = min(
                        max(min(geometry.size.width - 96, geometry.size.height * 0.28), 184),
                        compactHeight ? 228 : 248
                    )

                    VStack(spacing: 0) {
                        topBar(track)

                        ScrollView(showsIndicators: false) {
                            VStack(spacing: 0) {
                                artwork(track)
                                    .frame(width: artSide, height: artSide)
                                    .padding(.top, 10)

                                episodeHeader(track, compact: compactHeight)
                                    .padding(.top, 18)

                                if let summary = track.episodeSummary, !summary.isEmpty {
                                    showNotes(summary)
                                        .padding(.horizontal, 24)
                                        .padding(.top, 16)
                                }

                                NowPlayingScrubber()
                                    .padding(.horizontal, 24)
                                    .padding(.top, 18)

                                transport
                                    .padding(.top, 14)

                                footer(track)
                                    .padding(.horizontal, 24)
                                    .padding(.top, 18)

                                Spacer(minLength: 28)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 34, weight: .light))
                    Text("Nothing playing")
                        .font(.headline)
                }
                .foregroundStyle(.white.opacity(0.8))
            }
        }
        .environment(\.colorScheme, .dark)
        .sheet(isPresented: $showQueue) {
            UpNextView()
                .environmentObject(player)
                .environmentObject(player.progress)
        }
    }

    private func topBar(_ track: Track) -> some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .playerGlass(Circle())
            }
            .buttonStyle(PlayerControlPressStyle())
            .accessibilityLabel("Close player")

            Spacer(minLength: 4)

            Text("PODCAST")
                .font(.system(size: 10, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)

            Spacer(minLength: 4)

            AirPlayRoutePicker()
                .frame(width: 40, height: 40)
                .playerGlass(Circle())

            Menu {
                Section("Background") {
                    ForEach(PodcastPlayerBackground.allCases) { option in
                        Button {
                            backgroundRaw = option.rawValue
                        } label: {
                            HStack {
                                Label(option.title, systemImage: option.icon)
                                if background == option {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }

                Section("Playback Speed") {
                    speedOptions
                }

                Section("Sleep Timer") {
                    if player.isSleepTimerActive {
                        Button {
                            player.cancelSleepTimer()
                        } label: {
                            Label("Cancel Sleep Timer", systemImage: "xmark.circle")
                        }
                        Divider()
                    }

                    ForEach([5, 10, 15, 30, 45, 60], id: \.self) { minutes in
                        Button("\(minutes) minutes") {
                            player.setSleepTimer(minutes: minutes)
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .playerGlass(Circle())
            }
            .buttonStyle(PlayerControlPressStyle())
            .accessibilityLabel("Podcast options")
        }
        .padding(.horizontal, 20)
        .frame(height: 54)
        .overlay(alignment: .top) {
            if player.isSleepTimerActive {
                PodcastSleepCountdown(player: player)
                    .offset(y: 44)
            }
        }
    }

    private func artwork(_ track: Track) -> some View {
        ArtworkView(
            url: track.artworkURL,
            seed: track.title + track.artist,
            highResolution: true
        )
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.white.opacity(0.13), lineWidth: 0.8)
        }
        .shadow(color: .black.opacity(0.34), radius: 28, y: 16)
        .accessibilityLabel("Artwork for \(track.album)")
    }

    private func episodeHeader(_ track: Track, compact: Bool) -> some View {
        VStack(spacing: compact ? 7 : 9) {
            Text(track.album.isEmpty ? "Podcast" : track.album)
                .font(.system(size: 11, weight: .semibold))
                .tracking(1.2)
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.54))
                .lineLimit(1)
                .padding(.horizontal, 24)

            Text(track.title)
                .font(.system(size: min(titleSize, compact ? 25 : 30), weight: .bold))
                .tracking(-0.55)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 28)

            Text(track.artist)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white.opacity(0.66))
                .lineLimit(1)
                .padding(.horizontal, 28)

            Text(metadata(track))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
                .lineLimit(1)
                .padding(.horizontal, 28)
        }
    }

    private func showNotes(_ summary: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Text("SHOW NOTES")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.46))

                Spacer(minLength: 8)

                Image(systemName: "text.alignleft")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.38))
            }

            Text(summary)
                .font(.system(size: 13))
                .lineSpacing(3)
                .foregroundStyle(.white.opacity(0.70))
                .lineLimit(3)
                .truncationMode(.tail)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(0.055))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.7)
        }
    }

    private var transport: some View {
        HStack(spacing: 20) {
            skipButton(
                icon: "gobackward.15",
                label: "Back 15 seconds"
            ) {
                seek(by: -15)
            }

            Button {
                withAnimation(MotifMotion.control) {
                    player.toggle()
                }
            } label: {
                PlayPauseGlyph(isPlaying: player.isPlaying, size: 25, weight: .bold)
                    .foregroundStyle(.white)
                    .frame(width: 70, height: 70)
                    .playerGlass(Circle())
            }
            .buttonStyle(PlayerControlPressStyle(scale: 0.93, pressedOpacity: 0.9, haptic: .medium))
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            skipButton(
                icon: "goforward.30",
                label: "Forward 30 seconds"
            ) {
                seek(by: 30)
            }
        }
    }

    private func skipButton(
        icon: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            MotifHaptics.play(.light)
            action()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white.opacity(0.86))
                .frame(width: 50, height: 50)
                .playerGlass(Circle())
        }
        .buttonStyle(PlayerControlPressStyle())
        .accessibilityLabel(label)
    }

    private func footer(_ track: Track) -> some View {
        HStack(spacing: 9) {
            Button {
                showQueue = true
            } label: {
                Label("Up Next", systemImage: "list.bullet")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.76))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .playerGlass(Capsule(), interactive: true)
            }
            .buttonStyle(MotifPressStyle(scale: 0.95))
            .accessibilityLabel("Up Next")

            Spacer(minLength: 0)

            Text(track.durationText)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.38))
        }
    }

    @ViewBuilder
    private var speedOptions: some View {
        ForEach(PodcastSpeed.allCases) { speed in
            Button {
                selectSpeed(speed)
            } label: {
                if player.podcastSpeed == speed {
                    Label(speed.title, systemImage: "checkmark")
                } else {
                    Text(speed.title)
                }
            }
        }
    }

    private func selectSpeed(_ speed: PodcastSpeed) {
        guard player.podcastSpeed != speed else { return }
        MotifHaptics.play(.selection)
        player.setPodcastSpeed(speed)
    }

    private func metadata(_ track: Track) -> String {
        var parts: [String] = ["EPISODE"]
        if let published = track.episodePublishedAt {
            parts.append(published.formatted(date: .abbreviated, time: .omitted))
        }
        if track.duration.isFinite, track.duration > 0 {
            parts.append(track.durationText)
        }
        return parts.joined(separator: "  ·  ")
    }

    private func seek(by offset: Double) {
        let length = player.duration > 0
            ? player.duration
            : max(player.current?.duration ?? 0, 0)
        guard length > 0 else { return }
        let target = min(max(player.elapsed + offset, 0), length)
        player.seek(to: target)
    }
}

private struct PodcastSleepCountdown: View {
    @ObservedObject var player: PlayerManager

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if let remaining = player.sleepTimerRemainingText {
                Text("Sleep timer · \(remaining)")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.52))
            }
        }
    }
}

private struct PodcastBackdrop: View {
    let track: Track?
    let style: PodcastPlayerBackground
    let cachedImage: UIImage?

    @State private var gradient = PlayerGradient.fallback

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(red: 0.028, green: 0.028, blue: 0.036)

                if style == .gradient {
                    PlayerGradientView(gradient: gradient)
                        .saturation(1.08)
                        .opacity(0.94)

                    RadialGradient(
                        colors: [Color.white.opacity(0.08), .clear],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: geometry.size.width * 1.15
                    )
                } else {
                    PlayerGradientView(gradient: gradient)
                        .saturation(0.68)
                        .opacity(0.30)
                        .blur(radius: 48)

                    LinearGradient(
                        colors: [
                            Color(red: 0.11, green: 0.10, blue: 0.12),
                            Color(red: 0.055, green: 0.050, blue: 0.062),
                            Color(red: 0.025, green: 0.024, blue: 0.030)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .opacity(0.72)

                    if let cachedImage {
                        Image(uiImage: cachedImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .opacity(0.16)
                            .blur(radius: 38)
                    }

                    FilmGrainTexture()
                        .opacity(0.42)
                        .blendMode(.overlay)
                }

                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.38), location: 0),
                        .init(color: .black.opacity(0.12), location: 0.22),
                        .init(color: .black.opacity(0.16), location: 0.48),
                        .init(color: .black.opacity(0.42), location: 0.72),
                        .init(color: .black.opacity(0.72), location: 0.90),
                        .init(color: .black.opacity(0.90), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .task(id: track?.artworkURL) {
            guard let url = track?.artworkURL else {
                gradient = .fallback
                return
            }
            gradient = await PlaybackBackdropCache.shared.prepareGradient(for: url)
        }
    }
}
