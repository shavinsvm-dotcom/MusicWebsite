import Foundation

/// Songs that stream from SoundCloud or YouTube are copied into Tigris the
/// first time they play, and popular catalog songs are copied ahead of time.
/// Once a recording is stored, playback reads it from Tigris instead of
/// resolving a fresh provider stream.
actor TigrisCache {
    static let shared = TigrisCache()

    private static let indexKey = "motif.tigris.songCache"

    private var index: [String: String]
    private var inFlight: Set<String> = []

    init() {
        index = (UserDefaults.standard.dictionary(forKey: Self.indexKey) as? [String: String]) ?? [:]
    }

    /// Forgets every cached provider recording. The stored copies belong to
    /// the backend cache; playbacks simply resolve and store them again.
    func reset() {
        index.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.indexKey)
    }

    /// The stored copy of this recording, when one exists.
    func storedURL(for track: Track) -> URL? {
        guard let id = Self.identifier(for: track),
              let value = index[id] else { return nil }
        return URL(string: value)
    }

    /// Copies a provider recording into Tigris. Never throws: a failed copy
    /// only means the next play resolves the provider stream again.
    func store(_ track: Track, stream: ProviderStream? = nil) async {
        guard let id = Self.identifier(for: track),
              index[id] == nil,
              !inFlight.contains(id) else { return }
        inFlight.insert(id)
        defer { inFlight.remove(id) }

        do {
            let resolved: ProviderStream
            if let stream {
                resolved = stream
            } else {
                resolved = try await ProviderResolver.shared.stream(for: track)
            }

            // HLS packages are a folder of segments, not a file to upload.
            guard !resolved.isHLS else { return }

            let fileURL: URL
            if let length = resolved.contentLength, length > 0 {
                fileURL = try await LibraryStore.downloadProviderFile(
                    from: resolved.url,
                    contentLength: length
                )
            } else {
                fileURL = try await LibraryStore.downloadProviderFile(from: resolved.url)
            }
            defer { try? FileManager.default.removeItem(at: fileURL) }

            // Songs that end in minutes of dead air are trimmed once here, so
            // every later play comes from a copy that ends with the music.
            _ = await SilenceTrimmer.trimTrailingSilence(at: fileURL)

            let key = "cache/\(Self.key(for: id)).\(Self.fileExtension(for: resolved))"
            let remote = try await TigrisAPI.uploadAudio(
                fileURL: fileURL,
                key: key,
                contentType: resolved.mimeType.isEmpty ? "audio/mpeg" : resolved.mimeType
            )

            index[id] = remote.absoluteString
            UserDefaults.standard.set(index, forKey: Self.indexKey)
        } catch {
            return
        }
    }

    /// Popular songs, copied in the background so their first play already
    /// comes from storage. Wi-Fi only, like every other download.
    func prefetch(_ tracks: [CatalogTrack]) async {
        for item in tracks.prefix(8) {
            guard !Task.isCancelled else { return }
            await store(item.track)
        }
    }

    private static func identifier(for track: Track) -> String? {
        if let providerID = track.providerTrackID, !providerID.isEmpty {
            return providerID
        }
        return track.isProvider ? track.remoteID : nil
    }

    private static func key(for id: String) -> String {
        id.replacingOccurrences(
            of: "[^A-Za-z0-9]+",
            with: "-",
            options: .regularExpression
        )
    }

    private static func fileExtension(for stream: ProviderStream) -> String {
        if stream.codec == "mp3" || stream.mimeType.contains("mpeg") { return "mp3" }
        return "m4a"
    }
}
