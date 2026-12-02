import Foundation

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
        while let suffix = suffixes.first(where: { base.count > $0.count && base.hasSuffix($0) }) {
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

    /// 不把缺少日期的内容当作最近添加；相同日期保留接口顺序。
    static func latest<Item>(_ items: [Item], date: (Item) -> Date?, limit: Int) -> [Item] {
        guard limit > 0 else { return [] }
        let dated = items.enumerated().compactMap { index, item -> (Int, Item, Date)? in
            guard let value = date(item) else { return nil }
            return (index, item, value)
        }
        return dated.sorted {
            $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 > $1.2
        }.prefix(limit).map { $0.1 }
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
    static let featuredCover = "cover_13"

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
