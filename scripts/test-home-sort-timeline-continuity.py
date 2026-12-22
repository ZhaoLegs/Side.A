#!/usr/bin/env python3
"""Exercise the home timeline's real display decisions across loading and resume."""
import importlib.util
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location(
    "motion", Path(__file__).with_name("check-crate-motion.py")
)
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

def block(marker):
    return motion.block(source, marker).replace("private ", "")

# The gear opens Settings directly. Only the leading Home menu switches layouts.
home_header = block("private func header(sideTools: Bool) -> some View")
assert "NativeSearchChrome(" in home_header
assert "homeAlbumSortMenu" in motion.block(home_header, "if zm.tab == .library")
assert ".padding(.leading, DS.contentInset)" in home_header
chrome = block("private struct NativeSearchChrome:")
assert "NativeSearchHeaderController(" in chrome
header = block("private final class NativeSearchHeaderController:")
assert "settings.menu" not in header and "settings.showsMenuAsPrimaryAction" not in header
assert "#selector(settingsTapped)" in header
gear_action = motion.block(header, "func settingsTapped()")
assert "zm.showSettings = true" in gear_action
assert 'close ? "xmark" : "gearshape"' in motion.block(header, "func setCloseSymbol(")
assert 'close ? L("关闭搜索") : L("设置")' in header
settings = block("struct SettingsSheet:")
assert 'SettingsHeader(L("外观"))' not in settings and "SettingsCaseAppearanceRow" not in source
assert settings.index("SettingsHeader(") == settings.index('SettingsHeader(L("音乐"))')
assert settings.index('"settings.appleMusic"') < settings.index('"settings.spotify"') < settings.index('SettingsHeader(L("偏好"))')
assert "SettingsHomeLayoutRow" not in source and '"settings.homeLayout"' not in source
assert "homeLayout" not in settings and "HomeLayout.key" not in settings
assert source.count("@AppStorage(HomeLayout.key)") == 1
layout_menu = block("private var homeAlbumSortMenu")
assert "Picker(selection: homeLayoutSelection)" in layout_menu
assert r"ForEach(HomeLayout.available(onDuo: isDuo), id: \.self)" in layout_menu and ".tag(layout)" in layout_menu
assert "showSettings" not in layout_menu and "dismiss(" not in layout_menu

production = block("struct HomeTimelineNode") + "\n" + block("private enum HomeAlbumSort") + "\n" + block("private final class HomeSortTimelineCache")
production += "\nfunc L(_ s: String) -> String { s }\n" + block("private enum HomeLayout:").replace(
    "UserDefaults.standard", "layoutDefaults"
)
production += "\n" + block("private struct HomeAlphabeticalKey")
production += "\n" + block("private struct HomeSearchFollowRefresh")
production += "\n" + block("private enum HomeAlbumScope") + "\n" + block("private final class HomeAlbumItemsCache")
production += "\nenum LibraryView {\n" + block("private static var currentConnectionMonth:") + "\n}\n"
production += "\n" + motion.block(store, "enum HomeFollowFilter")
search_helpers = block("enum SearchSoloAlbums")
# Home ordering consumes aliases, not search filtering, ranking or album merging.
production += "\nenum SearchSoloAlbums {\n" + "\n".join(
    motion.block(search_helpers, marker).replace("private ", "") for marker in [
        "static func normalize(", "static func artistAliases(", "static func isCollaboration(",
        "static func hasFeaturedGuest(", "static func isSplit(",
    ]
) + "\n}\n"
members = block("private var homeSortTimelineValue: String?")
members += "\n" + block("private var timelineSort: HomeAlbumSort")
# The harness uses a class in place of SwiftUI's View struct. Give the binding
# explicit self captures, leaving the actual getter and setter unchanged.
members += "\n" + block("private func prepareLayoutSwitch(")
selection = block("private var homeLayoutSelection: Binding<HomeLayout>")
members += "\n" + block("private var homeLayout: HomeLayout")
members += "\n" + selection.replace("get: {", "get: { [self] in").replace("set: {", "set: { [self]")
members += "\n" + re.search(r"@State private (var wallLaunch\b[^\n]+)", source)[1]
members += "\n" + re.search(r"@State private (var wallPinchOrigin\b[^\n]+)", source)[1]
for layout in ("wall", "shelf"):
    # Preserve the real cold-start defaults, including the saved user preference.
    field = re.search(rf"@State private (var {layout}RevealPending\b[^\n]+)", source)
    assert field, f"Missing {layout} entrance state"
    members += "\n" + field[1]
members += "\n" + block("private var homeCrateHasVisibleSnapshot:")
members += "\n" + block("private var homeHoldsDemoWhileLoading:")
members += "\n" + block("private var reservesHomeTimeline: Bool")
if "private var homeSortTimelineVisible: Bool" in source:
    members += "\n" + block("private var homeSortTimelineVisible: Bool")
else:
    members += "\nvar homeSortTimelineVisible = false"
if "private var homeSortTimelineReady: Bool" in source:
    members += "\n" + block("private var homeSortTimelineReady: Bool")
if "private var homeSortTimelineCollection: MusicCollection?" in source:
    members += "\n" + block("private func homeIndex(") + "\n" + block("private var homeSortTimelineCollection: MusicCollection?")
if "private var homeSortTimelineItems: [MusicCollection]" in source:
    members += "\n" + block("private var homeSortTimelineItems: [MusicCollection]")

timeline = motion.block(source, "private var homeSortTimeline: some View")
condition = re.search(r"\.opacity\((.*?) \? 1 : 0\)", timeline).group(1)
# The year and rail must share one visibility gate and disappear from layout
# together on both the safe-area-bar path and the fallback for older iOS.
footer = motion.block(timeline, "return ZStack")
assert "homeSortTimelineLabel" in footer and "homeCDPositionIndicator" in footer
scroller = motion.block(source, "private func libraryScroller(in viewport: GeometryProxy) -> some View")
modern = motion.block(scroller, "if #available(iOS 26.0, *)")
legacy = scroller.split(modern, 1)[1]
for path in (modern, legacy):
    assert re.search(r"if reservesHomeTimeline\s*\{\s*homeSortTimeline\s*\}", path)
    assert len(re.findall(r"\bhomeSortTimeline\b", path)) == 1
    assert "homeSortTimelineLabel" not in path and "homeCDPositionIndicator" not in path
assert ".padding(.bottom, reservesHomeTimeline ? -2 * HomeTimelineLayout.contentOffset : 0)" in modern
position = motion.block(source, "private var homeCDPositionIndicator: some View")
position = position.split("{", 1)[1].split("return ZStack", 1)[0]

harness = r"""
import Foundation
import struct SwiftUI.Binding
let layoutDefaults = UserDefaults(suiteName: UUID().uuidString)!
enum AppLanguage { static var resolved = "zh-Hans" }
enum HomeFeed {
    static func albumTitleArtistKey(title: String, artist: String) -> String { title + "|" + artist }
}
enum Tab { case library, favorites }
struct Presentation {
    enum Phase { case closed, collapsing }
    var phase = Phase.closed
}
struct Zoom {
    var showSettings = false
    var searchQuery = ""
    var searchSubmitted = ""
    var searchBackdrop = false
    var tab = Tab.library
    var inlineSearch = false
    var presented = false
    var homeCratePreview = true
}
struct Music {
    var isPlaying = false
    var authorized = true
    var homeLoadedOnce = true
    var showingDemo = false
    var isLoading = false
    var isConnecting = false
    var isRefreshingFollowedHome = false
    var lastPlayedAlbum: Selection?
}
struct MusicCollection {
    var id: String
    var isPersonalMix = false
    var isStation = false
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
    var title = "Album"
    var artist = "Artist"
    var libraryAddedDate: Date?
    var releaseDate: Date?
    var sharedReleaseKeys: [String] = []
    var catalogArtistID: String? { nil }
    var homeCoverStamp: Int? { nil }
    var homeAlbumRelease: (tracks: Int, identifiers: [String])? { (0, [id]) }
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
    struct Snapshot { let firstIndexByID: [String: Int] }
    var homeCrateDisplayedSnapshot: Snapshot?
    var reduceMotion = false
    var revealOnFirstFrame = (wall: false, shelf: false)
    var isDuo = false
    var savedHomeLayout = HomeLayout.saved {
        willSet { revealOnFirstFrame = (wallRevealPending, shelfRevealPending) }
    }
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
    var resolvedPlayingCollection: MusicCollection?
    let homeCrateCoverSessionID = UUID()
    var wallMenuSelection: (session: UUID, index: Int)?
    var focusHomeID: String?
    var cratePlaybackSelection: Selection?
    var suggestedCollection: MusicCollection? {
        homeItems.first { $0.id == focusCrateID } ?? homeItems.first
    }
""" + members + r"""
    var presentation = Presentation()
""" + gear_action + r"""
    var displayed: Bool { """ + condition + r""" }
    var displayedDate: String? { reservesHomeTimeline && displayed ? homeSortTimelineValue : nil }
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

check(HomeLayout.allCases == [.shelf, .vertical, .wall], "legacy vertical preferences must remain decodable")
for isDuo in [false, true] {
    check(HomeLayout.available(onDuo: isDuo) == [.shelf, .wall], "only the shelf and wall are offered")
}
check(HomeLayout.allCases.map(\.title) == ["CD 架", "竖排 CD 架", "封面墙"], "each layout needs its own title")
check(HomeLayout.allCases.map(\.systemImage) == ["square.3.layers.3d.down.left", "square.stack", "square.grid.2x2"],
      "each layout needs its own menu icon")
layoutDefaults.set(true, forKey: "vinyl.homeCoverWall")
check(HomeLayout.saved == .wall, "existing wall users retain their legacy preference")
layoutDefaults.set("vertical", forKey: HomeLayout.key)
check(HomeLayout.saved == .vertical, "restore the saved vertical shelf")
let playingHome = Home()
playingHome.homeItems = [album("a", year: 2019), album("b", year: 2021), album("c", year: 2023)]
playingHome.savedHomeLayout = .shelf
playingHome.focusCrateID = "a"
playingHome.music.isPlaying = true
playingHome.resolvedPlayingCollection = playingHome.homeItems[2]
playingHome.homeLayoutSelection.wrappedValue = .wall
check(playingHome.focusCrateID == "c" && playingHome.wallMenuSelection?.index == 2,
      "switching from the shelf should center the playing CD, even after browsing away")
playingHome.focusCrateID = "b"
playingHome.homeLayoutSelection.wrappedValue = .shelf
check(playingHome.focusCrateID == "c", "return to the playing CD on the shelf")
playingHome.focusCrateID = "a"
playingHome.music.isPlaying = false
playingHome.homeLayoutSelection.wrappedValue = .wall
check(playingHome.wallMenuSelection?.index == 0, "paused browsing retains the selected CD")
playingHome.music.isPlaying = true
playingHome.resolvedPlayingCollection = album("filtered", year: 1984)
playingHome.homeLayoutSelection.wrappedValue = .shelf
check(playingHome.focusCrateID == "a", "a filtered-out CD must not replace a visible selection")
let duo = Home()
duo.isDuo = true
check(duo.homeLayout == .shelf && duo.homeLayoutSelection.wrappedValue == .shelf,
      "Duo uses and selects the horizontal shelf for a saved vertical shelf")
duo.shelfRevealPending = false
duo.homeLayoutSelection.wrappedValue = .shelf
check(duo.savedHomeLayout == .vertical && !duo.shelfRevealPending && duo.wallLaunch,
      "reselecting the fallback must not overwrite the saved layout or replay the entrance")
duo.isDuo = false
check(duo.homeLayout == .shelf && duo.homeLayoutSelection.wrappedValue == .shelf
      && duo.savedHomeLayout == .vertical && HomeLayout.saved == .vertical,
      "phones also display the horizontal shelf without rewriting the legacy preference")
duo.isDuo = true
duo.homeLayoutSelection.wrappedValue = .wall
check(duo.savedHomeLayout == .wall && duo.homeLayout == .wall && duo.revealOnFirstFrame == (true, false),
      "selecting the wall on Duo saves and reveals the wall")
duo.wallRevealPending = false
duo.homeLayoutSelection.wrappedValue = .vertical
check(duo.savedHomeLayout == .wall && duo.homeLayout == .wall && !duo.wallRevealPending && !duo.shelfRevealPending,
      "a stale vertical choice cannot replace the Duo wall or trigger a shelf reveal")
duo.homeLayoutSelection.wrappedValue = .shelf
check(duo.savedHomeLayout == .shelf && duo.homeLayout == .shelf && duo.revealOnFirstFrame == (false, true),
      "the shelf remains selectable on Duo")
layoutDefaults.set("carousel", forKey: HomeLayout.key)
check(HomeLayout.saved == .shelf, "the removed layout must fall back to the CD shelf")
layoutDefaults.set("invalid", forKey: HomeLayout.key)
check(HomeLayout.saved == .shelf, "unknown layouts must fall back to the CD shelf")
for layout in HomeLayout.allCases {
    layoutDefaults.set(layout.rawValue, forKey: HomeLayout.key)
    check(HomeLayout.saved == layout, "saved layouts must round-trip")
    let cold = Home()
    check(cold.wallLaunch, "the launch reveal must be available on a saved wall")
    check(cold.wallRevealPending == (layout == .wall) && cold.shelfRevealPending == (layout != .wall),
          "cold start must arm only the saved layout")
}
layoutDefaults.removeObject(forKey: HomeLayout.key)
layoutDefaults.removeObject(forKey: "vinyl.homeCoverWall")
let home = Home()
home.settingsTapped()
check(home.zm.showSettings, "the home gear must open settings directly")
home.zm.showSettings = false
home.homeItems = [album("a", year: 2020), album("b", year: 2021), album("c", year: 2022)]
home.music.isConnecting = true
home.music.isLoading = true
check(!home.displayed && !home.reservesHomeTimeline && home.displayedDate == nil,
      "cached data must not reveal the rail or date before the live CDs appear")
home.caseRowReady = true
home.music.isConnecting = false
check(!home.displayed && !home.reservesHomeTimeline, "authorization alone cannot reveal the rail")
home.music.isLoading = false
check(!home.displayed && !home.reservesHomeTimeline,
      "receiving metadata before the first artwork snapshot must not reveal the timeline early")
home.homeCrateSnapshotReady = true
check(home.displayed && home.reservesHomeTimeline && home.displayedDate == "2021",
      "the timeline and date must appear with the CDs without waiting for the title animation")
home.homeCrateContentReady = true
check(home.displayed, "an idle home must show the timeline without requiring a swipe")
home.focusCrateID = "b"
check(home.homeSortTimelineValue == "2021", "the number must describe the focused CD")
check(abs(home.thumbOffset - 52) < 0.001, "the thumb must follow the focused CD")
home.homeLayoutSelection.wrappedValue = .wall
check(!home.wallLaunch, "selecting a layout must keep the shuffled entrance")
check(home.homeLayoutSelection.wrappedValue == .wall && home.revealOnFirstFrame == (true, false),
      "only the wall entrance must be armed before changing the visible layout")
check(!home.displayed && !home.reservesHomeTimeline && home.displayedDate == nil,
      "switching to covers must remove the entire rail, date and reserved bottom space")
// Returning before the wall finishes must arm the diagonal shelf on the same snapshot.
home.wallPinchOrigin = (UUID(), 3, 0.25, nil)
home.homeLayoutSelection.wrappedValue = .shelf
check(home.wallPinchOrigin == nil, "switching to the shelf resets the previous wall pinch anchor")
check(home.homeLayout == .shelf && home.revealOnFirstFrame == (false, true),
      "returning mid-entrance must switch the reveal to the CD shelf")
home.shelfRevealPending = false
home.homeLayoutSelection.wrappedValue = .shelf
check(!home.shelfRevealPending, "reselecting the active shelf must not replay the entrance")
home.homeLayoutSelection.wrappedValue = .wall
home.wallRevealPending = false
home.homeLayoutSelection.wrappedValue = .wall
check(!home.wallRevealPending, "reselecting the active wall must not replay the entrance")
home.homeLayoutSelection.wrappedValue = .shelf
check(home.revealOnFirstFrame == (false, true) && home.shelfRevealPending,
      "switching from a settled wall opens the diagonal shelf")
for origin in [HomeLayout.shelf, .wall] {
    home.homeLayoutSelection.wrappedValue = origin
    home.wallRevealPending = false
    home.shelfRevealPending = false
    home.homeLayoutSelection.wrappedValue = .vertical
    check(home.savedHomeLayout == origin && home.homeLayout == origin && !home.wallRevealPending && !home.shelfRevealPending,
          "a stale vertical choice must leave the current layout and entrance unchanged")
    check(home.reservesHomeTimeline == (origin == .shelf) && home.displayedDate == (origin == .shelf ? "2021" : nil),
          "a stale layout choice must keep the focused year and rail on the CD shelf only")
    check(abs(home.thumbOffset - 52) < 0.001, "the focused CD must retain its thumb position")
    home.zm.tab = .favorites
    check(!home.reservesHomeTimeline && home.displayedDate == nil, "the rail must stay off Favorites")
    home.zm.tab = .library
}
check(!home.zm.showSettings, "layout selection must stay on Home")
home.homeLayoutSelection.wrappedValue = .shelf
check(home.shelfRevealPending && !home.wallRevealPending, "switching from the wall reopens the diagonal shelf")
home.reduceMotion = true
home.homeLayoutSelection.wrappedValue = .wall
check(home.homeLayout == .wall && home.revealOnFirstFrame == (false, false),
      "Reduce Motion must bypass the wall entrance")
home.homeLayoutSelection.wrappedValue = .vertical
check(home.homeLayout == .wall && !home.wallRevealPending && !home.shelfRevealPending,
      "Reduce Motion must also ignore the hidden vertical choice")
home.homeLayoutSelection.wrappedValue = .shelf
check(home.homeLayout == .shelf && home.revealOnFirstFrame == (false, false),
      "Reduce Motion must bypass the shelf entrance")
home.reduceMotion = false
check(home.displayed && home.reservesHomeTimeline && home.displayedDate == "2021",
      "switching back to the CD shelf must restore its focused timeline")
home.music.showingDemo = true
home.homeAlbumSort = .addedDate
check(home.displayed && home.reservesHomeTimeline && home.displayedDate == "2021",
      "preview albums need a usable timeline even without library dates")
home.music.showingDemo = false
check(home.timelineSort == .addedDate, "leaving preview must restore library dates")
home.homeAlbumSort = .year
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
check(partial.homeHoldsDemoWhileLoading, "the first library load must still hold until ready")
partial.homeCrateFilterTransition = true
check(!partial.homeHoldsDemoWhileLoading,
      "switching filters during a refresh must not blank an available mini cover")
partial.homeCrateFilterTransition = false
check(!partial.displayed && !partial.reservesHomeTimeline,
      "partial metadata alone must not reveal an early rail")
partial.caseRowReady = true
partial.homeCrateSnapshotReady = true
check(partial.displayed, "partial metadata must keep the position rail displayed")
check(partial.homeSortTimelineValue == "—", "unknown dates must keep their label slot without inventing a date")
partial.homeItems[0].releaseDate = album("pending", year: 2024).releaseDate
check(partial.homeSortTimelineValue == "2024", "late metadata must fill the same date slot")

let empty = Home()
empty.music.isLoading = true
check(!empty.displayed && !empty.reservesHomeTimeline && empty.displayedDate == nil,
      "the first loading state must show neither a date nor a position rail")
check(empty.homeSortTimelineValue == "—", "the empty metadata fallback must not invent a date")
empty.music.isLoading = false
check(!empty.displayed, "a final empty home must not present a fictitious album timeline")
home.zm.inlineSearch = true
check(!home.displayed, "the timeline must remain hidden during inline search")
home.settingsTapped()
check(!home.zm.inlineSearch && !home.zm.showSettings, "the close button must only dismiss search")
home.presentation.phase = .collapsing
home.settingsTapped()
check(!home.zm.showSettings, "a second tap during search dismissal must not open settings")
home.presentation.phase = .closed
home.zm.tab = .favorites
check(!home.displayed, "the album timeline belongs only to home")
home.settingsTapped()
check(home.zm.showSettings, "the Favorites gear must continue opening settings directly")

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
print("PASS: home gear, saved entrances, rapid layout changes, reduced motion, timeline, focus and refresh")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-timeline-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(harness)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
