#!/usr/bin/env python3
"""Exercise the production bookmark policy and atomic disk storage."""
from pathlib import Path
from runpy import run_path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
path = root / "Side.A/Side.A/PlaybackMemory.swift"
assert path.exists(), "Playback progress has no durable bookmark storage"
source = path.read_text().replace("import MusicKit", "")
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
store = (path.parent / "AppleMusicStore.swift").read_text()
checkpoint = block(store, "private func checkpointPlaybackMemory(")
assert "!isStationQueue" in checkpoint[:checkpoint.index("playbackMemoryGate.shouldSave(")], \
    "MusicKit station tracks must never be saved as a resumable song queue"
swift = r"""
import Foundation
struct MusicItemID: Codable, Sendable, Equatable { let rawValue: String }
struct Song: Codable, Sendable {
    let id: MusicItemID
    let title: String
    var duration: Double? = 200
}
struct Album: Codable, Sendable {}
struct Playlist: Codable, Sendable {}
enum MusicCollection {
    case album(Album, catalog: Bool), playlist(Playlist), librarySongs([Song])
}
""" + source + r"""
func run() async throws {
    var gate = PlaybackMemoryGate()
    precondition(!gate.shouldSave(songID: "one", position: 30, playing: false, now: 0),
                 "A restored or paused display alone must never create history")
    precondition(!gate.shouldSave(songID: "one", position: 0, playing: true, now: 1))
    precondition(gate.shouldSave(songID: "one", position: 0.3, playing: true, now: 1.3),
                 "Actual forward progress verifies a song")
    precondition(!gate.shouldSave(songID: "one", position: 5, playing: true, now: 6),
                 "Normal clock samples must coalesce")
    precondition(gate.shouldSave(songID: "one", position: 10.5, playing: true, now: 11.5))
    precondition(gate.shouldSave(songID: "one", position: 12, playing: false, now: 12),
                 "Pause must immediately checkpoint the verified track")
    precondition(!gate.shouldSave(songID: "two", position: 60, playing: false, now: 13, force: true),
                 "A seek or queue change cannot validate an unplayed song")
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let disk = PlaybackMemoryDisk(directory: directory)
    let song = Song(id: MusicItemID(rawValue: "one"), title: "Song")
    let context = PlaybackMemoryContext(songs: [song], collection: nil, fromCatalog: true,
                                        favorites: false, complete: true)
    let checkpoint = PlaybackMemoryCheckpoint(contextID: context.id, songID: "one",
        position: 42, duration: 200, playMode: 2, savedAt: Date())
    let bookmark = PlaybackBookmark(context: context, checkpoint: checkpoint)
    await disk.save(bookmark, revision: 2)
    let restored = await PlaybackMemoryDisk(directory: directory).load()
    precondition(restored?.checkpoint.position == 42 && restored?.song?.title == "Song")
    precondition(restored?.checkpoint.playMode == 2, "Playback mode must round-trip")
    var older = checkpoint; older.position = 10
    await disk.save(PlaybackBookmark(context: context, checkpoint: older), revision: 1)
    let afterOldWrite = await disk.load()
    precondition(afterOldWrite?.checkpoint.position == 42, "Out-of-order writes cannot rewind progress")
    await disk.clear(revision: 4)
    await disk.save(bookmark, revision: 3)
    let cleared = await disk.load()
    precondition(cleared == nil, "Revocation must fence late writes")
    await disk.save(bookmark, revision: 5)
    var invalid = checkpoint; invalid.position = .infinity
    await disk.save(PlaybackBookmark(context: context, checkpoint: invalid), revision: 6)
    let afterInvalidWrite = await disk.load()
    precondition(afterInvalidWrite?.checkpoint.position == 42, "Invalid time must not poison good data")
    var mismatch = checkpoint; mismatch.contextID = UUID()
    precondition(!PlaybackBookmark(context: context, checkpoint: mismatch).isValid)
    let progress = directory.appendingPathComponent("progress.json")
    var updated = checkpoint; updated.position = 50
    await disk.save(PlaybackBookmark(context: context, checkpoint: updated), revision: 7)
    let latest = await disk.load()
    precondition(latest?.checkpoint.position == 50, "Tiny matching checkpoints supersede the base")
    let next = PlaybackMemoryContext(songs: [song], collection: nil, fromCatalog: true,
                                     favorites: false, complete: true)
    // A discontinued write or a stale progress file must not invalidate the
    // previously committed base or the next complete base.
    try JSONEncoder().encode(mismatch).write(to: progress, options: .atomic)
    let afterPartial = await disk.load()
    precondition(afterPartial?.context.id == context.id && afterPartial?.checkpoint.position == 42)
    var nextProgress = checkpoint; nextProgress.contextID = next.id; nextProgress.position = 77
    await disk.save(PlaybackBookmark(context: next, checkpoint: nextProgress), revision: 8)
    try Data("corrupt".utf8).write(to: progress)
    let afterCorrupt = await PlaybackMemoryDisk(directory: directory).load()
    precondition(afterCorrupt?.context.id == next.id && afterCorrupt?.checkpoint.position == 77)
    let legacy = directory.appendingPathComponent("legacy", isDirectory: true)
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
    try JSONEncoder().encode(context).write(to: legacy.appendingPathComponent("queue.json"))
    try JSONEncoder().encode(checkpoint).write(to: legacy.appendingPathComponent("progress.json"))
    let recoveredLegacy = await PlaybackMemoryDisk(directory: legacy).load()
    precondition(recoveredLegacy?.checkpoint.position == 42)
    print("PASS: verified progress, atomic context commits, small checkpoints, legacy reads, revocation and corruption")
}
func awaitValue(_ bookmark: PlaybackBookmark?) -> Double? { bookmark?.checkpoint.position }
Task { do { try await run(); exit(0) } catch { fatalError("\(error)") } }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-playback-memory-") as temp:
    directory = Path(temp)
    (directory / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", str(directory / "main.swift"),
                    "-o", str(directory / "check")], check=True)
    subprocess.run([str(directory / "check"), str(directory / "data")], check=True)
