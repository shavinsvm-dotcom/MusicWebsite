import Foundation

/// Liner's text layer, ported to Swift: how a title is cleaned before it is
/// compared, how a SoundCloud upload is split into artist and title, and how
/// two spellings of the same artist are recognised. Every catalogue match in
/// the app goes through these rules.
enum SearchText {
    // MARK: - Normalisation

    /// Lowercase letters and digits with single spaces: the form every
    /// comparison uses.
    static func normalizeWords(_ value: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in value.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                scalars.append(scalar)
            } else {
                scalars.append(" ")
            }
        }
        return String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func normalizeTrackString(_ value: String) -> String {
        let withoutExtension = replacing(
            #"\.(?:mp3|wav|flac|m4a|aac|ogg)\b"#,
            in: value,
            with: ""
        )
        return normalizeWords(withoutExtension.replacingOccurrences(of: "ё", with: "е"))
    }

    static func normalizeSearchText(_ value: String) -> String {
        var result = value.lowercased()
        result = result.replacingOccurrences(of: "ё", with: "е")
        result = result.replacingOccurrences(of: "!", with: "i")
        result = result.replacingOccurrences(of: "$", with: "s")
        let punctuation = CharacterSet(charactersIn: "()[]-–—_\u{2018}\u{2019}\"'!?.,:;/\\|#")
        var scalars = String.UnicodeScalarView()
        for scalar in result.unicodeScalars {
            scalars.append(punctuation.contains(scalar) ? " " : scalar)
        }
        return String(scalars)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func replacing(
        _ pattern: String,
        in value: String,
        with template: String = "",
        options: NSRegularExpression.Options = [.caseInsensitive]
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return value
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.stringByReplacingMatches(in: value, range: range, withTemplate: template)
    }

    // MARK: - Junk

    private static let junkPatterns: [(String, String)] = [
        (#"\.(?:mp3|wav|flac|m4a|aac|ogg)\b"#, ""),
        (#"(?:\(|\[|\{)?\s*(?:tgk|tg|t\.me|vk\.com|soundcloud\.com|soundcloud|instagram\.com|instagram|insta|inst|twitter\.com|x\.com)\s*[:/]?\s*[^)\]\}]+(?:\)|\]|\})?"#, ""),
        (#"@[\w.-]+"#, ""),
        (#"(?:\(|\[|\{)?\s*(?:prod(?:uced)?\s+by|beat\s+by|prod\b\.?|beat\b\.?)\s*[:/]?\s*[^)\]\}]+(?:\)|\]|\})?"#, ""),
        (#"(?:\(|\[|\{)\s*(?:free\s*(?:dl|download)|download(?:\s*link)?|free\s*beat|link\s+in\s+(?:bio|desc(?:ription)?)|out\s+now|stream\s+now|buy\s+now|premiere|exclusive|clip\s+officiel|official\s+video|official\s+audio|official\s+music\s+video|music\s+video|lyric\s+video|visualizer|official\s+visualizer|audio\s+visualizer|og\s+version|og\s+beat|full\s+version|hq|hd|4k)[^)\]\}]*[)\]\}]"#, ""),
        (#"\s*[(\[{]\s*(?:remaster(?:ed)?(?:\s*\d{4})?|ремастеринг(?:\s*\d{4})?|deluxe(?:\s+edition)?|anniversary(?:\s+edition)?|original\s+mix|album\s+version|single\s+version|ost|soundtrack|из\s+(?:телесериала|фильма|к\/ф)[^)\]\}]*)[^)\]\}]*[)\]\}]"#, ""),
        (#"\s*[-–—|]\s*(?:out\s+now|premiere|exclusive|free\s*dl|official\s*video|visualizer|audio|remaster(?:ed)?|ремастеринг|prod\s+by[^\s]+).*$"#, ""),
        (#"\*+[^*]+\*+"#, ""),
        (#"\(\s*\)|\[\s*\]|\{\s*\}"#, "")
    ]

    static func stripJunk(_ value: String) -> String {
        var result = value
        for (pattern, replacement) in junkPatterns {
            result = replacing(pattern, in: result, with: replacement)
        }
        return result
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    static func cleanSearchTitle(_ value: String) -> String {
        var result = replacing(
            #"[([]\s*(?:official\s+(?:music\s+)?(?:video|audio)|visualizer|lyrics?|audio|hd|4k|mood\s+video|music\s+video|best\s+part)\s*[)\]]"#,
            in: value,
            with: " "
        )
        result = replacing(
            #"[([]\s*p(?:rod)?(?:\.|uced)?\s+by\s+[^)\]]+[)\]]"#,
            in: result,
            with: " "
        )
        result = replacing(#"\[\s*p\.[^\]]+\]"#, in: result, with: " ")
        result = replacing(#"@\w+"#, in: result, with: " ")
        result = replacing(#"[([]\s*(?:explicit|e|18\+)\s*[)\]]"#, in: result, with: " ")
        return result
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanBaseTitle(_ value: String) -> String {
        var result = stripJunk(value)
        result = replacing(
            #"[([{]?\s*(?:feat\.?|ft\.?|with)\s+[^)\]\}]+\s*[)\]\}]?"#,
            in: result,
            with: ""
        )
        result = replacing(
            #"\s*[-–—]\s*(?:mono|stereo|remaster(?:ed)?(?:\s*\d{4})?|ремастеринг|live(?:\s+at[^)]+)?|acoustic|instrumental|radio\s+edit|single\s+version|original\s+mix|album\s+version)\b.*$"#,
            in: result,
            with: ""
        )
        for pattern in versionPatterns.map({ $0.1 }) {
            result = replacing(pattern, in: result, with: "")
        }
        return normalizeTrackString(result)
    }

    static func tokens(_ value: String) -> Set<String> {
        Set(cleanBaseTitle(value).split(whereSeparator: { $0.isWhitespace }).map(String.init))
    }

    static func overlap(_ left: String, _ right: String) -> Double {
        let a = tokens(left)
        let b = tokens(right)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let common = a.intersection(b).count
        return Double(common) / Double(a.union(b).count)
    }

    // MARK: - Versions

    static let versionPatterns: [(tag: String, pattern: String)] = [
        ("remix", #"\b(remix(?:ed)?|ремикс|rmx)\b"#),
        ("vip", #"\b(vip|v\.i\.p\.?)\b"#),
        ("flip", #"\b(flip|флип)\b"#),
        ("bootleg", #"\b(bootleg|бутлег)\b"#),
        ("mashup", #"\b(mash\s*up|мэшап|мешап)\b"#),
        ("edit", #"\b((?:radio|club|extended)?\s*edit|эдит)\b"#),
        ("slowed", #"\b(slowed(?:\s*(?:\+|&|and)\s*reverb)?|слоу)\b"#),
        ("reverb", #"\b(reverb|реверб)\b"#),
        ("sped_up", #"\b(sp(?:ed|eed)\s*up|sp(?:ed|eed)up|спид\s*ап|спидап)\b"#),
        ("nightcore", #"\b(nightcore|найткор)\b"#),
        ("instrumental", #"\b(instrumental|инструментал|inst\b\.?)\b"#),
        ("acoustic", #"\b(acoustic|акустика)\b"#),
        ("live", #"\b(live(?:\s+at[^)]+)?|лайв|концерт)\b"#),
        ("cover", #"\b(cover|кавер)\b"#),
        ("bass_boosted", #"\b(bass\s*boost(?:ed)?|басс\s*буст)\b"#)
    ]

    static func versionTags(_ value: String) -> Set<String> {
        var tags = Set<String>()
        for entry in versionPatterns where matches(entry.pattern, value) {
            tags.insert(entry.tag)
        }
        return tags
    }

    static func compareVersionTags(
        source: Set<String>,
        candidate: Set<String>
    ) -> (matches: Bool, penalty: Int, bonus: Int) {
        if source.isEmpty && candidate.isEmpty { return (true, 0, 5) }
        if !source.isEmpty && !candidate.isEmpty {
            let common = !source.intersection(candidate).isEmpty
            return common ? (true, 0, 15) : (false, 50, 0)
        }
        return (false, 50, 0)
    }

    // MARK: - Artist and title

    static let titleDelimiter = #"\s*[-–—:|~]\s*"#

    struct ParsedTitle {
        let artist: String?
        let title: String
    }

    static func parseArtistAndTitle(_ rawTitle: String) -> ParsedTitle {
        cleanParsedArtistAndTitle(rawTitle)
    }

    /// Splits on `-`, `–`, `—`, `:`, `|` and `~`, keeping the surrounding
    /// spaces out of each part.
    static func titleParts(_ value: String) -> [String] {
        var parts: [String] = [""]
        for character in value {
            if ["-", "–", "—", ":", "|", "~"].contains(character) {
                parts.append("")
            } else {
                parts[parts.count - 1].append(character)
            }
        }
        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    struct SoundCloudMetadata {
        let artist: String
        let title: String
        let cleanTitle: String
        let versionTags: Set<String>
        let searchQuery: String
    }

    static func cleanSoundCloudMetadata(
        rawTitle: String,
        uploaderArtist: String? = nil
    ) -> SoundCloudMetadata {
        let parsed = cleanParsedArtistAndTitle(rawTitle)
        let tags = versionTags(rawTitle)
        let cleanedTitle = stripJunk(parsed.title)
        let artist = (parsed.artist ?? uploaderArtist ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let query: String
        if !artist.isEmpty,
           !cleanedTitle.lowercased().hasPrefix(artist.lowercased()) {
            query = "\(artist) \(cleanedTitle)"
        } else {
            query = cleanedTitle
        }

        return SoundCloudMetadata(
            artist: artist,
            title: cleanedTitle,
            cleanTitle: cleanBaseTitle(cleanedTitle),
            versionTags: tags,
            searchQuery: query.replacingOccurrences(
                of: #"\s+"#,
                with: " ",
                options: .regularExpression
            )
        )
    }

    static func cleanParsedArtistAndTitle(_ rawTitle: String) -> ParsedTitle {
        let cleaned = stripJunk(rawTitle)
        let parts = titleParts(cleaned)
        if parts.count >= 3, parts[1].count >= 2, !parts[2].isEmpty {
            return ParsedTitle(
                artist: parts[1],
                title: parts.dropFirst(2).joined(separator: " - ")
            )
        }
        if parts.count == 2,
           parts[0].count >= 2,
           !parts[1].isEmpty,
           parts[0].rangeOfCharacter(from: .letters) != nil {
            return ParsedTitle(artist: parts[0], title: parts[1])
        }
        return ParsedTitle(artist: nil, title: cleaned)
    }

    private static func matches(_ pattern: String, _ value: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return false
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.firstMatch(in: value, range: range) != nil
    }

    // MARK: - Phonetics and aliases

    private static let cyrillicToLatin: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e",
        "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l", "м": "m",
        "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u",
        "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "shch",
        "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya", "є": "ye",
        "і": "i", "ї": "yi", "ґ": "g"
    ]

    static func toPhoneticLatin(_ value: String) -> String {
        var result = ""
        for character in value.lowercased() {
            result += cyrillicToLatin[character] ?? String(character)
        }
        result = result
            .replacingOccurrences(of: "kh", with: "h")
            .replacingOccurrences(of: "y", with: "i")
            .replacingOccurrences(of: "j", with: "i")
            .replacingOccurrences(of: "w", with: "v")
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "oo", with: "u")
            .replacingOccurrences(of: "ee", with: "i")
            .replacingOccurrences(of: "z", with: "s")
        result = replacing(#"e\b"#, in: result, with: "")
        return normalizeWords(result)
    }

    private static let knownArtistAliases: [Set<String>] = [
        ["в цой", "виктор цой", "цой", "кино"],
        ["горшок", "михаил горшенев", "князь", "андрей князев", "киш", "король и шут"],
        ["лсп", "lsp"],
        ["пошлая молли", "poshlaya molly"],
        ["xxxmanera", "хххманера"],
        ["og buda", "ог буда"],
        ["scally milano", "скалли милано"],
        ["uglystephan", "аглистефан"],
        ["три дня дождя", "three days of rain"],
        ["miyagi", "мияги", "эндшпиль", "endspiel", "andy panda", "энди панда", "hajime"],
        ["скриптонит", "scriptonite", "gruppa skryptonite"],
        ["pharaoh", "фараон"],
        ["boulevard depo", "бульвар депо"],
        ["saluki", "салуки"],
        ["markul", "маркул"],
        ["oxxxymiron", "оксимирон"],
        ["noize mc", "нойз мс"],
        ["валентин стрыкало", "юрий каплан", "стрыкало"],
        ["serebro", "серебро"],
        ["tatu", "t a t u", "тату"],
        ["macan", "макан"],
        ["kizaru", "кизару"],
        ["big baby tape", "биг бейби тейп", "bbtape"],
        ["егор крид", "egor kreed"],
        ["morgenshtern", "моргенштерн"],
        ["mc doni", "doni", "дони"],
        ["не будите спящих", "ne budite spyashchikh"],
        ["дискотека авария", "diskoteka avariya"]
    ]

    static func artistsMatch(_ sourceArtist: String, _ candidateArtist: String) -> Bool {
        guard !sourceArtist.isEmpty, !candidateArtist.isEmpty else { return false }
        let source = normalizeTrackString(sourceArtist)
        let candidate = normalizeTrackString(candidateArtist)
        if !source.isEmpty, source == candidate { return true }

        let sourceCompact = source.replacingOccurrences(of: " ", with: "")
        let candidateCompact = candidate.replacingOccurrences(of: " ", with: "")
        if !sourceCompact.isEmpty, sourceCompact == candidateCompact { return true }

        if knownArtistAliases.contains(where: {
            $0.contains(source) && $0.contains(candidate)
        }) {
            return true
        }
        if containsEither(sourceCompact, candidateCompact, minimum: 3) { return true }

        let sourcePhonetic = toPhoneticLatin(sourceArtist)
        let candidatePhonetic = toPhoneticLatin(candidateArtist)
        if !sourcePhonetic.isEmpty, sourcePhonetic == candidatePhonetic { return true }
        return containsEither(sourcePhonetic, candidatePhonetic, minimum: 4)
    }

    private static func containsEither(
        _ left: String,
        _ right: String,
        minimum: Int
    ) -> Bool {
        left.count >= minimum
            && right.count >= minimum
            && (left.contains(right) || right.contains(left))
    }

    // MARK: - Similarity

    static func levenshtein(_ left: String, _ right: String) -> Int {
        let a = Array(left)
        let b = Array(right)
        if a == b { return 0 }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }

        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 0..<a.count {
            current[0] = i + 1
            for j in 0..<b.count {
                let cost = a[i] == b[j] ? 0 : 1
                current[j + 1] = min(current[j] + 1, previous[j + 1] + 1, previous[j] + cost)
            }
            previous = current
        }
        return previous[b.count]
    }

    static func tokenSortRatio(_ left: String, _ right: String) -> Int {
        let a = normalizeTrackString(left)
        let b = normalizeTrackString(right)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 100 }

        let sortedA = a.split(separator: " ").sorted().joined(separator: " ")
        let sortedB = b.split(separator: " ").sorted().joined(separator: " ")
        if sortedA == sortedB { return 100 }

        let distance = levenshtein(sortedA, sortedB)
        let maxLength = max(sortedA.count, sortedB.count)
        return max(0, Int((1 - Double(distance) / Double(maxLength)) * 100))
    }

    static func tokenSetRatio(_ left: String, _ right: String) -> Int {
        let a = normalizeTrackString(left)
        let b = normalizeTrackString(right)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 100 }

        let setA = Set(a.split(separator: " ").map(String.init))
        let setB = Set(b.split(separator: " ").map(String.init))
        let intersection = setA.intersection(setB)
        guard !intersection.isEmpty else { return 0 }
        if setA == setB { return 100 }

        let minTokens = min(setA.count, setB.count)
        let maxTokens = max(setA.count, setB.count)
        var ratio = Int((2.0 * Double(intersection.count) / Double(setA.count + setB.count)) * 100)

        if intersection.count == minTokens {
            if minTokens >= 2 {
                ratio = max(ratio, Int((Double(minTokens) / Double(maxTokens)) * 35 + 55))
            } else if minTokens == 1,
                      let only = intersection.first,
                      only.count >= 5,
                      Double(minTokens) / Double(maxTokens) >= 0.5 {
                ratio = max(ratio, 72)
            }
        }
        return ratio
    }

    // MARK: - Counts

    static func parsePlayCount(_ text: String) -> Int? {
        let pattern = #"^([\d][\d,]*(?:\.\d+)?)\s*(k|m|b|thousand|million|billion)?\s+(?:plays?|views?)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        // The range must belong to the string that is searched. Building it
        // from `text` and searching the trimmed copy could hand the regex an
        // out-of-bounds range and abort the process.
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        guard let match = regex.firstMatch(in: trimmed, range: range),
              let valueRange = Range(match.range(at: 1), in: trimmed)
        else { return nil }
        let raw = trimmed[valueRange].replacingOccurrences(of: ",", with: "")
        guard let value = Double(raw) else { return nil }
        var multiplier = 1.0
        if match.numberOfRanges > 2, let unitRange = Range(match.range(at: 2), in: trimmed) {
            switch trimmed[unitRange].lowercased() {
            case "k", "thousand": multiplier = 1_000
            case "m", "million": multiplier = 1_000_000
            case "b", "billion": multiplier = 1_000_000_000
            default: multiplier = 1
            }
        }
        return Int((value * multiplier).rounded())
    }

    static func isPlayCountText(_ text: String) -> Bool {
        parsePlayCount(text) != nil
    }

    /// `5000` is easier to scan as `5K`, and `5000000` as `5M`.
    static func abbreviatedCount(_ value: Int) -> String {
        let amount = abs(value)
        let sign = value < 0 ? "-" : ""
        if amount >= 1_000_000_000 {
            return sign + compact(Double(amount) / 1_000_000_000) + "B"
        }
        if amount >= 1_000_000 {
            return sign + compact(Double(amount) / 1_000_000) + "M"
        }
        if amount >= 1_000 {
            return sign + compact(Double(amount) / 1_000) + "K"
        }
        return "\(value)"
    }

    /// Rewrites full follower/listener/subscriber counts inside an existing
    /// subtitle while leaving already-abbreviated values untouched.
    static func abbreviatingCounts(in text: String) -> String {
        let pattern = #"(\d[\d,]*)\s*(followers|monthly listeners|subscribers)"#
        guard let regex = try? NSRegularExpression(
            pattern: pattern,
            options: [.caseInsensitive]
        ) else { return text }

        let source = text as NSString
        let matches = regex.matches(
            in: text,
            range: NSRange(location: 0, length: source.length)
        )
        guard !matches.isEmpty else { return text }

        let output = NSMutableString(string: text)
        for match in matches.reversed() {
            guard match.numberOfRanges >= 3 else { continue }
            let number = source.substring(with: match.range(at: 1))
                .replacingOccurrences(of: ",", with: "")
            guard let value = Int(number) else { continue }
            let unit = source.substring(with: match.range(at: 2))
            output.replaceCharacters(
                in: match.range,
                with: "\(abbreviatedCount(value)) \(unit)"
            )
        }
        return output as String
    }

    private static func compact(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == rounded.rounded() {
            return String(Int(rounded))
        }
        return String(format: "%.1f", rounded)
    }

    static func parseMonthlyListenersCount(_ value: String?) -> Int? {
        guard let value else { return nil }
        let compact = value.replacingOccurrences(of: #"[\s\u{00A0}\u{202F}]"#, with: "", options: .regularExpression)
        let pattern = #"([\d.,]+)\s*(k|m|b|thousand|million|billion|тыс|млн|млрд|mln|bln)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(compact.startIndex..<compact.endIndex, in: compact)
        guard let match = regex.firstMatch(in: compact, range: range),
              let numberRange = Range(match.range(at: 1), in: compact)
        else { return nil }
        var raw = String(compact[numberRange])
        if raw.contains(","), raw.contains(".") {
            raw = raw.replacingOccurrences(of: ",", with: "")
        } else {
            raw = raw.replacingOccurrences(of: ",", with: ".")
        }
        guard let amount = Double(raw) else { return nil }
        var multiplier = 1.0
        if match.numberOfRanges > 2, let unitRange = Range(match.range(at: 2), in: compact) {
            switch compact[unitRange].lowercased() {
            case "k", "thousand", "тыс": multiplier = 1_000
            case "m", "million", "mln", "млн": multiplier = 1_000_000
            case "b", "billion", "bln", "млрд": multiplier = 1_000_000_000
            default: multiplier = 1
            }
        }
        return Int((amount * multiplier).rounded())
    }

    static func isVerifiedArtist(monthlyListeners: String?) -> Bool {
        guard let count = parseMonthlyListenersCount(monthlyListeners) else { return false }
        return count >= 50_000
    }

    // MARK: - Query ranking

    private static let stopWords: Set<String> = [
        "the", "a", "an", "of", "in", "on", "to", "and", "or", "feat", "ft",
        "official", "audio", "video", "music", "lyrics", "и", "в", "на", "с",
        "со", "к", "по", "о", "об", "из", "клип", "трек", "песня"
    ]

    private static let junkPhrases: [String] = [
        "reaction", "reacts", "reacting", "first time hearing",
        "first time listening", "first time reacting", "tutorial",
        "how to play", "guitar lesson", "bass lesson", "drum lesson",
        "piano tutorial", "sheet music", "synthesia", "guitar tab", "bass tab",
        "drum tab", "drum cover", "guitar cover", "bass cover", "fingerstyle",
        "choreography", "dance cover", "dance practice", "dance video",
        "unboxing", "review", "podcast", "interview", "full episode",
        "1 hour loop", "10 hours", "1 hour version", "top 10", "top 20",
        "top 50", "all songs compilation", "playlist", "full album",
        "album stream", "greatest hits", "discography", "реакция", "реакции",
        "реакцию", "реагирует", "разбор", "как играть", "ноты", "обучение",
        "гитарный кавер", "бас кавер", "барабанный кавер", "интервью",
        "подкаст", "обзор", "плейлист", "полный альбом", "дискография",
        "все песни"
    ]

    private static let modWords: [String] = [
        "nightcore", "slowed", "reverb", "sped up", "speed up", "bass boosted",
        "8d audio", "замедленная", "замедленный", "реверб"
    ]

    static func queryTokens(_ query: String) -> [String] {
        normalizeSearchText(query)
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty && !stopWords.contains($0) }
    }

    static func isJunkVideo(title: String, query: String) -> Bool {
        let normalizedTitle = normalizeSearchText(title)
        let normalizedQuery = normalizeSearchText(query)
        for phrase in junkPhrases
        where normalizedTitle.contains(phrase) && !normalizedQuery.contains(phrase) {
            return true
        }
        let userWantsMod = modWords.contains(where: { normalizedQuery.contains($0) })
        return !userWantsMod && modWords.contains(where: { normalizedTitle.contains($0) })
    }

    static func matchesQueryWell(
        query: String,
        title: String,
        artists: [String] = []
    ) -> Bool {
        let tokens = queryTokens(query)
        guard !tokens.isEmpty else { return true }
        let combined = normalizeSearchText(([title] + artists).joined(separator: " "))
        let matched = tokens.filter { combined.contains($0) }.count
        let threshold = tokens.count <= 2 ? tokens.count : Int(ceil(Double(tokens.count) * 0.75))
        return matched >= threshold
    }
}
