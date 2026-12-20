#!/usr/bin/env python3
"""Exercise the actual preview clock gate and timeline publishers without streaming audio."""
import importlib.util
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
block = motion.block
demo = block(store, "final class DemoAudioPlayer")
sync = block(store, "private func syncPlayback()")
assert "timeline.setAdvancing(false)" in block(store, "private func clearPlaybackDisplay()")
assert "timeline.setAdvancing(false)" in block(sync, "if isPreparing &&")
assert "timeline.setAdvancing(demoAudio.isAdvancing)" in block(store, "private func syncDemoPlayback()")
music_sample = sync[sync.index("let time = player.playbackTime"):sync.index("PlaybackPerformance.observe(")]

swift = """
import Foundation
import Combine
enum AppleMusicStore { static let demoDuration = 30.0 }
""" + block(store, "final class PlaybackTimeline") + """
struct Item {
    enum Status { case unknown, readyToPlay, failed }
    var status = Status.readyToPlay
    var isPlaybackBufferEmpty = false
}
struct Player {
    enum State { case paused, playing, waitingToPlayAtSpecifiedRate }
    var timeControlStatus = State.playing
    var currentItem: Item? = Item()
    var rate = 1.0
}
struct Preview {
    var active = true, unavailable = false, wantsPlayback = true
    var fallbackPreparation: Int?
    var player = Player()
""" + block(demo, "var isPlaying: Bool") + "\n" + block(demo, "var isAdvancing: Bool") + """
}
let timeline = PlaybackTimeline()
var changes: [Bool] = []
let observation = timeline.$isAdvancing.sink { changes.append($0) }
var demo = Preview()
func poll() { timeline.setAdvancing(demo.isAdvancing) }
poll()
precondition(demo.isPlaying && timeline.isAdvancing)
demo.player.timeControlStatus = .waitingToPlayAtSpecifiedRate
poll()
precondition(demo.isPlaying && !timeline.isAdvancing)
timeline.sampledAt = .distantPast
for _ in 0..<16 { poll() }
precondition(timeline.sampledAt == .distantPast)
demo.player.timeControlStatus = .playing
demo.player.currentItem?.isPlaybackBufferEmpty = true
poll()
precondition(demo.isPlaying && !timeline.isAdvancing)
demo.player.currentItem = Item()
demo.fallbackPreparation = 1
poll()
precondition(demo.isPlaying && !timeline.isAdvancing)
demo.fallbackPreparation = nil
poll()
precondition(timeline.isAdvancing && timeline.sampledAt != .distantPast)
for _ in 0..<16 { poll() }
precondition(changes == [false, true, false, true])
demo.player.rate = 0
precondition(!demo.isAdvancing)
demo.player.timeControlStatus = .paused
precondition(!demo.isPlaying && !demo.isAdvancing)
demo = Preview()
demo.player.currentItem?.status = .unknown
precondition(!demo.isAdvancing)
demo.player.currentItem = nil
precondition(!demo.isAdvancing)
demo = Preview(unavailable: true)
precondition(!demo.isAdvancing)
demo = Preview(active: false)
precondition(!demo.isAdvancing)

struct MusicPlayer {
    var playbackTime: Double
    struct State { var playbackStatus: Player.State }
    var state: State
}
func musicSample(_ status: Player.State, _ seconds: Double, entry: Int? = 1) {
    let player = MusicPlayer(playbackTime: seconds, state: .init(playbackStatus: status))
    var position: Double
""" + music_sample + """
    precondition(position.isFinite)
}
musicSample(.paused, 2)
precondition(!timeline.isAdvancing)
musicSample(.playing, 2)
precondition(timeline.isAdvancing)
musicSample(.playing, 0, entry: nil)
precondition(!timeline.isAdvancing)
musicSample(.playing, 0, entry: 2)
precondition(timeline.isAdvancing)
musicSample(.playing, .nan)
precondition(!timeline.isAdvancing)
print("PASS: preview waiting, fallback, pause, resume, MusicKit changes and deduplicated clock updates")
"""
subprocess.run(["swift", "-"], input=swift, text=True, check=True)
