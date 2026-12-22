#!/usr/bin/env python3
"""Run production prefetch plus disk cache through restart, library completion and revocation."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
cache = (root / "Side.A/Side.A/TracklistDiskCache.swift").read_text().replace("import MusicKit", "")
cache = cache.replace("static let shared = TracklistDiskCache()",
                      "static let shared = TracklistDiskCache(directory: URL(fileURLWithPath: CommandLine.arguments[1]))")
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
prefetch = blocks.block(source, "struct IncompleteTracklist") + "\n@MainActor\n" + blocks.block(library, "final class TrackPrefetch")
swift = r"""
import Foundation
enum UIApplication { static let didReceiveMemoryWarningNotification = Notification.Name("test.memoryWarning") }
struct MusicItemID: Sendable { let rawValue: String }
struct Song: Codable, Sendable, Equatable { let id: String }
struct Album: Sendable {
    let id: MusicItemID
    let title: String
    let artistName = "Artist"
    let trackCount: Int
    let releaseDate: Date? = nil
}
@MainActor enum AppLanguage {
    static var locale = Locale(identifier: "zh-Hans")
    static var catalogLanguage: String { locale.identifier }
}
@MainActor enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
enum DemoLibrary { static func isDemo(_ c: MusicCollection) -> Bool { c.title == "Demo" } }
@MainActor enum Reads {
    static var count = 0
    static var blocked = false
    static var partial = false
    static var waiting: CheckedContinuation<Void, Never>?
    static var catalogCount = 0
    static var holdCatalog = false
    static var catalogWaiting: CheckedContinuation<Void, Never>?
}
enum MusicCollection: Sendable {
    var isSpotify: Bool { id.hasPrefix("spotify-") }
    case album(Album, catalog: Bool)
    case playlist
    case librarySongs([Song])
    var id: String {
        if case .album(let a, _) = self { return a.id.rawValue }
        return "playlist"
    }
    var title: String {
        if case .album(let a, _) = self { return a.title }
        return "Playlist"
    }
    var artist: String { "Artist" }
    var releaseDate: Date? { nil }
    var isStation: Bool { false }
    var isPersonalMix: Bool { false }
    var mixLastModified: Date? { nil }
    var isCatalog: Bool {
        if case .album(_, let catalog) = self { return catalog }
        return false
    }
    @MainActor func songs() async throws -> [Song] {
        Reads.count += 1
        if Reads.blocked { await withCheckedContinuation { Reads.waiting = $0 } }
        if Reads.partial { throw IncompleteTracklist(songs: [Song(id: "one")]) }
        return [Song(id: "one"), Song(id: "two")]
    }
    @MainActor func prewarmSongs(maximumSongs: Int) async -> [Song]? {
        guard let songs = try? await songs(), songs.count <= maximumSongs else { return nil }
        return songs
    }
    @MainActor func catalogSongs(librarySongs: [Song]) async -> [Song]? {
        Reads.catalogCount += 1
        if Reads.holdCatalog { await withCheckedContinuation { Reads.catalogWaiting = $0 } }
        if case .album(_, catalog: false) = self { return librarySongs + [Song(id: "three"), Song(id: "four")] }
        return nil
    }
}
""" + cache + prefetch + r"""
extension TrackPrefetch {
    func allowsDiskCache(_ collection: MusicCollection) -> Bool { diskDescriptor(collection) != nil }
}
@MainActor func run() async {
    let album = Album(id: MusicItemID(rawValue: "catalog"), title: "Title", trackCount: 2)
    let c = MusicCollection.album(album, catalog: true)
    let descriptor = TracklistCacheDescriptor(albumID: "catalog", title: "Title", artist: "Artist",
        releaseDate: nil, trackCount: 2,
        language: "metadata-v2|\(AppLanguage.catalogLanguage)")
    let first = TrackPrefetch()
    Reads.partial = true
    let incomplete = await first.quick(c)
    precondition(incomplete.count == 1 && first.cached(c) == nil,
                 "A partial response is displayable but must not freeze in memory")
    Reads.partial = false
    let songs = await first.quick(c)
    precondition(songs.count == 2 && Reads.count == 2, "Reopening after recovery must complete the list")
    var saved = false
    for _ in 0..<1000 {
        if await TracklistDiskCache.shared.load(for: descriptor, generation: 0) == songs { saved = true; break }
        await Task.yield()
    }
    precondition(saved, "Loaded complete catalog list must reach disk")
    let relaunched = TrackPrefetch()
    Reads.count = 0
    let restored = await relaunched.quick(c)
    precondition(restored == songs && Reads.count == 0, "Cold prefetch must restore disk before calling MusicKit")
    let ready = await TrackPrefetch().ready(c, timeout: 0.01)
    precondition(ready == songs && Reads.count == 0, "Mini-player handoff must use durable tracks too")
    let local = MusicCollection.album(Album(id: MusicItemID(rawValue: "local"), title: "Library", trackCount: 2), catalog: false)
    let warming = TrackPrefetch()
    warming.warm(local)
    let full = await warming.quick(local)
    precondition(full.count == 4 && warming.cached(local)?.count == 4,
                 "Library prefetch must still await complete catalog tracks")
    let localDescriptor = TracklistCacheDescriptor(albumID: "local", title: "Library", artist: "Artist",
        releaseDate: nil, trackCount: 2, language: descriptor.language)
    let localDisk = await TracklistDiskCache.shared.load(for: localDescriptor, generation: 0)
    precondition(localDisk == nil, "Library albums must not freeze partial lists across launches")
    let sharing = TrackPrefetch()
    Reads.count = 0; Reads.catalogCount = 0; Reads.blocked = true; Reads.holdCatalog = true
    sharing.warm(local)
    while Reads.waiting == nil { await Task.yield() }
    let mini = Task { try? await sharing.firstSongs(local) }
    for _ in 0..<50 { await Task.yield() }
    Reads.blocked = false; Reads.waiting?.resume(); Reads.waiting = nil
    while Reads.catalogWaiting == nil { await Task.yield() }
    let preview = await mini.value
    let early = try? await sharing.firstSongs(local)
    precondition(preview == songs && early == songs && Reads.count == 1 && sharing.cached(local) == nil,
                 "A mini and detail reader must share warm-up and show library rows before catalog completion")
    let upgrade = Task { await sharing.completedCatalog(local, shown: songs) }
    for _ in 0..<50 { await Task.yield() }
    Reads.holdCatalog = false; Reads.catalogWaiting?.resume(); Reads.catalogWaiting = nil
    let upgraded = await upgrade.value
    let again = await sharing.completedCatalog(local, shown: songs)
    precondition(upgraded == full && again == full && Reads.catalogCount == 1 && sharing.cached(local) == full,
                 "Catalog completion must reuse the same pending request and then the completed cache")
    let demo = MusicCollection.album(Album(id: MusicItemID(rawValue: "demo"), title: "Demo", trackCount: 2), catalog: false)
    MusicAuthorization.currentStatus = .denied
    Reads.count = 0; Reads.catalogCount = 0
    let demoCache = TrackPrefetch()
    let warmed = await demoCache.ready(demo, timeout: 0)
    let repeated = await demoCache.quick(demo)
    precondition(warmed == songs && repeated == songs && Reads.count == 1 && Reads.catalogCount == 0,
                 "Bundled songs must not wait for a poll, authorization or catalog completion")
    let coldDemo = TrackPrefetch()
    _ = await coldDemo.quick(demo)
    precondition(coldDemo.cached(demo) == songs, "A first direct demo page read must seed its cache")
    let spotifyAlbum = Album(id: MusicItemID(rawValue: "spotify-album-123"), title: "Release", trackCount: 2)
    let spotify = MusicCollection.album(spotifyAlbum, catalog: false)
    let spotifyCache = TrackPrefetch()
    Reads.count = 0; Reads.catalogCount = 0
    spotifyCache.warm(spotify)
    let remote = await spotifyCache.quick(spotify)
    precondition(spotifyCache.cached(spotify) == remote && remote == songs && Reads.count == 1 && Reads.catalogCount == 0,
                 "Spotify tracks must share one memory read and never request Apple catalog completion")
    MusicAuthorization.currentStatus = .authorized
    precondition(!spotifyCache.allowsDiskCache(.album(spotifyAlbum, catalog: true)),
                 "Apple Music authorization must not let Spotify metadata enter the disk cache")
    let lru = TrackPrefetch()
    let albums = (0...61).map {
        MusicCollection.album(Album(id: MusicItemID(rawValue: "lru-\($0)"), title: "LRU \($0)",
                                   trackCount: 2), catalog: false)
    }
    for album in albums.prefix(60) { lru.store(album, songs) }
    _ = lru.cached(albums[0])
    lru.store(albums[60], songs)
    precondition(lru.cached(albums[0]) != nil && lru.cached(albums[1]) == nil,
                 "Reading an old album must make it recently used")
    lru.store(albums[2], songs)
    lru.store(albums[61], songs)
    precondition(lru.cached(albums[2]) != nil && lru.cached(albums[3]) == nil,
                 "Refreshing an album must update recency too")
    AppLanguage.locale = Locale(identifier: "en")
    precondition(relaunched.cached(c) == nil, "Changing language invalidates in-memory text")
    Reads.count = 0
    _ = await relaunched.quick(c)
    precondition(Reads.count == 1, "A different language must request fresh localized metadata")
    Reads.blocked = true
    let languageRace = MusicCollection.album(Album(id: MusicItemID(rawValue: "language-race"),
        title: "Language race", trackCount: 2), catalog: true)
    let oldLanguage = Task { await relaunched.quick(languageRace) }
    while Reads.waiting == nil { await Task.yield() }
    AppLanguage.locale = Locale(identifier: "zh-Hant")
    Reads.blocked = false
    Reads.waiting?.resume(); Reads.waiting = nil
    let obsolete = await oldLanguage.value
    precondition(obsolete.isEmpty && relaunched.cached(languageRace) == nil,
                 "An English response finishing after a Chinese switch must not be tagged as Chinese")
    let localized = await relaunched.quick(languageRace)
    precondition(localized.count == 2, "The chosen language can reload after discarding the obsolete response")
    Reads.blocked = true
    let stale = MusicCollection.album(Album(id: MusicItemID(rawValue: "stale"), title: "Stale", trackCount: 2), catalog: true)
    relaunched.warm(stale)
    while Reads.waiting == nil { await Task.yield() }
    MusicAuthorization.currentStatus = .denied
    await relaunched.reset()
    Reads.waiting?.resume(); Reads.waiting = nil
    for _ in 0..<100 { await Task.yield() }
    precondition(relaunched.cached(stale) == nil && relaunched.cached(c) == nil,
                 "Revocation must reject late network results and existing memory")
    let files = (try? FileManager.default.contentsOfDirectory(atPath: CommandLine.arguments[1])) ?? []
    precondition(files.isEmpty, "Revocation must remove durable metadata and fence pending writes")
    print("PASS: prefetch/disk integration, cold reads without network, mini handoff, library completeness, language and revocation races")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-prefetch-cache-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check"), str(path / "cache")], check=True, timeout=20)
