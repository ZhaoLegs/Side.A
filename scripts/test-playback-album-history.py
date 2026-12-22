#!/usr/bin/env python3
"""Verify real UserDefaults round trips and actual-playback-only album history."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
assert "enum PlaybackAlbumHistory" in store, "Missing persistent last-played album history"
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

real_sync = motion.block(store, "private func syncPlayback()")
demo_sync = motion.block(store, "private func syncDemoPlayback()")
assert real_sync.index("trackAutoNextQueue()") < real_sync.index("rememberPlayedAlbum()"), \
    "Persist after resolving automatic album transitions"
assert "rememberPlayedAlbum()" in demo_sync, "Demo audio must also remember listened albums"
assert "lastPlayedAlbum: music.lastPlayedAlbum" in library, "Wire history into home launch selection"
production = (
    motion.block(crate, "struct CratePlaybackSelection") + "\n"
    + motion.block(store, "enum PlaybackAlbumHistory")
)
support = r"""
import Foundation
struct MusicCollection { let id: String; let title: String; let artist: String }
struct MusicItemID { let rawValue: String }
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { print("FAIL: \(message)"); exit(1) }
}
final class CountingDefaults: UserDefaults {
    var writes = 0
    override func set(_ value: Any?, forKey key: String) {
        writes += 1
        super.set(value, forKey: key)
    }
}
"""
remember = motion.block(store, "private func rememberPlayedAlbum()").replace("private ", "")
remember = remember.replace("previous: lastPlayedAlbum)", "previous: lastPlayedAlbum, defaults: defaults)")
harness = """
final class Player {
    let defaults: UserDefaults
    var lastPlayedAlbum: CratePlaybackSelection?
    var currentSongID: MusicItemID?
    var currentAlbumTitle = ""
    var currentArtist = ""
    var queueOwner: (id: String, title: String, favorites: Bool)?
    var currentQueueCollection: MusicCollection?
    var isPlaying = false
    init(_ defaults: UserDefaults) {
        self.defaults = defaults
        lastPlayedAlbum = PlaybackAlbumHistory.load(defaults: defaults)
    }
""" + remember + "\n}\n"
checks = r"""
let suite = "vinyl.album-history.test.\(UUID().uuidString)"
let defaults = CountingDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
check(PlaybackAlbumHistory.load(defaults: defaults) == nil, "fresh install must have no history")
let player = Player(defaults)
player.currentSongID = MusicItemID(rawValue: "one")
player.currentAlbumTitle = "Last Album"
player.currentArtist = "Artist"
player.queueOwner = ("album", "Last Album", false)
player.rememberPlayedAlbum()
check(player.lastPlayedAlbum == nil && defaults.writes == 0,
      "browsing, prepared queues and failed playback must not overwrite history")
player.isPlaying = true
player.rememberPlayedAlbum()
let first = player.lastPlayedAlbum!
check(first.collectionID == "album" && first.trackID == "one", "successful play records the album and song")
check(defaults.writes == 1, "one playback change writes once")
for _ in 0..<240 { player.rememberPlayedAlbum() }
check(defaults.writes == 1, "repeated playback clock samples must not rewrite disk")
let relaunched = Player(UserDefaults(suiteName: suite)!)
check(relaunched.lastPlayedAlbum == first, "a new process/store must recover the listened album")
player.isPlaying = false
player.currentSongID = MusicItemID(rawValue: "failed")
player.currentAlbumTitle = "Unplayed Album"
player.rememberPlayedAlbum()
check(player.lastPlayedAlbum == first, "a paused/failed replacement queue must retain the last actual play")
player.isPlaying = true
player.currentSongID = MusicItemID(rawValue: "two")
player.currentAlbumTitle = "Next Album"
player.rememberPlayedAlbum()
check(player.lastPlayedAlbum?.collectionID == nil && player.lastPlayedAlbum?.albumTitle == "Next Album",
      "stale queue owner must never be saved as the new song's album")
player.queueOwner = ("next-album", "Next Album", false)
player.rememberPlayedAlbum()
check(player.lastPlayedAlbum?.collectionID == "next-album", "auto-next ownership must resolve to the new album")
player.queueOwner = ("mix", "Favorites Mix", false)
player.currentQueueCollection = MusicCollection(id: "mix", title: "Favorites Mix", artist: "Apple Music")
player.rememberPlayedAlbum()
check(player.lastPlayedAlbum?.collectionID == "mix" && player.lastPlayedAlbum?.albumTitle == "Next Album",
      "The confirmed mix wins over an individual song's source album, with title fallback preserved")
let next = player.lastPlayedAlbum
player.currentSongID = nil
player.rememberPlayedAlbum()
check(player.lastPlayedAlbum == next, "clearing the player must retain history")
let empty = CratePlaybackSelection(trackID: "", collectionID: nil, albumTitle: "", artist: "")
check(PlaybackAlbumHistory.updated(empty, playing: true, previous: next, defaults: defaults) == next,
      "invalid metadata must never replace useful history")
defaults.set(Data("bad json".utf8), forKey: PlaybackAlbumHistory.key)
check(PlaybackAlbumHistory.load(defaults: defaults) == nil, "corrupt history must fail safely")
defaults.set(try JSONEncoder().encode(empty), forKey: PlaybackAlbumHistory.key)
check(PlaybackAlbumHistory.load(defaults: defaults) == nil, "decoded but invalid history must fail safely")
print("PASS: persistence round trip, actual-play gate, deduplicated clock writes, queue ownership and corrupt/empty data")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-album-history-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + production + harness + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
