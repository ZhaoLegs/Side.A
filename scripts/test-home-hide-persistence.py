#!/usr/bin/env python3
"""Check local hide persistence and explicit pause using production methods."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
assert "static var homeCollections:" in store, "Hidden demo albums currently reappear after relaunch"
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

pause = motion.block(store, "func pausePlayback()")
begin_request = motion.block(store, "private func beginPlaybackErrorRequest()")
hide = motion.block(store, "func hideFromHome(").replace("UserDefaults.standard", "defaults")
home = motion.block(store, "static var homeCollections:").replace("UserDefaults.standard", "defaults")
real_play = motion.block(store, "func play(_ song:")
assert "if playbackPauseRequested { player.pause() }" in real_play, "Late preparation must respect pause"
swift = r"""
import Foundation
func check(_ ok: @autoclosure () -> Bool, _ name: String) {
    if !ok() { print("FAIL: \(name)"); exit(1) }
}
struct MusicCollection: Equatable { let id: String }
enum HomeCache {
    static var saved: [MusicCollection] = []
    static func save(_ items: [MusicCollection]) { saved = items }
}
final class Audio {
    var active = false
    var playing = false
    var pauses = 0
    func pause() { pauses += 1; playing = false }
}
final class Playback {
    let usesSpotify = false
    enum SpotifyAction { case pause }
    func runSpotify(_ action: SpotifyAction, request: Int) async { fatalError("Unexpected remote pause") }
    var playbackPauseRequested = false, endArmed = true, demoPlaying = true
    var isPreparing = false
    var existingPlayer: Audio?
    var demoAudio = Audio()
    var isPlaying: Bool { demoAudio.active ? demoAudio.playing : (existingPlayer?.playing ?? false) }
    var playbackErrorRequest = 1
    var pendingUserPlaybackRequest: Int? = 1
    var syncs = 0
    func clearOwnedPlaybackFailure() {}
    func cancelPendingSkips() {}
    func syncPlayback() { syncs += 1 }
""" + begin_request + "\n" + pause + r"""
}
final class Store {
    final class SpotifySource { var hidden = Set<String>() }
    var spotify: SpotifySource?
    func displaySpotify(_ source: SpotifySource) { collections.removeAll { source.hidden.contains($0.id) } }
    static let hiddenKey = "vinyl.hiddenHome"
    let defaults: UserDefaults
    var collections: [MusicCollection]
    var hiddenHome: Set<String> { Set(defaults.stringArray(forKey: Self.hiddenKey) ?? []) }
    init(_ defaults: UserDefaults, _ items: [MusicCollection]) { self.defaults = defaults; collections = items }
""" + hide + r"""
}
enum Demo {
    static var defaults: UserDefaults!
    static var collections: [MusicCollection] = []
""" + home + r"""
}
let suite = "vinyl.hide.test.\(UUID().uuidString)"
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let albums = [MusicCollection(id: "one"), MusicCollection(id: "two")]
let remote = Store(defaults, albums)
remote.spotify = Store.SpotifySource()
remote.hideFromHome(albums[0])
check(remote.collections == [albums[1]] && remote.hiddenHome.isEmpty && HomeCache.saved.isEmpty,
      "Hiding a Spotify album keeps Apple Music preferences and cache untouched")
let store = Store(defaults, albums)
store.hideFromHome(albums[0])
check(store.collections == [albums[1]] && HomeCache.saved == [albums[1]], "hide updates display and disk cache together")
check(Store(UserDefaults(suiteName: suite)!, albums).hiddenHome == ["one"], "hide survives a new store")
Demo.defaults = defaults
Demo.collections = albums
check(Demo.homeCollections == [albums[1]], "demo home also respects hidden IDs on relaunch")
check(Demo.collections == albums, "hiding from home does not remove library/favorites data")
for demo in [false, true] {
    for playing in [false, true] {
        let p = Playback()
        let real = Audio()
        p.existingPlayer = real
        p.demoAudio.active = demo
        p.demoAudio.playing = playing
        real.playing = playing
        p.pausePlayback()
        p.pausePlayback()
        check(!real.playing && (!demo || !p.demoAudio.playing), "repeat pause cannot resume audio")
        check(!p.endArmed && !p.demoPlaying && p.syncs == 2, "pause suppresses auto-next and publishes state")
        check(p.playbackPauseRequested, "a preparing queue must honor pause when it completes")
        check(p.pendingUserPlaybackRequest == nil && p.playbackErrorRequest != 1,
              "pause invalidates an older playback request")
    }
}
let idle = Playback()
idle.pausePlayback()
check(idle.existingPlayer == nil, "pause without playback must not create a music player")
print("PASS: hidden home/cache persistence, demo relaunch filtering and idempotent real/demo pause")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-hide-persistence-") as temp:
    swift_file = Path(temp) / "main.swift"
    swift_file.write_text(swift)
    subprocess.run(["xcrun", "swift", str(swift_file)], check=True)
