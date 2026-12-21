import Foundation

/// Presentation only. Keep full titles for song identity, search, and lyric matching.
enum SongTitle {
    static func display(_ raw: String) -> String {
        guard let last = raw.last, last == ")" || last == "）" || last.isWhitespace else { return raw }
        var title = raw[...]
        while title.last?.isWhitespace == true { title.removeLast() }
        while title.last == ")" || title.last == "）" {
            // Peel one balanced suffix at a time, including nested edition names.
            var base = title
            var depth = 0
            repeat {
                guard let c = base.popLast() else { return String(title) }
                switch c {
                case ")", "）": depth += 1
                case "(", "（": depth -= 1
                default: break
                }
            } while depth > 0
            while base.last?.isWhitespace == true { base.removeLast() }
            if base.hasSuffix(" -") || base.hasSuffix(" /") || base.last.map({ "–—|｜".contains($0) }) == true {
                base.removeLast()
                while base.last?.isWhitespace == true { base.removeLast() }
            }
            guard !base.isEmpty else { break } // e.g. "(What's the Story?)"
            title = base
        }
        return String(title)
    }
}

enum HomeFeed {
    /// Full input strings are the keys, so metadata edits cannot reuse stale
    /// identities. These thread-safe caches only retain small derived strings.
    private static let normalizedCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 1024
        cache.totalCostLimit = 256 * 1024
        return cache
    }()
    private static let editionBrackets = try? NSRegularExpression(pattern: "[（(\\[【][^）)\\]】]*[）)\\]】]")

    /// MusicKit can expose the same release through library and catalog records with different IDs and no UPC.
    /// This stable metadata key lets the home feed keep one CD without merging different artists' releases.
    static func albumIdentityKey(title: String, artist: String, releaseDate: Date?) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let date = releaseDate.map {
            let parts = calendar.dateComponents([.year, .month, .day], from: $0)
            return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        } ?? "unknown"
        return "album-meta-\(normalized(title))|\(normalized(artist))|\(date)"
    }

    /// Library records usually omit UPC and often the release date, while the catalog copy has both.
    /// Title + artist is the fallback alias that still keeps one CD for the same release.
    static func albumTitleArtistKey(title: String, artist: String) -> String {
        "album-title-artist-\(normalized(title))|\(normalized(artist))"
    }

    static func isLiveRecording(_ title: String) -> Bool {
        let value = normalized(title)
        return value.contains("live") || value.contains("演唱会") || value.contains("现场")
    }

    /// Multi-track editions of one album share a cover in practice (`Nine Track Mind`,
    /// `… (Special Edition)`, `… 豪华版`). They collapse to the first edition; one-track
    /// remix releases are handled separately once a related single family is present.
    static func albumEditionFamilyKey(title: String, artist: String, trackCount: Int) -> String? {
        guard trackCount > 1, !isLiveRecording(title) else { return nil }
        var base = normalized(title)
        if let regex = editionBrackets {
            base = regex.stringByReplacingMatches(in: base,
                                                  range: NSRange(base.startIndex..., in: base),
                                                  withTemplate: "")
        }
        base = trimmingEditionSeparators(base)
        let suffixes = [
            "anniversaryedition", "collectorsedition", "completeedition", "deluxeedition",
            "expandededition", "expandedversion", "specialedition", "ultimateedition",
            "deluxeversion", "specialversion", "remasteredversion", "remastered",
            "anniversaryversion", "expanded", "remaster", "deluxe", "-single", "-ep",
            "豪华版本", "豪華版本", "特别版本", "特別版本", "扩展版本", "擴展版本",
            "重新灌录版", "重新灌錄版", "豪华版", "豪華版", "特别版", "特別版",
            "扩展版", "擴展版", "扩充版", "擴充版", "加长版", "加長版",
            "重制版", "重製版", "纪念版", "紀念版", "周年版", "週年版",
            "收藏版", "珍藏版", "典藏版", "完整版", "完全版", "终极版", "終極版"
        ]
        while let suffix = suffixes.first(where: { base.hasSuffix($0) && base.count > $0.count }) {
            base.removeLast(suffix.count)
            base = trimmingEditionSeparators(base)
        }
        guard !base.isEmpty else { return nil }
        return "album-family-\(base)|\(normalized(artist))"
    }

    /// A catalog can expose one song as multiple one-track remix releases.
    /// Keep that family separate from albums and live recordings, then collapse
    /// it only when at least one alternate version is present.
    static func singleReleaseFamilyKey(title: String, artist: String, trackCount: Int) -> String? {
        guard trackCount == 1, !isLiveRecording(title) else { return nil }
        var base = normalized(title)
        while base.hasSuffix("-single") {
            base.removeLast("-single".count)
            base = trimmingEditionSeparators(base)
        }
        if let regex = editionBrackets {
            base = regex.stringByReplacingMatches(in: base,
                                                  range: NSRange(base.startIndex..., in: base),
                                                  withTemplate: "")
        }
        base = trimmingEditionSeparators(base)
        guard !base.isEmpty else { return nil }
        return "single-family-\(base)|\(normalized(artist))"
    }

    static func isAlternateSingleRelease(_ title: String) -> Bool {
        let value = normalized(title)
        let markers = [
            "remix", "rework", "acoustic", "instrumental", "extendedmix",
            "clubmix", "radioedit", "slowed", "spedup", "nightcore", "dubmix"
        ]
        return markers.contains { value.contains($0) }
    }

    struct SingleVersion {
        let title: String
        let artist: String
        let trackCount: Int
        var isSingle: Bool? = nil
        var artistID: String? = nil
    }

    private struct SingleKey: Hashable {
        let title: String
        let leadArtist: String
    }

    private static let singleSuffix = try? NSRegularExpression(
        pattern: #"\s*[-–—]\s*(?:single|单曲|單曲|シングル|싱글|sencillo)$"#, options: .caseInsensitive)
    private static let versionSuffix = try? NSRegularExpression(
        pattern: #"\s*(?:\([^()]+\)|\[[^\[\]]+\]|【[^【】]+】|\s[-–—]\s+[^()【】\[\]–—-]+)$"#)
    private static let liveEdition = try? NSRegularExpression(
        pattern: #"[(\[【][^)\]】]*\blive\b|\blive\s+(?:at|from|in)\b|[-–—]\s*live\b|演唱会|演唱會|现场|現場"#,
        options: .caseInsensitive)
    private static let creditSeparator = try? NSRegularExpression(
        pattern: #"\s+(?:&|x|feat(?:uring)?\.?|ft\.?)\s+|\s*(?:,\s+|[，、;；])"#, options: .caseInsensitive)

    static func singleVersionLabel(_ title: String) -> String? {
        singleParts(title, requiresSuffix: false)?.label
    }

    /// Remove only edition and guest labels. Keep subtitles and part numbers in the song name.
    private static func singleParts(_ title: String, requiresSuffix: Bool) -> (title: String, label: String?)? {
        var base = title.folding(options: .widthInsensitive, locale: nil)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let suffix = singleSuffix?.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
           let range = Range(suffix.range, in: base) {
            base.removeSubrange(range)
        } else if requiresSuffix { return nil }
        if liveEdition?.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)) != nil { return nil }

        var version: String?
        while let suffix = versionSuffix?.firstMatch(in: base, range: NSRange(base.startIndex..., in: base)),
              let range = Range(suffix.range, in: base) {
            let label = String(base[range]).trimmingCharacters(in: CharacterSet(charactersIn: " ()[]【】–—-"))
            let lower = label.lowercased()
            let guest = ["feat.", "feat ", "ft.", "ft ", "featuring "].contains { lower.hasPrefix($0) }
            if !guest {
                guard isAlternateSingleRelease(label) ||
                    ["混音版", "加长版", "加長版", "伴奏版", "不插电版", "不插電版"].contains(label) else { break }
                version = version.map { "\(label) \($0)" } ?? label
            }
            base.removeSubrange(range)
        }
        guard !base.isEmpty else { return nil }
        return (base.lowercased(), version)
    }

    private static func singleKey(_ record: SingleVersion) -> (SingleKey, Bool)? {
        guard record.trackCount == 1, record.isSingle != false,
              let parts = singleParts(record.title, requiresSuffix: record.isSingle != true) else { return nil }
        var artist = record.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if let split = creditSeparator?.firstMatch(in: artist, range: NSRange(artist.startIndex..., in: artist)),
           let range = Range(split.range, in: artist) {
            artist.removeSubrange(range.lowerBound...)
        }
        guard !artist.isEmpty else { return nil }
        return (SingleKey(title: parts.title, leadArtist: artist.lowercased()), parts.label != nil)
    }

    /// Presentation only. Keep the original and every playable release index, in source order
    /// within each tier. Avoid guessing when different artists or originals share a title.
    static func singleVersionGroups(_ records: [SingleVersion]) -> [[Int]] {
        struct Group {
            var originals: [Int] = []
            var alternates: [Int] = []
        }
        var positions = [SingleKey: Int]()
        var groups = [Group]()
        for (index, record) in records.enumerated() {
            guard let (key, alternate) = singleKey(record) else { continue }
            let position = positions[key, default: groups.count]
            if position == groups.count {
                positions[key] = position
                groups.append(Group())
            }
            if alternate { groups[position].alternates.append(index) }
            else { groups[position].originals.append(index) }
        }
        return groups.compactMap { group in
            guard group.originals.count <= 1, !group.alternates.isEmpty else { return nil }
            let indices = group.originals + group.alternates
            guard indices.count > 1, Set(indices.compactMap { records[$0].artistID }).count <= 1 else { return nil }
            return indices
        }
    }

    /// Preserve the input order while keeping one representative for any
    /// one-track family that includes an alternate version.
    static func collapseRelatedSingles<Item>(
        _ items: [Item],
        familyKey: (Item) -> String?,
        isAlternate: (Item) -> Bool,
        preference: (Item) -> Int
    ) -> [Item] {
        var families = [Int: String]()
        var evaluated = Set<Int>()
        func family(at index: Int) -> String? {
            if evaluated.insert(index).inserted {
                families[index] = familyKey(items[index])
            }
            return families[index]
        }
        var alternateFamilies = Set<String>()
        for (index, item) in items.enumerated() where isAlternate(item) {
            if let key = family(at: index) { alternateFamilies.insert(key) }
        }
        guard !alternateFamilies.isEmpty else { return items }

        var winnerIndex: [String: Int] = [:]
        for (index, item) in items.enumerated() {
            guard let family = family(at: index), alternateFamilies.contains(family) else { continue }
            if let current = winnerIndex[family] {
                if preference(item) < preference(items[current]) { winnerIndex[family] = index }
            } else {
                winnerIndex[family] = index
            }
        }
        let winnerIndices = Set(winnerIndex.values)
        return items.enumerated().compactMap { index, item in
            guard let family = family(at: index), alternateFamilies.contains(family) else { return item }
            return winnerIndices.contains(index) ? item : nil
        }
    }

    private static func trimmingEditionSeparators(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet(charactersIn: "-–—_:·"))
    }

    private static func normalized(_ value: String) -> String {
        if let cached = normalizedCache.object(forKey: value as NSString) { return cached as String }
        let result = value
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
            // Same release can be titled with or without the space before a bracket.
            .filter { !$0.isWhitespace }
        normalizedCache.setObject(result as NSString, forKey: value as NSString,
                                  cost: (value.utf16.count + result.utf16.count) * 2)
        return result
    }

    /// 保留来源顺序。重复项的新别名也记下来，避免后续缺少 UPC 的同专辑再次出现。
    static func merged<Item>(groups: [[Item]], identityKeys: (Item) -> [String],
                             preferredItems: [Item] = []) -> [Item] {
        var preferredByKey: [String: (item: Item, keys: [String])] = [:]
        for item in preferredItems {
            let keys = identityKeys(item)
            for key in keys where preferredByKey[key] == nil {
                preferredByKey[key] = (item, keys)
            }
        }
        var seen = Set<String>()
        var result: [Item] = []
        for group in groups {
            for item in group {
                let sourceKeys = identityKeys(item)
                // The common single-ID case needs only one set lookup. Multi-key
                // substitutions must still register all aliases, even on duplicates.
                if sourceKeys.count == 1, let key = sourceKeys.first,
                   (preferredByKey[key]?.keys.count ?? 1) == 1 {
                    if seen.insert(key).inserted { result.append(preferredByKey[key]?.item ?? item) }
                    continue
                }
                let preferred = sourceKeys.lazy.compactMap { preferredByKey[$0] }.first
                let resolved = preferred?.item ?? item
                let keys = preferred.map { sourceKeys + $0.keys } ?? sourceKeys
                let duplicate = keys.contains { seen.contains($0) }
                seen.formUnion(keys)
                if !duplicate { result.append(resolved) }
            }
        }
        return result
    }
}

/// 分页位置按接口实际返回数量推进，不能使用去重后的显示数量。
struct MusicPageCursor {
    let pageSize: Int
    private(set) var offset = 0
    private(set) var hasMore = false

    mutating func consume(_ count: Int) {
        offset += count
        hasMore = count == pageSize && count > 0
    }
}

struct Track: Identifiable {
    let id = UUID()
    let side: String
    let bpm: Int
    let title: String
    var isPlaying: Bool = false
}

enum AlbumData {
    static let coverCount = 28
    /// 原片中被点击的是第 4 行第 1 张（1-based 索引 13）
    static let featuredIndex = 13

    static let title = "Mind Games"
    static let artist = "Deluka"
    static let catalog = "SK11X027"
    static let release = "SK_Eleven"

    static let tracks: [Track] = [
        Track(side: "A", bpm: 140, title: "Deluka - Mind Games", isPlaying: true),
        Track(side: "",  bpm: 140, title: "Deluka - Braunschweig"),
        Track(side: "B", bpm: 140, title: "Deluka - Everybody Talkin"),
        Track(side: "",  bpm: 139, title: "Deluka - Bunker")
    ]
}
