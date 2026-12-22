#!/usr/bin/env python3
"""Home tap playback handoff and single-cover focus after mini-player dismissal."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
layouts = " ".join(blocks.block(source, "private var crateOrGrid:").split())
wall, shelf = layouts.split("case .wall:", 1)[1].split("case .shelf, .vertical:", 1)
assert "HomeCoverWall(" in wall and "onOpen: openFromCrate" in wall
assert "onFocus: focusPreviewAlbum" in wall.split("SingleAlbumWall(", 1)[1].split("HomeCoverWall(", 1)[0]
assert "HomeCrateStackView(" in shelf and "onOpen: openFromCrate" in shelf
closing = blocks.block(source, ".onChange(of: closing)")
closed = blocks.block(source.split(closing, 1)[1], ".onChange(of: presented)")
assert "if !open { miniWallEntryID = nil" in " ".join(closed.split())
methods = "\n".join(blocks.block(source, marker).replace("private ", "") for marker in [
    "private func playStationFromHome(", "private func openFromCrate(", "private func hidesCurrentPlayback(",
    "private func focusPreviewAlbum(", "private var suggestedCollection:", "private var idleHomeAlbum:",
    "private var miniUsesCurrentTrack:", "private var miniAlbum:",
    "private func openNowPlaying()", "private func openPreloaded(",
    "private func openAsSheet(", "private func openCollection(",
    "private func waitForLanding()", "private func shouldAutoplay(", "private func finishCoverPlayback(",
    "private var autoplayControlsPending:",
])
methods += "\nfunc closingChanged(_ closing: Bool) {" + closing.split("_, closing in", 1)[1]
swift = r"""
import Foundation
import QuartzCore
struct SingleGroup {
    let tracks: [Song]
    var sources: [String: MusicCollection] = [:]
    func cached() -> [Song]? { tracks }
    func load() async throws -> [Song] { tracks }
}
enum PlaybackHaptic { static func fire() {} }
struct Song { let id: String; var playParameters: Bool? = true }
struct MusicCollection {
    let id: String
    var isPersonalMix = false
    var isStation = false
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
""" + blocks.block(source, "func matchesMixQueue(") + r"""
    var title: String { id }
    var artist: String { id + "-artist" }
    var isCatalog: Bool { true }
    var tracks: [Song] { [Song(id: id + "-first")] }
    func songs() async throws -> [Song] { tracks }
}
enum DemoLibrary { static func isDemo(_ c: MusicCollection) -> Bool { false } }
enum DemoMode { static let enabled = false }
enum CoverWallDensity { case one, three }
""" + blocks.block(source, "enum HomeLayout:") + r"""
@MainActor enum DetailHintHistory {
    enum Scope { case preview, connected }
    enum Hint { case wall, shelf }
    static var events = [(Hint, Scope)]()
    static func scope(authorized: Bool, isDemo: Bool) -> Scope { authorized && !isDemo ? .connected : .preview }
    static func complete(_ hint: Hint, scope: Scope) { events.append((hint, scope)) }
}
enum OpenLog { static var trace = false }
enum ZoomLog { static func log(_ s: String) {} }
func L(_ s: String) -> String { s }
struct Transaction { var disablesAnimations = false }
func withTransaction(_ t: Transaction, _ work: () -> Void) { work() }
func withoutAnimation(_ work: () -> Void) { work() }
enum AlbumData { static let featuredIndex = 0 }
@MainActor enum AlbumColorBackdrop {
    static func prefetch(_ c: MusicCollection, seed: Int? = nil) {}
    static func isReady(_ c: MusicCollection) -> Bool { true }
    static func isPending(_ c: MusicCollection) -> Bool { false }
}
@MainActor final class TrackPrefetch {
    static let shared = TrackPrefetch()
    func firstSongs(_ c: MusicCollection) async throws -> [Song] {
        if let cached = await restored(c) { return cached }
        return try await c.songs()
    }
    var cache = [String: [Song]]()
    var waiting = [String: CheckedContinuation<[Song]?, Never>]()
    var holdRestore = false
    var restoreWaiting: CheckedContinuation<Void, Never>?
    func cached(_ c: MusicCollection) -> [Song]? { cache[c.id] }
    func inFlight(_ c: MusicCollection) async -> [Song]? { cache[c.id] }
    func restored(_ c: MusicCollection) async -> [Song]? {
        if holdRestore { await withCheckedContinuation { restoreWaiting = $0 } }
        return cached(c)
    }
    func ready(_ c: MusicCollection, timeout: Double) async -> [Song]? {
        await withCheckedContinuation { waiting[c.id] = $0 }
    }
    func store(_ c: MusicCollection, _ songs: [Song]) { cache[c.id] = songs }
    func release(_ c: MusicCollection) { waiting.removeValue(forKey: c.id)?.resume(returning: c.tracks) }
}
@MainActor final class Music {
    var collections = [MusicCollection]()
    var browsingFavorites = false
    var currentSongID: String?
    var homeSingleGroups = [String: SingleGroup]()
    var authorized = true, showingDemo = false
    var requestID = 0, releases = [Int]()
    var pendingRequest: Int?
    var hasCurrentTrack = false, isPlaying = false
    var isPreparing = false, isRestoringPlayback = false
    var currentQueueCollection: MusicCollection?
    var position = 0.0
    var currentAlbumTitle = "", currentArtist = ""
    var played = [String]()
    var errorMessage: String?
    var acceptsPlayback = true
    var playbackRequestAccepted: Bool { acceptsPlayback }
    func playStation(_ c: MusicCollection, request: Int) async {
        played.append(c.id)
        releasePlaybackRequest(request)
    }
    func reservePlaybackRequest() -> Int {
        requestID += 1; pendingRequest = requestID; return requestID
    }
    func releasePlaybackRequest(_ request: Int) {
        releases.append(request)
        if pendingRequest == request { pendingRequest = nil }
    }
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { request == requestID }
    func play(_ song: Song, in: [Song], fromCatalog: Bool, collection: MusicCollection,
              request: Int? = nil) async -> Bool {
        guard request == requestID, acceptsPlayback else { return false }
        position = 0
        played.append(song.id); return true
    }
}
@MainActor final class Zoom {
    enum Tab { case library, favorites }
    var tab = Tab.library, inlineSearch = false, homeCratePreview = true, detailPaged = false
    var homeSingleGroups = [String: SingleGroup]()
    struct Artwork { var image: Int? }
    var miniArtwork: Artwork?
    var fromFavorites = false, slideChrome = false, rowEntry = false, rowGyro = 0
    var crateLidWanted = false
    var caseEntry = false, openFromMini = false, searchResultOpen = false, searchSheetPresent = false
    var extPushFrames = [String: Int](), extPageList: [MusicCollection]?
    var flyToTile = false
    var miniEntryAlbumID: String?
    var sheetEntry = false, homeKeep = false
    var sheetDrag = 0.0, playbackStarting = 0
    var coverPlaybackPending: (albumID: String, request: Int)?
}
@MainActor final class Host {
    var homeLayout = HomeLayout.shelf
    var wallDensity = CoverWallDensity.one
    var miniWallEntryID: String?
    let music = Music(), zm = Zoom()
    var homeItems = [MusicCollection]()
    let homeHoldsDemoWhileLoading = false
    var focusCrateID: String?, focusHomeID: String?
    var homeSortTimelineCollection: MusicCollection? { homeItems.first }
    struct Snapshot { var suggestion: String? }
    var homeTimelineMiniContent: Snapshot?
    var miniSuggestedCollection: MusicCollection? { suggestedCollection }
    var resolvedPlayingCollection: MusicCollection? { music.currentQueueCollection ?? nowPlayingCollection }
    func homeIndex(of id: String?, in items: [MusicCollection]) -> Int? { items.firstIndex { $0.id == id } }
    func warmCrateAlbum(_ c: MusicCollection) {}
    var targetKey: Int?, selectedIndex = 0, origin = 0
    var cellFrames = [Int: Int]()
    var sheetOpenGeneration = 0
    var detailPageLoadGeneration = 0
    var selectedCollection: MusicCollection?, nowPlayingCollection: MusicCollection?
    var browseAutoplayID: String?, collectionSongs: [Song]?
    var zoom = 1.0, contentAlpha = 1.0
    var presented = false, landed = false, closing = false
    var closeQueued = false, swipePlaybackControlsPending = false
    var opens = [String](), expansions = [String]()
    func open() { opens.append(selectedCollection!.id); presented = true; landed = true }
    func prefetchNeighbours() {}
    func upgradeToCatalogTracks(_ c: MusicCollection, shown: [Song]) {}
    func expandDiscIfCurrent(_ c: MusicCollection) { expansions.append(c.id) }
""" + methods + r"""
}
@MainActor func until(_ condition: () -> Bool) async {
    for _ in 0..<1000 { if condition() { return }; await Task.yield() }
    fatalError("Did not reach controlled metadata checkpoint")
}
@MainActor func drain() async { for _ in 0..<100 { await Task.yield() } }
@MainActor func queue(on album: MusicCollection, playing: Bool = true) -> Host {
    let host = Host()
    host.music.hasCurrentTrack = true
    host.music.isPlaying = playing
    host.music.currentAlbumTitle = album.title
    host.music.currentArtist = album.artist
    host.nowPlayingCollection = album
    return host
}
@MainActor func run() async {
    let a = MusicCollection(id: "all-A"), b = MusicCollection(id: "followed-B")
    let p = TrackPrefetch.shared
    let station = MusicCollection(id: "station-1", isStation: true)
    for layout in [HomeLayout.wall, .shelf] {
        let radio = Host()
        radio.homeLayout = layout
        radio.openFromCrate(station)
        await until { radio.music.played == [station.id] }
        precondition(!radio.presented && radio.selectedCollection == nil && p.waiting[station.id] == nil)
    }
    // During a cold tap the queue moves from A to the second track in a
    // grouped album outside the current filter. Opening must remain read-only.
    let advancing = queue(on: a)
    advancing.music.collections = [a]
    advancing.openNowPlaying()
    await until { p.waiting[a.id] != nil }
    advancing.music.currentQueueCollection = b
    advancing.music.browsingFavorites = true
    advancing.music.currentSongID = "remix"
    advancing.music.homeSingleGroups[b.id] = SingleGroup(tracks: b.tracks + [Song(id: "remix")],
                                                        sources: ["remix": b])
    p.release(a)
    await drain()
    precondition(advancing.zm.miniEntryAlbumID == b.id &&
                 advancing.opens == [b.id] && advancing.nowPlayingCollection?.id == b.id &&
                 advancing.collectionSongs?.last?.id == "remix" && advancing.targetKey == nil)
    precondition(advancing.music.requestID == 0 && advancing.music.played.isEmpty &&
                 advancing.music.currentSongID == "remix" && advancing.music.isPlaying)
    precondition(advancing.miniWallEntryID == nil, "Shelf details do not own a wall return")
    // On the one-cover wall, A is still playing after the swipe to B.
    // Once paused the bar previews B. A late focus callback must not retarget
    // the tap, but resuming A while the sheet warms should locate the live song.
    let c = MusicCollection(id: "other-C")
    for (warm, resume, focus) in [(true, false, b), (false, false, c), (false, false, a), (false, true, c)] {
        let paused = queue(on: a)
        paused.homeLayout = .wall
        paused.homeItems = [a, b, c]
        paused.music.collections = paused.homeItems
        paused.music.currentQueueCollection = a
        paused.music.currentSongID = a.tracks[0].id
        paused.music.position = 42.5
        paused.focusPreviewAlbum(b)
        precondition(paused.miniAlbum?.id == a.id)
        paused.music.isPlaying = false
        precondition(paused.miniAlbum?.id == b.id)
        p.cache[b.id] = warm ? b.tracks : nil
        paused.openNowPlaying()
        if !warm {
            await until { p.waiting[b.id] != nil }
            paused.focusPreviewAlbum(focus)
            paused.music.isPlaying = resume
            p.release(b)
        }
        await drain()
        let target = resume ? a : b
        precondition(paused.opens == [target.id] && paused.collectionSongs?.first?.id == target.tracks[0].id,
                     "Preview must open tapped B unless A resumed, got \(paused.opens)")
        precondition(paused.zm.miniEntryAlbumID == (resume ? a.id : nil))
        precondition(paused.miniWallEntryID == target.id, "Record the resolved mini album, including a paused preview")
        paused.zm.detailPaged = true
        paused.selectedCollection = c
        paused.closingChanged(true)
        precondition(paused.focusCrateID == c.id && paused.miniAlbum?.id == (resume ? a.id : c.id),
                     "Only a paused bar should preview the page on return")
        paused.focusPreviewAlbum(a)
        precondition(paused.miniAlbum?.id == a.id && paused.nowPlayingCollection?.id == a.id &&
                     paused.music.currentSongID == a.tracks[0].id && paused.music.isPlaying == resume &&
                     paused.music.position == 42.5 && paused.music.requestID == 0 && paused.music.played.isEmpty)
    }
    // A plays, B is on the wall, and the user pages the mini detail to C.
    // Only a committed close on the original single-cover surface can move B.
    p.cache[a.id] = a.tracks
    let mini = queue(on: a)
    mini.homeLayout = .wall
    mini.music.collections = [a, b, c]
    mini.homeItems = [a, b, c]
    mini.focusPreviewAlbum(b)
    mini.openNowPlaying()
    await drain()
    precondition(mini.miniWallEntryID == a.id && mini.selectedCollection?.id == a.id)
    mini.closingChanged(true)
    precondition(mini.focusCrateID == b.id, "Dismissal without paging must preserve the current cover")
    mini.zm.detailPaged = true
    mini.selectedCollection = c
    mini.closingChanged(false)
    precondition(mini.focusCrateID == b.id, "Cancelled dismissal must not move the wall")
    mini.zm.inlineSearch = true
    mini.closingChanged(true)
    mini.zm.inlineSearch = false
    mini.zm.tab = .favorites
    mini.closingChanged(true)
    mini.zm.tab = .library
    mini.wallDensity = .three
    mini.closingChanged(true)
    mini.wallDensity = .one
    mini.homeItems = [a, b]
    mini.closingChanged(true)
    precondition(mini.focusCrateID == b.id, "Other surfaces and filtered-out albums must not move the wall")
    mini.homeItems = [a, b, c]
    mini.closingChanged(true)
    precondition(mini.focusCrateID == c.id && mini.miniAlbum?.id == a.id &&
                 mini.music.requestID == 0 && mini.music.played.isEmpty,
                 "Returning to the browsed album must leave the live queue alone")
    p.cache.removeAll()
    // Selecting a followed album while the first cold sheet is pending must
    // preserve the latest request instead of invalidating A and discarding B.
    let latest = Host()
    latest.openFromCrate(a)
    await until { p.waiting[a.id] != nil }
    latest.openAsSheet(b, startPlayback: true)
    await drain()
    p.release(a); p.release(b)
    await drain()
    precondition(latest.opens == [b.id] && latest.music.played == ["followed-B-first"],
                 "Cold all→followed taps must open AND autoplay the latest album")
    p.cache.removeAll()
    let transferring = Host()
    p.holdRestore = true
    transferring.openAsSheet(a, startPlayback: true)
    await until { p.waiting[a.id] != nil }
    p.release(a)
    await until { p.restoreWaiting != nil }
    precondition(transferring.autoplayControlsPending,
                 "Opening the sheet must disable playback while its first songs load")
    precondition(transferring.music.pendingRequest == transferring.music.requestID,
                 "Prewarm must retain request ownership until the detail finishes starting playback")
    p.holdRestore = false
    p.restoreWaiting?.resume(); p.restoreWaiting = nil
    await drain()
    precondition(transferring.music.pendingRequest == nil && transferring.music.played == ["all-A-first"])
    precondition(!transferring.autoplayControlsPending && transferring.zm.coverPlaybackPending == nil)
    p.cache.removeAll()
    // A system state sample arriving during prewarming must not rewrite the
    // explicit play intent already captured at the user's tap.
    let captured = Host()
    captured.openAsSheet(b, startPlayback: true)
    await until { p.waiting[b.id] != nil }
    captured.music.isPlaying = true
    p.release(b); await drain()
    precondition(captured.music.played == ["followed-B-first"],
                 "The same sheet request must not re-evaluate autoplay after metadata loading")
    p.cache.removeAll()
    let cancelled = Host()
    cancelled.openAsSheet(a, startPlayback: true)
    await until { p.waiting[a.id] != nil }
    _ = cancelled.music.reservePlaybackRequest() // newer play/pause invalidates the old selection
    p.release(a); await drain()
    precondition(cancelled.music.played.isEmpty && !cancelled.autoplayControlsPending,
                 "A stale open must not supersede or block a newer user operation")
    p.cache.removeAll()
    let preview = Host()
    preview.homeLayout = .wall
    preview.openAsSheet(b, startPlayback: false)
    await until { p.waiting[b.id] != nil }
    p.release(b); await drain()
    precondition(preview.opens == [b.id] && preview.music.played.isEmpty, "A regular preview stays browsing only")
    precondition(preview.miniWallEntryID == nil, "A regular sheet must not claim a mini-player return")
    let playing = Host()
    playing.music.isPlaying = true
    p.cache[b.id] = b.tracks
    playing.openAsSheet(b, startPlayback: true)
    await drain()
    precondition(playing.music.played.isEmpty, "An initial tap while already playing keeps existing browsing behavior")

    // All layouts use openFromCrate. A direct tap on B while A plays owns
    // one request from the tap until the first playable track in B is started.
    precondition(DetailHintHistory.events.isEmpty, "Superseded and non-cover opens must not complete a hint")
    let tracks = [Song(id: "B-blocked", playParameters: nil), Song(id: "B-second"), Song(id: "B-third")]
    let cases = HomeLayout.allCases.flatMap { layout in
        [false, true].map { (layout, $0) }
    }
    for (layout, warm) in cases {
        let switching = queue(on: a)
        p.cache[b.id] = warm ? tracks : nil
        switching.homeLayout = layout
        switching.music.showingDemo = warm
        DetailHintHistory.events.removeAll()
        switching.openFromCrate(b)
        precondition(switching.music.pendingRequest == 1, "The home tap must reserve at tap time")
        if warm { precondition(switching.autoplayControlsPending, "A warm open must lock before its first frame") }
        if !warm {
            await until { p.waiting[b.id] != nil }
            precondition(DetailHintHistory.events.isEmpty)
            precondition(switching.music.played.isEmpty && switching.nowPlayingCollection?.id == a.id)
            p.waiting.removeValue(forKey: b.id)?.resume(returning: tracks)
        }
        await until { switching.music.pendingRequest == nil }
        precondition(DetailHintHistory.events.count == 1)
        precondition(DetailHintHistory.events[0] == (layout == .wall ? .wall : .shelf, warm ? .preview : .connected))
        precondition(switching.opens == [b.id] && switching.nowPlayingCollection?.id == b.id)
        precondition(switching.miniWallEntryID == nil, "A cover tap must not claim a mini-player return")
        precondition(switching.music.played == ["B-second"] && switching.expansions == [b.id],
                     "Switch once to the first playable song, regardless of track cache state")
        precondition(switching.music.releases == [1] && switching.zm.playbackStarting == 0)
    }

    let rejected = queue(on: a)
    rejected.music.acceptsPlayback = false
    rejected.openFromCrate(b)
    await until { rejected.music.pendingRequest == nil }
    precondition(rejected.nowPlayingCollection?.id == a.id && rejected.expansions.isEmpty,
                 "An unsuccessful switch must not relabel the original song or open the new disc")
    p.cache[a.id] = a.tracks
    for isPlaying in [true, false] {
        let same = queue(on: a, playing: isPlaying)
        same.openFromCrate(a)
        await drain()
        precondition(same.opens == [a.id] && same.music.requestID == 0 && same.music.played.isEmpty,
                     "Reopening the playing or paused album must preserve the current position")
        precondition(!same.shouldAutoplay(b, browsing: true), "Detail swipes must not replace a loaded queue")
    }
    let restored = queue(on: a)
    restored.nowPlayingCollection = nil
    restored.music.currentAlbumTitle = a.title.uppercased()
    restored.music.currentArtist = a.artist.uppercased()
    restored.openFromCrate(a)
    await drain()
    precondition(restored.opens == [a.id] && restored.music.requestID == 0 && restored.music.played.isEmpty,
                 "An ownerless restored queue must recognize its current title and artist")
    let differentArtist = queue(on: a)
    differentArtist.nowPlayingCollection = nil
    differentArtist.music.currentArtist = b.artist
    differentArtist.openFromCrate(a)
    await drain()
    precondition(differentArtist.music.played == ["all-A-first"],
                 "A different artist sharing the album title must still switch")
    let browsing = queue(on: a)
    browsing.openAsSheet(b, startPlayback: true)
    await drain()
    precondition(browsing.opens == [b.id] && browsing.music.requestID == 0 && browsing.music.played.isEmpty,
                 "Opening another album outside the home layouts must not interrupt active playback")

    p.cache[b.id] = nil
    let interrupted = queue(on: a)
    interrupted.openFromCrate(b)
    await until { p.waiting[b.id] != nil }
    let newer = interrupted.music.reservePlaybackRequest()
    p.release(b)
    await until { interrupted.music.releases == [1] }
    precondition(interrupted.music.pendingRequest == newer && interrupted.music.played.isEmpty
                 && interrupted.nowPlayingCollection?.id == a.id && interrupted.expansions.isEmpty,
                 "A cancelled home switch cannot replace the queue or release its successor")
    let dismissed = queue(on: a)
    p.cache[b.id] = tracks
    p.holdRestore = true
    dismissed.openFromCrate(b)
    await until { p.restoreWaiting != nil }
    dismissed.closing = true
    p.holdRestore = false
    p.restoreWaiting?.resume(); p.restoreWaiting = nil
    await until { dismissed.music.pendingRequest == nil }
    precondition(dismissed.music.played.isEmpty && dismissed.nowPlayingCollection?.id == a.id,
                 "Closing the sheet before its songs arrive must preserve the previous album")
    print("PASS: all home layouts, warm + cold switching, mini-player wall return, cancellation, browsing, handoff")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="sidea-sheet-autoplay-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=15)
