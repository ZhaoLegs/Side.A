#!/usr/bin/env python3
"""Exercise actual disk cache TTL, restart, corruption, budgets and reset fencing."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
cache = root / "Vinyl/Vinyl/TracklistDiskCache.swift"
assert cache.exists(), "Tracklists have no disk cache across launches"
source = cache.read_text().replace("import MusicKit", "")
swift = r"""
import Foundation
struct Song: Codable, Sendable, Equatable {
    let id: String
    var playParameters: Int? = 1
}
""" + source + r"""
func check(_ value: Bool, _ reason: String) { precondition(value, reason) }
func run() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let now = Date(timeIntervalSince1970: 1_000_000)
    let descriptor = TracklistCacheDescriptor(albumID: "album", title: "Title", artist: "Artist",
                                             releaseDate: nil, trackCount: 2, language: "zh-Hans")
    let songs = [Song(id: "one"), Song(id: "two")]
    let cache = TracklistDiskCache(directory: folder, limit: 2, byteLimit: 4096, entryByteLimit: 2048)
    await cache.save(songs, for: descriptor, generation: 0, now: now)
    let restored = TracklistDiskCache(directory: folder)
    check(await restored.load(for: descriptor, generation: 0, now: now) == songs,
          "Tracklists must survive a new cache instance / process restart")
    var changed = descriptor
    changed.trackCount = 3
    check(await restored.load(for: changed, generation: 0, now: now) == nil,
          "Changed album metadata must invalidate stale lists")
    await cache.save(songs, for: descriptor, generation: 0, now: now)
    check(await restored.load(for: descriptor, generation: 0, now: now.addingTimeInterval(86_401)) == nil,
          "Expired play parameters must fall back to fresh network data")
    await cache.save([songs[0]], for: descriptor, generation: 0, now: now)
    check(await cache.load(for: descriptor, generation: 0, now: now) == nil,
          "Partial album pagination must never become durable")
    for index in 0..<3 {
        var d = descriptor
        d.albumID = "album-\(index)"
        await cache.save(songs, for: d, generation: 0, now: now.addingTimeInterval(Double(index)))
    }
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    check(files.count == 2, "File count must remain bounded")
    try Data("corrupt".utf8).write(to: files[0])
    var corrupt = descriptor
    corrupt.albumID = files[0].lastPathComponent == TracklistDiskCache.filename(for: {
        var d = descriptor; d.albumID = "album-1"; return d
    }()) ? "album-1" : "album-2"
    check(await cache.load(for: corrupt, generation: 0, now: now) == nil, "Corruption must be a safe cache miss")
    await cache.reset(to: 1)
    await cache.save(songs, for: descriptor, generation: 0, now: now)
    check(await cache.load(for: descriptor, generation: 1, now: now) == nil,
          "A delayed pre-revocation write must not recreate personal metadata")
    await cache.save(songs, for: descriptor, generation: 1, now: now)
    check(await cache.load(for: descriptor, generation: 1, now: now) == songs,
          "New authorized session must still cache")
    let tinyFolder = folder.appendingPathComponent("tiny")
    let tiny = TracklistDiskCache(directory: tinyFolder, limit: 3, byteLimit: 300, entryByteLimit: 2048)
    await tiny.save(songs, for: descriptor, generation: 0, now: now)
    let tinyFiles = (try? FileManager.default.contentsOfDirectory(at: tinyFolder, includingPropertiesForKeys: nil)) ?? []
    let bytes = tinyFiles.reduce(0) { $0 + ((try? Data(contentsOf: $1).count) ?? 0) }
    check(bytes <= 300, "Byte budget must hold even for a single larger entry")
    print("PASS: restart restoration, full-list validation, TTL/fingerprint, corruption, count/byte budgets and revocation fencing")
}
Task { do { try await run(); exit(0) } catch { fatalError("\(error)") } }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-track-cache-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
