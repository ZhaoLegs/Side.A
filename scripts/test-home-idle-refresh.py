#!/usr/bin/env python3
"""Exercise production snapshot acceptance and the monotonic home refresh gate."""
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

assert "private struct HomeCrateRefreshGate" in source, "home needs an idle gate before publishing background batches"

def block(marker):
    return motion.block(source, marker).replace("private ", "")

production = "\n".join(block(marker) for marker in [
    "private enum HomeAlbumSort", "private enum HomeAlbumScope", "private struct HomeCratePreparationKey",
    "private struct HomeCrateSnapshot", "private struct HomeCrateRefreshGate",
    "private struct HomeSearchFollowRefresh",
])
members = "\n".join(block(marker) for marker in [
    "private var preparedHomeItems: [MusicCollection]",
    "private var homeItems: [MusicCollection]",
    "private func canShowHomeCrate", "private func homeIndex(",
    "private var homeCrateHasVisibleSnapshot",
    "private func receivePreparedHomeCrateSnapshot",
    "private func commitHomeCrateRefresh",
])
harness = r"""
import Foundation
struct MusicCollection { let id: String }
enum DemoLibrary {
    static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") || id.hasPrefix("album-demo-") }
    static func isDemo(_ item: MusicCollection) -> Bool { isDemoID(item.id) }
}
final class Music {
    var authorized = true
    var order = [MusicCollection]()
    func setHomePlaybackOrder(_ items: [MusicCollection]) { order = items }
}
struct Transaction { var disablesAnimations = false }
func withTransaction(_ t: Transaction, _ action: () -> Void) { action() }
""" + motion.block(tokens, "func withoutAnimation(") + "\n" + production + r"""
final class Home {
    let music = Music()
    var launchScreenCleared = true
    var homeIncomingItems = [MusicCollection]()
    var homeCrateDisplayedSnapshot: HomeCrateSnapshot?
    var homeCratePendingSnapshot: HomeCrateSnapshot?
    var homeCrateRefreshGate = HomeCrateRefreshGate()
    var homeSearchFollowRefresh = HomeSearchFollowRefresh()
    var homeCrateSnapshotReady = false
    var homeCrateFadingOut = false
    var homeCrateLoading = false
    var homeCratePreparedSessionID: UUID?
    var homeCrateCoverSessionID = UUID()
    var homeBackgroundWorkActive = true
    var revision = 1
    var initialReveals = 0
    var homeCratePreparationID: HomeCratePreparationKey {
        HomeCratePreparationKey(sessionID: homeCrateCoverSessionID, revision: revision, sort: .year)
    }
    func finishHomeCratePreparationIfReady() {
        homeCrateSnapshotReady = true
        homeCrateLoading = false
        initialReveals += 1
    }
    func snapshot(_ ids: [String]) -> HomeCrateSnapshot {
        HomeCrateSnapshot(key: homeCratePreparationID, items: ids.map { MusicCollection(id: $0) })
    }
""" + members + r"""
}
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
let focus = Home()
let duplicate = focus.snapshot(["a", "b", "a", "c"])
focus.homeCrateDisplayedSnapshot = duplicate
check(focus.homeIndex(of: "a", in: focus.homeItems) == 0, "preserve the first matching duplicate")
check(focus.homeIndex(of: nil, in: focus.homeItems) == nil, "empty focus stays empty")
check(focus.homeIndex(of: "gone", in: focus.homeItems) == nil, "missing focus must fall back")
focus.homeCrateDisplayedSnapshot = duplicate.filtered { $0.id != "a" }
check(focus.homeIndex(of: "c", in: focus.homeItems) == 1, "pruning must rebuild positions")
focus.homeCrateFadingOut = true
check(focus.homeIndex(of: "c", in: focus.snapshot(["c", "b"]).items) == 0, "crossfade uses the outgoing order")
focus.homeCrateFadingOut = false
focus.music.authorized = false
check(focus.homeItems.isEmpty && focus.homeIndex(of: "c", in: focus.homeItems) == nil, "lost authorization hides the snapshot immediately")
focus.homeCrateDisplayedSnapshot = focus.snapshot(["demo-a", "album-demo-b", "real"])
check(focus.homeItems.isEmpty, "one real item must gate the entire snapshot")
focus.homeCrateDisplayedSnapshot = focus.homeCrateDisplayedSnapshot?.filtered { $0.id != "real" }
check(focus.homeItems.count == 2, "re-evaluate demo status after removing the only live album")
let launching = Home()
launching.launchScreenCleared = false
launching.receivePreparedHomeCrateSnapshot(launching.snapshot(["cached"]))
launching.revision += 1
launching.receivePreparedHomeCrateSnapshot(launching.snapshot(["updated"]))
check(launching.homeItems.map(\.id) == ["updated"] && launching.homeCratePendingSnapshot == nil,
      "A refresh under the launch screen must replace the hidden shelf before its entrance")
let home = Home()
home.homeIncomingItems = [MusicCollection(id: "a")]
check(home.homeItems.map(\.id) == ["a"], "first load can use incoming data before its artwork is prepared")
home.receivePreparedHomeCrateSnapshot(home.snapshot(["a"]))
let session = home.homeCrateCoverSessionID
check(home.initialReveals == 1, "the first prepared snapshot must reveal exactly once")
home.homeCrateRefreshGate.noteMotion(true, at: 1)
home.revision = 2
home.homeIncomingItems = [MusicCollection(id: "a"), MusicCollection(id: "b")]
let second = home.snapshot(["a", "b"])
home.homeCrateRefreshGate.postpone(at: 1.1)
home.receivePreparedHomeCrateSnapshot(second)
home.commitHomeCrateRefresh(at: 5)
check(home.homeItems.map(\.id) == ["a"], "finger, inertia and spring motion must retain the displayed snapshot")
check(home.music.order.map(\.id) == ["a"], "pending batches must retain the published playback order")
home.homeCrateRefreshGate.noteMotion(false, at: 5)
home.commitHomeCrateRefresh(at: 5.399)
check(home.homeItems.count == 1, "the rack must remain unchanged for the full 0.4 seconds after settling")
home.homeCrateRefreshGate.noteMotion(true, at: 5.4)
home.commitHomeCrateRefresh(at: 6)
check(home.homeItems.count == 1, "a new touch must invalidate a pending quiet-window publication")
home.homeCrateRefreshGate.noteMotion(false, at: 6)
home.revision = 3
home.homeCrateRefreshGate.postpone(at: 6.1)
home.commitHomeCrateRefresh(at: 7)
check(home.homeItems.count == 1, "an older ready batch must not publish while newer covers are still preparing")
home.receivePreparedHomeCrateSnapshot(second)
check(home.homeCratePendingSnapshot?.key.revision == 2, "late stale preparation must not replace the pending snapshot")
home.receivePreparedHomeCrateSnapshot(home.snapshot(["a", "b", "c"]))
home.receivePreparedHomeCrateSnapshot(second)
check(home.homeCratePendingSnapshot?.key.revision == 3, "late older covers must never overwrite the newest prepared batch")
home.homeBackgroundWorkActive = false
home.commitHomeCrateRefresh(at: 8)
check(home.homeItems.count == 1, "hidden home must not publish a pending snapshot")
home.homeBackgroundWorkActive = true
home.homeSearchFollowRefresh.noteAddition()
home.commitHomeCrateRefresh(at: 8)
check(home.homeItems.count == 1, "the passive refresh gate must not publish into an active search-follow transaction")
home.homeSearchFollowRefresh.complete()
home.commitHomeCrateRefresh(at: 8)
check(home.homeItems.map(\.id) == ["a", "b", "c"], "only the newest fully prepared batch should publish")
check(home.music.order.map(\.id) == ["a", "b", "c"], "playback order must publish with the finished shelf")
check(home.homeCratePendingSnapshot == nil, "committing must consume the pending batch")
check(home.initialReveals == 1 && !home.homeCrateLoading, "background updates must not reveal again or reopen Loading")
check(home.homeCrateCoverSessionID == session, "background updates must retain the cover session")
home.revision = 4
home.homeCrateRefreshGate.postpone(at: 9)
home.commitHomeCrateRefresh(at: 20)
check(home.homeItems.count == 3, "elapsed quiet time alone cannot publish artwork that is not ready")
home.receivePreparedHomeCrateSnapshot(home.snapshot([]))
home.commitHomeCrateRefresh(at: 20)
check(home.homeItems.isEmpty, "a final empty result must eventually replace the retained snapshot")
home.revision = 5
home.homeIncomingItems = [MusicCollection(id: "recovered")]
home.receivePreparedHomeCrateSnapshot(home.snapshot(["recovered"]))
check(home.homeItems.map(\.id) == ["recovered"] && home.initialReveals == 2,
      "the first prepared CDs after an empty state must reveal without a background idle delay")
let staleSession = home.snapshot(["stale"])
home.homeCrateCoverSessionID = UUID()
home.receivePreparedHomeCrateSnapshot(staleSession)
check(home.homeCratePendingSnapshot == nil, "old sort/access sessions must not resurrect stale content")
if !failures.isEmpty {
    failures.forEach { print("FAIL: \($0)") }; exit(1)
}
print("PASS: idle-gated refresh, stale session rejection, and immediate prepared reveal after an empty home")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-idle-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(harness)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
