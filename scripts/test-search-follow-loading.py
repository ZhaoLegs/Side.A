#!/usr/bin/env python3
"""Exercise real search-follow presentation decisions and snapshot publication."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
tokens = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
assert "private struct HomeSearchFollowRefresh" in source, "search additions need one coordinated loading transaction"

def block(marker):
    return motion.block(source, marker).replace("private ", "")

definitions = "\n".join(block(marker) for marker in [
    "private enum HomeAlbumSort", "private enum HomeAlbumScope", "private struct HomeCratePreparationKey",
    "private struct HomeCrateSnapshot", "private struct HomeSearchFollowRefresh",
])
methods = "\n".join(block(marker) for marker in [
    "private var homeCrateHasVisibleSnapshot",
    "private func beginHomeSearchFollowRefresh",
    "private func receivePreparedHomeCrateSnapshot",
    "private var readyHomeSearchFollowSnapshot",
    "private func finishHomeSearchFollowRefresh",
])
swift = r"""
import Foundation
enum DemoLibrary { static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") || id.hasPrefix("album-demo-") } }
struct MusicCollection { let id: String }
struct Zoom { var homeStartupReady = true }
final class Music {
    func setHomePlaybackOrder(_ items: [MusicCollection]) {}
}
struct Transaction { var disablesAnimations = false }
func withTransaction(_ t: Transaction, _ action: () -> Void) { action() }
func withAnimation(_ a: Int?, _ action: () -> Void) { action() }
extension Int { static func easeIn(duration: Double) -> Int { 0 } }
""" + motion.block(tokens, "func withoutAnimation(") + "\n" + definitions + r"""
final class Home {
    let music = Music()
    var launchScreenCleared = true
    var zm = Zoom()
    var homeItems: [MusicCollection] { homeCrateDisplayedSnapshot?.items ?? [] }
    var homeSearchFollowRefresh = HomeSearchFollowRefresh()
    var homeCrateDisplayedSnapshot: HomeCrateSnapshot?
    var homeCratePendingSnapshot: HomeCrateSnapshot?
    var homeCrateSnapshotReady = true
    var homeCratePreparedSessionID: UUID?
    var homeCrateCoverSessionID = UUID()
    var homeCrateFilterTransition = false
    var homeCrateFadingOut = false
    var homeCrateLoading = false
    var reduceMotion = false
    var revision = 1
    var focusCrateID = "old"
    var initialReveals = 0
    var homeCratePreparationID: HomeCratePreparationKey {
        HomeCratePreparationKey(sessionID: homeCrateCoverSessionID, revision: revision, sort: .year)
    }
    func finishHomeCratePreparationIfReady() { initialReveals += 1 }
    func snapshot(_ ids: [String]) -> HomeCrateSnapshot {
        HomeCrateSnapshot(key: homeCratePreparationID, items: ids.map { MusicCollection(id: $0) })
    }
""" + methods + r"""
}
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
typealias Refresh = HomeSearchFollowRefresh
var refresh = Refresh()
check(refresh.request(searchOpen: false, active: true, fetchBusy: true, artworkReady: false) == .wait,
      "a passive refresh must never open the search-follow loader")
refresh.noteAddition()
refresh.noteAddition()
check(refresh.pending, "multiple artist additions form one pending transaction")
check(refresh.request(searchOpen: true, active: true, fetchBusy: true, artworkReady: false) == .wait
      && !refresh.hidesCrate, "search can continue while its additions load in the background")
check(refresh.request(searchOpen: false, active: true, fetchBusy: true, artworkReady: true) == .fadeOut,
      "closing search must wait for all artist lookups/catalog requests, even if old covers are ready")
check(refresh.hidesCrate && !refresh.showsSpinner, "fade out before displaying the centered spinner")
check(refresh.request(searchOpen: false, active: true, fetchBusy: false, artworkReady: true) == .wait,
      "results arriving during fade-out must not reverse the incomplete fade")
refresh.didFadeOut()
check(refresh.showsSpinner, "only one spinner belongs to the completed fade-out")
check(refresh.request(searchOpen: false, active: true, fetchBusy: false, artworkReady: false) == .wait,
      "finishing network work is insufficient while covers still prepare")
check(refresh.request(searchOpen: false, active: false, fetchBusy: false, artworkReady: true) == .wait,
      "hidden/detail/background home must not publish")
check(refresh.request(searchOpen: true, active: true, fetchBusy: false, artworkReady: true) == .wait,
      "reopening search keeps ready results pending until it closes")
check(refresh.request(searchOpen: false, active: true, fetchBusy: false, artworkReady: true) == .publish,
      "a ready batch may complete after the fade")
refresh.complete()
check(!refresh.pending && !refresh.hidesCrate, "completion restores the crate and footer together")
var ready = Refresh()
ready.noteAddition()
check(ready.request(searchOpen: false, active: true, fetchBusy: false, artworkReady: true) == .publish
      && !ready.hidesCrate, "already ready data must skip Loading entirely")
let coldHome = Home()
coldHome.launchScreenCleared = false
coldHome.zm.homeStartupReady = false
coldHome.homeCrateSnapshotReady = false
coldHome.beginHomeSearchFollowRefresh()
check(!coldHome.homeSearchFollowRefresh.pending,
      "following from the early shell must not block the first shelf snapshot")
coldHome.receivePreparedHomeCrateSnapshot(coldHome.snapshot(["first-album"]))
check(coldHome.initialReveals == 1 && coldHome.homeCratePendingSnapshot == nil,
      "the first shelf must be free to appear after a follow during startup")
let emptyReadyHome = Home()
emptyReadyHome.beginHomeSearchFollowRefresh()
check(emptyReadyHome.homeSearchFollowRefresh.pending && emptyReadyHome.homeCrateDisplayedSnapshot?.items.isEmpty == true,
      "a resolved empty home still keeps the normal search-follow transition")
let home = Home()
home.homeCrateDisplayedSnapshot = home.snapshot(["old", "recommendation"])
let session = home.homeCrateCoverSessionID
home.homeSearchFollowRefresh.noteAddition()
home.revision = 2
let next = home.snapshot(["new-artist", "old", "recommendation"])
home.receivePreparedHomeCrateSnapshot(next)
check(home.homeCrateDisplayedSnapshot?.items.map(\.id) == ["old", "recommendation"],
      "prepared data must retain the old rack throughout the search transaction")
home.revision = 3
home.finishHomeSearchFollowRefresh()
check(home.homeSearchFollowRefresh.pending, "a stale prepared batch cannot finish Loading")
home.receivePreparedHomeCrateSnapshot(home.snapshot(["new-artist", "second-artist", "old", "recommendation"]))
home.receivePreparedHomeCrateSnapshot(next)
home.homeCrateLoading = true
home.homeCrateFilterTransition = true
home.finishHomeSearchFollowRefresh()
check(home.homeCrateDisplayedSnapshot?.items.map(\.id) == ["new-artist", "second-artist", "old", "recommendation"],
      "the newest artist batch merges with original albums and recommendations once")
check(home.focusCrateID == "old" && home.homeCrateCoverSessionID == session && home.initialReveals == 0,
      "search additions must preserve focused identity and cover session without replaying initial reveal")
check(!home.homeSearchFollowRefresh.pending && home.homeCratePendingSnapshot == nil,
      "publication consumes the single search transaction")
check(!home.homeCrateLoading && !home.homeCrateFilterTransition,
      "sorting while the search batch prepares must not leave a second loader or hidden footer behind")
home.homeSearchFollowRefresh.noteAddition()
home.finishHomeSearchFollowRefresh()
check(!home.homeSearchFollowRefresh.pending && home.homeCrateDisplayedSnapshot?.items.count == 4,
      "failed/no-change requests restore the previous prepared homepage without staying in Loading")
home.homeSearchFollowRefresh.noteAddition()
home.revision = 4
home.finishHomeSearchFollowRefresh()
check(home.homeSearchFollowRefresh.pending,
      "old artwork must not let the previous batch finish a newer refresh")
home.receivePreparedHomeCrateSnapshot(home.snapshot(["new-artist", "second-artist", "old", "recommendation", "failed-cover"]))
home.finishHomeSearchFollowRefresh()
check(!home.homeSearchFollowRefresh.pending && home.homeCrateDisplayedSnapshot?.items.count == 5,
      "a fetched batch with missing artwork must still publish all albums and finish Loading")
if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
print("PASS: single/multiple follows, lookup/cover waits, ready skip, hidden/reopened search, stale batches and failure recovery")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-search-follow-") as temp:
    folder = Path(temp)
    script = folder / "main.swift"
    script.write_text(swift)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", str(script), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
