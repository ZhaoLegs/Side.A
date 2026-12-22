#!/usr/bin/env python3
"""Exercise confirmed hide through production pause/retract/close orchestration."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
assert "private func hideDetailFromHome" in library, "Missing confirmed detail hide workflow"
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

assert 'presenting: hideCandidate' in detail, "Confirmation must capture the selected album"
assert 'onHideFromHome(candidate)' in detail, "Only confirmation should execute hide"
assert 'hide: { hideCandidate = c }' in detail, "Menu only requests confirmation"
assert '隐藏后，此专辑将不再出现在首页。' in detail
assert "HideAlbumAlertScrim(active: hideCandidate != nil)" in detail, \
    "Hide confirmation must dim the detail behind the native alert"
scrim = detail[detail.index("private struct HideAlbumAlertScrim"):detail.index("\nprivate struct DetailBottomFade", detail.index("private struct HideAlbumAlertScrim"))]
assert "Color.black.opacity(active ? 0.12 : 0)" in scrim, "Hide scrim must remain subtle"
assert ".allowsHitTesting(false)" in scrim, "The native alert must retain all interaction"
panel = motion.block(detail, "panelLayout {")
cover = panel[panel.index("sleeveView"):panel.index("if collection != nil {")]
assert cover.index(".compositingGroup()") < cover.index(".overlay(alignment: .topLeading)"), \
    "Menu anchor must be outside the cover's composited layer"
assert ".zIndex(lyricsMode || lyricsParked || lyricsClosePending ? 2 : 0)" in cover
assert "Task.sleep" not in motion.block(detail, "private func detailMenu("), "No guessed hide delay"

methods = "\n".join(motion.block(library, marker).replace("private ", "") for marker in [
    "private func hideDetailFromHome",
    "private func close(haptic:",
    "private func applyPendingHomeHide",
    "private func hidesCurrentPlayback",
])
# The production owner is a value-type View with reference-backed state;
# the harness is a class so Swift requires an explicit capture.
methods = methods.replace("animatePull(to: 0, pullAnim(false)) {",
                          "animatePull(to: 0, pullAnim(false)) { [self] in")
support = r"""
import Foundation
struct MusicCollection: Equatable {
    let id: String
    let title: String
    let artist: String
    var isStation = false
    var isPersonalMix = false
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
""" + motion.block(library, "func matchesMixQueue(") + r"""
    init(id: String, title: String = "Album", artist: String = "Artist") {
        self.id = id
        self.title = title
        self.artist = artist
    }
}
enum DetailCloseReason { case button, gesture }
enum DetailCloseStyle { case shrink, slide }
enum DetailCloseRouting {
    static func style(reason: DetailCloseReason, paged: Bool, alreadySheet: Bool) -> DetailCloseStyle {
        alreadySheet ? .slide : .shrink
    }
}
enum OpenHaptic { static func fire() {} }
final class Model {
    var pendingHomeHide: MusicCollection?
    var pendingCloseReason = DetailCloseReason.button
    var detailPaged = false
    var sheetEntry = true
    var tab = "favorites"
    var inlineSearch = true
    var searchOpenedID: String? = "album"
}
extension String { static let library = "library" }
final class Music {
    var playing = true
    var pauses = 0
    var discards = 0
    var hasCurrentTrack = true
    var currentQueueCollection: MusicCollection?
    var currentAlbumTitle = "Album"
    var currentArtist = "Artist"
    var collections = [MusicCollection(id: "album"), MusicCollection(id: "other")]
    func pausePlayback() { pauses += 1; playing = false }
    func discardPlaybackForHiddenHome() {
        discards += 1
        playing = false
        hasCurrentTrack = false
    }
    func hideFromHome(_ c: MusicCollection) { collections.removeAll { $0.id == c.id } }
}
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { print("FAIL: \(message)"); exit(1) }
}
final class Home {
    let zm = Model()
    let music = Music()
    var presented = true, closing = false, closeQueued = false
    var lyricsMode = false, flipBusy = false, lyricsClosePending = false
    var reduceMotion = false, autoplay = true
    var demoToken = 0
    var flip = 0.0, pull = 1.0
    var selectedCollection: MusicCollection? = MusicCollection(id: "album")
    var nowPlayingCollection: MusicCollection? = MusicCollection(id: "album")
    var browseAutoplayID: String? = "album"
    var pendingRetraction: (() -> Void)?
    var closes = 0
    func demoteSheetForShrink() { zm.sheetEntry = false }
    func promoteToSheetThenClose() { zm.sheetEntry = true; beginCloseFlight() }
    func prepareLyricsThenClose(haptic: Bool) { lyricsClosePending = true }
    func pullAnim(_ out: Bool) -> Bool { out }
    func animatePull(to: Double, _ animation: Bool, completion: @escaping () -> Void) {
        pendingRetraction = { self.pull = to; completion() }
    }
    func beginCloseFlight() {
        applyPendingHomeHide()
        check(!music.playing, "confirmed hide must pause before dismissal")
        check(pull == 0 || reduceMotion, "CD must finish retracting before dismissal")
        closing = true
        closes += 1
    }
""" + methods + "\n}\n"
checks = r"""
let radioHome = Home()
var radio = MusicCollection(id: "station-heavy")
radio.isStation = true
check(!radioHome.hidesCurrentPlayback(radio), "A station with the same title cannot own an album's queue")
radioHome.music.currentQueueCollection = radio
check(radioHome.hidesCurrentPlayback(radio), "The station must recognize its own queue across track changes")
let album = MusicCollection(id: "album")
for sheet in [true, false] {
    for reduced in [true, false] {
        for playing in [true, false] {
            let home = Home()
            home.zm.sheetEntry = sheet
            home.reduceMotion = reduced
            home.music.playing = playing
            home.hideDetailFromHome(album)
            check(!home.music.playing && home.music.pauses == 1, "hide pauses idempotently, never toggles")
            if !reduced {
                check(home.closes == 0 && home.pendingRetraction != nil, "sheet/zoom must wait for retraction")
                check(home.music.collections.contains(album), "retain album until retraction completes")
                home.hideDetailFromHome(album)
                check(home.music.pauses == 1, "duplicate confirmation must not execute twice")
                home.pendingRetraction?()
            }
            check(home.closes == 1, "hide must dismiss exactly once")
            check(home.music.discards == 1 && !home.music.hasCurrentTrack,
                  "hiding the current album must clear its mini-player state")
            check(home.nowPlayingCollection == nil && home.browseAutoplayID == nil,
                  "hidden playback must not leave a home album owner")
            check(!home.music.collections.contains(album), "album is gone before home is revealed")
            check(home.music.collections.count == 1, "other albums remain")
            check(home.zm.tab == .library && !home.zm.inlineSearch, "hidden detail returns to home")
            check(home.zm.searchOpenedID == nil, "search close must not re-pin the hidden album")
        }
    }
}
let stale = Home()
stale.selectedCollection = MusicCollection(id: "other")
stale.hideDetailFromHome(album)
check(stale.music.pauses == 0 && stale.closes == 0, "a stale confirmation cannot hide a newly paged album")
let cancelled = Home()
check(cancelled.music.playing && cancelled.music.collections.contains(album), "before confirmation nothing changes")
let lyrics = Home()
lyrics.lyricsMode = true
lyrics.hideDetailFromHome(album)
check(lyrics.lyricsClosePending && !lyrics.music.playing && lyrics.closes == 0,
      "lyrics close must finish its existing return before dismissal")
let otherPlayback = Home()
otherPlayback.nowPlayingCollection = MusicCollection(id: "other")
otherPlayback.music.currentAlbumTitle = "Other"
otherPlayback.music.currentArtist = "Other Artist"
otherPlayback.hideDetailFromHome(album)
otherPlayback.pendingRetraction?()
check(otherPlayback.music.discards == 0 && otherPlayback.nowPlayingCollection?.id == "other",
      "hiding a browsed album must not clear another album's mini player")
print("PASS: confirmation, pause, sheet/zoom retraction completion, duplicate/stale requests and home removal")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-hide-home-") as temp:
    swift = Path(temp) / "main.swift"
    swift.write_text(support + checks)
    subprocess.run(["xcrun", "swift", str(swift)], check=True)
