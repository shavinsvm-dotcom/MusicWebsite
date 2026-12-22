import Foundation

struct SharedNowPlaying: Codable, Equatable {
    struct NextItem: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var artist: String

        init(id: String, title: String, artist: String) {
            self.id = id
            self.title = title
            self.artist = artist
        }
    }

    var title: String
    var artist: String
    var album: String
    var artworkURL: String?
    var isPlaying: Bool
    var elapsed: Double
    var duration: Double
    var updatedAt: Date
    var trackID: String?
    var artworkFileName: String?
    var next: [NextItem]?

    init(
        title: String,
        artist: String,
        album: String,
        artworkURL: String?,
        isPlaying: Bool,
        elapsed: Double,
        duration: Double,
        updatedAt: Date,
        trackID: String? = nil,
        artworkFileName: String? = nil,
        next: [NextItem]? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.isPlaying = isPlaying
        self.elapsed = elapsed
        self.duration = duration
        self.updatedAt = updatedAt
        self.trackID = trackID
        self.artworkFileName = artworkFileName
        self.next = next
    }

    /// The instant the track ends, used to seed a final timeline entry so a
    /// widget cannot keep claiming "Playing" forever if the app is killed.
    var endDate: Date? {
        guard duration.isFinite, duration > 0 else { return nil }
        let remaining = max(0, duration - max(0, elapsed))
        return updatedAt.addingTimeInterval(remaining)
    }

    /// True once the anchored elapsed time has run past the track length.
    /// A widget can read a snapshot days after the app last wrote it.
    func hasEnded(at date: Date) -> Bool {
        guard let end = endDate else { return false }
        return end <= date
    }

    /// A date range the system can animate without reloading the widget.
    var timerWindow: ClosedRange<Date>? {
        guard isPlaying,
              duration.isFinite,
              duration > 0,
              elapsed.isFinite,
              elapsed >= 0,
              elapsed < duration
        else { return nil }

        let start = updatedAt.addingTimeInterval(-elapsed)
        let end = start.addingTimeInterval(duration)
        guard end > updatedAt else { return nil }
        return start...end
    }

    func ended(at date: Date) -> SharedNowPlaying {
        var copy = self
        copy.isPlaying = false
        copy.elapsed = max(0, duration)
        copy.updatedAt = date
        return copy
    }

    /// The shared container named by both targets' entitlements files. It is
    /// fixed on purpose: sideload signing tools rewrite bundle ids, and a
    /// group that followed the id would stop matching the provisioning
    /// profile after that rewrite. Keep this in step with
    /// MOTIF/MOTIF.entitlements and MOTIFWidgets/MOTIFWidgets.entitlements;
    /// the build checks all three agree.
    static let appGroup = "group.com.example.motif"

    /// The group this signed copy can really open. A signer may rename the
    /// group: AltStore and SideStore register it for a free Apple ID as
    /// `<declared>.<team id>` and list it under ALTAppGroups. Other signers
    /// may record it only in the embedded provisioning profile. The app and
    /// the widget run the same rule, so both pick the same container.
    static let activeAppGroup: String = resolveActiveAppGroup()

    /// False when the signed app cannot reach its shared container, which is
    /// the usual reason a sideloaded widget has nothing to draw.
    static var hasAppGroup: Bool {
        containerURL(for: activeAppGroup) != nil
    }

    private static let storageKey = "motif.nowPlaying"

    private static func containerURL(for group: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }

    /// The first candidate the system says this copy is entitled to. Falls
    /// back to the declared group when none works, so the status screen can
    /// still show what the build asks for.
    private static func resolveActiveAppGroup() -> String {
        let candidates = appGroupCandidates()
        if let entitled = candidates.first(where: { containerURL(for: $0) != nil }) {
            return entitled
        }
        return appGroup
    }

    private static func appGroupCandidates() -> [String] {
        let declared = normalizedGroup(appGroup)
        let bundles = selfBundles()
        var altStore: [String] = []
        for bundle in bundles {
            altStore.append(contentsOf: altStoreGroups(in: bundle))
        }
        var profile: [String] = []
        for bundle in bundles {
            profile.append(contentsOf: profileGroups(in: bundle))
        }

        var ordered: [String] = []
        var seen = Set<String>()
        func add(_ raw: String?) {
            guard let id = normalizedGroup(raw), seen.insert(id).inserted else { return }
            ordered.append(id)
        }
        add(declared)
        // A resigned group extends the declared id with the team id, so try
        // those before any other entry the signer wrote.
        if let declared {
            for raw in altStore where normalizedGroup(raw)?.hasPrefix(declared + ".") == true {
                add(raw)
            }
        }
        for raw in altStore { add(raw) }
        if let declared {
            for raw in profile where normalizedGroup(raw)?.hasPrefix(declared + ".") == true {
                add(raw)
            }
        }
        for raw in profile { add(raw) }
        return ordered
    }

    /// The widget extension sits in the app's PlugIns folder. SideStore
    /// writes ALTAppGroups into the app that contains it, so the extension
    /// checks its own bundle and then the app bundle.
    private static func selfBundles() -> [Bundle] {
        var bundles: [Bundle] = [Bundle.main]
        let mainURL = Bundle.main.bundleURL
        if mainURL.pathExtension == "appex" {
            let appURL = mainURL.deletingLastPathComponent().deletingLastPathComponent()
            if let app = Bundle(url: appURL), app.bundleURL != mainURL {
                bundles.append(app)
            }
        }
        return bundles
    }

    private static func altStoreGroups(in bundle: Bundle) -> [String] {
        guard let value = bundle.object(forInfoDictionaryKey: "ALTAppGroups") else { return [] }
        if let one = value as? String { return [one] }
        if let list = value as? [Any] { return list.compactMap { $0 as? String } }
        return []
    }

    /// Reads the App Group names from the embedded provisioning profile. The
    /// file is CMS-signed, and the plist inside it starts at `<?xml`.
    private static func profileGroups(in bundle: Bundle) -> [String] {
        let url = bundle.bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), options: .backwards),
              start.lowerBound < end.upperBound
        else { return [] }
        let slice = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(
            from: slice,
            options: [],
            format: nil
        ),
        let root = plist as? [String: Any],
        let entitlements = root["Entitlements"] as? [String: Any],
        let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups
    }

    private static func normalizedGroup(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              value.hasPrefix("group."),
              value.count > "group.".count,
              !value.contains("$("),
              !value.contains(" ")
        else { return nil }
        return value
    }

    static func save(_ snapshot: SharedNowPlaying) {
        guard let defaults = UserDefaults(suiteName: activeAppGroup),
              let data = try? JSONEncoder().encode(snapshot)
        else { return }
        defaults.set(data, forKey: storageKey)
    }

    static func load() -> SharedNowPlaying? {
        guard let defaults = UserDefaults(suiteName: activeAppGroup),
              let data = defaults.data(forKey: storageKey)
        else { return nil }
        return try? JSONDecoder().decode(SharedNowPlaying.self, from: data)
    }

    static func clear() {
        UserDefaults(suiteName: activeAppGroup)?.removeObject(forKey: storageKey)
    }
}
