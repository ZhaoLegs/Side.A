#!/usr/bin/env python3
"""Exercise actual disk cache TTL, restart, corruption, budgets and reset fencing."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
cache = root / "Side.A/Side.A/TracklistDiskCache.swift"
assert cache.exists(), "Tracklists have no disk cache across launches"
source = cache.read_text().replace("import MusicKit", "")
swift = r"""
import Foundation
struct Song: Codable, Sendable, Equatable {
    let id: String
    var playParameters: Int? = 1
    // The harness exercises a single cache actor at a time.
    static var decodes = 0
    init(id: String) { self.id = id }
    init(from decoder: Decoder) throws {
        Self.decodes += 1
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        playParameters = try values.decodeIfPresent(Int.self, forKey: .playParameters)
    }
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

    let batchFolder = folder.appendingPathComponent("batch")
    let batch = TracklistDiskCache(directory: batchFolder)
    let albums = (0..<64).map { i -> TracklistCacheDescriptor in
        var d = descriptor; d.albumID = "batch-\(i)"; return d
    }
    Song.decodes = 0
    for (index, album) in albums.enumerated() {
        await batch.save(songs, for: album, generation: 0, now: now.addingTimeInterval(Double(index)))
    }
    check(Song.decodes == 0, "Pruning must not re-decode previously saved songs")
    func exists(_ d: TracklistCacheDescriptor) -> Bool {
        FileManager.default.fileExists(atPath: batchFolder.appendingPathComponent(TracklistDiskCache.filename(for: d)).path)
    }
    check(albums.allSatisfy(exists), "All 64 records must still be present")
    check(await batch.load(for: albums[0], generation: 0, now: now.addingTimeInterval(70)) == songs,
          "Reading the oldest record must refresh its LRU position")
    await batch.save(songs, for: descriptor, generation: 0, now: now.addingTimeInterval(71))
    check(exists(albums[0]) && !exists(albums[1]), "Pruning must use the refreshed LRU order")
    check(Song.decodes == songs.count, "Only the explicit read should have decoded songs")
    let changedFile = batchFolder.appendingPathComponent(TracklistDiskCache.filename(for: albums[2]))
    try Data("invalid record".utf8).write(to: changedFile, options: .atomic)
    await batch.save(songs, for: descriptor, generation: 0, now: now.addingTimeInterval(86_400))
    check(!exists(albums[2]), "Pruning must invalidate changed, corrupt files")
    check(!exists(albums[0]) && exists(albums[3]), "An LRU touch must not extend metadata expiry")
    print("PASS: restart, validation, TTL, corruption, LRU, budgets, revocation and no repeated Song decodes")
}
Task { do { try await run(); exit(0) } catch { fatalError("\(error)") } }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-track-cache-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
