#!/usr/bin/env python3
"""Exercise production scope selection, album navigation and live queue replacement."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
assert "enum HomePlaybackOrder" in source, "Playback still navigates the unfiltered source list"
assert "static func scoped(" in source, "Followed scope needs ownership-aware filtering"
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

def block(marker):
    return motion.block(source, marker).replace("private ", "").replace("MusicKit.", "")

production = block("enum HomeFollowFilter") + "\n" + block("enum HomePlaybackOrder")
methods = "\n".join(block(marker) for marker in [
    "private struct PlaybackQueueContext", "private struct PreparedPlaybackQueue",
    "func setHomePlaybackOrder(", "private var playbackOrderRevision:",
    "private var playbackAlbumItems:", "private func removeUpcomingEntries(",
    "private func resolveAppendedAlbum(", "private func trackAutoNextQueue()",
    "private func nextAlbumAfterCurrent()", "private func computeNextAlbumAfterCurrent()", "private func previousAlbumAtQueueStart()",
    "private var atCurrentAlbumStart:",
    "private func beginAutoNext(",
    "private func removeAutoAppendedAlbum(",
    "private var currentAlbumLastEntryID:",
])
assert "music.setHomePlaybackOrder(snapshot.items)" in motion.block(
    library, "private func receivePreparedHomeCrateSnapshot")
assert "music.setHomePlaybackOrder(snapshot.items)" in motion.block(
    library, "private func commitHomeCrateRefresh")
assert "music.setHomePlaybackOrder(snapshot.items)" in motion.block(
    library, "private func finishHomeSearchFollowRefresh")
assert "music.setHomePlaybackOrder(displayed.items)" in motion.block(
    library, "private func pruneHomeCrateSnapshots")

swift = r"""
import Foundation
typealias MusicItemID = String
enum MusicCollection: Equatable {
    case album(String, String, String)
    case mix(Date)
    case station
    var isStation: Bool { self == .station }
    case librarySongs
    var id: String { if case .album(let id, _, _) = self { return id }; return mixLastModified == nil ? "songs" : "mix" }
    var mixLastModified: Date? { if case .mix(let date) = self { return date }; return nil }
    var title: String { if case .album(_, let title, _) = self { return title }; return "Songs" }
    var artist: String { if case .album(_, _, let artist) = self { return artist }; return "" }
    var catalogArtistID: String? { nil }
    var isCatalog: Bool { true }
}
struct Song { let id: String }
enum ZoomLog { static func log(_ text: String) {} }
enum MusicPlayer {
    enum Queue {
        struct Entry: Identifiable {
            enum Item { case song(Song) }
            let id: String
            var item: Item?
            var transientItem: Any? = nil
        }
    }
}
@MainActor final class ApplicationMusicPlayer {
    final class Queue {
        enum Position { case tail }
        var entries: [MusicPlayer.Queue.Entry]
        var currentEntry: MusicPlayer.Queue.Entry?
        var inserting: CheckedContinuation<Void, Never>?
        var blockInsert = false
        init(_ ids: [String]) {
            entries = ids.map { .init(id: $0, item: .song(Song(id: $0))) }
            currentEntry = entries.first
        }
        func insert(_ songs: [Song], position: Position) async throws {
            if blockInsert { await withCheckedContinuation { inserting = $0 } }
            entries += songs.map { .init(id: $0.id, item: .song($0)) }
        }
    }
    var queue = Queue(["a1", "a2"])
    var playbackTime = 37.0
    var paused = true
    enum Shuffle { case off, songs }
    struct State { var shuffleMode = Shuffle.off }
    var state = State()
}
""" + production + r"""
@MainActor final class Store {
    var collections = [MusicCollection]()
    var displayedLovedItems = [MusicCollection]() { didSet { listRevision += 1 } }
    var lovedItems: [MusicCollection] { displayedLovedItems }
    var homePlaybackItems: [MusicCollection]?
    var homePlaybackRevision = 0
    var listRevision = 0
    var queueOwner: (id: String, title: String, favorites: Bool)? = ("a", "A", false)
    var isStationQueue = false
    var queueOwnerCollection: MusicCollection? = .album("a", "A", "Artist")
    var queueOwnerSongIDs = Set<String>()
    var queueOwnerEntryIDs = Set<String>()
    var currentAlbumTitle = "A"
    var nextAlbumMemo: (key: String, pick: MusicCollection?)?
    var hasNextKey = ""
    var endArmed = false
    var existingPlayer: ApplicationMusicPlayer? = ApplicationMusicPlayer()
    var player: ApplicationMusicPlayer { existingPlayer! }
    var demoAudio = Demo()
    struct Demo { var active = false }
    var authorized = true
    var autoNextAlbum = true
    var playMode = 0
    var crossfadeEnabled = true
    var hasCurrentTrack = true
    var isPreparing = false
    var queueGeneration = 0
    var preparedQueue: PreparedPlaybackQueue?
    var appendingNext = false
    var autoNextBusy = false
    var playbackPauseRequested = false
    var playbackErrorRequest = 0
    var pendingUserPlaybackRequest: Int?
    struct Sleep {
        enum Mode { case album }
        var mode: Mode?
    }
    var sleep = Sleep()
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == playbackErrorRequest && !playbackPauseRequested }
    var playedAlbum: MusicCollection?
    var recoveredNext: MusicCollection?
    var lastNoAppendWhy = ""
    var appendedNext: (id: String, title: String, collection: MusicCollection, songIDs: Set<String>, entryIDs: Set<String>)?
    var autoAdvanceFrom: String?
    var autoAdvanceFromCollection: MusicCollection?
    var autoAdvanceTo: MusicCollection?
    var autoAdvanceToken = 0
    var fetchWaiting: CheckedContinuation<[Song], Never>?
    var blockFetch = false
    func playable(_ album: MusicCollection, homeOrder: Bool = false) async -> [Song] {
        if blockFetch { return await withCheckedContinuation { fetchWaiting = $0 } }
        return [Song(id: album.id + "1")]
    }
    func applyCrossfade() {}
    func checkSleepTimer() {}
    func parkSleepAlbumTail() {}
    func resumeAutoNextAtQueueEnd() { recoveredNext = nextAlbumAfterCurrent() }
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection,
              favoritesContext: Bool? = nil, request: Int? = nil) async -> Bool {
        playedAlbum = collection
        queueGeneration += 1
        queueOwner = (collection.id, collection.title, favoritesContext ?? false)
        queueOwnerCollection = collection
        return true
    }
""" + methods + r"""
}
func album(_ id: String, _ artist: String = "Artist") -> MusicCollection {
    .album(id, id.uppercased(), artist)
}
@MainActor func run() async {
    let a = album("a"), b = album("b"), c = album("c")
    let pending = Store()
    pending.collections = [a, b]
    pending.pendingUserPlaybackRequest = 1
    pending.beginAutoNext(to: b, from: "a", favorites: false, reason: "test")
    precondition(!pending.autoNextBusy, "Auto-next must not borrow a pending user request")
    pending.trackAutoNextQueue()
    precondition(!pending.appendingNext, "Auto-append must wait for the pending user selection")
    let tail = Store()
    tail.collections = [a, b]
    tail.queueOwnerEntryIDs = ["a1", "a2"]
    var cached = Store.PreparedPlaybackQueue(identity: ObjectIdentifier(tail.player.queue),
        context: .init(fromCatalog: true, collectionID: "a", favorites: false), songIDs: ["a1", "a2"])
    cached.resolve(tail.player.queue.entries)
    precondition(!cached.matchesPrefix(["a2", "a1", "b1"]))
    tail.preparedQueue = cached
    tail.trackAutoNextQueue()
    while tail.appendingNext { await Task.yield() }
    precondition(tail.appendedNext?.id == "b" && tail.preparedQueue?.entries?.count == 2)
    precondition(tail.currentAlbumLastEntryID == "a2" && tail.preparedQueue?.entries?["b1"] == nil)
    tail.player.queue.currentEntry = tail.player.queue.entries.last
    tail.resolveAppendedAlbum(from: tail.player.queue)
    precondition(tail.queueOwner?.id == "b" && tail.preparedQueue == nil)
    let owned = MusicCollection.album("owned", "Owned", "English Name")
    let wrong = MusicCollection.album("wrong", "Wrong", "周杰伦")
    let library = MusicCollection.album("library", "Library", "周杰倫")
    let scopes = [owned, wrong, library, b]
    let owners: [String: Set<String>] = ["owned": ["jay"], "wrong": ["other"]]
    precondition(HomeFollowFilter.scoped(scopes, onlyFollowed: false,
        followedArtistNames: ["jay": "周杰伦"], artistOwnership: owners) == scopes)
    precondition(HomeFollowFilter.scoped(scopes, onlyFollowed: true,
        followedArtistNames: ["jay": "周杰伦"], artistOwnership: owners).map(\.id) == ["owned", "library"])
    precondition(HomeFollowFilter.scoped(scopes, onlyFollowed: true,
        followedArtistNames: [:], artistOwnership: owners).isEmpty)
    precondition(HomePlaybackOrder.neighbor(in: [c, a, b], ownerID: "a", ownerTitle: "A", next: true) == b)
    precondition(HomePlaybackOrder.neighbor(in: [c, a, b], ownerID: "a", ownerTitle: "A", next: false) == c)
    precondition(HomePlaybackOrder.neighbor(in: [a, .station, b], ownerID: "a", ownerTitle: "A", next: true) == b)
    precondition(HomePlaybackOrder.neighbor(in: [a, .station, b], ownerID: "b", ownerTitle: "B", next: false) == a)
    precondition(HomePlaybackOrder.neighbor(in: [c, b], ownerID: "a", ownerTitle: "A", next: true) == nil)
    let store = Store()
    store.autoNextAlbum = false
    store.collections = [a, b, c]
    store.setHomePlaybackOrder([c, a, b])
    precondition(store.nextAlbumAfterCurrent() == b)
    store.setHomePlaybackOrder([b, a, c])
    precondition(store.nextAlbumAfterCurrent() == c)
    store.autoNextAlbum = true
    store.player.playbackTime = 0
    store.queueOwnerSongIDs = ["a1", "a2"]
    precondition(store.previousAlbumAtQueueStart() == b, "Previous album must follow the new order")
    store.isStationQueue = true
    precondition(store.previousAlbumAtQueueStart() == nil, "Station skips must not start an adjacent album")
    precondition(store.nextAlbumAfterCurrent() == nil, "A cached adjacent album must not be appended to radio")
    store.isStationQueue = false
    store.player.queue.currentEntry = store.player.queue.entries[1]
    precondition(store.previousAlbumAtQueueStart() == nil, "Previous within an album keeps its track order")
    store.player.queue.currentEntry = store.player.queue.entries[0]
    store.player.playbackTime = 4
    precondition(store.previousAlbumAtQueueStart() == nil, "After three seconds retain native restart behavior")
    store.displayedLovedItems = [a, b]
    store.queueOwner = ("a", "A", true)
    precondition(store.nextAlbumAfterCurrent() == b, "Home filtering cannot change a favorites queue")
    store.displayedLovedItems = [b]
    precondition(store.nextAlbumAfterCurrent() == nil, "Removed favorites must not fall back to home")

    let live = Store()
    live.queueOwnerEntryIDs = ["a1", "a2"]
    live.collections = [a, b, c]
    live.homePlaybackItems = [a, b, c]
    live.player.queue.entries += [.init(id: "b1", item: .song(Song(id: "b1")))]
    live.appendedNext = ("b", "B", b, ["b1"], ["b1"])
    precondition(live.currentAlbumLastEntryID == "a2", "Album end excludes automatically appended B")
    live.queueOwnerSongIDs = ["a1", "a2"]
    live.player.queue.entries.append(.init(id: "a2-manual", item: .song(Song(id: "a2"))))
    precondition(live.currentAlbumLastEntryID == "a2",
                 "A second entry for the same song must not extend the album boundary")
    live.player.queue.entries.removeLast()
    let unresolved = Store()
    unresolved.queueOwnerSongIDs = ["a1", "a2"]
    unresolved.player.queue.entries[1] = .init(id: "a2-new", item: nil, transientItem: Song(id: "a2"))
    unresolved.player.queue.entries.append(.init(id: "b1", item: .song(Song(id: "b1"))))
    precondition(unresolved.currentAlbumLastEntryID == "a2-new",
                 "An unresolved album song remains the boundary before a queued song")
    live.removeAutoAppendedAlbum()
    precondition(live.player.queue.entries.map(\.id) == ["a1", "a2"] && live.appendedNext == nil,
                 "Disabling auto-next must remove an already appended album")
    live.player.queue.entries += [.init(id: "b1", item: .song(Song(id: "b1")))]
    live.appendedNext = ("b", "B", b, ["b1"], ["b1"])
    live.autoNextAlbum = false
    live.setHomePlaybackOrder([a, c])
    precondition(live.player.queue.entries.map(\.id) == ["a1", "a2"])
    precondition(live.player.queue.currentEntry?.id == "a1" && live.player.playbackTime == 37 && live.player.paused,
                 "Changing filters must preserve current track, time and paused state")
    live.removeUpcomingEntries(["a1", "a2"], from: live.player.queue)
    precondition(live.player.queue.entries.map(\.id) == ["a1"], "Never remove the current entry")

    let refreshed = Store()
    let old = MusicCollection.mix(Date(timeIntervalSince1970: 1000))
    let new = MusicCollection.mix(Date(timeIntervalSince1970: 605800))
    refreshed.homePlaybackItems = [a, old]
    refreshed.player.queue.entries.append(.init(id: "old", item: .song(Song(id: "old"))))
    refreshed.appendedNext = ("mix", old.title, old, ["old"], ["old"])
    refreshed.setHomePlaybackOrder([a, new])
    while refreshed.appendingNext { await Task.yield() }
    precondition(refreshed.appendedNext?.collection == new &&
                 refreshed.player.queue.entries.map(\.id) == ["a1", "a2", "mix1"] &&
                 refreshed.player.queue.currentEntry?.id == "a1" && refreshed.player.playbackTime == 37,
                 "Refresh future mix tracks without interrupting or seeking the current CD")

    let fetching = Store()
    fetching.collections = [a, b, c]
    fetching.homePlaybackItems = [a, b, c]
    fetching.blockFetch = true
    fetching.trackAutoNextQueue()
    while fetching.fetchWaiting == nil { await Task.yield() }
    fetching.setHomePlaybackOrder([a, c])
    fetching.blockFetch = false
    fetching.fetchWaiting?.resume(returning: [Song(id: "b1")]); fetching.fetchWaiting = nil
    while fetching.appendingNext { await Task.yield() }
    for _ in 0..<100 { await Task.yield() }
    precondition(fetching.appendedNext?.id == "c" && !fetching.player.queue.entries.contains { $0.id == "b1" },
                 "A stale song fetch must not append the old next album")

    let inserting = Store()
    inserting.collections = [a, b, c]
    inserting.homePlaybackItems = [a, b, c]
    inserting.player.queue.blockInsert = true
    inserting.trackAutoNextQueue()
    while inserting.player.queue.inserting == nil { await Task.yield() }
    inserting.setHomePlaybackOrder([a, c])
    inserting.player.queue.blockInsert = false
    inserting.player.queue.inserting?.resume(); inserting.player.queue.inserting = nil
    while inserting.appendingNext { await Task.yield() }
    for _ in 0..<100 { await Task.yield() }
    precondition(inserting.appendedNext?.id == "c" && inserting.player.queue.entries.map(\.id) == ["a1", "a2", "c1"],
                 "An insertion finishing after a filter change must replace its stale tail")
    precondition(inserting.player.queue.currentEntry?.id == "a1" && inserting.player.playbackTime == 37)
    let endFetch = Store()
    endFetch.collections = [a, b, c]
    endFetch.homePlaybackItems = [a, b, c]
    endFetch.blockFetch = true
    endFetch.beginAutoNext(to: b, from: "a", favorites: false, reason: "test")
    while endFetch.fetchWaiting == nil { await Task.yield() }
    endFetch.setHomePlaybackOrder([a, c])
    endFetch.blockFetch = false
    endFetch.fetchWaiting?.resume(returning: [Song(id: "b1")]); endFetch.fetchWaiting = nil
    while endFetch.autoNextBusy { await Task.yield() }
    precondition(endFetch.playedAlbum == nil && endFetch.recoveredNext == c,
                 "End-of-queue loading must reject an obsolete album and recover in the new order")

    let favorites = Store()
    favorites.queueOwner = ("a", "A", true)
    favorites.displayedLovedItems = [a, b, c]
    favorites.homePlaybackItems = [a, b, c]
    favorites.blockFetch = true
    favorites.beginAutoNext(to: b, from: "a", favorites: true, reason: "test")
    while favorites.fetchWaiting == nil { await Task.yield() }
    favorites.setHomePlaybackOrder([a, c])
    favorites.blockFetch = false
    favorites.fetchWaiting?.resume(returning: [Song(id: "b1")]); favorites.fetchWaiting = nil
    while favorites.autoNextBusy { await Task.yield() }
    precondition(favorites.playedAlbum == b && favorites.queueOwner?.favorites == true,
                 "Home changes during favorite-album loading must preserve its original queue context")

    let sharedSong = Store()
    sharedSong.autoNextAlbum = false
    sharedSong.collections = [a, b]
    sharedSong.queueOwnerSongIDs = ["a1", "a2"]
    sharedSong.appendedNext = ("b", "B", b, ["a1"], ["b-entry"])
    sharedSong.resolveAppendedAlbum(from: sharedSong.player.queue)
    precondition(sharedSong.queueOwner?.id == "a", "A shared song ID cannot falsely advance album ownership")
    sharedSong.player.queue.currentEntry = .init(id: "b-entry", item: .song(Song(id: "a1")))
    sharedSong.resolveAppendedAlbum(from: sharedSong.player.queue)
    precondition(sharedSong.queueOwner?.id == "b" && sharedSong.autoAdvanceTo == b,
                 "Any inserted playlist entry must resolve its actual album ownership")
    precondition(sharedSong.autoAdvanceFromCollection == a,
                 "The boundary must retain the ended album before ownership changes")
    let removed = Store()
    removed.autoNextAlbum = false
    removed.collections = [c]
    removed.homePlaybackItems = [c]
    removed.appendedNext = ("b", "B", b, ["b1"], ["b-entry"])
    removed.player.queue.currentEntry = .init(id: "b-entry", item: .song(Song(id: "b1")))
    removed.resolveAppendedAlbum(from: removed.player.queue)
    precondition(removed.autoAdvanceTo == b && removed.queueOwnerCollection == b,
                 "An album already playing must resolve even after it leaves the visible lists")
    let regeneratedEntry = Store()
    regeneratedEntry.autoNextAlbum = false
    regeneratedEntry.collections = [a, b]
    regeneratedEntry.queueOwnerSongIDs = ["a1", "a2"]
    regeneratedEntry.appendedNext = ("b", "B", b, ["b1", "b2"], ["inserted-b1", "inserted-b2"])
    regeneratedEntry.player.queue.currentEntry = .init(id: "system-b2", item: .song(Song(id: "b2")))
    regeneratedEntry.resolveAppendedAlbum(from: regeneratedEntry.player.queue)
    precondition(regeneratedEntry.autoAdvanceTo == b && regeneratedEntry.autoAdvanceFromCollection == a,
                 "A regenerated system entry ID must still resolve a song belonging only to the appended album")
    print("PASS: all/followed ownership, displayed order, previous/next, favorites isolation, preserved playback and async races")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-home-playback-order-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=30)
