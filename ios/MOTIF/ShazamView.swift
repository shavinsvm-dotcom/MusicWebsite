import SwiftUI

/// "What is this?" — listens through the microphone, runs the clip through
/// Shazam, then resolves the match into the catalog so it can be played or
/// saved.
struct ShazamView: View {
    @Binding var showNowPlaying: Bool
    @EnvironmentObject private var player: PlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var capture = ShazamCapture()

    private enum Phase: Equatable {
        case idle
        case listening
        case identifying
        case matched
        case failed
    }

    @State private var phase: Phase = .idle
    @State private var match: MusicIdentifier.Match?
    @State private var message: String?
    @State private var available: Bool?
    @State private var secondsLeft = 6
    @State private var isResolving = false
    @State private var saved = false
    @State private var pulse = false

    private let listenSeconds: Double = 6

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 26) {
                    listenControl

                    statusCopy

                    if let match {
                        resultCard(match)
                    }

                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8)
                    }

                    if available == false {
                        unavailableNote
                    }

                    Spacer(minLength: 40)
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .background(AppBackground())
            .navigationTitle("Shazam")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .task {
                available = await MusicIdentifier.isAvailable()
            }
            .task(id: phase) {
                guard phase == .listening else { return }
                let started = Date()
                while !Task.isCancelled, phase == .listening {
                    let remaining = max(0, listenSeconds - Date().timeIntervalSince(started))
                    secondsLeft = max(1, Int(remaining.rounded(.up)))
                    try? await Task.sleep(nanoseconds: 200_000_000)
                }
            }
            .onChange(of: phase) { next in
                // Pulse rings only exist while listening. Starting the
                // endless animation on appear kept it running after the
                // rings were gone.
                pulse = false
                guard next == .listening else { return }
                withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                    pulse = true
                }
            }
            .onDisappear {
                capture.cancel()
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Listening

    private var listenControl: some View {
        Button(action: listen) {
            ZStack {
                if phase == .listening {
                    Circle()
                        .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                        .frame(width: 176, height: 176)
                        .scaleEffect(pulse ? 1.28 : 0.86)
                        .opacity(pulse ? 0 : 1)

                    Circle()
                        .stroke(Color.primary.opacity(0.07), lineWidth: 1)
                        .frame(width: 176, height: 176)
                        .scaleEffect(pulse ? 1.16 : 0.92)
                        .opacity(pulse ? 0 : 1)
                }

                Circle()
                    .fill(.ultraThinMaterial)
                    .frame(width: 150, height: 150)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
                    }
                    .overlay {
                        Circle()
                            .stroke(
                                Color.primary.opacity(0.22),
                                lineWidth: 1.2
                            )
                            .scaleEffect(0.72 + capture.level * 0.26)
                            .opacity(phase == .listening ? 1 : 0)
                            .animation(.easeOut(duration: 0.12), value: capture.level)
                    }

                Image(systemName: phase == .identifying ? "waveform.path.ecg" : "waveform")
                    .font(.system(size: 44, weight: .light))
                    .foregroundStyle(.primary)
                    .opacity(phase == .listening ? 0.9 : 1)
            }
            .frame(width: 200, height: 200)
            .contentShape(Circle())
        }
        .buttonStyle(MotifPressStyle(scale: 0.96))
        .disabled(phase == .listening || phase == .identifying || available == false)
        .accessibilityLabel(phase == .listening ? "Listening" : "Listen and identify")
    }

    private var statusCopy: some View {
        VStack(spacing: 6) {
            Text(statusTitle)
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.4)
                .multilineTextAlignment(.center)

            Text(statusDetail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var statusTitle: String {
        switch phase {
        case .idle: return "What’s playing?"
        case .listening: return "Listening… \(secondsLeft)s"
        case .identifying: return "Looking it up…"
        case .matched: return "Found it."
        case .failed: return "Nothing yet"
        }
    }

    private var statusDetail: String {
        switch phase {
        case .idle: return "Tap the circle and hold your phone near the music."
        case .listening: return "Stay close to the speaker so the fingerprint is clear."
        case .identifying: return "Matching the clip with Shazam."
        case .matched: return "Play it from the catalog, or save it to your library."
        case .failed: return "Try again with the music a little louder."
        }
    }

    // MARK: - Match

    private func resultCard(_ match: MusicIdentifier.Match) -> some View {
        VStack(spacing: 16) {
            ArtworkView(
                url: match.coverURL,
                seed: "\(match.title)\(match.artist)",
                card: true,
                lookupTitle: match.title,
                lookupArtist: match.artist,
                lookupAlbum: match.album
            )
            .frame(width: 196, height: 196)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.18), radius: 20, y: 10)

            VStack(spacing: 5) {
                Text(match.title)
                    .font(.system(size: 20, weight: .semibold))
                    .tracking(-0.3)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text(match.artist)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                if let detail = albumLine(match) {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 10) {
                LiltPrimaryButton(
                    title: isResolving ? "Finding…" : "Play",
                    systemImage: "play.fill",
                    expands: false,
                    isEnabled: !isResolving
                ) {
                    play(match)
                }

                GlassActionButton(
                    title: saved ? "Saved" : "Save",
                    systemImage: saved ? "checkmark" : "plus",
                    accessibilityLabel: saved ? "Saved to library" : "Save to library"
                ) {
                    save(match)
                }
                .disabled(saved || isResolving)

                GlassActionButton(
                    title: "Again",
                    systemImage: "arrow.clockwise",
                    accessibilityLabel: "Listen again"
                ) {
                    listen()
                }
                .disabled(phase == .listening || phase == .identifying)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
    }

    private func albumLine(_ match: MusicIdentifier.Match) -> String? {
        var parts: [String] = []
        if !match.album.isEmpty { parts.append(match.album) }
        if let year = match.year { parts.append(String(year)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var unavailableNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recognition isn’t configured.")
                .font(.footnote.weight(.semibold))
            Text("Set RAPIDAPI_KEY to a Shazam RapidAPI key on the Worker, and allow microphone access for Lilt. The clip never leaves your phone except as a four-second fingerprint.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .nativeGlass(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Actions

    private func listen() {
        guard phase != .listening, phase != .identifying else { return }
        match = nil
        message = nil
        saved = false
        secondsLeft = Int(listenSeconds)
        phase = .listening

        Task {
            do {
                let clip = try await capture.capture(seconds: listenSeconds)
                guard phase == .listening else { return }
                phase = .identifying
                let found = try await MusicIdentifier.identify(clip: clip)
                if let found {
                    match = found
                    phase = .matched
                } else {
                    message = "Shazam couldn’t recognise that clip. Try again with the music closer and the room quieter."
                    phase = .failed
                }
            } catch is CancellationError {
                phase = .idle
            } catch {
                message = error.localizedDescription
                phase = .failed
            }
        }
    }

    private func play(_ match: MusicIdentifier.Match) {
        guard !isResolving else { return }
        isResolving = true
        message = nil

        Task {
            defer { isResolving = false }
            do {
                let results = try await CatalogClient.shared.search(match.searchQuery)
                guard let best = Self.bestTrack(in: results.tracks, for: match) else {
                    message = "Shazam found “\(match.title)”, but neither catalog has it right now."
                    return
                }
                player.play(best.track, queue: results.tracks.map(\.track))
                showNowPlaying = true
            } catch {
                message = "The catalog is unavailable right now. Try again in a moment."
            }
        }
    }

    private func save(_ match: MusicIdentifier.Match) {
        guard !isResolving, !saved else { return }
        isResolving = true
        message = nil

        Task {
            defer { isResolving = false }
            do {
                let results = try await CatalogClient.shared.search(match.searchQuery)
                guard let best = Self.bestTrack(in: results.tracks, for: match) else {
                    message = "Shazam found “\(match.title)”, but neither catalog has it right now."
                    return
                }
                _ = library.addProviderTrack(best.providerTrack)
                saved = true
            } catch {
                message = "The catalog is unavailable right now. Try saving again in a moment."
            }
        }
    }

    // MARK: - Matching

    private static func bestTrack(
        in tracks: [CatalogTrack],
        for match: MusicIdentifier.Match
    ) -> CatalogTrack? {
        let targetTitle = normalized(match.title)
        let targetArtist = normalized(match.artist)
        guard !targetTitle.isEmpty else { return tracks.first }

        var best: (track: CatalogTrack, score: Int)?
        for track in tracks {
            let title = normalized(track.title)
            var score = 0
            if title == targetTitle {
                score += 6
            } else if title.contains(targetTitle) || targetTitle.contains(title) {
                score += 3
            } else {
                continue
            }

            if !targetArtist.isEmpty {
                let artist = normalized(track.artist)
                if artist == targetArtist {
                    score += 4
                } else if artist.contains(targetArtist) || targetArtist.contains(artist) {
                    score += 2
                }
            }

            if best == nil || score > best!.score {
                best = (track, score)
            }
        }
        return best?.track ?? tracks.first
    }

    private static func normalized(_ value: String) -> String {
        value
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .replacingOccurrences(
                of: #"[^a-z0-9]+"#,
                with: " ",
                options: .regularExpression
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
