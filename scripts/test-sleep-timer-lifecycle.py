#!/usr/bin/env python3
"""Exercise the production timer without the scene's foreground playback clock."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
timer = blocks.block(source, "final class SleepTimer:")
settings = blocks.block(library, "struct SettingsSheet: View")
menu = blocks.block(library, "struct SleepTimerMenu: View")
general = settings.split('SettingsHeader(L("通用"))', 1)[1].split('SettingsHeader(L("支持"))', 1)[0]
assert general.index('title: L("语言")') < general.index("if !spotifyMode { AppleSleepRow() }")
assert "SleepTimerMenu(sleep: music.sleep, inSettings: true)" in blocks.block(settings, "private struct AppleSleepRow:")
assert settings.count("settings.sleepTimer") == 1
assert "SleepTimerMenu(sleep: music.sleep)" in blocks.block(library, "struct AlbumMenuContent")
assert "ForEach(Self.presets," in menu and "albumPresets" not in menu
assert 'if !inSettings { option(L("播完这张专辑"), .album) }' in menu
assert "sleep.cancel()" in menu and "sleep.set(mode)" in menu
assert "sleep.deadline" in menu and "sleep.mode == .album" in menu
presets = next(line for line in menu.splitlines() if "static let presets =" in line)
assert "expirationTask" in timer, "Sleep expiry still depends only on foreground polling"
methods = "\n".join(blocks.block(source, marker).replace("private ", "") for marker in [
    "private func applyPlayMode(", "private func sleepTimerDidChange()",
    "private func fireSleepTimer()", "private func checkSleepTimer()",
    "private func parkSleepAlbumTail()", "private func parkSleepEntries(",
    "private func captureSleepManualBoundary()", "private var sleepAlbumLastEntryID:",
    "private func restoreSleepAlbumTail()", "private func insertIntoPlaybackQueue(",
]).replace("ApplicationMusicPlayer.Queue", "Player.Queue").replace("MusicKit.MusicPlayer.Queue.Entry", "Player.Entry")
swift = r"""
import Foundation
import Combine
@MainActor
""" + timer + r"""
enum MusicPlayer { enum RepeatMode { case none, all, one } }
@MainActor final class Player {
    enum Status { case playing, paused, stopped }
    enum Shuffle { case songs, off }
    struct State {
        var playbackStatus = Status.playing
        var shuffleMode = Shuffle.off
        var repeatMode: MusicPlayer.RepeatMode? = .all
    }
    struct Entry {
        typealias ID = String
        var id: String
        init(_ song: Song) { id = song.id }
    }
    final class Queue {
        enum Position { case afterCurrentEntry, tail }
        var entries = [Entry(Song(id: "first")), Entry(Song(id: "last"))]
        var currentEntry: Entry? = Entry(Song(id: "last"))
        func insert(_ songs: [Song], position: Position) async throws {
            let index = position == .afterCurrentEntry
                ? (entries.firstIndex { $0.id == currentEntry?.id } ?? entries.count - 1) + 1
                : entries.count
            entries.insert(contentsOf: songs.map(Entry.init), at: index)
        }
    }
    var state = State(), queue = Queue()
    func pause() { state.playbackStatus = .paused }
}
struct Song { let id: String }
enum ZoomLog { static func log(_ s: String) {} }
@MainActor final class Store {
    let usesSpotify = false
    var isStationQueue = false
    let sleep = SleepTimer()
    let player = Player()
    var existingPlayer: Player? { player }
    var autoNextAlbum = true, playMode = 0, isPlaying = true
    var endArmed = false, playbackPauseRequested = false, demoPlaying = true
    var playbackErrorRequest = 0, removedAppended = 0
    var currentAlbumLastEntryID: String? = "last"
    var duration = 120.0, position = 119.5
    var sleepAlbumEndArmed = false, sleepAlbumSawPlayback = false
    var parkedSleepEntries: (queue: Player.Queue, entries: [Player.Entry])?
    var sleepManualBoundary: (queue: Player.Queue, entryID: String)?
    var preparedQueue: Bool? = true
    var hasNextKey = ""
    struct Demo {
        var active = true, paused = false, finishedQueue = false
        mutating func pause() { paused = true }
    }
    var demoAudio = Demo()
    func beginPlaybackErrorRequest() -> Int { playbackErrorRequest += 1; return playbackErrorRequest }
    func cancelPendingSkips() {}
    func invalidatePlaybackQueue() { preparedQueue = nil }
    func removeAutoAppendedAlbum() { removedAppended += 1 }
    func updateSleepBackgroundTask() {}
    func endSleepBackgroundTask() {}
    init() {
        sleep.onChange = { [weak self] in self?.sleepTimerDidChange() }
        sleep.onExpire = { [weak self] in self?.fireSleepTimer() }
    }
""" + methods + r"""
}
@MainActor func run() async throws {
    """ + presets.replace("private static let", "let") + r"""
    precondition(presets == [10, 20, 30, 60, 90])
    let start = Date()
    for n in presets {
        let store = Store()
        store.sleep.set(.minutes(n), now: start)
        let deadline = start.addingTimeInterval(Double(n * 60))
        precondition(store.sleep.deadline == deadline)
        store.sleep.checkDeadline(now: deadline.addingTimeInterval(-0.5))
        precondition(store.isPlaying && store.sleep.isActive)
        store.sleep.checkDeadline(now: deadline)
        precondition(!store.isPlaying && store.demoAudio.paused && store.player.state.playbackStatus == .paused)
        precondition(!store.sleep.isActive && store.sleep.deadline == nil)
    }
    let s = Store()
    s.sleep.set(.minutes(1), now: Date().addingTimeInterval(-59.95))
    try await Task.sleep(for: .milliseconds(140))
    precondition(s.playbackPauseRequested && s.playbackErrorRequest == 1,
                 "Expiry must invalidate pending plays without a foreground clock")
    precondition(s.player.state.playbackStatus == .paused && s.demoAudio.paused && !s.demoPlaying)
    precondition(!s.sleep.isActive, "Expiry must fire once and clear the timer")
    let t = SleepTimer()
    var expired = 0
    t.onExpire = { expired += 1; t.cancel() }
    t.set(.minutes(1), now: Date().addingTimeInterval(-59.95))
    t.set(.minutes(1))
    try await Task.sleep(for: .milliseconds(100))
    precondition(expired == 0 && t.isActive, "Rescheduling must cancel the old deadline")
    t.set(.minutes(1), now: Date().addingTimeInterval(-59.95))
    t.cancel()
    try await Task.sleep(for: .milliseconds(100))
    precondition(expired == 0, "Cancelled timers must not stop future playback")
    t.set(.minutes(1), now: Date().addingTimeInterval(-120))
    t.checkDeadline()
    t.checkDeadline()
    precondition(expired == 1, "Foreground reconciliation must consume overdue deadline once")
    let a = Store()
    a.demoAudio.active = false
    a.playMode = 1
    a.player.queue.entries.append(Player.Entry(Song(id: "queued-earlier")))
    a.sleep.set(.album)
    precondition(a.player.state.repeatMode == MusicPlayer.RepeatMode.none && a.removedAppended == 1,
                 "Album sleep must have a native finite queue even in repeat-one mode")
    precondition(a.player.queue.entries.map(\.id) == ["first", "last"],
                 "Queued tracks beyond the album must be parked before background playback")
    try await a.insertIntoPlaybackQueue([Song(id: "queued-later")], next: false)
    try await a.insertIntoPlaybackQueue([Song(id: "play-next")], next: true)
    precondition(a.player.queue.entries.last?.id == "last")
    a.checkSleepTimer()
    precondition(!a.playbackPauseRequested, "Do not cut off the last 0.6 seconds")
    a.position = 0
    a.player.state.playbackStatus = .stopped
    a.checkSleepTimer()
    precondition(a.playbackPauseRequested && !a.sleep.isActive)
    precondition(a.player.queue.entries.map(\.id) == ["first", "last", "play-next", "queued-earlier", "queued-later"],
                 "An album ending in the background restores the deferred tracks in order")
    precondition(a.player.state.repeatMode == .one, "Restore the user's repeat mode after stopping")
    let b = Store()
    b.demoAudio.active = false
    b.player.queue.currentEntry = b.player.queue.entries[0]
    b.sleep.set(.album)
    try await b.insertIntoPlaybackQueue([Song(id: "within-album")], next: true)
    try await b.insertIntoPlaybackQueue([Song(id: "tail")], next: false)
    precondition(b.player.queue.entries.map(\.id) == ["first", "within-album", "last"])
    b.sleep.cancel()
    precondition(b.player.queue.entries.last?.id == "tail", "Cancel restores the tail without pausing")
    precondition(b.player.state.playbackStatus == .playing)
    let c = Store()
    c.demoAudio.active = false
    let manual = Player.Entry(Song(id: "manual-current"))
    c.player.queue.entries += [manual, Player.Entry(Song(id: "manual-next"))]
    c.player.queue.currentEntry = manual
    c.sleep.set(.album)
    c.checkSleepTimer()
    precondition(!c.playbackPauseRequested && c.player.queue.entries.last?.id == "manual-current",
                 "Enabling sleep after crossing the old album must finish the current manual track")
    c.player.state.playbackStatus = .stopped
    c.checkSleepTimer()
    precondition(c.playbackPauseRequested && c.player.queue.entries.last?.id == "manual-next",
                 "Stopping at the manual track must preserve the later queue")
    print("PASS: independent expiry, overdue wake, finite album queue, deferred inserts, natural stop and cancel")
}
Task { do { try await run(); exit(0) } catch { fatalError("\(error)") } }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-sleep-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True, timeout=15)
