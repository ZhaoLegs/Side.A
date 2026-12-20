#!/usr/bin/env python3
"""Run the shelf's release grouping against synthetic albums and an optional local feed."""
import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
model = (root / "Side.A/Side.A/Model.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
block = motion.block
cache = block(library, "private final class HomeAlbumItemsCache")
refresh = block(cache, "if key != nextKey")
assert refresh.index("let scoped = HomeFollowFilter.scoped") < refresh.index("distinctReleases(scoped, pinnedIDs: pinnedIDs, aliases: aliases")
assert "prepare(releases, aliases: aliases)" in refresh
assert "let sort:" not in block(cache, "private struct Key:"), "changing sort should not repeat release grouping"
assert "let pinnedIDs: Set<String>" in block(cache, "private struct Key:"), "pin changes invalidate the grouping"

search = block(library, "enum SearchSoloAlbums")
aliases = "\nenum SearchSoloAlbums {\n" + "\n".join(block(search, marker) for marker in [
    "static func normalize(", "static func artistAliases(", "static func isCollaboration(",
    "static func hasFeaturedGuest(", "static func isSplit(",
]) + "\n}\n"
swift = r"""
import Foundation
import CoreGraphics
""" + block(model, "enum HomeFeed") + aliases + r"""
struct Artwork {
    let maximumWidth, maximumHeight: Int
    let backgroundColor, primaryTextColor, secondaryTextColor, tertiaryTextColor, quaternaryTextColor: CGColor?
    init(_ values: [String: Any]) {
        maximumWidth = values["width"] as? Int ?? 0
        maximumHeight = values["height"] as? Int ?? 0
        func color(_ key: String) -> CGColor? {
            guard let hex = values[key] as? String, let rgb = Int(hex, radix: 16) else { return nil }
            return CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        backgroundColor = color("bgColor")
        primaryTextColor = color("textColor1")
        secondaryTextColor = color("textColor2")
        tertiaryTextColor = color("textColor3")
        quaternaryTextColor = color("textColor4")
    }
}
struct Album {
    let id: String, title: String, artistName: String, releaseDate: Date?, trackCount: Int
    let upc: String?, playParameters: [String: String]?, artistID: String?
    let artwork: Artwork?
}
enum MusicCollection {
    case album(Album, catalog: Bool)
    case playlist(String)
    var id: String {
        switch self {
        case .album(let a, _): return "album-\(a.id)"
        case .playlist(let id): return "playlist-\(id)"
        }
    }
    var title: String { if case .album(let a, _) = self { return a.title }; return "" }
    var artist: String { if case .album(let a, _) = self { return a.artistName }; return "" }
    var catalogArtistID: String? { if case .album(let a, _) = self { return a.artistID }; return nil }
    var releaseDate: Date? { if case .album(let a, _) = self { return a.releaseDate }; return nil }
""" + "\n".join(block(store, marker) for marker in [
    "var homeAlbumRelease:", "struct HomeCoverStamp:", "var homeCoverStamp:", "var searchReleaseIdentityKeys:"
]) + r"""
}
""" + block(cache, "private func distinctReleases(").replace("private ", "") + r"""
let date = Date(timeIntervalSince1970: 86400)
func copy(_ id: String, _ title: String = "Record", artist: String = "Band", tracks: Int = 10,
          released: Date? = date, upc: String? = nil, catalogID: String? = nil, artistID: String? = nil,
          artwork: Artwork? = nil) -> MusicCollection {
    .album(Album(id: id, title: title, artistName: artist, releaseDate: released, trackCount: tracks,
                 upc: upc, playParameters: catalogID.map { ["catalogId": $0] }, artistID: artistID, artwork: artwork), catalog: catalogID == nil)
}
func visible(_ items: [MusicCollection], pinned: Set<String> = [], ownership: [String: Set<String>] = [:]) -> [MusicCollection] {
    let aliases = SearchSoloAlbums.artistAliases(in: items, query: "", preferredChinese: true, artistIDsByCollection: ownership)
    return distinctReleases(items, pinnedIDs: pinned, aliases: aliases, artistOwnership: ownership)
}
func check(_ items: [MusicCollection], pinned: Set<String> = [], ownership: [String: Set<String>] = [:], expected: [String], _ why: String) {
    let shelf = visible(items, pinned: pinned, ownership: ownership)
    let actual = shelf.map(\.id)
    precondition(actual == expected, "\(why): \(actual) expected \(expected)")
    precondition(visible(shelf, pinned: pinned, ownership: ownership).map(\.id) == actual, "unstable shelf: \(why)")
}
let variants = [
    copy("short", tracks: 1, released: nil), copy("deluxe", "Record (Deluxe)"), copy("live", "Record (Live)"),
    copy("mix", "Record (Remix)"), copy("other", artist: "Another Band"), MusicCollection.playlist("short"),
    copy("full", "RÉCORD", artist: " band ", tracks: 14, upc: "123"),
    copy("later", tracks: 14, released: date.addingTimeInterval(86400), upc: "456"), copy("unknown", tracks: 0)
]
let trailing = ["album-deluxe", "album-live", "album-mix", "album-other", "playlist-short"]
check(variants, expected: ["album-full"] + trailing, "prefer first full copy without moving its group")
check(variants, pinned: ["album-short"], expected: ["album-short"] + trailing, "honor a pinned subset")
check(variants, pinned: ["album-later"], expected: ["album-later"] + trailing, "honor a later pinned copy")
check([copy("empty1", ""), copy("empty2", ""), copy("empty3", artist: ""), copy("empty4", artist: "")],
      expected: ["album-empty1", "album-empty2", "album-empty3", "album-empty4"], "ignore missing names")

// Strong IDs join bilingual metadata, even when only a library subset is saved.
let linked = [copy("saved", "唱片", artist: "乐队", tracks: 1, catalogID: "full"),
              copy("second", "Single"), copy("full", upc: "123"),
              copy("reissue", "Other title", artist: "Localized", tracks: 16, upc: "123")]
check(linked, expected: ["album-reissue", "album-second"], "catalog ID then UPC, preserving source order")
check(linked, pinned: ["album-saved"], expected: ["album-saved", "album-second"], "pin survives two links")
let bridge = [copy("a", "A", tracks: 2, upc: "123"), copy("b", "B", tracks: 16),
              copy("third", "Third"), copy("c", "C", tracks: 5, released: nil, upc: "123", catalogID: "b")]
check(bridge, expected: ["album-b", "album-third"], "late bridge joins earlier UPC and catalog groups")
check(bridge, pinned: ["album-c"], expected: ["album-c", "album-third"], "a bridge can itself be pinned")
let ties = [copy("a", "A", tracks: 2, upc: "123"), copy("b", "B", tracks: 16),
            copy("a-full", "A", tracks: 16), copy("bridge", "C", upc: "123", catalogID: "b")]
check(ties, expected: ["album-b"], "tie goes to the earliest full copy, independent of group order")
check(ties, pinned: ["album-a-full", "album-b"], expected: ["album-b"], "first pin wins a late merge")
check([], expected: [], "empty input")
let localized = [copy("seed", "Seed", artist: "Jay Chou", upc: "987"),
                 copy("same", "Seed", artist: "周杰伦", upc: "987"),
                 copy("small", "專輯", artist: "周杰倫", tracks: 2), copy("all", "专辑", artist: "Jay Chou"),
                 copy("live2", "專輯 (Live)", artist: "周杰伦"), copy("duet", "专辑", artist: "Jay Chou & Guest")]
check(localized, expected: ["album-seed", "album-all", "album-live2", "album-duet"], "verified aliases, script variants and intact credits")
check(localized, pinned: ["album-small"], expected: ["album-seed", "album-small", "album-live2", "album-duet"], "localized pin")
check([copy("a", artistID: "1"), copy("x"), copy("b", artistID: "2"), copy("c", artistID: "1")],
      expected: ["album-a", "album-x", "album-b"], "unknown credit cannot bridge namesakes")
check([copy("a", artistID: "1"), copy("b")], ownership: ["album-b": ["2"]],
      expected: ["album-a", "album-b"], "follow ownership protects a different artist")
check([copy("a", "   "), copy("b", "   "), copy("c", artist: " "), copy("d", artist: " ")],
      expected: ["album-a", "album-b", "album-c", "album-d"], "ignore blank names")
check([copy("a", "专辑", artist: "Jay Chou"), copy("b", "专辑", artist: "周杰伦")],
      expected: ["album-a", "album-b"], "no alias inferred from title alone")
let metadata: [String: Any] = ["width": 800, "height": 800, "bgColor": "112233", "textColor1": "121212",
                               "textColor2": "221122", "textColor3": "00ff00", "textColor4": "0000ff"]
let cover = Artwork(metadata)
let singles = [copy("ep", "Episode 2 - EP", tracks: 3, artwork: cover),
               copy("single", "Episode 2 - Single", tracks: 3, artwork: cover),
               copy("different", "Episode 2 - Single", artist: "Other", tracks: 3, artwork: cover)]
check(singles, expected: ["album-ep", "album-different"], "same artwork and count, different distribution suffix")
check(singles, pinned: ["album-single"], expected: ["album-single", "album-different"], "pin survives matching artwork")
check([copy("a", "Test Part 2 - Single", artwork: cover), copy("b", "Test, Pt. 2 - Single", artwork: cover),
       copy("c", "Test Pt. 1 - Single", artwork: cover)], expected: ["album-a", "album-c"], "retain part number")
check([copy("a", "Test Pt. 2 - Single", tracks: 2, artwork: cover),
       copy("b", "Test, Pt. 2 - Single", tracks: 3, artwork: cover),
       copy("c", "Test Part 2 - Single", tracks: 4, artwork: cover)],
      expected: ["album-a", "album-b", "album-c"], "retain different track counts even when only punctuation differs")
check([copy("a", "Test (Remix) [feat. One] - Single", artwork: cover),
       copy("b", "Test (feat. One) [Remix] - Single", artwork: cover),
       copy("c", "Test (Remix) [feat. Two] - Single", artwork: cover),
       copy("d", "Test (feat. One) [Club Remix] - Single", artwork: cover),
       copy("e", "Test (Live) - Single", artwork: cover), copy("f", "Test (Video) - Single", artwork: cover)],
      expected: ["album-a", "album-c", "album-d", "album-e", "album-f"], "retain different guest, mix, video and live recording")
check([singles[0], copy("b", "Episode 2 - Single", tracks: 2, artwork: cover)],
      expected: ["album-ep", "album-b"], "different track count")
for key in metadata.keys {
    var values = metadata
    values.removeValue(forKey: key)
    check([singles[0], copy("b", "Episode 2 - Single", tracks: 3, artwork: Artwork(values))],
          expected: ["album-ep", "album-b"], "missing \(key)")
    values[key] = key == "width" || key == "height" ? 801 as Any : "0000fe" as Any
    check([singles[0], copy("b", "Episode 2 - Single", tracks: 3, artwork: Artwork(values))],
          expected: ["album-ep", "album-b"], "different \(key)")
}
if CommandLine.arguments.count > 1 {
    let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
    let rows = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withFullDate]
    let records = rows.compactMap { row -> MusicCollection? in
        guard let album = row["album"] as? [String: Any], let catalog = album["_1"] as? Bool,
              let item = album["_0"] as? [String: Any], let id = item["id"] as? String,
              let a = item["attributes"] as? [String: Any], let title = a["name"] as? String,
              let artist = a["artistName"] as? String else { return nil }
        let date = (a["releaseDate"] as? String).flatMap { formatter.date(from: $0) }
        let parameters = a["playParams"] as? [String: Any]
        return copy(id, title, artist: artist, tracks: a["trackCount"] as? Int ?? 0, released: date,
                    upc: a["upc"] as? String, catalogID: catalog ? nil : parameters?["catalogId"] as? String,
                    artwork: (a["artwork"] as? [String: Any]).map(Artwork.init))
    }
    let shelf = visible(records)
    precondition(!shelf.isEmpty && visible(shelf).map(\.id) == shelf.map(\.id))
    let keys = shelf.flatMap { Set($0.homeAlbumRelease?.identifiers ?? []) }
    precondition(Set(keys).count == keys.count, "visible copies still share release links")
    print("Local feed: \(records.count) albums, \(shelf.count) visible, \(records.count - shelf.count) duplicates")
}
print("PASS: complete and pinned copies, stable order, separate editions, bilingual links and idempotence")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-display-") as directory:
    source = Path(directory) / "main.swift"
    source.write_text(swift)
    subprocess.run(["xcrun", "swift", str(source), *sys.argv[1:]], check=True)
