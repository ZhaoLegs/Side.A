import Foundation
import CryptoKit

/// t287u: lyrics latency trace. `--log-lyrics` prints ms since the last mark (lyrics toggle / album open).
/// t308u: catalog tracks come back in the storefront's default language (e.g. "Khalil Fong") while the
/// library header is localized ("方大同"). One display name per artist within an album:
/// library song's artist > header name when the catalog artist is the catalog album artist > catalog artist.
/// t319u: which track of the album on screen the lyrics panel shows — the playing one if it is on this album,
/// else the first playable one, else the first. nil only for an empty album.
enum LyricsTarget {
    static func index(count: Int, isCurrent: (Int) -> Bool, playable: (Int) -> Bool) -> Int? {
        guard count > 0 else { return nil }
        if let i = (0..<count).first(where: isCurrent) { return i }
        return (0..<count).first(where: playable) ?? 0
    }
}

enum ArtistNames {
    /// catalog song ID → display artist (main actor only; written when a catalog tracklist is merged)
    static var overrides: [String: String] = [:]

    static func display(id: String?, raw: String) -> String {
        guard let id, let name = overrides[id] else { return raw }
        return name
    }

    static func key(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
            .filter { !$0.isWhitespace }
    }

    static func localized(catalog: String, catalogAlbumArtist: String, header: String, library: String?) -> String {
        if let library, !library.isEmpty { return library }
        let album = catalogAlbumArtist.trimmingCharacters(in: .whitespaces)
        guard !header.isEmpty, !album.isEmpty, key(header) != key(album) else { return catalog }
        if key(catalog) == key(album) { return header }
        // "Khalil Fong & X" → "方大同 & X"
        if catalog.range(of: album, options: [.caseInsensitive]) != nil {
            return catalog.replacingOccurrences(of: album, with: header, options: [.caseInsensitive])
        }
        return catalog
    }
}

enum LyricsTrace {
    static let on = ProcessInfo.processInfo.arguments.contains("--log-lyrics")
    nonisolated(unsafe) static var t0 = CFAbsoluteTimeGetCurrent()
    static func mark(_ s: @autoclosure () -> String) {
        guard on else { return }
        t0 = CFAbsoluteTimeGetCurrent(); print("[t287] T+    0ms MARK " + s())
    }
    /// hit-rate harness only: true = Build 180 matching (no script alias, ±3s everywhere, NetEase for CJK titles only)
    nonisolated(unsafe) static var legacy = false
    static let hitrate = ProcessInfo.processInfo.arguments.contains("--debug-lyrics-hitrate")
    /// miss-reason lines, printed for the hit-rate harness (or with --log-lyrics)
    static func why(_ s: @autoclosure () -> String) {
        guard on || hitrate else { return }
        print("[t295]   " + s())
    }
    static func log(_ s: @autoclosure () -> String) {
        guard on else { return }
        print(String(format: "[t287] T+%5.0fms ", (CFAbsoluteTimeGetCurrent() - t0) * 1000) + s())
    }
    static func kind(_ r: LyricsResult) -> String {
        switch r { case .synced(let l): return "synced \(l.count) lines"; case .plain: return "plain"; case .none: return "none" }
    }
    static func ms(since t: CFAbsoluteTime) -> Int { Int((CFAbsoluteTimeGetCurrent() - t) * 1000) }
    /// `--debug-lyrics-cold`: wipe the on-disk lyrics cache at launch so a run measures cold fetches
    static func wipeIfCold() {
        guard ProcessInfo.processInfo.arguments.contains("--debug-lyrics-cold") else { return }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("lyrics-v3", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        print("[t287] cold: lyrics disk cache wiped")
    }
}

public struct LyricLine: Codable, Equatable, Identifiable, Sendable {
    public let id: Int
    public let time: Double
    public let text: String
    var marks: [Mark]? = nil
    struct Mark: Codable, Equatable, Sendable { let char: Int; let time: Double }

    // The next line may be outside a preview. Keep the original wipe speed in that case.
    var previewEnd: Double? = nil

    /// A single point, an empty span, or two timestamps for a whole sentence
    /// cannot tell us when individual words were sung.
    var hasWordTiming: Bool {
        guard let marks, marks.count >= 2 else { return false }
        if marks.count == 2, marks[0].char == 0, marks[1].char == text.count,
           text.contains(where: \.isWhitespace) || (text.count > 1 && LyricsRecord.hasCJK(text)) { return false }
        return zip(marks, marks.dropFirst()).contains { a, b in
            b.char > a.char && b.time > a.time
        }
    }

    fileprivate var timedHighlight: LyricHighlight? {
        guard let marks, hasWordTiming else { return nil }
        return .timed(LyricHighlight.visibleMarks(marks, text: text), count: text.count)
    }

    func sungCharacters(at time: Double) -> Double? {
        timedHighlight?.progress(at: time)
    }

    func endTime(next: Double?) -> Double {
        if let previewEnd { return previewEnd }
        if let end = marks?.last, end.char == text.count, end.time > time {
            return end.time
        }
        let duration = next.map { $0 - time } ?? 8
        // The 8 s estimate limits untimed instrumental gaps. A real final
        // syllable may run longer, including across the start of a preview.
        let estimate = time + max(0, min(8, duration))
        return max(estimate, marks?.last?.time ?? time)
    }
}

/// Display only. Estimated progress never becomes a timestamp in the cache,
/// so a better timed source can still upgrade the line during playback.
enum LyricHighlight {
    case timed([LyricLine.Mark], count: Int)
    case estimated(start: Double, end: Double, letters: [Int], count: Int)

    private static func isEnglishLine(_ text: String) -> Bool {
        LyricsRecord.hasLatin(text) && !text.contains { $0.isLetter && !$0.isASCII }
    }

    /// Providers attach spaces and punctuation to either side of a sung word.
    /// Cross those separators at the boundary, keeping the original vocal interval.
    fileprivate static func visibleMarks(_ marks: [LyricLine.Mark], text: String) -> [LyricLine.Mark] {
        guard isEnglishLine(text) else { return marks }
        let chars = Array(text)
        var result: [LyricLine.Mark] = []
        for (a, b) in zip(marks, marks.dropFirst()) {
            result.append(a)
            guard a.char >= 0, a.char < b.char, b.char <= chars.count else { continue }
            let span = chars[a.char..<b.char]
            if span.allSatisfy({ $0.isWhitespace || $0.isPunctuation }) {
                result.append(.init(char: a.char, time: b.time))
                continue
            }
            guard let first = span.firstIndex(where: { $0.isLetter || $0.isNumber }),
                  let last = span.lastIndex(where: { $0.isLetter || $0.isNumber }) else { continue }
            if first > a.char { result.append(.init(char: first, time: a.time)) }
            if last + 1 < b.char { result.append(.init(char: last + 1, time: b.time)) }
        }
        if let last = marks.last { result.append(last) }
        return result
    }

    fileprivate static func englishWordRanges(_ text: String) -> [Range<Int>] {
        guard isEnglishLine(text) else { return [] }
        let chars = Array(text)
        return chars.indices.split { i in
            let c = chars[i]
            return !c.isLetter && !c.isNumber && !"'’-".contains(c)
        }.compactMap { range in
            let chunk = chars[range]
            guard let first = chunk.firstIndex(where: { $0.isLetter || $0.isNumber }),
                  let last = chunk.lastIndex(where: { $0.isLetter || $0.isNumber }) else { return nil }
            return first..<(last + 1)
        }
    }

    /// Only used without real word times. Reserve part of the existing line
    /// for breaths so the next phrase doesn't light during a break.
    private static func breath(_ gap: ArraySlice<Character>, english: Bool) -> Double {
        if gap.contains(where: { "…—。！？!?；;".contains($0) }) || gap.starts(with: "...") { return 1 }
        if gap.contains(where: { "，,、：:".contains($0) }) { return 0.55 }
        if !english && gap.contains(where: \.isWhitespace) { return 0.4 }
        return 0
    }

    private static let weakWords: Set<String> = [
        "a", "an", "the", "and", "or", "of", "for", "to", "in", "at", "on", "with", "me"
    ]

    private static func estimatedMarks(_ chars: [Character], ranges: [Range<Int>],
                                       start: Double, end: Double, english: Bool) -> [LyricLine.Mark] {
        var elapsed = 0.0
        var guide: [LyricLine.Mark] = []
        for (i, range) in ranges.enumerated() {
            if i > 0 {
                let gap = chars[ranges[i - 1].upperBound..<range.lowerBound]
                elapsed += breath(gap, english: english)
            }
            guide.append(.init(char: range.lowerBound, time: elapsed))
            if english {
                let word = String(chars[range]).lowercased()
                let weak = i > 0 && i + 1 < ranges.count && weakWords.contains(word)
                elapsed += weak ? 0.65 : syllables(word)
            } else {
                elapsed += 1
            }
            guide.append(.init(char: range.upperBound, time: elapsed))
        }
        let beat = (end - start) / elapsed
        return guide.map { .init(char: $0.char, time: start + $0.time * beat) }
    }

    private static func syllables(_ word: String) -> Double {
        let groups = word.split { !"aeiouy".contains($0) }.count
        let silentE = word.hasSuffix("e") && !word.hasSuffix("le")
        return Double(max(1, groups - (silentE ? 1 : 0)))
    }

    init(line: LyricLine, end: Double, words: [Range<Int>]? = nil) {
        if let timed = line.timedHighlight {
            self = timed
            return
        }
        // Compute the visible glyph positions once, outside TimelineView.
        let letters = line.text.enumerated().compactMap { i, c in
            c.isLetter || c.isNumber ? i : nil
        }
        let count = line.text.count
        let start = line.marks?.first.flatMap { $0.char == 0 ? $0.time : nil } ?? line.time
        let markedEnd = line.marks?.last.flatMap { $0.char == count && $0.time > start ? $0.time : nil }
        // Respect a known sentence ending. Otherwise don't stretch a short
        // phrase through a long instrumental break or the last line's tail.
        let limit = markedEnd ?? (start + max(1, 0.6 * Double(letters.count)))
        let ranges = words ?? Self.englishWordRanges(line.text)
        if !ranges.isEmpty, min(end, limit) > start {
            // The guide is display-only. A real word-timed source can still replace it.
            let guide = Self.estimatedMarks(Array(line.text), ranges: ranges, start: start,
                                            end: min(end, limit), english: true)
            self = .timed(guide, count: count)
        } else {
            self = .estimated(start: start, end: min(end, limit), letters: letters, count: count)
        }
    }

    /// Prepare onset-based animation once per line. Keep source marks intact
    /// for seeking, previews and later upgrades. English runs include their
    /// original separators so wrapping and typography stay identical.
    static func karaoke(line: LyricLine, end: Double) -> (highlight: Self, words: [String]) {
        let words = englishWordRanges(line.text)
        let raw = Self(line: line, end: end, words: words)
        let english = !words.isEmpty
        guard english || LyricsRecord.hasCJK(line.text) else { return (raw, []) }
        let chars = Array(line.text)
        let ranges = english ? words : chars.indices.compactMap { i in
            chars[i].isLetter || chars[i].isNumber ? i..<(i + 1) : nil
        }
        guard !ranges.isEmpty else { return (raw, []) }
        var marks: [LyricLine.Mark]
        switch raw {
        case .timed(let points, _):
            marks = points
        case .estimated(let start, let finish, _, _):
            // Keep the existing continuous Chinese wipe without a phrasing cue.
            guard finish > start, zip(ranges, ranges.dropFirst()).contains(where: {
                breath(chars[$0.upperBound..<$1.lowerBound], english: false) > 0
            }) else { return (raw, []) }
            marks = estimatedMarks(chars, ranges: ranges, start: start, end: finish, english: false)
        }
        // Anchor each phrase at its first sung unit, even when the provider
        // puts a space after the timestamp. Never distribute a rest over words.
        if let first = marks.first, first.char > 0 {
            marks.insert(.init(char: 0, time: line.time), at: 0)
        }
        if let last = marks.last, last.char < chars.count {
            marks.append(.init(char: chars.count, time: max(last.time, end)))
        }
        var onsets: [Double] = []
        for (a, b) in zip(marks, marks.dropFirst()) {
            let first = onsets.count
            var last = first
            while last < ranges.count && ranges[last].lowerBound < b.char { last += 1 }
            guard first < last else { continue }
            let midWord = first > 0 && a.char < ranges[first - 1].upperBound
            if last == first + 1 && !midWord {
                onsets.append(a.time)
                continue
            }
            // Estimate only within this pair of anchors. A split syllable
            // from the previous word still occupies part of this interval.
            var phrase = Array(ranges[first..<last])
            if midWord { phrase.insert(a.char..<ranges[first - 1].upperBound, at: 0) }
            let guide = estimatedMarks(chars, ranges: phrase, start: a.time, end: b.time, english: english)
            for i in stride(from: midWord ? 2 : 0, to: guide.count, by: 2) {
                onsets.append(guide[i].time)
            }
        }
        guard onsets.count == ranges.count else { return (raw, []) }
        var chunks: [String] = []
        var display: [LyricLine.Mark] = []
        for (i, range) in ranges.enumerated() {
            let next = i + 1 < ranges.count ? onsets[i + 1] : end
            let start = onsets[i]
            let unit = english ? i : range.lowerBound
            display.append(.init(char: unit, time: start))
            display.append(.init(char: unit + 1, time: max(start, min(start + 0.12, next))))
            if english {
                let first = i == 0 ? 0 : range.lowerBound
                let last = i + 1 < ranges.count ? ranges[i + 1].lowerBound : chars.count
                chunks.append(String(chars[first..<last]))
            }
        }
        return (.timed(display, count: english ? chunks.count : chars.count), chunks)
    }

    /// First instant each displayed unit can move. Repeated indices hold through rests.
    /// Build outside the frame loop from the very same guide used for the ink.
    var liftOnsets: [Double] {
        var starts: [Double] = []
        switch self {
        case let .timed(marks, count):
            guard let first = marks.first, let last = marks.last else { return [] }
            starts.reserveCapacity(count)
            starts.append(contentsOf: repeatElement(first.time, count: min(count, max(0, first.char))))
            for (a, b) in zip(marks, marks.dropFirst()) where b.char > a.char {
                while starts.count < min(count, b.char) {
                    let fraction = Double(max(0, starts.count - a.char)) / Double(b.char - a.char)
                    starts.append(a.time + (b.time - a.time) * fraction)
                }
            }
            starts.append(contentsOf: repeatElement(last.time, count: count - starts.count))
        case let .estimated(start, end, letters, count):
            starts.reserveCapacity(count)
            let step = max(0, end - start) / Double(max(1, letters.count))
            for (beat, index) in letters.enumerated() {
                while starts.count <= index { starts.append(start + Double(beat) * step) }
            }
            starts.append(contentsOf: repeatElement(letters.isEmpty ? start : max(start, end),
                                                    count: count - starts.count))
        }
        return starts
    }

    func progress(at time: Double) -> Double {
        switch self {
        case let .timed(marks, count):
            // Validate once per line. Equal character indices hold the lyric
            // through a rest, equal timestamps jump at the next onset.
            guard let first = marks.first, time >= first.time else { return 0 }
            guard let i = marks.firstIndex(where: { time < $0.time }) else { return Double(count) }
            let a = marks[i - 1], b = marks[i]
            let fraction = (time - a.time) / (b.time - a.time)
            return Double(a.char) + fraction * Double(b.char - a.char)
        case let .estimated(start, end, letters, count):
            guard time >= start else { return 0 }
            guard time < end, !letters.isEmpty else { return Double(count) }
            let position = (time - start) / (end - start) * Double(letters.count)
            let index = min(Int(position), letters.count - 1)
            return Double(letters[index]) + (position - Double(index))
        }
    }
}

public enum LyricsResult: Codable, Equatable, Sendable {
    case synced([LyricLine])
    case plain(String)
    case none
}

public struct LyricsQuery: Sendable {
    let title: String
    let artist: String
    let album: String?
    let duration: Double?

    public init(title: String, artist: String, album: String?, duration: Double?) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = Self.durationSecond(duration) == nil ? nil : duration
    }

    private static let brackets = try! NSRegularExpression(pattern: #"\s*[\(\[（【]([^\)\]）】]*)[\)\]）】]"#)
    private static let edition = try! NSRegularExpression(pattern:
        #"(?i)\s+[-–—]\s*(?:(?:single|live|remaster(?:ed)?|deluxe|radio edit|version|acoustic|remix|ep)\b.*|.+(?:\b(?:re)?mix\b|混音版?))$"#)
    private static let feature = try! NSRegularExpression(pattern: #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+.*$"#)
    private static let bareVersion = try! NSRegularExpression(pattern:
        #"(?i)\s*(?:[-–—]\s*)?(?:现场版?|演唱会版?|live版|\blive\b(?:\s+version)?|\bremaster(?:ed)?\b(?:\s*\d{4})?|\d{4}\s+remaster(?:ed)?)\s*$"#)
    private static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)

    static func clean(_ value: String) -> String {
        var text = value
        func replace(_ pattern: NSRegularExpression, with replacement: String = "") -> String {
            pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        text = replace(brackets)
        text = replace(edition)
        text = replace(feature)
        if !LyricsTrace.legacy {
            // Keep a bare title such as "Live" when removing the suffix would erase it.
            let stripped = replace(bareVersion)
            if stripped.contains(where: { $0.isLetter || $0.isNumber }) { text = stripped }
        }
        return replace(whitespace, with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let suffix = try! NSRegularExpression(pattern: #"(?i)(?:(?:^|\s|[-–—])(?:(?:live|acoustic|unplugged|remix|radio edit|instrumental|clean|explicit|remaster(?:ed)?)(?:\s+(?:version|mix|\d{4}))?|\d{4}\s+remaster(?:ed)?)|现场版?|演唱会版?|不插电版?|混音版?|伴奏版?|重制版?|live版)\s*$"#)

    /// Search may strip annotations, but accepting a recording must not erase them.
    /// Only explicit brackets/separated or bare suffix labels count, not words inside a song title.
    static func recordingVersions(title: String, album: String?) -> Set<String> {
        var labels: [String] = []
        let album = album.map(simplified)
        for case let text? in [simplified(title), album] {
            let ns = text as NSString, fullRange = NSRange(text.startIndex..., in: text)
            labels += brackets.matches(in: text, range: fullRange).map { ns.substring(with: $0.range(at: 1)) }
            if let range = text.range(of: #"\s+[-–—]\s+"#, options: .regularExpression) { labels.append(String(text[range.upperBound...])) }
            if let match = suffix.firstMatch(in: text, range: fullRange) {
                labels.append(ns.substring(with: match.range))
            }
        }
        if let name = album {
            if name.range(of: #"(?i)^live (?:at|in|from)\s"#, options: .regularExpression) != nil { labels.append(name) }
            if name.contains("演唱会") { labels.append("演唱会") }
        }
        let patterns = [("live", #"(?i)\blive\b|live版|现场|演唱会"#),
                        ("acoustic", #"(?i)\bacoustic\b|\bunplugged\b|不插电"#),
                        ("remix", #"(?i)\b(?:re)?mix\b|混音"#),
                        ("radio-edit", #"(?i)\bradio\s+edit\b|电台剪辑"#),
                        ("instrumental", #"(?i)\binstrumental\b|伴奏|纯音乐"#),
                        ("clean", #"(?i)\bclean\b|洁净版|净化版"#),
                        ("explicit", #"(?i)\bexplicit\b"#),
                        ("remaster", #"(?i)\bremaster(?:ed)?\b|重制"#)]
        var result = Set<String>()
        for label in labels {
            for (tag, pattern) in patterns where label.range(of: pattern, options: .regularExpression) != nil {
                result.insert(tag)
                // Two remixes or performances of identical length can have different vocals.
                guard tag == "live" || tag == "remix" else { continue }
                let detail = label.replacingOccurrences(
                    of: #"(?i)\blive\b(?:\s+(?:at|in|from)\b)?|live版|现场版?|演唱会版?|\b(?:re)?mix\b|混音版?|\b(?:version|single|ep)\b"#,
                    with: "", options: .regularExpression)
                let key = albumIdentity(detail)
                if !key.isEmpty { result.insert(tag + ":" + key) }
            }
            if label.range(of: #"(?i)remaster|重制"#, options: .regularExpression) != nil,
               let year = label.range(of: #"\b(?:19|20)\d{2}\b"#, options: .regularExpression) { result.insert("remaster:" + label[year]) }
        }
        return result
    }

    static func primaryArtist(_ value: String) -> String {
        let separated = value.replacingOccurrences(
            of: #"(?i)\s*(?:&|,|，|、|;|；|\s+feat\.?\s+|\s+ft\.?\s+|\s+featuring\s+)\s*"#,
            with: "\u{1F}", options: .regularExpression)
        return clean(separated.components(separatedBy: "\u{1F}").first ?? value)
    }

    private static func convertScript(_ value: String, _ transform: String) -> String {
        if value.utf8.allSatisfy({ $0 < 128 }) { return value }
        return value.applyingTransform(StringTransform(transform), reverse: false) ?? value
    }
    static func simplified(_ value: String) -> String { convertScript(value, "Traditional-Simplified") }
    static func traditional(_ value: String) -> String { convertScript(value, "Simplified-Traditional") }
    static func canonical(_ value: String) -> String {
        String(simplified(clean(value)).folding(options: [.caseInsensitive, .diacriticInsensitive],
                                               locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber })
    }

    /// Normalized edit similarity, with a conservative threshold at the selection boundary.
    static func artistSimilarity(_ a: String, _ b: String) -> Double {
        // t295u: word order ("Yanzi Sun" / "Sun Yanzi" / "Sun, Stefanie") — compare sorted words too
        if !LyricsTrace.legacy, a == b, a.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) { return 1 }
        let ca = canonical(primaryArtist(a)), cb = canonical(primaryArtist(b))
        if !ca.isEmpty, ca == cb { return 1 }
        if LyricsTrace.legacy { return editDistanceScore(ca, cb) }
        func words(_ s: String) -> String {
            simplified(s).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }.sorted().joined()
        }
        let target = words(b)
        if !target.isEmpty, words(a) == target ||
            (a.contains(",") && words(a.components(separatedBy: ",").reversed().joined(separator: " ")) == target) {
            return 1
        }
        // t309u: one name containing the other ("Step.Jad" / "step.jad依加"), ≥5 chars
        let contains = min(ca.count, cb.count) >= 5 && (ca.contains(cb) || cb.contains(ca))
        return max(editDistanceScore(ca, cb), contains ? 0.9 : 0)
    }
    private static func editDistanceScore(_ a: String, _ b: String) -> Double {
        let lhs = Array(a), rhs = Array(b)
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        if lhs == rhs { return 1 }
        var row = Array(0...rhs.count)
        for (i, character) in lhs.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, other) in rhs.enumerated() {
                let above = row[j + 1]
                row[j + 1] = min(row[j] + 1, above + 1, diagonal + (character == other ? 0 : 1))
                diagonal = above
            }
        }
        return 1 - Double(row[rhs.count]) / Double(max(lhs.count, rhs.count))
    }

    var isChinese: Bool {
        (title + artist).unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }
    struct Variant: Equatable, Sendable { let title: String; let artist: String }
    var variants: [Variant] {
        let t = Self.clean(title), a = Self.primaryArtist(artist)
        let keepVersion = title != t && !Self.recordingVersions(title: title, album: nil).isDisjoint(with: ["live", "remix"])
        let original = keepVersion ? [Variant(title: title, artist: a)] : []
        return (original + [Variant(title: t, artist: a),
                Variant(title: Self.simplified(t), artist: Self.simplified(a)),
                Variant(title: Self.traditional(t), artist: Self.traditional(a))]
            + (LyricsTrace.legacy ? [] : Self.segments(t).prefix(1).map { Variant(title: $0, artist: a) }))
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
    /// t309u: "Hey Hey You + Angel vs Devil" → ["Hey Hey You", "Angel vs Devil"] (only when there is a separator)
    private static let separators = CharacterSet(charactersIn: "+＋/／|｜&＆")
    static func segments(_ title: String) -> [String] {
        guard title.rangeOfCharacter(from: separators) != nil else { return [] }
        let parts = clean(title).components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { canonical($0).count >= 4 }
        return parts.count >= 2 ? parts : []
    }
    var cacheKey: String { cacheKeys[0] }
    /// Cache identity keeps recording annotations; search cleanup must never be used here.
    static func albumIdentity(_ album: String?) -> String {
        String((album ?? "").folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                                    locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber })
    }
    private static func durationSecond(_ duration: Double?) -> Int? {
        guard let duration, duration.isFinite, duration > 0,
              let seconds = Int(exactly: duration.rounded()), seconds < Int.max else { return nil }
        return seconds
    }
    static func durationBuckets(_ duration: Double?) -> [String] {
        guard let seconds = durationSecond(duration) else { return ["unknown"] }
        return [seconds, seconds - 1, seconds + 1].map(String.init)
    }
    /// t287u: the exact key first, then ±1s neighbours — library and catalog copies of a track differ by
    /// fractions of a second, and matching already allows ±3s, so a neighbour's entry is the same lyrics.
    var cacheKeys: [String] {
        // Preserve recording labels even when search strips them. The album keeps alternate releases from sharing
        // a cached lyric result merely because title, artist, and duration happen to match.
        let albumKey = Self.albumIdentity(Self.simplified(album ?? ""))
        let head = [Self.simplified(title).lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
                    Self.canonical(Self.primaryArtist(artist)),
                    "album:" + (albumKey.isEmpty ? "unknown" : albumKey)].joined(separator: "\u{1F}")
        return Self.durationBuckets(duration).map { "\(head)\u{1F}\($0)" }
    }
}

/// t339u: credit / metadata lines at the top of LRC / YRC / plain lyrics (NetEase and LRCLIB):
/// 作词 / 作曲 / 编曲 / 制作人 / 混音 / 母带 / 和声 / 吉他 / 录音 / 监制 / 出品 / OP / SP … with ':' or '：',
/// "Lyrics by / Composed by / Arranger / Producer …", NetEase JSON credit lines ('{…'), and a leading
/// "Title - Artist" line. Only the top of the file is examined: the first `scanLines` lines plus any longer
/// contiguous credit block, so a real lyric containing ':' further down survives.
public enum LyricsCredits {
    static let scanLines = 8
    private static let label = try! NSRegularExpression(pattern:
        #"^(?:作词|作詞|作曲|编曲|編曲|词|詞|曲|制作人|製作人|制作|製作|混音|母带|母帶|和声|和聲|吉他|贝斯|貝斯|鼓|键盘|鍵盤|弦乐|弦樂|录音|錄音|监制|監製|出品|统筹|統籌|企划|企劃|发行|發行|原唱|配唱|人声|人聲|OP|SP|ISRC|lyrics|lyricist|composer|composed|music|arranger|arranged|arrangement|producer|produced|production|mix|mixed|mixing|master|mastered|mastering|recorded|recording|vocal|guitar|bass|drums|keyboard|strings)[^:：\n]{0,10}[:：]"#,
        options: [.caseInsensitive])
    private static let byLine = try! NSRegularExpression(pattern:
        #"^(?:lyrics|music|words|composed|arranged|produced|mixed|mastered|recorded|written)\s+by\b"#, options: [.caseInsensitive])
    private static let titleArtist = try! NSRegularExpression(pattern: #"^.{1,80}\s[-–—]\s.{1,80}$"#)

    /// collects removed lines for the live check (`--hit20`)
    public final class Log: @unchecked Sendable {
        private let lock = NSLock(); private var lines: [String] = []
        func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
        public func drain() -> [String] { lock.lock(); defer { lines = []; lock.unlock() }; return lines }
    }
    public static let log = Log()

    static func isCredit(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("{") { return true }
        let r = NSRange(t.startIndex..., in: t)
        return label.firstMatch(in: t, range: r) != nil || byLine.firstMatch(in: t, range: r) != nil
    }
    static func isTitleArtist(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespaces)
        return titleArtist.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil
    }

    /// `items` must be in time order.
    static func strip<T>(_ items: [T], text: (T) -> String, time: (T) -> Double?) -> [T] {
        var out: [T] = []
        var lastWasCredit = false
        var sawCredit = items.prefix(scanLines).contains { isCredit(text($0)) }
        if !sawCredit, let first = items.first, !isTitleArtist(text(first)) { return items }
        out.reserveCapacity(items.count)
        for (i, item) in items.enumerated() {
            guard i < scanLines || lastWasCredit else {
                out.append(contentsOf: items[i...])
                break
            }
            let s = text(item)
            if isCredit(s) { log.add(s); lastWasCredit = true; sawCredit = true; continue }
            // leading "Title - Artist": the first kept line, at ~0s or heading a credit block
            if out.isEmpty, isTitleArtist(s), (time(item).map { $0 < 1 } ?? false) || sawCredit {
                log.add(s); lastWasCredit = true; continue
            }
            lastWasCredit = false
            out.append(item)
        }
        return out
    }
    static func stripPlain(_ text: String) -> String {
        strip(text.components(separatedBy: .newlines), text: { $0 }, time: { _ in nil }).joined(separator: "\n")
    }
}

enum LyricsParser {
    /// Parenthesized backing vocals such as "(oh, yeah)" are lyric text, not headers.
    private static let yrcMark = try! NSRegularExpression(
        pattern: #"\(\s*([+-]?\d+(?:\.\d+)?|nan|inf)\s*,\s*([+-]?\d+(?:\.\d+)?|nan|inf)\s*(?:,\s*-?\d+\s*)?\)"#,
        options: .caseInsensitive)

    /// t309u: NetEase YRC → enhanced LRC. Line format (go-musicfox internal/lyric/yrc.go, parseLRCStyleYRCLine):
    /// `[lineStartMs,lineDurMs](wordStartMs,wordDurMs,0)word(…)word…`; JSON lines (`{"t":…,"c":[…]}`) are
    /// credits and are skipped. Each word becomes `<start>word<end>`, so the wipe holds through gaps between
    /// words. nil when fewer than `minSyncedLines` timed lines.
    static func yrcToLRC(_ yrc: String) -> String? {
        func stamp(_ ms: Double) -> String {
            let s = max(0, ms) / 1000
            return String(format: "%02d:%06.3f", Int(s) / 60, s - Double(Int(s) / 60 * 60))
        }
        var out: [String] = []
        for raw in yrc.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("["), let close = line.firstIndex(of: "]") else { continue }
            let head = line[line.index(after: line.startIndex)..<close].split(separator: ",")
            guard head.count >= 2, let start = Double(head[0].trimmingCharacters(in: .whitespaces)),
                  let duration = Double(head[1].trimmingCharacters(in: .whitespaces)),
                  start.isFinite, duration.isFinite, start >= 0, duration >= 0,
                  start + duration < 60_000_000 else { continue }
            let rest = String(line[line.index(after: close)...]) as NSString
            let tokens = yrcMark.matches(in: rest as String, range: NSRange(location: 0, length: rest.length))
            guard let first = tokens.first else { continue }
            var body = rest.substring(to: first.range.location)
            var words = body
            var validMarks = true
            var last = start
            for (index, token) in tokens.enumerated() {
                let after = NSMaxRange(token.range)
                let next = index + 1 < tokens.count ? tokens[index + 1].range.location : rest.length
                let word = rest.substring(with: NSRange(location: after, length: next - after))
                words += word
                guard let ws = Double(rest.substring(with: token.range(at: 1))),
                      let wd = Double(rest.substring(with: token.range(at: 2))) else { validMarks = false; continue }
                // AMLL can represent separators as untimed (0,0,0) tokens.
                if ws == 0, wd == 0, word.allSatisfy({ $0.isWhitespace || $0.isPunctuation }) {
                    body += word
                    continue
                }
                // Some providers encode silence as a timestamp with no text.
                // Its two marks have the same character index and hold the note.
                guard ws.isFinite, wd.isFinite, ws >= last, wd >= 0,
                      ws <= start + duration else { validMarks = false; continue }
                // A slightly long release must not erase the onsets and rests
                // of a whole line. Never move the following word's start.
                var boundary = start + duration
                if index + 1 < tokens.count,
                   let onset = Double(rest.substring(with: tokens[index + 1].range(at: 1))),
                   onset.isFinite, onset > ws {
                    boundary = min(boundary, onset)
                }
                guard ws + wd <= boundary + 50 else { validMarks = false; continue }
                let we = min(ws + wd, boundary)
                body += "<\(stamp(ws))>\(word)<\(stamp(we))>"
                last = we
            }
            guard !words.isEmpty else { continue }
            // Real line starts remain usable when word timing is corrupt; do not invent word positions.
            out.append("[\(stamp(start))]" + (validMarks ? body : words))
        }
        guard out.count >= LyricsRepository.minSyncedLines else { return nil }
        return out.joined(separator: "\n")
    }

    private static let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[\.:]\d{1,3})?)\]"#)
    private static let word = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:[\.:]\d{1,3})?)>"#)

    /// Parse LRC line timestamps and optional word-level timing.
    static func parseLRC(_ text: String, duration: Double? = nil) -> [LyricLine] {
        func time(_ minutes: String, _ seconds: String) -> Double? {
            let normalized = seconds.contains(":") ? seconds.replacingOccurrences(of: ":", with: ".") : seconds
            guard let mm = Double(minutes), let ss = Double(normalized),
                  mm.isFinite, ss.isFinite, (0..<60).contains(ss) else { return nil }
            return mm * 60 + ss
        }
        var out: [(Double, String, [LyricLine.Mark]?)] = []
        // t297u: honour [offset:±ms] (LRC spec: positive = lyrics appear sooner)
        var shift = 0.0
        if let r = text.range(of: #"\[offset:\s*([+-]?\d+)\s*\]"#, options: [.regularExpression, .caseInsensitive]) {
            let digits = text[r].filter { $0.isNumber || $0 == "-" }
            if let milliseconds = Double(digits), milliseconds.isFinite { shift = -milliseconds / 1000 }
        }
        for raw in text.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = stamp.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let rawBody = ns.substring(from: last.range.location + last.range.length)
            var body = "", marks: [LyricLine.Mark] = []
            var validMarks = true
            let wns = rawBody as NSString
            var cursor = 0
            let wordStamps = rawBody.contains("<") ? word.matches(in: rawBody, range: NSRange(location: 0, length: wns.length)) : []
            for w in wordStamps {
                body += wns.substring(with: NSRange(location: cursor, length: w.range.location - cursor))
                if let timestamp = time(wns.substring(with: w.range(at: 1)), wns.substring(with: w.range(at: 2))),
                   timestamp >= (marks.last?.time ?? 0) {
                    marks.append(.init(char: body.count, time: timestamp))
                } else { validMarks = false }
                cursor = w.range.location + w.range.length
            }
            body += wns.substring(from: cursor)
            let lead = body.prefix(while: \.isWhitespace).count
            body = body.trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { continue }
            let anchors = matches.compactMap { time(ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2))) }
            guard let first = anchors.first else { continue }
            validMarks = validMarks && !marks.isEmpty && marks.allSatisfy { $0.time >= first }
            let length = validMarks ? body.count : 0
            for anchor in anchors {
                let repeatedMarks = validMarks ? marks.map {
                    // Compute the shift first. Adding and then subtracting the same
                    // timestamp can move a touching endpoint past the next line.
                    LyricLine.Mark(char: max(0, min(length, $0.char - lead)), time: $0.time + (anchor - first))
                } : nil
                out.append((anchor, body, repeatedMarks))
            }
        }
        out.sort { $0.0 < $1.0 }
        out = LyricsCredits.strip(out, text: { $0.1 }, time: { $0.0 })
        if shift != 0 {
            out = out.map { (max(0, $0.0 + shift), $0.1, $0.2?.map { .init(char: $0.char, time: max(0, $0.time + shift)) }) }
        }
        // Removing credits and applying the same clamped offset preserve the sorted order.
        let recordingEnd = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? .infinity
        var nextIndex = 0
        return out.enumerated().map { index, line in
            while nextIndex < out.count, out[nextIndex].0 <= line.0 { nextIndex += 1 }
            let next = nextIndex < out.count ? out[nextIndex].0 : .infinity
            let valid = line.2?.allSatisfy { $0.time >= line.0 && $0.time <= min(next, recordingEnd) } ?? false
            return LyricLine(id: index, time: line.0, text: line.1, marks: valid ? line.2 : nil)
        }
    }
}

/// 342 (user t1201u): instrumental ("pure music") tracks — the lyric sources answer with a placeholder instead of
/// "no lyrics" (NetEase: "纯音乐，请欣赏" / "此歌曲为没有填词的纯音乐，请您欣赏"; others: "Instrumental", "♪").
/// Treated exactly like no lyrics, so the panel shows the same empty state.
enum InstrumentalLyrics {
    static func isPlaceholder(_ lines: some Sequence<String>) -> Bool {
        // The fourth nonblank line rules out a placeholder, including in cached lyrics.
        let body = Array(lines.lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.prefix(4))
        return (1...3).contains(body.count) && body.allSatisfy(isPlaceholderLine)
    }
    static func isPlaceholderLine(_ raw: String) -> Bool {
        let t = raw.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation && !$0.isSymbol }
        if raw.allSatisfy({ $0.isWhitespace || $0.isPunctuation || $0.isSymbol }) { return true }   // "♪", "..."
        if t.contains("纯音乐") || t.contains("純音樂") || t.contains("纯音樂") { return true }
        return ["instrumental", "instrumentalversion", "noLyrics".lowercased(), "暂无歌词", "暫無歌詞"].contains(t)
    }
}

struct LyricsRecord: Decodable, Sendable {
    let id: Int?
    let trackName: String?
    let artistName: String?
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?

    /// t295u: the catalog often names Chinese artists in English (Khalil Fong / 方大同, Jay Chou / 周杰伦) while
    /// NetEase / LRCLIB use the Chinese name, so the edit-distance check is 0. When the two names are in different
    /// scripts, an exact title plus a duration within `aliasTolerance` stands in for the artist check.
    static var durationTolerance: Double { LyricsTrace.legacy ? 3 : 2 }
    static let aliasTolerance: Double = 2
    static func hasCJK(_ s: String) -> Bool { s.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) } }
    static func hasLatin(_ s: String) -> Bool { s.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) } }
    static func differentScripts(_ a: String, _ b: String) -> Bool {
        (hasCJK(a) && !hasCJK(b) && hasLatin(b)) || (hasCJK(b) && !hasCJK(a) && hasLatin(a))
    }

    func matches(_ query: LyricsQuery, tolerance: Double = LyricsRecord.durationTolerance) -> Bool {
        matchingArtistScore(query, tolerance: tolerance) != nil
    }

    fileprivate func matchingArtistScore(_ query: LyricsQuery, tolerance: Double) -> Double? {
        guard let trackName, let artistName else { return nil }
        var delta = 0.0
        if let expected = query.duration {
            guard let duration, duration.isFinite, duration > 0 else { return nil }
            delta = abs(duration - expected)
            // Reject clearly different recordings before any script conversion or regular expressions.
            guard delta <= max(tolerance, Self.aliasTolerance) else { return nil }
        }
        let qt = LyricsQuery.canonical(query.title)
        guard !qt.isEmpty else { return nil }
        if trackName != query.title || albumName != query.album {
            let versions = LyricsQuery.recordingVersions(title: query.title, album: query.album)
            guard versions == LyricsQuery.recordingVersions(title: trackName, album: albumName) else { return nil }
            // Generic "(Live)" tags can refer to different tours. Keep aliases with an artist prefix.
            if versions.contains("live"), let requested = query.album, let candidate = albumName,
               requested != candidate, !Self.differentScripts(requested, candidate) {
                let a = LyricsQuery.canonical(requested), b = LyricsQuery.canonical(candidate)
                if !a.isEmpty, !b.isEmpty, !a.contains(b), !b.contains(a) { return nil }
            }
        }
        let rt = trackName == query.title ? qt : LyricsQuery.canonical(trackName)
        // t295u: bilingual titles ("美好的舊時光 In My Heart" for "In My Heart"): containment is accepted only with a
        // matching artist and a duration within 3s
        let contained = !LyricsTrace.legacy && qt != rt && min(qt.count, rt.count) >= 4 && (rt.contains(qt) || qt.contains(rt))
        if contained && query.duration == nil { return nil }
        let medley = qt != rt && !contained
        if medley {
            // Medleys can share one segment while the remainder is translated.
            guard !LyricsTrace.legacy, query.duration != nil, delta <= 1.5 else { return nil }
            func parts(_ title: String, canonical: String) -> Set<String> {
                let segments = LyricsQuery.segments(title)
                return segments.isEmpty ? [canonical] : Set(segments.map(LyricsQuery.canonical))
            }
            let qs = parts(query.title, canonical: qt), rs = parts(trackName, canonical: rt)
            guard qs.count + rs.count > 2, !qs.isDisjoint(with: rs) else { return nil }
        }
        let similarity = LyricsQuery.artistSimilarity(artistName, query.artist)
        if similarity >= 0.85 {
            let limit = contained ? min(3, tolerance) : tolerance
            return query.duration == nil || medley || delta <= limit ? similarity : nil
        }
        guard !contained, !LyricsTrace.legacy, query.duration != nil, delta <= Self.aliasTolerance,
              Self.differentScripts(artistName, query.artist) else { return nil }
        return similarity
    }

    /// t295u diagnostic: why `matches` said no
    func rejection(_ query: LyricsQuery) -> String {
        guard let trackName, let artistName else { return "no name" }
        if LyricsQuery.canonical(trackName) != LyricsQuery.canonical(query.title) { return "title '\(trackName)'" }
        let sim = LyricsQuery.artistSimilarity(artistName, query.artist)
        let alias = sim < 0.85 && Self.differentScripts(artistName, query.artist)
        if sim < 0.85 && !alias { return "artist '\(artistName)' sim \(String(format: "%.2f", sim))" }
        if let expected = query.duration {
            guard let duration else { return "no duration" }
            let limit = alias ? Self.aliasTolerance : Self.durationTolerance
            if abs(duration - expected) > limit { return "duration \(Int(duration))s vs \(Int(expected))s\(alias ? " (alias)" : "")" }
        }
        return "ok"
    }

    var result: LyricsResult? {
        if instrumental == true { return LyricsResult.none }   // 342: LRCLIB's flag wins over any placeholder text
        if let syncedLyrics {
            let lines = LyricsParser.parseLRC(syncedLyrics, duration: duration)
            // 342: NetEase answers instrumentals with a placeholder line ("纯音乐，请欣赏") → same as no lyrics
            if lines.count <= 3, InstrumentalLyrics.isPlaceholder(lines.lazy.map(\.text)) { return LyricsResult.none }
            if !lines.isEmpty {
                if let duration, duration.isFinite, duration > 0, let last = lines.last, last.time > duration {
                    return .plain(lines.map(\.text).joined(separator: "\n"))
                }
                return .synced(lines)
            }
        }
        if let text = plainLyrics.map(LyricsCredits.stripPlain)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            if InstrumentalLyrics.isPlaceholder(text.components(separatedBy: .newlines)) { return LyricsResult.none }
            return .plain(text)
        }
        return nil
    }
}

public struct LyricsFetch: Codable, Equatable, Sendable {
    public let result: LyricsResult
    public let source: String
    public let recordID: String?
    public let matchedDuration: Double?
    public var isFound: Bool { result != .none }

    private var exactCatalogTiming: Bool {
        source == AMLLTiming.source && recordID.map(AMLLTiming.isCatalogID) == true
    }

    /// Count real onsets, independent of line breaks, punctuation and vocal rests.
    private static func onsetCoverage(_ lines: [LyricLine]) -> (total: Int, timed: Int)? {
        var total = 0, timed = 0
        for line in lines {
            let starts: [Int]
            if LyricsRecord.hasCJK(line.text) {
                starts = line.text.enumerated().compactMap { i, c in c.isLetter || c.isNumber ? i : nil }
            } else {
                starts = LyricHighlight.englishWordRanges(line.text).map(\.lowerBound)
                if starts.isEmpty && line.text.contains(where: \.isLetter) { return nil }
            }
            total += starts.count
            guard case .timed(let marks, _)? = line.timedHighlight else { continue }
            let onsets = Set(marks.map(\.char))
            for start in starts where onsets.contains(start) { timed += 1 }
        }
        return total > 0 ? (total, timed) : nil
    }

    /// Compare the displayed windows, not the full tracks. A late word source
    /// must improve this excerpt without replacing it with silence or a fragment.
    func improvesTiming(over current: LyricsFetch) -> Bool {
        guard case .synced(let incoming) = result else { return false }
        func timedCount(_ lines: [LyricLine]) -> Int {
            lines.reduce(0) { $0 + ($1.hasWordTiming ? 1 : 0) }
        }
        let timed = timedCount(incoming)
        guard timed > 0 else { return false }
        guard case .synced(let existing) = current.result else { return true }
        // A fragment can have the same number of words but omit most of the text.
        let existingLength = existing.reduce(0) { $0 + $1.text.count }
        guard incoming.reduce(0, { $0 + $1.text.count }) * 2 >= existingLength else { return false }
        let exact = exactCatalogTiming
        if exact != current.exactCatalogTiming,
           let next = Self.onsetCoverage(incoming), let old = Self.onsetCoverage(existing) {
            // Allow small transcription differences. Prefer an exact recording
            // when both sources time nearly the whole song.
            let complete = 0.9
            let minimum = complete * Double(max(next.total, old.total))
            guard Double(next.total) >= minimum else { return false }
            if Double(min(next.timed, old.timed)) >= minimum { return exact }
            let oldRatio = Double(old.timed) / Double(old.total)
            return next.timed > old.timed && Double(next.timed) / Double(next.total) >= min(complete, oldRatio)
        }
        return timed > timedCount(existing)
    }

    /// Make a display-only slice. Repository and prefetch caches always hold the full recording.
    func preview(start: Double?, duration: Double) -> LyricsFetch {
        var excerpt: [LyricLine] = []
        if case .synced(let lines) = result, let start, start.isFinite, start >= 0,
           duration.isFinite, duration > 0 {
            for (index, line) in lines.enumerated() {
                guard line.time < start + duration else { break }
                let next = index + 1 < lines.count ? lines[index + 1].time : nil
                if let next, next <= start, line.time < start { continue }
                let end = line.endTime(next: next)
                guard end > start else { continue }
                // A negative onset retains the sung portion of a line already underway.
                // The player clamps a tap on that line to the start of the clip.
                let marks = line.marks?.map { LyricLine.Mark(char: $0.char, time: $0.time - start) }
                excerpt.append(LyricLine(id: excerpt.count, time: line.time - start, text: line.text,
                                         marks: marks, previewEnd: end - start))
            }
        }
        return LyricsFetch(result: excerpt.isEmpty ? .none : .synced(excerpt),
                           source: source, recordID: recordID, matchedDuration: matchedDuration)
    }
}

/// Optional, exact Apple Music track-ID lookup for the visible lyrics panel.
/// AMLL publishes a YRC export of its TTML, so we can keep one native parser.
/// https://github.com/amll-dev/amll-ttml-db
enum AMLLTiming {
    static let source = "AMLL TTML DB"
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        config.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 0)
        return URLSession(configuration: config)
    }()

    static func isCatalogID(_ id: String) -> Bool {
        (1...19).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) } && id.first != "0"
    }

    static func load(catalogID: String, duration: Double?) async throws -> LyricsFetch? {
        guard isCatalogID(catalogID),
              let url = URL(string: "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/refs/heads/main/am-lyrics/\(catalogID).yrc")
        else { return nil }
        let (data, response) = try await session.data(from: url)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else { throw LyricsHTTPClient.Failure.status(http.statusCode) }
        return parse(data, catalogID: catalogID, duration: duration)
    }

    static func parse(_ data: Data, catalogID: String, duration: Double?) -> LyricsFetch? {
        guard isCatalogID(catalogID), data.count <= 512 * 1024,
              let yrc = String(data: data, encoding: .utf8),
              let lrc = LyricsParser.yrcToLRC(yrc) else { return nil }
        let lines = LyricsParser.parseLRC(lrc, duration: duration)
        guard lines.count >= LyricsRepository.minSyncedLines,
              lines.filter(\.hasWordTiming).count * 2 >= lines.count else { return nil }
        if let duration {
            guard duration.isFinite, duration > 0, let last = lines.last, last.time < duration else { return nil }
        }
        return LyricsFetch(result: .synced(lines), source: source, recordID: catalogID, matchedDuration: duration)
    }
}

/// t287u: foreground requests (the lyrics panel is waiting) never queue: short first timeout, a hedged second copy
/// if the first hasn't answered after `hedgeAfter`, one quick retry. Background prefetch shares `backgroundSlots`
/// so a whole album's prefetch can't starve the network, with a longer timeout and two retries.
public actor LyricsHTTPClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
    typealias Sleeper = @Sendable (Double) async throws -> Void
    static let shared = LyricsHTTPClient()
    enum Failure: Error, LocalizedError {
        case invalidResponse, status(Int)
        var errorDescription: String? {
            switch self { case .invalidResponse: return "invalid response"; case .status(let s): return "HTTP \(s)" }
        }
    }
    static let backgroundSlots = 2
    static let foregroundTimeout: Double = 3
    static let longTimeout: Double = 8
    static let hedgeAfter: Double = 1.5
    static let foregroundRetries = 1, backgroundRetries = 2
    static let rateLimitExtraRetries = 1
    private let transport: Transport
    private let sleep: Sleeper
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(spacing: Double = 0, transport: @escaping Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        return (data, http)
    }, sleep: @escaping Sleeper = { try await Task.sleep(for: .seconds($0)) }) {
        self.transport = transport
        self.sleep = sleep
    }

    private func acquire() async {
        if active < Self.backgroundSlots { active += 1; return }
        await withCheckedContinuation { waiters.append($0) }   // slot handed over by release()
    }
    private func release() {
        if waiters.isEmpty { active -= 1 } else { waiters.removeFirst().resume() }
    }

    func request(_ request: URLRequest, foreground: Bool = false) async throws -> (Data, Int) {
        try Task.checkCancellation()
        let queued = CFAbsoluteTimeGetCurrent()
        let label = (foreground ? "FG " : "bg ") + (request.url?.host ?? "") + (request.url?.path ?? "")
        if !foreground { await acquire() }
        defer { if !foreground { release() } }
        LyricsTrace.log("http start \(label) (queued \(LyricsTrace.ms(since: queued))ms)")
        let t = CFAbsoluteTimeGetCurrent()
        do {
            let r = try await perform(request, foreground: foreground, label: label)
            LyricsTrace.log("http done  \(label) \(r.1) in \(LyricsTrace.ms(since: t))ms")
            return r
        } catch {
            LyricsTrace.log("http FAIL  \(label) in \(LyricsTrace.ms(since: t))ms: \(error.localizedDescription)")
            throw error
        }
    }

    private func perform(_ request: URLRequest, foreground: Bool, label: String) async throws -> (Data, Int) {
        let retries = foreground ? Self.foregroundRetries : Self.backgroundRetries
        var limited = 0
        for attempt in 0...(retries + Self.rateLimitExtraRetries) {
            try Task.checkCancellation()
            var retryAfter: Double = 0
            do {
                let (data, response) = try await foreground
                    ? hedged(request, label: label)
                    : once(request, timeout: Self.longTimeout)
                let status = response.statusCode
                if status == 429 || (500...599).contains(status) {
                    if let header = response.value(forHTTPHeaderField: "Retry-After") {
                        let parser = DateFormatter()
                        parser.locale = Locale(identifier: "en_US_POSIX")
                        parser.timeZone = TimeZone(secondsFromGMT: 0)
                        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
                        retryAfter = max(0, Double(header) ?? parser.date(from: header)?.timeIntervalSinceNow ?? 0)
                    }
                    throw Failure.status(status)
                }
                guard status == 200 || status == 404 else { throw Failure.status(status) }
                return (data, status)
            } catch {
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                let retryable: Bool
                if let urlError = error as? URLError {
                    retryable = [.networkConnectionLost, .timedOut, .notConnectedToInternet,
                                 .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed].contains(urlError.code)
                } else if case Failure.status(let status) = error {
                    retryable = status == 429 || (500...599).contains(status)
                } else { retryable = false }
                let rateLimited: Bool
                if case .status(429)? = error as? Failure { rateLimited = true } else { rateLimited = false }
                if rateLimited { limited += 1 }
                // t309u: HTTP 429 gets its own back-off (1s, 2s… or Retry-After, ±20% jitter) and one extra attempt
                guard retryable, attempt < retries + (rateLimited ? Self.rateLimitExtraRetries : 0) else { throw error }
                let jitter = Double.random(in: 0.8...1.2)
                let delay = rateLimited
                    ? (foreground ? min(3, max(1, retryAfter)) : max(pow(2, Double(limited - 1)), retryAfter)) * jitter
                    : foreground ? max(0.3, min(retryAfter, 2)) : max(0.5 * pow(2, Double(attempt)), retryAfter)
                print("[lyrics] retry \(attempt + 1)/\(retries) after \(delay)s: \(error.localizedDescription)")
                try await sleep(delay)
            }
        }
        throw Failure.invalidResponse
    }

    private func once(_ request: URLRequest, timeout: Double) async throws -> (Data, HTTPURLResponse) {
        var r = request; r.timeoutInterval = timeout
        return try await transport(r)
    }

    private enum HedgeEvent: Sendable {
        case primary(Result<(Data, HTTPURLResponse), Error>)
        case hedge(Result<(Data, HTTPURLResponse), Error>)
        case timer(fired: Bool)
    }
    /// Primary copy with a 3s timeout. If it is still silent after `hedgeAfter`, a second copy with a long timeout
    /// races it; the first success wins. A primary that fails before the hedge fires fails fast (→ retry).
    private func hedged(_ request: URLRequest, label: String) async throws -> (Data, HTTPURLResponse) {
        let transport = transport
        var primary = request; primary.timeoutInterval = Self.foregroundTimeout
        var backup = request; backup.timeoutInterval = Self.longTimeout
        let a = primary, b = backup
        return try await withThrowingTaskGroup(of: HedgeEvent.self) { group in
            group.addTask {
                do { return .primary(.success(try await transport(a))) } catch { return .primary(.failure(error)) }
            }
            group.addTask {
                do { try await Task.sleep(for: .seconds(Self.hedgeAfter)); return .timer(fired: true) }
                catch { return .timer(fired: false) }
            }
            var hedging = false, primaryFailure: Error?, hedgeFailure: Error?
            while let event = try await group.next() {
                switch event {
                case .primary(.success(let v)), .hedge(.success(let v)):
                    group.cancelAll(); return v
                case .primary(.failure(let e)):
                    primaryFailure = e
                    if !hedging || hedgeFailure != nil { group.cancelAll(); throw e }
                case .hedge(.failure(let e)):
                    hedgeFailure = e
                    if let primaryFailure { group.cancelAll(); throw primaryFailure }
                case .timer(let fired):
                    guard fired, primaryFailure == nil else { break }
                    hedging = true
                    LyricsTrace.log("http hedge \(label)")
                    group.addTask {
                        do { return .hedge(.success(try await transport(b))) } catch { return .hedge(.failure(error)) }
                    }
                }
            }
            throw primaryFailure ?? hedgeFailure ?? Failure.invalidResponse
        }
    }
}

struct LyricsCacheEntry: Codable, Sendable {
    /// Recording-version acceptance and timing validation changed; do not reuse old guesses/timestamps.
    static let current = 8
    let version: Int
    let savedAt: Date
    let value: LyricsFetch
    func valid(at now: Date) -> Bool {
        version == Self.current && (value.isFound || now.timeIntervalSince(savedAt) < LyricsRepository.notFoundTTL)
    }
}

public actor LyricsRepository {
    public static let shared = LyricsRepository()
    /// t295u: 3 days → 6 hours; a miss is often a transient mismatch / outage, and matching keeps improving
    static let notFoundTTL: TimeInterval = 6 * 3600
    private let directory: URL
    private let client: LyricsHTTPClient
    private let now: @Sendable () -> Date
    private var memory: [String: LyricsCacheEntry] = [:]
    private var inflight: [String: (task: Task<LyricsCacheEntry, Error>, foreground: Bool, token: UUID)] = [:]
    private var writers: [String: UUID] = [:]
    private var generation: UInt64 = 0

    public init(directory: URL) {
        self.directory = directory
        self.client = .shared
        self.now = { Date() }
    }
    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
         .appendingPathComponent("lyrics-v3", isDirectory: true),
         client: LyricsHTTPClient = .shared, now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.client = client
        self.now = now
    }

    public func load(_ query: LyricsQuery, foreground: Bool = true) async throws -> LyricsFetch {
        try await loadEntry(query, foreground: foreground).value
    }

    private func file(_ key: String) -> URL {
        directory.appendingPathComponent(
            SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    /// t287u: memory → in-flight (a foreground caller never waits on a background flight; it starts its own) →
    /// disk (exact key, then ±1s neighbours) → network.
    public static let upgraded = Notification.Name("LyricsRepository.upgraded")
    /// t292u: 设置 › 清除歌词缓存
    public func cacheBytes() -> Int {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total = 0
        for case let url as URL in e { total += (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        return total
    }
    public func clearCache() {
        generation &+= 1
        for flight in inflight.values { flight.task.cancel() }
        inflight = [:]
        writers = [:]
        memory = [:]
        try? FileManager.default.removeItem(at: directory)
    }

    /// All writes and upgrade notifications share actor isolation with clearing and request replacement.
    private func store(_ entry: LyricsCacheEntry, key: String, query: LyricsQuery, generation: UInt64,
                       token: UUID, upgraded: Bool = false) throws -> LyricsCacheEntry {
        guard generation == self.generation, writers[key] == token else { throw CancellationError() }
        // A late foreground completion must not downgrade a word-timed upgrade from its own flight.
        if let current = memory[key], current.value.improvesTiming(over: entry.value) { return current }
        memory[key] = entry
        var encoded: Data?
        do {
            let data = try JSONEncoder().encode(entry)
            encoded = data
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file(key), options: .atomic)
        } catch { print("[lyrics] cache write failed: \(error.localizedDescription)") }
        if upgraded {
            LyricsTrace.log("repo upgrade \(query.title) → \(entry.value.source)")
            let info: [String: Any?] = ["title": query.title, "artist": query.artist, "album": query.album ?? "",
                                        "duration": query.duration ?? -1,
                                        // Keep the public JSON payload, but pass the same immutable value to the panel.
                                        "entry": encoded, "decodedEntry": encoded.map { _ in entry }]
            NotificationCenter.default.post(name: Self.upgraded, object: nil, userInfo: info.compactMapValues { $0 })
        }
        return entry
    }

    func loadEntry(_ query: LyricsQuery, foreground: Bool = true) async throws -> LyricsCacheEntry {
        try Task.checkCancellation()
        let generation = generation
        let keys = query.cacheKeys, key = keys[0]
        for k in keys { if let entry = memory[k], entry.valid(at: now()) { LyricsTrace.log("repo memory hit \(query.title)"); return entry } }
        for k in keys {
            if let flight = inflight[k], flight.foreground || !foreground {
                LyricsTrace.log("repo join inflight \(query.title)")
                let entry = try await flight.task.value
                try Task.checkCancellation()
                guard generation == self.generation, writers[k] == flight.token else { throw CancellationError() }
                return memory[k] ?? entry
            }
        }
        let files = keys.map(file)
        let client = client, now = now
        let token = UUID()
        let task = Task.detached(priority: foreground ? .userInitiated : .utility) {
            try Task.checkCancellation()
            let t0 = CFAbsoluteTimeGetCurrent()
            for f in files {
                if let data = try? Data(contentsOf: f),
                   let entry = try? JSONDecoder().decode(LyricsCacheEntry.self, from: data), entry.valid(at: now()) {
                    LyricsTrace.log("repo disk hit \(query.title) in \(LyricsTrace.ms(since: t0))ms")
                    return entry
                }
            }
            LyricsTrace.log("repo fetch start \(foreground ? "FG" : "bg") \(query.title)")
            let t = CFAbsoluteTimeGetCurrent()
            // A later word-timed answer can also upgrade a visible, matching panel.
            let value = try await Self.fetch(query, client: client, foreground: foreground, upgrade: { better in
                let entry = LyricsCacheEntry(version: LyricsCacheEntry.current, savedAt: now(), value: better)
                _ = try? await self.store(entry, key: key, query: query, generation: generation, token: token, upgraded: true)
            })
            LyricsTrace.log("repo fetch done \(query.title) via \(value.source) in \(LyricsTrace.ms(since: t))ms")
            try Task.checkCancellation()
            return LyricsCacheEntry(version: LyricsCacheEntry.current, savedAt: now(), value: value)
        }
        for k in keys { writers[k] = token }
        inflight[key] = (task, foreground, token)
        defer { if inflight[key]?.task == task { inflight[key] = nil } }
        let entry = try await task.value
        try Task.checkCancellation()
        return try store(entry, key: key, query: query, generation: generation, token: token)
    }

    private static func request(_ host: String, _ path: String, _ items: [URLQueryItem],
                                client: LyricsHTTPClient, foreground: Bool) async throws -> (Data, Int) {
        var components = URLComponents(string: host + path)!
        components.queryItems = items
        var request = URLRequest(url: components.url!, timeoutInterval: LyricsHTTPClient.longTimeout)
        request.setValue("Side.A/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if host.contains("music.163.com") {
            request.setValue(host + "/", forHTTPHeaderField: "Referer")
            request.httpShouldHandleCookies = false
        }
        return try await client.request(request, foreground: foreground)
    }

    /// t309u: POST https://interface3.music.163.com/api/song/lyric/v1 (form, no cookies) → lrc / klyric / yrc
    private static func lyricV1(_ id: Int, client: LyricsHTTPClient, foreground: Bool) async throws -> (Data, Int) {
        var request = URLRequest(url: URL(string: "https://interface3.music.163.com/api/song/lyric/v1")!,
                                 timeoutInterval: LyricsHTTPClient.longTimeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Side.A/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.httpShouldHandleCookies = false
        request.httpBody = "id=\(id)&cp=false&tv=0&lv=0&rv=0&kv=0&yv=0&ytv=0&yrv=0".data(using: .utf8)
        return try await client.request(request, foreground: foreground)
    }

    private static func lrclib(_ path: String, _ items: [URLQueryItem],
                               client: LyricsHTTPClient, foreground: Bool) async throws -> Data? {
        let (data, status) = try await request("https://lrclib.net", "/api/" + path, items, client: client, foreground: foreground)
        return status == 404 ? nil : data
    }

    static func selected(_ records: [LyricsRecord], _ query: LyricsQuery, tolerance: Double = 3) -> LyricsRecord? {
        selection(records, query, tolerance: tolerance)?.record
    }

    /// Keep the first highest-scoring result, preferring the requested album whenever it has usable lyrics.
    private static func selection(_ records: [LyricsRecord], _ query: LyricsQuery, tolerance: Double)
        -> (record: LyricsRecord, result: LyricsResult)? {
        let album = query.album.map(LyricsQuery.canonical)
        let artistWeight = 1000.0, syncedBonus = 20.0, albumBonus = 5.0
        let maximum = artistWeight + syncedBonus + (album == nil ? 0 : albumBonus)
        var best: (record: LyricsRecord, result: LyricsResult)?
        var bestScore = -Double.infinity
        var foundExactAlbum = false
        for record in records {
            guard let similarity = record.matchingArtistScore(query, tolerance: tolerance) else { continue }
            let albumMatches = album != nil &&
                (record.albumName == query.album || LyricsQuery.canonical(record.albumName ?? "") == album)
            let exact = albumMatches && album != ""
            if foundExactAlbum && !exact { continue }
            let promote = exact && !foundExactAlbum
            func score(_ adjustment: Double) -> Double {
                var score = similarity * artistWeight + adjustment
                if albumMatches { score += albumBonus }
                if let expected = query.duration, let actual = record.duration { score -= abs(actual - expected) }
                return score
            }
            // Ties keep the earlier record. Skip parsing when even perfectly synced lyrics cannot win.
            guard promote || score(syncedBonus) > bestScore, let result = record.result else { continue }
            let value: Double
            switch result {
            case .synced: value = score(syncedBonus)
            case .plain: value = score(0)
            case .none: value = score(-100)
            }
            guard promote || value > bestScore else { continue }
            best = (record, result)
            bestScore = value
            foundExactAlbum = exact
            if value == maximum { break }
        }
        return best
    }

    private static func hit(_ record: LyricsRecord, source: String, result: LyricsResult? = nil) -> LyricsFetch? {
        guard let result = result ?? record.result else { return nil }
        return LyricsFetch(result: result, source: source, recordID: record.id.map(String.init),
                           matchedDuration: record.duration)
    }

    private static func isCancel(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
    private static func isSynced(_ f: LyricsFetch) -> Bool { if case .synced = f.result { return true }; return false }
    /// t295u: a synced answer with only a few lines (seen: NetEase 4 lines vs LRCLIB 38) is a fragment, not lyrics
    static let minSyncedLines = 8
    static let yrcSource = "NetEase YRC"
    static func hasWordTiming(_ f: LyricsFetch) -> Bool {
        guard isFullSynced(f), case .synced(let lines) = f.result else { return false }
        return lines.contains(where: \.hasWordTiming)
    }
    private static func isFullSynced(_ f: LyricsFetch) -> Bool {
        if case .synced(let l) = f.result { return l.count >= minSyncedLines }; return false
    }

    typealias Job = @Sendable () async throws -> LyricsFetch?
    /// Runs jobs concurrently; the earliest job (in list order) with a hit wins as soon as everything before it
    /// has answered. Returns the first failure alongside so callers can refuse to negative-cache a partial outage.
    static func firstHit(_ jobs: [Job]) async throws -> (LyricsFetch?, Error?) {
        guard !jobs.isEmpty else { return (nil, nil) }
        return try await withThrowingTaskGroup(of: (Int, Result<LyricsFetch?, Error>).self) { group in
            for (i, job) in jobs.enumerated() {
                group.addTask { do { return (i, .success(try await job())) } catch { return (i, .failure(error)) } }
            }
            var results: [Int: Result<LyricsFetch?, Error>] = [:], next = 0, failure: Error?
            while let next1 = try await group.next() {
                let (i, r) = next1
                if case .failure(let e) = r, isCancel(e) { group.cancelAll(); throw e }
                results[i] = r
                while let r = results[next] {
                    switch r {
                    case .success(let v?): group.cancelAll(); return (v, failure)
                    case .success(nil): break
                    case .failure(let e): failure = failure ?? e
                    }
                    next += 1
                }
                if next == jobs.count { break }
            }
            return (nil, failure)
        }
    }

    /// t627u: fuzzy search and NetEase tolerate only two seconds for the same title/artist, reducing cross-release hits.
    static var searchTolerance: Double { LyricsTrace.legacy ? 3 : 2 }
    /// LRCLIB: all script variants' /get in parallel (earlier variant preferred), then all searches in parallel.
    static func fetchLRCLIB(_ query: LyricsQuery, client: LyricsHTTPClient, foreground: Bool) async throws -> LyricsFetch? {
        let variants = query.variants
        let gets: [Job] = variants.map { variant in
            var items = [URLQueryItem(name: "track_name", value: variant.title),
                         URLQueryItem(name: "artist_name", value: variant.artist)]
            if let album = query.album, !album.isEmpty { items.append(.init(name: "album_name", value: album)) }
            if let duration = query.duration, (1...3600).contains(duration) {
                items.append(.init(name: "duration", value: String(Int(duration.rounded()))))
            }
            let q = items
            return {
                guard let data = try await lrclib("get", q, client: client, foreground: foreground) else { return nil }
                let record = try JSONDecoder().decode(LyricsRecord.self, from: data)
                guard record.matches(query) else {
                    LyricsTrace.why("\(query.title): LRCLIB/get rejected — \(record.rejection(query))")
                    return nil
                }
                let value = hit(record, source: "LRCLIB/get")
                if value == nil { LyricsTrace.why("\(query.title): LRCLIB/get record has no lyrics") }
                return value
            }
        }
        let (got, getFailure) = try await firstHit(gets)
        if let got { return got }
        // A failing /get (offline, 5xx, bad JSON) means LRCLIB is unusable right now: skip the searches, as before.
        if let getFailure { throw getFailure }
        var searches = variants.map {
            [URLQueryItem(name: "track_name", value: $0.title), .init(name: "artist_name", value: $0.artist)]
        }
        searches += variants.map(\.title).reduce(into: [String]()) {
            if !$0.contains($1) { $0.append($1) }
        }.map { [URLQueryItem(name: "track_name", value: $0)] }
        let jobs: [Job] = searches.map { items in {
            guard let data = try await lrclib("search", items, client: client, foreground: foreground) else { return nil }
            let records = try JSONDecoder().decode([LyricsRecord].self, from: data)
            let pick = selection(records, query, tolerance: searchTolerance).flatMap {
                hit($0.record, source: "LRCLIB/search", result: $0.result)
            }
            if pick == nil, LyricsTrace.on || LyricsTrace.hitrate {
                let reasons = records.prefix(3).map { "\($0.trackName ?? "?")/\($0.artistName ?? "?"): \($0.rejection(query))" }
                LyricsTrace.why("\(query.title): LRCLIB/search \(items.map { $0.value ?? "" }) → \(records.count) records, none usable \(reasons)")
            }
            return pick
        } }
        let (found, searchFailure) = try await firstHit(jobs)
        if let found { return found }
        if let searchFailure { throw searchFailure }
        return nil
    }

    /// Show usable lyrics after a short grace period. Word timings may arrive later.
    static let preferenceGrace: Double = 0.3
    private enum Leg: Sendable { case lrclib, netease }
    private static func fetch(_ query: LyricsQuery, client: LyricsHTTPClient, foreground: Bool,
                              upgrade: (@Sendable (LyricsFetch) async -> Void)? = nil) async throws -> LyricsFetch {
        // NetEase may outlive first display to supply a word-timed upgrade.
        let netease: Task<LyricsFetch?, Error>? = (!LyricsTrace.legacy || query.isChinese)
            ? Task { try await fetchChineseBackup(query, client: client, foreground: foreground) } : nil
        let result: LyricsFetch
        do {
            result = try await race(query, client: client, foreground: foreground, netease: netease)
            try Task.checkCancellation()
        } catch {
            netease?.cancel()
            throw error
        }
        if let netease, let upgrade, result.source != yrcSource {
            Task.detached(priority: .utility) {
                if let n = try? await netease.value, hasWordTiming(n), n.improvesTiming(over: result) { await upgrade(n) }
            }
        }
        return result
    }

    /// Cancelling a race waiter must not await or cancel the source retained for an upgrade.
    private static func raceValue(_ task: Task<LyricsFetch?, Error>) async throws -> LyricsFetch? {
        let (events, continuation) = AsyncStream<Result<LyricsFetch?, Error>>.makeStream()
        let delivery = Task {
            continuation.yield(await task.result)
            continuation.finish()
        }
        defer { delivery.cancel() }
        var iterator = events.makeAsyncIterator()
        guard let result = await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return try result.get()
    }

    private static func race(_ query: LyricsQuery, client: LyricsHTTPClient, foreground: Bool,
                             netease: Task<LyricsFetch?, Error>?) async throws -> LyricsFetch {
        try await withThrowingTaskGroup(of: (Leg, Result<LyricsFetch?, Error>)?.self) { group in
            group.addTask {
                do { return (.lrclib, .success(try await fetchLRCLIB(query, client: client, foreground: foreground))) }
                catch { return (.lrclib, .failure(error)) }
            }
            var pending = 1
            // t295u: NetEase for every query, not only CJK titles — English-titled Mandopop
            // ("I Do" / Jay Chou) only had LRCLIB's plain text before
            if let netease {
                pending += 1
                group.addTask {
                    do { return (.netease, .success(try await raceValue(netease))) }
                    catch { return (.netease, .failure(error)) }
                }
            }
            var best: [Leg: LyricsFetch] = [:], failure: Error?, graceArmed = false
            func pick() -> LyricsFetch? {
                if let l = best[.lrclib], hasWordTiming(l) { return l }
                if let n = best[.netease], isFullSynced(n) { return n }
                if let l = best[.lrclib] { return l }
                return best[.netease]
            }
            while let item = try await group.next() {
                guard let answer = item else {          // grace window over
                    if let p = pick(), isSynced(p) { group.cancelAll(); LyricsTrace.log("race: \(p.source) (other leg >300ms late)"); return p }
                    continue
                }
                let (leg, result) = answer
                pending -= 1
                switch result {
                case .success(let f?): best[leg] = f
                case .success(nil): break
                case .failure(let e):
                    if isCancel(e) { group.cancelAll(); throw e }
                    failure = e
                    print("[lyrics] \(leg == .lrclib ? "LRCLIB" : "NetEase") failed: \(query.title) — \(e.localizedDescription)")
                }
                // t309u: word-timed NetEase (YRC) wins outright; LRCLIB synced now waits ≤ preferenceGrace for it
                if let n = best[.netease], hasWordTiming(n) { group.cancelAll(); return n }
                if LyricsTrace.legacy, let l = best[.lrclib], isSynced(l) { group.cancelAll(); return l }
                if pending == 0 { group.cancelAll(); break }
                let lrclibSynced = best[.lrclib].map(isSynced) ?? false
                if (lrclibSynced || (best[.netease].map(isFullSynced) ?? false)), !graceArmed {
                    graceArmed = true
                    group.addTask { try? await Task.sleep(for: .seconds(preferenceGrace)); return nil }
                }
            }
            if let p = pick() { return p }
            // Only all-successful empty lookups can become a three-day negative cache.
            if let failure { throw failure }
            return LyricsFetch(result: .none, source: "none", recordID: nil, matchedDuration: nil)
        }
    }

    private struct NetEaseSearch: Decodable {
        let code: Int
        let result: Result?
        struct Result: Decodable { let songs: [Song]? }
        struct Song: Decodable {
            let id: Int
            let name: String
            let duration: Double
            let artists: [Artist]
            let album: Album?
            struct Artist: Decodable { let name: String }
            struct Album: Decodable { let name: String }
            var record: LyricsRecord {
                LyricsRecord(id: id, trackName: name, artistName: artists.map(\.name).joined(separator: " & "),
                             albumName: album?.name, duration: duration / 1000,
                             instrumental: nil, plainLyrics: nil, syncedLyrics: nil)
            }
        }
    }
    private struct NetEaseLyrics: Decodable {
        let code: Int
        let lrc: Text?
        let klyric: Text?
        let yrc: Text?
        let nolyric: Bool?
        let uncollected: Bool?
        struct Text: Decodable { let lyric: String? }
    }

    public static func fetchChineseBackup(_ query: LyricsQuery) async throws -> LyricsFetch? {
        try await fetchChineseBackup(query, client: .shared, foreground: true)
    }
    static func fetchChineseBackup(_ query: LyricsQuery, client: LyricsHTTPClient,
                                   foreground: Bool = true) async throws -> LyricsFetch? {
        let host = "https://music.163.com"
        var checked = Set<Int>()
        var failure: Error?
        for variant in query.variants {
            let (data, status) = try await request(host, "/api/search/get",
                [.init(name: "s", value: "\(variant.title) \(variant.artist)"), .init(name: "type", value: "1"),
                 .init(name: "limit", value: "30"), .init(name: "offset", value: "0")], client: client, foreground: foreground)
            guard status == 200 else { throw LyricsHTTPClient.Failure.status(status) }
            let search = try JSONDecoder().decode(NetEaseSearch.self, from: data)
            guard search.code == 200 else {
                LyricsTrace.why("\(query.title): NetEase search code \(search.code)")
                throw LyricsHTTPClient.Failure.invalidResponse
            }
            let all = search.result?.songs ?? []
            let album = query.album.map(LyricsQuery.canonical) ?? ""
            let candidates = all.compactMap { song -> (song: NetEaseSearch.Song, similarity: Double, exact: Bool)? in
                guard let similarity = song.record.matchingArtistScore(query, tolerance: searchTolerance) else { return nil }
                return (song, similarity, !album.isEmpty && LyricsQuery.canonical(song.album?.name ?? "") == album)
            }
            if candidates.isEmpty {
                LyricsTrace.why("\(query.title): NetEase '\(variant.title) \(variant.artist)' → \(all.count) songs, none match \(all.prefix(3).map { "\($0.name)/\($0.record.artistName ?? ""): \($0.record.rejection(query))" })")
            }
            let exactAlbum = candidates.filter(\.exact)
            let songs = (exactAlbum.isEmpty ? candidates : exactAlbum).sorted {
                if $0.similarity != $1.similarity { return $0.similarity > $1.similarity }
                guard let duration = query.duration else { return false }
                return abs($0.song.duration / 1000 - duration) < abs($1.song.duration / 1000 - duration)
            }.map(\.song)
            for song in songs.prefix(4) where checked.insert(song.id).inserted {
                do {
                    // t309u: the v1 endpoint also carries YRC (word-level timings) when NetEase has it
                    let (data, status) = try await lyricV1(song.id, client: client, foreground: foreground)
                    guard status == 200 else { throw LyricsHTTPClient.Failure.status(status) }
                    let response = try JSONDecoder().decode(NetEaseLyrics.self, from: data)
                    guard response.code == 200 else { throw LyricsHTTPClient.Failure.invalidResponse }
                    if response.nolyric == true || response.uncollected == true { LyricsTrace.why("\(query.title): NetEase \(song.id) nolyric/uncollected"); continue }
                    let enhanced = response.klyric?.lyric.flatMap { $0.contains("<") ? $0 : nil }
                    let yrc = LyricsTrace.legacy ? nil : response.yrc?.lyric.flatMap(LyricsParser.yrcToLRC)
                    let text = yrc ?? enhanced ?? response.lrc?.lyric
                    let plain = text.flatMap { raw -> String? in
                        let body = raw.replacingOccurrences(
                            of: #"(?im)^\s*\[(?:ar|ti|al|by|offset|re|ve):[^\]]*\]\s*$"#,
                            with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !body.isEmpty, !body.contains("[") else { return nil }
                        return body
                    }
                    let record = LyricsRecord(id: song.id, trackName: song.name,
                        artistName: song.record.artistName, albumName: song.album?.name,
                        duration: song.duration / 1000, instrumental: nil,
                        plainLyrics: plain,
                        syncedLyrics: text)
                    if let value = hit(record, source: yrc != nil ? yrcSource : "NetEase") { return value }
                } catch {
                    if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                    failure = error
                }
            }
        }
        if let failure { throw failure }
        return nil
    }
}
