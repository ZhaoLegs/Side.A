#!/usr/bin/env python3
"""Exercise the home timeline's real display decisions across loading and resume."""
import importlib.util
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
store = (root / "Vinyl/Vinyl/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location(
    "motion", Path(__file__).with_name("check-crate-motion.py")
)
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

def block(marker):
    return motion.block(source, marker).replace("private ", "")

production = block("struct HomeTimelineNode") + "\n" + block("private enum HomeAlbumSort") + "\n" + block("private final class HomeSortTimelineCache")
production += "\n" + block("private struct HomeAlphabeticalKey")
production += "\n" + block("private struct HomeSearchFollowRefresh")
production += "\n" + block("private final class HomeAlbumItemsCache")
production += "\n" + motion.block(store, "enum HomeFollowFilter")
search_helpers = block("private enum SearchSoloAlbums")
# Home ordering consumes aliases, not search filtering, ranking or album merging.
production += "\nenum SearchSoloAlbums {\n" + "\n".join(
    motion.block(search_helpers, marker).replace("private ", "") for marker in [
        "static func normalize(", "static func artistAliases(", "static func isCollaboration(",
        "static func hasFeaturedGuest(", "static func isSplit(",
    ]
) + "\n}\n"
members = block("private var homeSortTimelineValue: String?")
if "private var homeSortTimelineVisible: Bool" in source:
    members += "\n" + block("private var homeSortTimelineVisible: Bool")
else:
    members += "\nvar homeSortTimelineVisible = false"
if "private var homeSortTimelineReady: Bool" in source:
    members += "\n" + block("private var homeSortTimelineReady: Bool")
if "private var homeSortTimelineCollection: MusicCollection?" in source:
    members += "\n" + block("private var homeSortTimelineCollection: MusicCollection?")
if "private var homeSortTimelineItems: [MusicCollection]" in source:
    members += "\n" + block("private var homeSortTimelineItems: [MusicCollection]")

timeline = motion.block(source, "private var homeSortTimeline: some View")
condition = re.search(r"\.opacity\((.*?) \? 1 : 0\)", timeline).group(1)
position = motion.block(source, "private var homeCDPositionIndicator: some View")
position = position.split("{", 1)[1].split("return ZStack", 1)[0]

harness = r"""
import Foundation
enum AppLanguage { static var resolved = "zh-Hans" }
enum HomeFeed {
    static func albumTitleArtistKey(title: String, artist: String) -> String { title + "|" + artist }
}
enum Tab { case library, favorites }
struct Zoom {
    var tab = Tab.library
    var inlineSearch = false
    var presented = false
    var homeCratePreview = true
}
struct Music {
    var isLoading = false
    var isConnecting = false
    var isRefreshingFollowedHome = false
    var lastPlayedAlbum: Selection?
}
struct MusicCollection {
    var id: String
    var title = "Album"
    var artist = "Artist"
    var libraryAddedDate: Date?
    var releaseDate: Date?
    var sharedReleaseKeys: [String] = []
    var catalogArtistID: String? { nil }
    var searchReleaseIdentityKeys: [String] { [id] + sharedReleaseKeys }
    var searchIdentityKeys: [String] { [id] }
}
struct Selection {
    var id: String
    func index(in items: [MusicCollection]) -> Int? { items.firstIndex { $0.id == id } }
}
enum DemoMode { static let enabled = false }
""" + production + r"""
final class Home {
    var zm = Zoom()
    var music = Music()
    var homeItems = [MusicCollection]()
    var homeAlbumSort = HomeAlbumSort.year
    var homeSortTimelineCache = HomeSortTimelineCache()
    var homeAlbumItemsCache = HomeAlbumItemsCache()
    var homeCrateLoading = false
    var homeCrateFadingOut = false
    var homeCrateFilterTransition = false
    var homeSearchFollowRefresh = HomeSearchFollowRefresh()
    var homeCrateFadingItems = [MusicCollection]()
    var homeCrateFadingSort = HomeAlbumSort.year
    var caseRowReady = false
    var homeCrateSnapshotReady = false
    var homeCrateContentReady = false
    var focusCrateID: String?
    var focusHomeID: String?
    var cratePlaybackSelection: Selection?
    var suggestedCollection: MusicCollection? {
        homeItems.first { $0.id == focusCrateID } ?? homeItems.first
    }
""" + members + r"""
    var displayed: Bool { """ + condition + r""" }
    var thumbOffset: CGFloat {
""" + position + r"""
        return offset
    }
}
var failures = [String]()
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { failures.append(message) }
}
func album(_ id: String, year: Int?) -> MusicCollection {
    var value = MusicCollection(id: id)
    value.releaseDate = year.flatMap {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: $0, month: 6, day: 1))
    }
    return value
}

let home = Home()
home.homeItems = [album("a", year: 2020), album("b", year: 2021), album("c", year: 2022)]
home.music.isConnecting = true
home.music.isLoading = true
check(home.displayed, "cached timeline must show before startup data and artwork finish")
home.caseRowReady = true
home.homeCrateSnapshotReady = true
home.homeCrateContentReady = true
home.music.isConnecting = false
home.music.isLoading = false
check(home.displayed, "an idle home must show the timeline without requiring a swipe")
home.focusCrateID = "b"
check(home.homeSortTimelineValue == "2021", "the number must describe the focused CD")
check(abs(home.thumbOffset - 52) < 0.001, "the thumb must follow the focused CD")
home.music.isRefreshingFollowedHome = true
home.homeCrateLoading = true
check(home.displayed, "a foreground data refresh must retain the timeline")
check(home.homeSortTimelineValue == "2021", "a foreground refresh must retain its date")
home.homeItems.append(album("d", year: 2023))
check(home.displayed, "receiving another page must not hide the timeline")
check(home.homeSortTimelineValue == "2021", "receiving another page must retain focused identity")
check(abs(home.thumbOffset - 104.0 / 3) < 0.001, "new pages must correct the thumb to the updated count")
home.homeCrateFilterTransition = true
home.homeCrateFadingOut = true
home.homeCrateFadingItems = home.homeItems
home.homeCrateFadingSort = .year
home.homeAlbumSort = .title
check(!home.displayed, "an explicit filter change must fade out both the date and position rail")
check(home.homeSortTimelineValue == "2021", "fade-out must retain the previous label until it is invisible")
home.homeCrateFadingOut = false
home.homeCrateFilterTransition = false
check(home.displayed && home.homeSortTimelineValue == "A", "prepared filter results must reveal their new label")
home.homeSearchFollowRefresh.noteAddition()
_ = home.homeSearchFollowRefresh.request(searchOpen: false, active: true, fetchBusy: true, artworkReady: false)
check(!home.displayed, "search-follow Loading must hide the date and rail together")
home.homeSearchFollowRefresh.complete()
check(home.displayed, "finishing search-follow Loading must restore the footer")

let startup = Home()
startup.homeItems = home.homeItems
startup.music.lastPlayedAlbum = Selection(id: "c")
check(startup.homeSortTimelineValue == "2022", "before focus arrives, the date must match restored album history")
check(abs(startup.thumbOffset - 104.0 * 2 / 3) < 0.001, "history and initial thumb must agree")
startup.cratePlaybackSelection = Selection(id: "a")
check(startup.homeSortTimelineValue == "2020", "live playback must take precedence over history")
check(startup.thumbOffset == 0, "live playback and initial thumb must agree")

let partial = Home()
partial.homeItems = [album("pending", year: nil)]
partial.music.isLoading = true
check(partial.displayed, "partial metadata must keep the position rail displayed")
check(partial.homeSortTimelineValue == "—", "unknown dates must keep their label slot without inventing a date")
partial.homeItems[0].releaseDate = album("pending", year: 2024).releaseDate
check(partial.homeSortTimelineValue == "2024", "late metadata must fill the same date slot")

let empty = Home()
empty.music.isLoading = true
check(empty.displayed, "the first loading state must reserve a visible position rail")
check(empty.homeSortTimelineValue == "—", "the first loading state must preserve the date slot")
empty.music.isLoading = false
check(!empty.displayed, "a final empty home must not present a fictitious album timeline")
home.zm.inlineSearch = true
check(!home.displayed, "the timeline must remain hidden during inline search")
home.zm.inlineSearch = false
home.zm.tab = .favorites
check(!home.displayed, "the album timeline belongs only to home")

let artistHome = Home()
artistHome.homeAlbumSort = .artist
let bilingual = [
    MusicCollection(id: "jay-en", artist: "Jay Chou", sharedReleaseKeys: ["jay-release"]),
    MusicCollection(id: "jay-zh", artist: "周杰伦", sharedReleaseKeys: ["jay-release"])
]
artistHome.homeItems = artistHome.homeAlbumItemsCache.items(source: bilingual, sort: .artist, revision: 1)
artistHome.focusCrateID = "jay-en"
check(artistHome.homeSortTimelineValue == "Z",
      "the actual footer must use the shelf's Chinese artist projection")
AppLanguage.resolved = "en"
artistHome.homeItems = artistHome.homeAlbumItemsCache.items(source: bilingual, sort: .artist, revision: 1)
check(artistHome.homeSortTimelineValue == "J",
      "language changes must invalidate both the shelf and focused footer without a data revision")

let labels = home.homeSortTimelineCache.nodes(for: home.homeItems, sort: .year, revision: 1,
                                             artistName: { $0.artist })
check(labels.map(\.label) == ["2020", "2021", "2022", "2023"],
      "timeline nodes must use the same date labels as the focused footer")
let calendar = Calendar(identifier: .gregorian)
let history = (0..<36).map { index -> MusicCollection in
    var item = MusicCollection(id: "month-\(index)")
    item.libraryAddedDate = calendar.date(from: DateComponents(year: 2020 + index / 12,
                                                              month: index % 12 + 1, day: 1))
    return item
}
let years = home.homeSortTimelineCache.nodes(for: history, sort: .addedDate, revision: 2,
                                            artistName: { $0.artist })
check(years.map(\.label) == ["2020", "2021", "2022"] && years.map(\.firstIndex) == [0, 12, 24],
      "a dense month history must expand into selectable year nodes")
let replaced = home.homeSortTimelineCache.nodes(for: [album("new", year: 2025)], sort: .year,
                                               revision: 3, artistName: { $0.artist })
check(replaced.count == 1 && replaced[0].label == "2025" && replaced[0].collectionID == "new",
      "a new source revision must replace stale timeline targets")

if !failures.isEmpty {
    for failure in failures { print("FAIL: \(failure)") }
    exit(1)
}
print("PASS: startup, idle, foreground refresh, partial metadata, pagination, initial focus and empty/search states")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-timeline-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(harness)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
