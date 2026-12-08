import AVFoundation
import Combine
import Foundation

/// One pinned provider download. Provider tracks are downloaded before they
/// are playable, so the cache is also the offline source of truth for them.
struct CachedAudio: Codable, Identifiable {
    let key: String
    let trackID: UUID
    let source: Track.Source
    let providerID: String
    /// Relative to the cache root for progressive files. HLS packages are
    /// owned by AVFoundation, so they store a path relative to the app home.
    let relativePath: String
    let byteSize: Int64
    var lastPlayedAt: Date
    let createdAt: Date
    var isPinned: Bool
    let codec: String
    let isHLS: Bool
    let duration: Double

    var id: String { key }
}

/// Pinned provider audio. Phase 1 keeps every entry pinned; the `isPinned`
/// field is already here so the later LRU cache can share this index.
@MainActor
final class MediaCache: ObservableObject {
    static let shared = MediaCache()

    @Published private(set) var entries: [String: CachedAudio] = [:]

    private let fileManager: FileManager
    private let rootURL: URL
    private let indexURL: URL

    init(fileManager: FileManager = .default, rootURL: URL? = nil) {
        self.fileManager = fileManager
        let documents = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.rootURL = rootURL ?? documents
            .appendingPathComponent("Offline", isDirectory: true)
            .appendingPathComponent("Providers", isDirectory: true)
        self.indexURL = self.rootURL.appendingPathComponent("index.json")
        try? fileManager.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        loadIndex()
    }

    nonisolated static func cacheKey(for track: Track) -> String {
        if let providerID = track.providerTrackID, !providerID.isEmpty {
            return providerID
        }
        return "\(track.source.rawValue):\(track.remoteID ?? track.id.uuidString)"
    }

    func key(for track: Track) -> String {
        Self.cacheKey(for: track)
    }

    /// Provider files that exist on disk right now, keyed by cache key. The
    /// library reads this on the main actor and then validates saved rows
    /// against it off the main actor.
    func localURLSnapshot() -> [String: URL] {
        var result: [String: URL] = [:]
        result.reserveCapacity(entries.count)
        for entry in entries.values {
            let url = localURL(for: entry)
            if fileManager.fileExists(atPath: url.path) {
                result[entry.key] = url
            }
        }
        return result
    }



    func isDownloaded(_ track: Track) -> Bool {
        guard let entry = entries[key(for: track)] else { return false }
        return fileManager.fileExists(atPath: localURL(for: entry).path)
    }

    func localURL(for track: Track) -> URL? {
        guard let entry = entries[key(for: track)] else { return nil }
        let url = localURL(for: entry)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func cachedByteSize(for track: Track) -> Int64? {
        entries[key(for: track)]?.byteSize
    }

    func cachedCodec(for track: Track) -> String? {
        entries[key(for: track)]?.codec
    }

    func cachedIsHLS(for track: Track) -> Bool {
        entries[key(for: track)]?.isHLS ?? false
    }

    /// HLS packages live outside `Documents/Offline`, so storage accounting
    /// and the Remove All button need these bytes separately.
    var externalByteSize: Int64 {
        entries.values
            .filter(\.isHLS)
            .reduce(0) { $0 + $1.byteSize }
    }

    func touch(_ track: Track) {
        let key = key(for: track)
        guard var entry = entries[key] else { return }
        entry.lastPlayedAt = Date()
        entries[key] = entry
        saveIndex()
    }

    /// Progressive files are moved into the cache. HLS packages are left at
    /// the location AVFoundation chose; Apple explicitly asks callers not to
    /// move an `AVAssetDownloadTask` result.
    func store(track: Track, fileURL: URL, codec: String, isHLS: Bool) throws {
        let key = key(for: track)

        if isHLS {
            let entry = CachedAudio(
                key: key,
                trackID: track.id,
                source: track.source,
                providerID: track.providerTrackID ?? key,
                relativePath: Self.relativePath(for: fileURL),
                byteSize: Self.bytes(at: fileURL),
                lastPlayedAt: Date(),
                createdAt: Date(),
                isPinned: true,
                codec: codec,
                isHLS: true,
                duration: track.duration
            )
            entries[key] = entry
            saveIndex()

            // Pinned downloads must not be the first thing iOS purges when
            // the device runs low on space.
            let policy = AVMutableAssetDownloadStorageManagementPolicy()
            policy.priority = .important
            AVAssetDownloadStorageManager.shared()
                .setStorageManagementPolicy(policy, for: fileURL)
            return
        }

        let folder = rootURL.appendingPathComponent(Self.safeName(key), isDirectory: true)
        if fileManager.fileExists(atPath: folder.path) {
            try? fileManager.removeItem(at: folder)
        }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        let ext = codec == "mp3" ? "mp3" : "m4a"
        let destination = folder.appendingPathComponent("audio.\(ext)")
        try fileManager.moveItem(at: fileURL, to: destination)

        let relative = "\(Self.safeName(key))/audio.\(ext)"
        let entry = CachedAudio(
            key: key,
            trackID: track.id,
            source: track.source,
            providerID: track.providerTrackID ?? key,
            relativePath: relative,
            byteSize: Self.bytes(at: destination),
            lastPlayedAt: Date(),
            createdAt: Date(),
            isPinned: true,
            codec: codec,
            isHLS: false,
            duration: track.duration
        )
        entries[key] = entry
        saveIndex()
    }

    func remove(_ track: Track) {
        let key = key(for: track)
        guard let entry = entries[key] else { return }
        try? fileManager.removeItem(at: localURL(for: entry))
        entries.removeValue(forKey: key)
        saveIndex()
    }

    func removeAll() {
        for entry in entries.values {
            try? fileManager.removeItem(at: localURL(for: entry))
        }
        entries.removeAll()
        saveIndex()
    }

    private func localURL(for entry: CachedAudio) -> URL {
        if entry.isHLS {
            if entry.relativePath.hasPrefix("/") {
                return URL(fileURLWithPath: entry.relativePath)
            }
            return URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent(entry.relativePath)
        }
        return rootURL.appendingPathComponent(entry.relativePath)
    }

    private func loadIndex() {
        guard
            let data = try? Data(contentsOf: indexURL),
            let decoded = try? JSONDecoder().decode([CachedAudio].self, from: data)
        else { return }

        var valid: [String: CachedAudio] = [:]
        for entry in decoded {
            if fileManager.fileExists(atPath: localURL(for: entry).path) {
                valid[entry.key] = entry
            }
        }
        entries = valid
        if valid.count != decoded.count { saveIndex() }
    }

    private func saveIndex() {
        let list = entries.values.sorted { $0.createdAt > $1.createdAt }
        guard let data = try? JSONEncoder().encode(list) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private static func safeName(_ key: String) -> String {
        key
            .replacingOccurrences(of: ":", with: "_")
            .replacingOccurrences(of: "/", with: "_")
    }

    /// HLS locations live under the app container. Store a path that survives
    /// the container UUID changing between installs.
    private static func relativePath(for url: URL) -> String {
        let home = NSHomeDirectory()
        guard url.path.hasPrefix(home) else { return url.path }
        return String(url.path.dropFirst(home.count))
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private nonisolated static func bytes(at url: URL) -> Int64 {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return 0
        }
        if !isDirectory.boolValue {
            return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }

        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.fileSize ?? 0)
        }
        return total
    }
}
