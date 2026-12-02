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

    static func clean(_ value: String) -> String {
        var text = value
        for _ in 0..<3 {
            text = text.replacingOccurrences(of: #"\s*[\(\[（【][^\)\]）】]*[\)\]）】]"#,
                                             with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(
            of: #"(?i)\s+[-–—]\s*(?:single|live|remaster(?:ed)?|deluxe|radio edit|version|acoustic|remix|ep)\b.*$"#,
            with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+.*$"#,
                                         with: "", options: .regularExpression)
        // t309u: bare suffixes ("… Live", "… 现场版", "… Remastered 2011") — only if something is left
        if !LyricsTrace.legacy {
            let stripped = text.replacingOccurrences(
                of: #"(?i)\s*(?:[-–—]\s*)?(?:现场版?|演唱会版?|live版|\blive\b(?:\s+version)?|\bremaster(?:ed)?\b(?:\s*\d{4})?|\d{4}\s+remaster(?:ed)?)\s*$"#,
                with: "", options: .regularExpression)
            if stripped.contains(where: { $0.isLetter || $0.isNumber }) { text = stripped }
        }
        return text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Search may strip annotations, but accepting a recording must not erase them.
    /// Only explicit brackets/separated or bare suffix labels count, not words inside a song title.
    static func recordingVersions(title: String, album: String?) -> Set<String> {
        var labels: [String] = []
        let brackets = try! NSRegularExpression(pattern: #"[\(\[（【]([^\)\]）】]*)[\)\]）】]"#)
        let suffix = try! NSRegularExpression(pattern: #"(?i)(?:^|\s|[-–—])((?:live|acoustic|unplugged|remix|radio edit|instrumental|clean|explicit|remaster(?:ed)?)(?:\s+(?:version|mix|\d{4}))?|\d{4}\s+remaster(?:ed)?|现场版?|演唱会版?|不插电版?|混音版?|伴奏版?|重制版?)\s*$"#)
        for raw in [title, album ?? ""] {
            let text = simplified(raw), ns = text as NSString
            labels += brackets.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
            if let range = text.range(of: #"\s+[-–—]\s+"#, options: .regularExpression) { labels.append(String(text[range.upperBound...])) }
            if let match = suffix.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) { labels.append(ns.substring(with: match.range(at: 1))) }
        }
        let patterns = [("live", #"(?i)\blive\b|现场|演唱会"#),
                        ("acoustic", #"(?i)\bacoustic\b|\bunplugged\b|不插电"#),
                        ("remix", #"(?i)\bremix\b|混音"#),
                        ("radio-edit", #"(?i)\bradio\s+edit\b|电台剪辑"#),
                        ("instrumental", #"(?i)\binstrumental\b|伴奏|纯音乐"#),
                        ("clean", #"(?i)\bclean\b|洁净版|净化版"#),
                        ("explicit", #"(?i)\bexplicit\b"#),
                        ("remaster", #"(?i)\bremaster(?:ed)?\b|重制"#)]
        var result = Set<String>()
        for label in labels {
            for (tag, pattern) in patterns where label.range(of: pattern, options: .regularExpression) != nil { result.insert(tag) }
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

    static func simplified(_ value: String) -> String {
        value.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? value
    }
    static func traditional(_ value: String) -> String {
        value.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? value
    }
    static func canonical(_ value: String) -> String {
        String(simplified(clean(value)).folding(options: [.caseInsensitive, .diacriticInsensitive],
                                               locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber })
    }

    /// Normalized edit similarity, with a conservative threshold at the selection boundary.
    static func artistSimilarity(_ a: String, _ b: String) -> Double {
        // t295u: word order ("Yanzi Sun" / "Sun Yanzi" / "Sun, Stefanie") — compare sorted words too
        if LyricsTrace.legacy { return editSimilarity(a, b) }
        func words(_ s: String) -> String {
            simplified(s).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty }.sorted().joined()
        }
        let ws = { (x: String, y: String) -> Double in
            let l = words(x), r = words(y)
            return !l.isEmpty && l == r ? 1 : 0
        }
        // t309u: one name containing the other ("Step.Jad" / "step.jad依加"), ≥5 chars
        let ca = canonical(primaryArtist(a)), cb = canonical(primaryArtist(b))
        let contains = min(ca.count, cb.count) >= 5 && (ca.contains(cb) || cb.contains(ca)) ? 0.9 : 0
        return max(editSimilarity(a, b), ws(a, b), ws(a.components(separatedBy: ",").reversed().joined(separator: " "), b), contains)
    }
    static func editSimilarity(_ a: String, _ b: String) -> Double {
        let lhs = Array(canonical(primaryArtist(a))), rhs = Array(canonical(primaryArtist(b)))
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        if lhs == rhs { return 1 }
        var previous = Array(0...rhs.count)
        for (i, character) in lhs.enumerated() {
            var current = [i + 1]
            for (j, other) in rhs.enumerated() {
                current.append(min(current[j] + 1, previous[j + 1] + 1,
                                   previous[j] + (character == other ? 0 : 1)))
            }
            previous = current
        }
        return 1 - Double(previous[rhs.count]) / Double(max(lhs.count, rhs.count))
    }

    var isChinese: Bool {
        (title + artist).unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) }
    }
    struct Variant: Equatable, Sendable { let title: String; let artist: String }
    var variants: [Variant] {
        let t = Self.clean(title), a = Self.primaryArtist(artist)
        return ([Variant(title: t, artist: a),
                Variant(title: Self.simplified(t), artist: Self.simplified(a)),
                Variant(title: Self.traditional(t), artist: Self.traditional(a))]
            + (LyricsTrace.legacy ? [] : Self.segments(t).prefix(1).map { Variant(title: $0, artist: a) }))
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
    /// t309u: "Hey Hey You + Angel vs Devil" → ["Hey Hey You", "Angel vs Devil"] (only when there is a separator)
    static func segments(_ title: String) -> [String] {
        let parts = clean(title).components(separatedBy: CharacterSet(charactersIn: "+＋/／|｜&＆"))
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
                    albumKey.isEmpty ? "album:unknown" : "album:" + albumKey]
        return Self.durationBuckets(duration).map { (head + [$0]).joined(separator: "\u{1F}") }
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
        for (i, item) in items.enumerated() {
            let s = text(item)
            guard i < scanLines || lastWasCredit else { out.append(item); continue }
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
            var rest = line[line.index(after: close)...]
            var body = "", words = ""
            var validMarks = true
            var last = start
            while let open = rest.firstIndex(of: "("), let cp = rest[open...].firstIndex(of: ")") {
                let nums = rest[rest.index(after: open)..<cp].split(separator: ",")
                let after = rest.index(after: cp)
                let next = rest[after...].firstIndex(of: "(") ?? rest.endIndex
                let word = String(rest[after..<next])
                rest = rest[next...]
                words += word
                guard nums.count >= 2, let ws = Double(nums[0].trimmingCharacters(in: .whitespaces)),
                      let wd = Double(nums[1].trimmingCharacters(in: .whitespaces)), !word.isEmpty,
                       ws.isFinite, wd.isFinite, ws >= last, wd >= 0,
                       ws + wd <= start + duration else { validMarks = false; continue }
                let we = ws + wd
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

    /// Existing LRC parsing and character timestamps, moved without changing timing behavior.
    static func parseLRC(_ text: String, duration: Double? = nil) -> [LyricLine] {
        let stamp = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[\.:]\d{1,3})?)\]"#)
        let word = try! NSRegularExpression(pattern: #"<(\d{1,3}):(\d{1,2}(?:[\.:]\d{1,3})?)>"#)
        func time(_ minutes: String, _ seconds: String) -> Double? {
            guard let mm = Double(minutes), let ss = Double(seconds.replacingOccurrences(of: ":", with: ".")),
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
            for w in word.matches(in: rawBody, range: NSRange(location: 0, length: wns.length)) {
                body += wns.substring(with: NSRange(location: cursor, length: w.range.location - cursor))
                if let timestamp = time(wns.substring(with: w.range(at: 1)), wns.substring(with: w.range(at: 2))),
                   timestamp >= (marks.last?.time ?? 0) {
                    marks.append(.init(char: body.count, time: timestamp))
                } else { validMarks = false }
                cursor = w.range.location + w.range.length
            }
            body += wns.substring(from: cursor)
            let lead = body.prefix(while: { $0 == " " }).count
            body = body.trimmingCharacters(in: .whitespaces)
            marks = marks.map { .init(char: max(0, min(body.count, $0.char - lead)), time: $0.time) }
            guard !body.isEmpty else { continue }
            let anchors = matches.compactMap { time(ns.substring(with: $0.range(at: 1)), ns.substring(with: $0.range(at: 2))) }
            guard let first = anchors.first else { continue }
            validMarks = validMarks && marks.allSatisfy { $0.time >= first }
            for anchor in anchors {
                let repeatedMarks = validMarks && !marks.isEmpty
                    ? marks.map { LyricLine.Mark(char: $0.char, time: $0.time + anchor - first) } : nil
                out.append((anchor, body, repeatedMarks))
            }
        }
        out.sort { $0.0 < $1.0 }
        out = LyricsCredits.strip(out, text: { $0.1 }, time: { $0.0 })
        if shift != 0 {
            out = out.map { (max(0, $0.0 + shift), $0.1, $0.2?.map { .init(char: $0.char, time: max(0, $0.time + shift)) }) }
        }
        let sorted = out.sorted { $0.0 < $1.0 }
        let recordingEnd = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? .infinity
        return sorted.enumerated().map { index, line in
            let next = sorted.dropFirst(index + 1).first { $0.0 > line.0 }?.0 ?? .infinity
            let valid = line.2?.allSatisfy { $0.time >= line.0 && $0.time <= min(next, recordingEnd) } ?? false
            return LyricLine(id: index, time: line.0, text: line.1, marks: valid ? line.2 : nil)
        }
    }
}

/// 342 (user t1201u): instrumental ("pure music") tracks — the lyric sources answer with a placeholder instead of
/// "no lyrics" (NetEase: "纯音乐，请欣赏" / "此歌曲为没有填词的纯音乐，请您欣赏"; others: "Instrumental", "♪").
/// Treated exactly like no lyrics, so the panel shows the same empty state.
enum InstrumentalLyrics {
    static func isPlaceholder(_ lines: [String]) -> Bool {
        let body = lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !body.isEmpty, body.count <= 3 else { return false }
        return body.allSatisfy(isPlaceholderLine)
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
    static var aliasTolerance: Double { LyricsTrace.legacy ? 2 : 2 }
    static func hasCJK(_ s: String) -> Bool { s.unicodeScalars.contains { (0x3400...0x9FFF).contains($0.value) } }
    static func hasLatin(_ s: String) -> Bool { s.unicodeScalars.contains { ("a"..."z").contains($0) || ("A"..."Z").contains($0) } }
    static func differentScripts(_ a: String, _ b: String) -> Bool {
        (hasCJK(a) && !hasCJK(b) && hasLatin(b)) || (hasCJK(b) && !hasCJK(a) && hasLatin(a))
    }

    func matches(_ query: LyricsQuery, tolerance: Double = LyricsRecord.durationTolerance) -> Bool {
        guard let trackName, let artistName, !LyricsQuery.canonical(query.title).isEmpty else { return false }
        guard LyricsQuery.recordingVersions(title: query.title, album: query.album) ==
              LyricsQuery.recordingVersions(title: trackName, album: albumName) else { return false }
        let qt = LyricsQuery.canonical(query.title), rt = LyricsQuery.canonical(trackName)
        // t295u: bilingual titles ("美好的舊時光 In My Heart" for "In My Heart"): containment is accepted only with a
        // matching artist and a duration within 3s
        let contained = !LyricsTrace.legacy && qt != rt && min(qt.count, rt.count) >= 4 && (rt.contains(qt) || qt.contains(rt))
        if contained && query.duration == nil { return false }
        func within(_ limit: Double) -> Bool {
            guard let expected = query.duration else { return true }
            guard let duration, duration.isFinite, duration > 0 else { return false }
            return abs(duration - expected) <= limit
        }
        guard qt == rt || contained else {
            // t309u: medleys / half-translated titles ("Hey Hey You + Angel vs Devil (Live)" vs
            // "Hey Hey You + 天使与魔鬼的对话 (Live)"): a shared ≥4-char segment, a real duration within 1.5s,
            // and the artist (or a different-script alias)
            guard !LyricsTrace.legacy, query.duration != nil, within(1.5) else { return false }
            let qs = Set((LyricsQuery.segments(query.title).isEmpty ? [query.title] : LyricsQuery.segments(query.title)).map(LyricsQuery.canonical))
            let rs = Set((LyricsQuery.segments(trackName).isEmpty ? [trackName] : LyricsQuery.segments(trackName)).map(LyricsQuery.canonical))
            guard qs.count + rs.count > 2, !qs.isDisjoint(with: rs) else { return false }
            return LyricsQuery.artistSimilarity(artistName, query.artist) >= 0.85 || Self.differentScripts(artistName, query.artist)
        }
        if LyricsQuery.artistSimilarity(artistName, query.artist) >= 0.85 { return within(contained ? min(3, tolerance) : tolerance) }
        // alias path needs a real duration on both sides
        guard !contained, !LyricsTrace.legacy, query.duration != nil, Self.differentScripts(artistName, query.artist) else { return false }
        return within(Self.aliasTolerance)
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
        var untimedFallback: String?
        if let syncedLyrics {
            let lines = LyricsParser.parseLRC(syncedLyrics, duration: duration)
            // 342: NetEase answers instrumentals with a placeholder line ("纯音乐，请欣赏") → same as no lyrics
            if InstrumentalLyrics.isPlaceholder(lines.map(\.text)) { return LyricsResult.none }
            if !lines.isEmpty {
                if let duration, duration.isFinite, duration > 0, lines.contains(where: { $0.time > duration }) {
                    untimedFallback = lines.map(\.text).joined(separator: "\n")
                } else { return .synced(lines) }
            }
        }
        if let untimedFallback { return .plain(untimedFallback) }
        if let text = plainLyrics.map(LyricsCredits.stripPlain)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            if InstrumentalLyrics.isPlaceholder(text.components(separatedBy: .newlines)) { return LyricsResult.none }
            return .plain(text)
        }
        if instrumental == true { return LyricsResult.none }
        return nil
    }
}

public struct LyricsFetch: Codable, Equatable, Sendable {
    public let result: LyricsResult
    public let source: String
    public let recordID: String?
    public let matchedDuration: Double?
    public var isFound: Bool { result != .none }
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
    static let current = 7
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
    private func store(_ entry: LyricsCacheEntry, query: LyricsQuery, generation: UInt64, token: UUID,
                       upgraded: Bool = false) throws -> LyricsCacheEntry {
        let key = query.cacheKey
        guard generation == self.generation, writers[key] == token else { throw CancellationError() }
        // A late foreground completion must not downgrade a word-timed upgrade from its own flight.
        if let current = memory[key], Self.isYRC(current.value), !Self.isYRC(entry.value) { return current }
        memory[key] = entry
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: file(key), options: .atomic)
        } catch { print("[lyrics] cache write failed: \(error.localizedDescription)") }
        if upgraded {
            LyricsTrace.log("repo upgrade \(query.title) → \(entry.value.source)")
            let info: [String: Any?] = ["title": query.title, "artist": query.artist, "album": query.album ?? "",
                                        "duration": query.duration ?? -1,
                                        "entry": try? JSONEncoder().encode(entry)]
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
            // t309u: when line-level lyrics win the race, a later NetEase YRC answer upgrades the cache
            // (memory + disk + LyricsStore via notification); it is used the next time the panel loads
            let value = try await Self.fetch(query, client: client, foreground: foreground, upgrade: { better in
                let entry = LyricsCacheEntry(version: LyricsCacheEntry.current, savedAt: now(), value: better)
                _ = try? await self.store(entry, query: query, generation: generation, token: token, upgraded: true)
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
        return try store(entry, query: query, generation: generation, token: token)
    }

    private static func request(_ host: String, _ path: String, _ items: [URLQueryItem],
                                client: LyricsHTTPClient, foreground: Bool) async throws -> (Data, Int) {
        var components = URLComponents(string: host + path)!
        components.queryItems = items
        var request = URLRequest(url: components.url!, timeoutInterval: LyricsHTTPClient.longTimeout)
        request.setValue("Vinyl/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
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
        request.setValue("Vinyl/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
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
        func score(_ record: LyricsRecord) -> Double {
            var score = LyricsQuery.artistSimilarity(record.artistName ?? "", query.artist) * 1000
            if case .synced = record.result { score += 20 }
            if record.result == LyricsResult.none { score -= 100 }
            if let album = query.album, LyricsQuery.canonical(record.albumName ?? "") == LyricsQuery.canonical(album) {
                score += 5
            }
            if let expected = query.duration, let actual = record.duration { score -= abs(actual - expected) }
            return score
        }
        let candidates = records.filter { $0.matches(query, tolerance: tolerance) && $0.result != nil }
        let album = query.album.map(LyricsQuery.canonical) ?? ""
        let exactAlbum = candidates.filter {
            !album.isEmpty && LyricsQuery.canonical($0.albumName ?? "") == album
        }
        return (exactAlbum.isEmpty ? candidates : exactAlbum).sorted { score($0) > score($1) }.first
    }

    private static func hit(_ record: LyricsRecord, source: String) -> LyricsFetch? {
        guard let result = record.result else { return nil }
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
    static func isYRC(_ f: LyricsFetch) -> Bool {
        guard f.source == yrcSource, isFullSynced(f), case .synced(let lines) = f.result else { return false }
        return lines.contains { ($0.marks?.count ?? 0) >= 2 }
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
        let gets: [Job] = query.variants.map { variant in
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
                if !record.matches(query) { LyricsTrace.why("\(query.title): LRCLIB/get rejected — \(record.rejection(query))") }
                else if record.result == nil { LyricsTrace.why("\(query.title): LRCLIB/get record has no lyrics") }
                return record.matches(query) ? hit(record, source: "LRCLIB/get") : nil
            }
        }
        let (got, getFailure) = try await firstHit(gets)
        if let got { return got }
        // A failing /get (offline, 5xx, bad JSON) means LRCLIB is unusable right now: skip the searches, as before.
        if let getFailure { throw getFailure }
        var searches = query.variants.map {
            [URLQueryItem(name: "track_name", value: $0.title), .init(name: "artist_name", value: $0.artist)]
        }
        searches += query.variants.map(\.title).reduce(into: [String]()) {
            if !$0.contains($1) { $0.append($1) }
        }.map { [URLQueryItem(name: "track_name", value: $0)] }
        let jobs: [Job] = searches.map { items in {
            guard let data = try await lrclib("search", items, client: client, foreground: foreground) else { return nil }
            let records = try JSONDecoder().decode([LyricsRecord].self, from: data)
            let pick = selected(records, query, tolerance: searchTolerance).flatMap { hit($0, source: "LRCLIB/search") }
            if pick == nil {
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

    /// t287u: LRCLIB and (for Chinese titles) NetEase race in parallel. A synced LRCLIB answer wins at once; a synced
    /// NetEase answer waits `preferenceGrace` for LRCLIB to keep the old preference order; otherwise synced beats plain.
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
        if let netease, let upgrade, !isYRC(result) {
            Task.detached(priority: .utility) {
                if let n = try? await netease.value, isYRC(n) { await upgrade(n) }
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
                if let n = best[.netease], isYRC(n) { group.cancelAll(); return n }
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
            if !all.contains(where: { $0.record.matches(query, tolerance: searchTolerance) }) {
                LyricsTrace.why("\(query.title): NetEase '\(variant.title) \(variant.artist)' → \(all.count) songs, none match \(all.prefix(3).map { "\($0.name)/\($0.record.artistName ?? ""): \($0.record.rejection(query))" })")
            }
            let album = query.album.map(LyricsQuery.canonical) ?? ""
            let candidates = all.filter { $0.record.matches(query, tolerance: searchTolerance) }
            let exactAlbum = candidates.filter {
                !album.isEmpty && LyricsQuery.canonical($0.album?.name ?? "") == album
            }
            let songs = (exactAlbum.isEmpty ? candidates : exactAlbum).sorted {
                let a = LyricsQuery.artistSimilarity($0.record.artistName ?? "", query.artist)
                let b = LyricsQuery.artistSimilarity($1.record.artistName ?? "", query.artist)
                if a != b { return a > b }
                // t295u: same album breaks ties (studio vs live / compilation copies)
                let aa = !album.isEmpty && LyricsQuery.canonical($0.album?.name ?? "") == album
                let ba = !album.isEmpty && LyricsQuery.canonical($1.album?.name ?? "") == album
                if aa != ba { return aa }
                return abs($0.duration / 1000 - (query.duration ?? $0.duration / 1000)) <
                       abs($1.duration / 1000 - (query.duration ?? $1.duration / 1000))
            }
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
                        guard LyricsParser.parseLRC(raw).isEmpty else { return nil }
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
