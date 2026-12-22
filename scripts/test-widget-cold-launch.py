#!/usr/bin/env python3
"""Execute widget navigation and root readiness callbacks from production Swift."""
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
bridge = (root / "Side.A/Side.A/ArtistPileWidgetBridge.swift").read_text()
content = (root / "Side.A/Side.A/ContentView.swift").read_text()
shared = (root / "Side.A/WidgetShared/ArtistPileSnapshot.swift").read_text()
navigation = bridge[bridge.index("    static func open("):bridge.index("    private static func currentAlbumID")]
navigation = navigation.replace("UserDefaults.standard", "defaults")
def readiness_callback(property_name, method):
    match = re.search(
        rf"\.onChange\(of: {re.escape(property_name)}\) \{{ _, (\w+) in\n(.*?)\n        \}}",
        content, re.S,
    )
    assert match is not None, f"Missing {property_name} callback"
    parameter, body = match.groups()
    return f"    func {method}(_ {parameter}: Bool) {{\n{body}\n    }}"

callbacks = "\n".join([
    content[content.index("    private var launchContentReady:"):].split("\n    }", 1)[0].replace("private ", "") + "\n    }",
    readiness_callback("launchContentReady", "launchReadyChanged"),
    readiness_callback("zoomModel.homeStartupReady", "readyChanged"),
])

swift = "import Foundation\n" + shared + r'''

struct Album { var id: String }
enum MusicCollection {
    case album(Album, catalog: Bool)
    var id: String {
        switch self { case .album(let album, _): return "album-\(album.id)" }
    }
}
enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
enum DemoLibrary {
    static func isDemoID(_ id: String) -> Bool { id.hasPrefix("album-demo-") }
}
struct HomeRequest {
    enum Kind { case widgetOpen(MusicCollection) }
    var kind: Kind
}
@MainActor final class AppleMusicStore {
    var usesSpotify = false
    var collections: [MusicCollection] = []
    var lovedItems: [MusicCollection] = []
    var recommended: [MusicCollection] = []
    var recentlyPlayed: [MusicCollection] = []
    var topPins: [MusicCollection] = []
    var albums: [Album] = []
}
@MainActor final class LibraryZoomModel {
    enum Tab { case library, favorites }
    var tab = Tab.library
    var showSettings = false
    var presented = false
    var inlineSearch = true
    var homeStartupReady = false
    var opens = 0
    var homeRequest: HomeRequest? {
        didSet {
            if homeRequest != nil {
                opens += 1
                // Presenting detail pauses the crate before it can finish startup.
                homeStartupReady = false
            }
        }
    }
}
struct Animation {
    static func easeOut(duration: Double) -> Animation { Animation() }
}
func withAnimation(_ animation: Animation?, _ action: () -> Void, completion: () -> Void) {
    action()
    completion()
}
@MainActor enum AppLaunchPresentation { static var completed = false }
@MainActor enum ArtistPileWidgetBridge {
    static let pendingKey = "vinyl.pendingWidgetAlbumID"
    static let suite = "widget-launch-test-\(UUID().uuidString)"
    static let defaults = UserDefaults(suiteName: suite)!
''' + navigation + r'''
}
@MainActor final class Root {
    let music: AppleMusicStore
    let zoomModel: LibraryZoomModel
    var reduceMotion = true
    var secondaryReady = false
    var launchScreenVisible = true
    var launchScreenCleared = false
    init(_ music: AppleMusicStore, _ zoom: LibraryZoomModel) {
        self.music = music
        self.zoomModel = zoom
    }
''' + callbacks + r'''
}
@MainActor func run() {
    var failures: [String] = []
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures.append(message) }
    }
    let music = AppleMusicStore()
    music.collections = [.album(Album(id: "42"), catalog: true)]
    let zoom = LibraryZoomModel()
    let root = Root(music, zoom)
    let url = ArtistPileDeepLink.url(forAlbumID: "album-42")

    ArtistPileWidgetBridge.open(url, music: music, zoom: zoom)
    check(zoom.opens == 0, "cold widget click must let the crate finish before presenting detail")
    check(ArtistPileWidgetBridge.defaults.string(forKey: ArtistPileWidgetBridge.pendingKey) == "album-42",
          "cold widget click must persist its pending album")
    ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoom)
    check(zoom.opens == 0, "home data arriving before artwork/layout readiness must not open detail")
    root.launchReadyChanged(root.launchContentReady)
    check(root.launchScreenVisible && !root.launchScreenCleared, "the launch logo must cover the initial layout")
    root.secondaryReady = true
    root.launchReadyChanged(root.launchContentReady)
    check(root.launchScreenVisible && !AppLaunchPresentation.completed && !root.launchScreenCleared,
          "the empty home shell must stay behind the launch screen")
    check(zoom.opens == 0, "mounting the shell must not open the pending Widget album")
    zoom.homeStartupReady = true
    root.launchReadyChanged(root.launchContentReady)
    check(!root.launchScreenVisible && root.launchScreenCleared && AppLaunchPresentation.completed,
          "the first usable album snapshot must dismiss the launch screen")
    let fast = Root(music, LibraryZoomModel())
    fast.zoomModel.homeStartupReady = true
    check(!fast.launchContentReady, "the cached library cannot bypass initial layout")
    fast.secondaryReady = true
    check(fast.launchContentReady, "either completion order must work")
    fast.zoomModel.homeStartupReady = false
    fast.zoomModel.tab = .favorites
    check(fast.launchContentReady, "direct Favorites starts cannot wait on a paused shelf")
    root.readyChanged(true)
    check(zoom.opens == 1, "readiness callback must resume the pending widget click once")
    check(ArtistPileWidgetBridge.defaults.string(forKey: ArtistPileWidgetBridge.pendingKey) == nil,
          "successfully opened widget click must clear pending state")
    ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoom)
    check(zoom.opens == 1, "later data updates must not replay an already opened album")

    zoom.homeStartupReady = true
    ArtistPileWidgetBridge.open(url, music: music, zoom: zoom)
    check(zoom.opens == 2, "warm widget click must enqueue its home-sheet request immediately")
    check(zoom.tab == .library && !zoom.inlineSearch, "widget navigation must use the home detail route")

    zoom.homeStartupReady = false
    ArtistPileWidgetBridge.open(ArtistPileDeepLink.url(forAlbumID: "album-43"), music: music, zoom: zoom)
    ArtistPileWidgetBridge.open(ArtistPileDeepLink.url(forAlbumID: "album-44"), music: music, zoom: zoom)
    ArtistPileWidgetBridge.open(URL(string: "https://example.com")!, music: music, zoom: zoom)
    check(ArtistPileWidgetBridge.defaults.string(forKey: ArtistPileWidgetBridge.pendingKey) == "album-44",
          "newest cold click wins and unrelated URLs must not replace it")
    zoom.homeStartupReady = true
    root.readyChanged(true)
    check(zoom.opens == 2, "an unknown album must wait for data")
    check(ArtistPileWidgetBridge.defaults.string(forKey: ArtistPileWidgetBridge.pendingKey) == "album-44",
          "missing data must keep the pending click")
    music.albums = [Album(id: "44")]
    ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoom)
    check(zoom.opens == 3, "late library data must resolve the pending click")

    zoom.homeStartupReady = false
    ArtistPileWidgetBridge.open(url, music: music, zoom: zoom)
    zoom.homeStartupReady = true
    root.readyChanged(true)
    check(zoom.opens == 4, "readiness must resume pending navigation even after the launch overlay was dismissed")
    zoom.homeStartupReady = false
    ArtistPileWidgetBridge.open(url, music: music, zoom: zoom)
    MusicAuthorization.currentStatus = .denied
    zoom.homeStartupReady = true
    ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoom)
    check(zoom.opens == 4, "authorization can change between a click and showing detail")
    ArtistPileWidgetBridge.open(url, music: music, zoom: zoom)
    check(ArtistPileWidgetBridge.defaults.string(forKey: ArtistPileWidgetBridge.pendingKey) == nil,
          "a personal link from a stale Widget snapshot must not survive revocation")
    music.collections = [.album(Album(id: "demo-sample"), catalog: true)]
    ArtistPileWidgetBridge.open(ArtistPileDeepLink.url(forAlbumID: "album-demo-sample"), music: music, zoom: zoom)
    check(zoom.opens == 5, "bundled demo links keep working without Music authorization")
    ArtistPileWidgetBridge.defaults.removePersistentDomain(forName: ArtistPileWidgetBridge.suite)
    if !failures.isEmpty {
        failures.forEach { FileHandle.standardError.write(Data("FAIL: \($0)\n".utf8)) }
        exit(1)
    }
    print("PASS: ready-home launch handoff, deferred cold Widget navigation, late data, single consumption and revoked-access links")
}
MainActor.assumeIsolated { run() }
'''

with tempfile.TemporaryDirectory(prefix="vinyl-widget-launch-") as tmp:
    directory = Path(tmp)
    source = directory / "main.swift"
    source.write_text(swift)
    subprocess.run(["swiftc", str(source), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True)
