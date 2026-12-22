#!/usr/bin/env python3
"""Compile production home ordering and verify its alphabet rail never regresses."""
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

def block(source, marker):
    return motion.block(source, marker).replace("private ", "")

production = "\n".join(block(library, marker) for marker in [
    "private enum HomeAlbumScope", "private enum HomeAlbumSort", "private final class HomeAlbumItemsCache",
    "private final class HomeSortTimelineCache", "struct HomeTimelineNode",
])
if "private struct HomeAlphabeticalKey" in library:
    production += "\n" + block(library, "private struct HomeAlphabeticalKey")
production += "\nenum LibraryView {\n" + block(library, "private static var currentConnectionMonth:") + "\n}\n"
production += "\nenum HomeOrder {\n" + block(store, "static func newestFirst") + "\n}\n"
production += "\n" + block(store, "enum HomeFollowFilter")
search_helpers = block(library, "enum SearchSoloAlbums")
# Home ordering consumes aliases, not search filtering, ranking or album merging.
production += "\nenum SearchSoloAlbums {\n" + "\n".join(block(search_helpers, marker) for marker in [
    "static func normalize(", "static func artistAliases(", "static func isCollaboration(",
    "static func hasFeaturedGuest(", "static func isSplit(",
]) + "\n}\n"
artist_label_argument = ", artistName: cache.artistName(for: $0)" if "func artistName(for collection:" in library else ""
swift = r"""
import Foundation
enum AppLanguage { static var resolved = "zh-Hans" }
var groupingReads = 0
struct MusicCollection {
    let id: String
    var isPersonalMix = false
    var isStation = false
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
    var title: String
    var artist: String
    var releaseDate: Date?
    var libraryAddedDate: Date?
    var sharedReleaseKeys: [String] = []
    var homeAlbumRelease: (tracks: Int, identifiers: [String])? { groupingReads += 1; return (0, [id]) }
    var catalogArtistID: String? { nil }
    var homeCoverStamp: Int? { nil }
    var searchReleaseIdentityKeys: [String] { ["album-" + id] + sharedReleaseKeys }
    var searchIdentityKeys: [String] { [id] }
}
enum HomeFeed {
    static func albumTitleArtistKey(title: String, artist: String) -> String { title + "|" + artist }
}
""" + production + r"""
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
let cache = HomeAlbumItemsCache()
let labels = HomeSortTimelineCache()
let names = ["Zebra", "陈奕迅", "田馥甄", "Taylor Swift", "Céline Dion", "Ａdele",
             "a-ha", "周杰伦", "坂本龍一", "태연", "123 Band"]
let date = Date(timeIntervalSince1970: 1000)
let items = names.enumerated().map {
    MusicCollection(id: "\($0.offset)", title: $0.element, artist: $0.element,
                    releaseDate: date, libraryAddedDate: date)
}
func sections(_ ordered: [MusicCollection], sort: HomeAlbumSort) -> [String] {
    ordered.map { labels.label(for: $0, sort: sort""" + artist_label_argument + r""") ?? "?" }
}
func rank(_ section: String) -> Int {
    section == "#" ? 91 : Int(section.unicodeScalars.first!.value)
}
func monotonic(_ sequence: [String]) -> Bool {
    zip(sequence, sequence.dropFirst()).allSatisfy { rank($0) <= rank($1) }
}
for (revision, sort) in [HomeAlbumSort.artist, .title].enumerated() {
    let ordered = cache.items(source: items, sort: sort, revision: revision)
    let letters = sections(ordered, sort: sort)
    check(monotonic(letters), "\(sort) must use the same Latin/pinyin A-Z rule as its rail: \(letters)")
    check(ordered.last?.artist == "123 Band", "nonalphabetic names belong to the final # group")
    check(letters.contains("C") && letters.contains("T") && letters.contains("Z"),
          "Chinese, accented and full-width names must retain their existing alphabet labels")
}
let reads = groupingReads
for sort in [HomeAlbumSort.artist, .year, .addedDate, .title, .title] {
    let changed = cache.items(source: items, sort: sort, revision: 1)
    check(groupingReads == reads, "sort must reuse grouped releases")
    let fresh = HomeAlbumItemsCache().items(source: items, sort: sort, revision: 1)
    check(changed.map(\.id) == fresh.map(\.id), "reused keys must match a fresh sort")
    groupingReads = reads
}
let numeric = [MusicCollection(id: "10", title: "Album 10", artist: "Artist", releaseDate: nil, libraryAddedDate: nil),
               MusicCollection(id: "2", title: "Album 2", artist: "Artist", releaseDate: nil, libraryAddedDate: nil)]
check(HomeAlbumScope(rawValue: "recommended") == nil, "Removed scopes fall back to All")
let radio = MusicCollection(id: "station", isStation: true, title: "Discovery Station", artist: "Apple Music",
                            releaseDate: nil, libraryAddedDate: nil)
let mixes = [radio] + ["Z", "A"].map {
    MusicCollection(id: "mix-" + $0, isPersonalMix: true, title: $0, artist: "Apple Music",
                    releaseDate: nil, libraryAddedDate: nil)
}
for sort in [HomeAlbumSort.addedDate, .artist, .title, .year] {
    let albums = HomeAlbumItemsCache().items(source: items, sort: sort, revision: 2)
    let shelf = cache.items(source: mixes + items, sort: sort, revision: 3, pinnedIDs: [items[0].id]) { releases in
        check(!releases.contains(where: \.isPersonalRecommendation), "Stations and mixes must not merge into ordinary singles")
        return releases
    }
    check(shelf.map(\.id) == (mixes + albums).map(\.id), "Mixes keep Apple order ahead of the sorted releases")
    let nodes = labels.nodes(for: shelf, sort: sort, revision: 3, artistName: { $0.artist })
    check(nodes.first?.collectionID == mixes.first?.id && nodes.dropFirst().first?.firstIndex == mixes.count,
          "The timeline must reach the first mix and the first album separately")
}
check(cache.items(source: mixes + items, sort: .title, revision: 3, followedArtistNames: ["a": "Apple Music"],
                  scope: .followed).isEmpty, "Artist-only scope excludes mixes even if a name matches")
check(cache.items(source: numeric, sort: .title, revision: 20).map(\.id) == ["2", "10"],
      "natural numeric title order must remain intact")
var newer = items[1]
newer.libraryAddedDate = Date(timeIntervalSince1970: 3000)
newer.releaseDate = Date(timeIntervalSince1970: 500)
var older = items[0]
older.libraryAddedDate = Date(timeIntervalSince1970: 1000)
older.releaseDate = Date(timeIntervalSince1970: 2000)
var unknown = items[2]
unknown.libraryAddedDate = nil
unknown.releaseDate = Date(timeIntervalSince1970: 4000)
let mixed = [older, unknown, newer]
let calendar = Calendar(identifier: .gregorian)
let month = calendar.dateComponents([.year, .month], from: Date())
var secondDay = items[3]
secondDay.libraryAddedDate = calendar.date(from: DateComponents(year: month.year, month: month.month, day: 2))!
let byAddition = cache.items(source: mixed + [secondDay], sort: .addedDate, revision: 21)
check(byAddition.map(\.id) == [secondDay.id, unknown.id, newer.id, older.id],
      "missing addition dates must sort at the start of the connection month, after the second day")
check(labels.label(for: unknown, sort: .addedDate) == String(format: "%04d.%02d", month.year!, month.month!),
      "missing addition dates must use the connection month on the rail, never the release date")
check(cache.items(source: mixed, sort: .year, revision: 22).map(\.id) == [unknown.id, older.id, newer.id],
      "release sorting must use actual newest-to-oldest release dates")
let ties = cache.items(source: items, sort: .year, revision: 23)
check(monotonic(sections(ties, sort: .artist)), "equal release dates must use the same artist A-Z tie-breaker")
let firstPage = [items[0], items[5]]
_ = cache.items(source: firstPage, sort: .artist, revision: 24)
let refreshed = cache.items(source: firstPage + [items[1]], sort: .artist, revision: 25)
check(sections(refreshed, sort: .artist) == ["A", "C", "Z"],
      "a late Chinese artist must merge into C instead of being appended beyond Z")
check(cache.items(source: firstPage.reversed(), sort: .artist, revision: 24).count == 2,
      "new revision snapshots must invalidate the sort cache")

let bilingual = [
    MusicCollection(id: "catalog-jay", title: "Record 1", artist: "Jay Chou",
                    releaseDate: date, libraryAddedDate: date, sharedReleaseKeys: ["jay-release"]),
    MusicCollection(id: "library-jay", title: "Record 2", artist: "周杰伦",
                    releaseDate: date, libraryAddedDate: date, sharedReleaseKeys: ["jay-release"]),
    MusicCollection(id: "zebra", title: "Record 3", artist: "Zebra",
                    releaseDate: date, libraryAddedDate: date)
]
for language in ["zh-Hans", "zh-Hant"] {
    AppLanguage.resolved = language
    let ordered = cache.items(source: bilingual, sort: .artist, revision: 40)
    check(ordered.map(\.id) == ["zebra", "catalog-jay", "library-jay"],
          "\(language) must sort both Jay Chou credits using 周杰伦 pinyin after Zebra")
    check(sections(ordered, sort: .artist) == ["Z", "Z", "Z"],
          "\(language) artist rail must agree with the Chinese sorting names")
}
for language in ["en", "ja", "ko", "es", "fr", "de"] {
    AppLanguage.resolved = language
    let ordered = cache.items(source: bilingual, sort: .artist, revision: 40)
    check(ordered.map(\.id) == ["catalog-jay", "library-jay", "zebra"],
          "\(language) must sort both Chinese and English credits under Jay Chou without changing data revision")
    check(sections(ordered, sort: .artist) == ["J", "J", "Z"],
          "\(language) artist rail must switch back to J with the shelf")
}
AppLanguage.resolved = "zh-Hans"
let englishOnly = [MusicCollection(id: "owned-jay", title: "Record", artist: "Jay Chou",
                                   releaseDate: date, libraryAddedDate: date)]
_ = cache.items(source: englishOnly, sort: .artist, revision: 41,
                followedArtistNames: ["jay-id": "周杰伦"],
                artistOwnership: ["owned-jay": ["jay-id"]])
check(cache.artistName(for: englishOnly[0]) == "周杰伦",
      "authoritative followed artist IDs must supply Chinese names without needing a library copy")
let collaborations = bilingual + [
    MusicCollection(id: "jay-guest", title: "Duet", artist: "Jay Chou & Guest",
                    releaseDate: date, libraryAddedDate: date),
    MusicCollection(id: "tribute", title: "Tribute", artist: "Jay Chou Tribute Band",
                    releaseDate: date, libraryAddedDate: date)
]
_ = cache.items(source: collaborations, sort: .artist, revision: 42)
check(cache.artistName(for: collaborations[3]) == "周杰伦 & Guest",
      "a collaboration led by Jay Chou must share the Chinese primary artist initial")
check(cache.artistName(for: collaborations[4]) == "Jay Chou Tribute Band",
      "partial names must never merge an unrelated tribute artist")
if CommandLine.arguments.count > 1 {
    let data = try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let rows = try! JSONSerialization.jsonObject(with: data) as! [[String: Any]]
    let realItems = rows.compactMap { row -> MusicCollection? in
        guard let album = row["album"] as? [String: Any],
              let item = album["_0"] as? [String: Any],
              let attributes = item["attributes"] as? [String: Any],
              let id = item["id"] as? String,
              let title = attributes["name"] as? String,
              let artist = attributes["artistName"] as? String else { return nil }
        var keys = [String]()
        if let upc = attributes["upc"] as? String { keys.append("album-upc-" + upc) }
        if let parameters = attributes["playParams"] as? [String: Any],
           let catalogID = parameters["catalogId"] as? String { keys.append("album-" + catalogID) }
        return MusicCollection(id: id, title: title, artist: artist, releaseDate: nil, libraryAddedDate: nil,
                               sharedReleaseKeys: keys)
    }
    check(!realItems.isEmpty, "real iPhone cache must supply actual album metadata")
    for (revision, sort) in [HomeAlbumSort.artist, .title].enumerated() {
        let ordered = cache.items(source: realItems, sort: sort, revision: 50 + revision)
        let letters = sections(ordered, sort: sort)
        check(monotonic(letters), "real iPhone cache must have continuous \(sort) alphabet groups")
        let groups = letters.enumerated().filter { $0.offset == 0 || letters[$0.offset - 1] != $0.element }.map(\.element)
        print("Real iPhone cache: \(realItems.count) albums / \(sort) groups \(groups.joined(separator: " → "))")
    }
    let jay = realItems.filter { ["Jay Chou", "周杰伦", "周杰倫"].contains($0.artist) }
    check(jay.count > 3, "real catalog fixture must contain the previously missing Jay Chou releases")
    for language in ["zh-Hans", "zh-Hant", "en", "ja", "ko", "es", "fr", "de"] {
        AppLanguage.resolved = language
        _ = cache.items(source: realItems, sort: .artist, revision: 60)
        let initials = Set(sections(jay, sort: .artist))
        let expected = language.hasPrefix("zh") ? "Z" : "J"
        check(initials == [expected], "\(language): all actual Jay Chou catalog/library copies must use \(expected)")
        print("Real iPhone cache: \(language) / \(jay.count) Jay Chou albums → \(initials.sorted())")
    }
}
if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
print("PASS: multilingual artist/title A-Z, natural numbers, actual dates, missing dates, ties and late-data merging")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-sort-order-") as temp:
    folder = Path(temp)
    source = folder / "main.swift"
    source.write_text(swift)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", str(source), "-o", str(binary)], check=True)
    subprocess.run([str(binary)] + sys.argv[1:], check=True)
