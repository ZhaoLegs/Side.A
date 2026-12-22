#!/usr/bin/env python3
"""Exercise mini-player selection, live transport, retained metadata and stale responses."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
bars = (root / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
mini = blocks.block(bars, "struct MiniPlayer: View")
timeline = blocks.block(library, "private var homeSortTimeline:")
assert timeline.index("captureHomeTimelineMiniSnapshot()") < timeline.index("homeTimelineScrubbing = active")
assert "if !busy { releaseHomeTimelineMiniSnapshotIfSettled() }" in library
# Both OS branches share one player across Home layouts.
assert sum(line.strip() == "homeMiniPlayer" for line in library.splitlines()) == 2
assert "homeMiniPlayer" in blocks.block(library, ".safeAreaBar(edge: .bottom, spacing: 0)")
assert library.count("frozenContent: homeTimelineMiniContent") == 1
assert library.count("previewingSelection: !miniUsesCurrentTrack") == 1
assert library.count("homeCoverURL: miniHomeCoverURL(for: cover.1)") == 1
assert ".task(id: homeCoverURL)" in mini
assert library.count("onNext: releaseHomeMiniPlaybackLocks") == 1
assert ".onChange(of: music.currentSongID)" in blocks.block(library, "private var homeBody:")
assert ".task(id: miniSuggestionRequestID)" in library
response_guard = "guard !Task.isCancelled, miniSuggestionRequestID == requestID else { return }"
assert response_guard in library
assert "guard homeTimelineMiniSnapshot == nil else { return }" in blocks.block(library, "private func preloadMiniAlbum()")
play = blocks.block(mini, "SystemPlaybackButton(isPlaying:")
next_button = blocks.block(mini, "NextTrackButton(size:")
assert "usesCurrentTrack ? music.isPlaying" in play
assert next_button.index("onNext()") < next_button.index("await music.skip(next: true)")
next_disabled = next_button.split("disabled:", 1)[1].split(") {", 1)[0]

def production(text, marker):
    return blocks.block(text, marker).replace("private ", "")

swift = r"""
import Foundation
struct Artwork: Equatable { let id: String }
struct OfficialCoverQuery: Equatable { let id: String; var title = "", artist = "" }
struct HomeCrateCoverSession {
    static let shared = HomeCrateCoverSession()
    func appleURL(for collection: MusicCollection, sessionID: UUID) -> URL? {
        URL(string: "https://example.invalid/\(collection.id)/448.jpg")
    }
}
typealias UIImage = String
final class ArtworkCache {
    static let shared = ArtworkCache()
    var bitmaps = [URL: UIImage]()
    var requests = [URL]()
    func cachedHomeCover(for url: URL) -> UIImage? { bitmaps[url] }
    func homeCrateImage(for url: URL) async -> UIImage? {
        requests.append(url)
        return "loaded \(url.absoluteString)"
    }
}
struct MusicItemID: Hashable { let rawValue: String }
struct Album { let id: MusicItemID }
struct SingleGroup {
    let tracks: [Song]
    var sources: [String: MusicCollection] = [:]
    func cached() -> [Song]? { tracks }
    func load() async throws -> [Song] { tracks }
}
struct Song {
    let id: MusicItemID
    let title: String, artistName: String
    let duration: Double?
    let artwork: Artwork?
    var playParameters: Bool? = true
    var albums: [Album]?
}
enum MusicCollection {
    case album(String)
    case mix(String, Date? = nil)
    case station(String)
    var isStation: Bool { if case .station = self { return true }; return false }
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
    var isPersonalMix: Bool { if case .mix = self { return true }; return false }
    var mixLastModified: Date? { if case .mix(_, let date) = self { return date }; return nil }
""" + production(library, "var cdContentID:") + r"""
""" + production(library, "func matchesMixQueue(") + "\n" + production(library, "var showsOwnCD:") + r"""
    static func album(_ album: Album, catalog: Bool) -> Self { .album(album.id.rawValue) }
    static func librarySongs(_ songs: [Song]) -> Self { .album("library-songs") }
    init(id: String) { self = .album(id) }
    var id: String { switch self { case .album(let id), .mix(let id, _), .station(let id): return id } }
    var title: String { "Album " + id }
    var artist: String { "Artist " + id }
    var artwork: Artwork? { Artwork(id: id) }
    var officialQuery: OfficialCoverQuery { OfficialCoverQuery(id: id) }
    var isCatalog: Bool { true }
}
enum HomeDisplayIdentity { static func key(_ c: MusicCollection) -> String { c.id } }
""" + production(crate, "struct CratePlaybackSelection:") + r"""
struct QueueFixture {
    struct Demo { var active = false }
    var demoAudio = Demo()
    var isStationQueue = false
    var queueOwnerCollection: MusicCollection?, queueOwner: MusicCollection?
    var currentSongID: MusicItemID?, currentSongCatalogID: MusicItemID?, currentCatalogID: MusicItemID?
    var queueOwnerSongIDs = Set<MusicItemID>(), queueOwnerEntryIDs = Set<String>()
""" + production(store, "var currentQueueCollection:") + r"""
}
struct PlaybackBookmark {
    struct Context { let collection: MusicCollection; var id: String { collection.id } }
    struct Checkpoint { let duration = 145.0 }
    let context: Context
    let song: Song?
    let checkpoint = Checkpoint()
    let hasNextSong = true
}
enum DemoMode { static var enabled = false }
enum DemoLibrary {
    static var shouldShow = false
    static func isDemo(_ song: Song) -> Bool { song.id.rawValue.hasPrefix("demo-") }
    static var tracks: [String: [Song]] = [:]
    static func songs(for collection: MusicCollection) -> [Song]? { tracks[collection.id] }
}
enum AlbumData { static let artist = "Demo artist" }
func L(_ s: String) -> String { s }
enum MusicRequestFailure {
    static func isCancellation(_ error: Error) -> Bool { false }
    static func message(_ error: Error) -> String { "error" }
}
final class TrackPrefetch {
    static let shared = TrackPrefetch()
    var cache = [String: [Song]]()
    func firstSongs(_ c: MusicCollection) async throws -> [Song] { cache[c.id] ?? [] }
}
final class AppleMusicStore {
    var usesSpotify = false
    var homeSingleGroups = [String: SingleGroup]()
    var currentQueueCollection: MusicCollection?
    var currentSong: Song?
    var collections = [MusicCollection](), displayedLovedItems = [MusicCollection]()
    var isPreparing = false
    static let demoDuration: Double = 100
    var hasCurrentTrack = false
    var isPlaying = false, isRestoringPlayback = false, authorized = true
    var rememberedPlayback: PlaybackBookmark?
    var currentAlbumTitle = "", currentArtist = ""
    var currentSongID: MusicItemID?
    var currentTitle = "Live title"
    var currentArtistDisplay = "Live artist"
    var duration: Double = 200
    var demoMiniTitle = "Demo title"
    var demoCoverName = "Demo cover"
    var currentArtwork: Artwork? = Artwork(id: "live")
    var freezesTransportWithoutMembership = false, hasNextTrack = false
    var errorMessage: String?
    var demoTrack = 0
    var actions = [String]()
    var request = 0
    @MainActor func togglePlayback() async { actions.append("toggle") }
    @MainActor func skip(next: Bool) async { actions.append("skip") }
    func pausePlayback() { actions.append("pause") }
    func nextDemo() { actions.append("demo-next") }
    func selectDemo(_ index: Int) { actions.append("demo") }
    @MainActor func resumeRememberedPlayback(next: Bool) async -> Bool {
        actions.append(next ? "resume-next" : "resume"); return true
    }
    func reservePlaybackRequest() -> Int { request += 1; return request }
    func releasePlaybackRequest(_ id: Int) {}
    func isCurrentPlaybackRequest(_ id: Int) -> Bool { request == id }
    func finishPlaybackFeedback(accepted: Bool) {}
    var playbackRequestAccepted = true
    @MainActor func playStation(_ c: MusicCollection, request: Int) async { actions.append(c.id) }
    @MainActor func playHomeTrack(in collection: MusicCollection, offset: Int, loaded: [Song]?, request: Int) async -> Bool {
        let songs = (loaded ?? TrackPrefetch.shared.cache[collection.id] ?? []).filter { $0.playParameters != nil }
        guard isCurrentPlaybackRequest(request), songs.indices.contains(offset) else { return false }
        actions.append(collection.id + "/" + songs[offset].id.rawValue)
        return true
    }
}
final class Zoom {
    enum Tab { case library, favorites }
    var tab = Tab.library, inlineSearch = false
    var closeBarLockedTitle: String?
    var closeBarLockedArtist: String?
}
""" + production(bars, "struct MiniSuggestion") + "\n" \
    + production(bars, "struct MiniPlayerContentSnapshot") + r"""
// Keep SwiftUI's reference-backed state semantics for the real suggestion closures.
@propertyWrapper final class State<T> {
    var wrappedValue: T
    init(wrappedValue: T) { self.wrappedValue = wrappedValue }
}
struct Home {
    static let debugMiniOfficialArg = false
    let homeCrateCoverSessionID = UUID()
    var homeCrateSnapshotReady = true
    let music = AppleMusicStore()
    let zm = Zoom()
    @State var homeTimelineScrubbing = false
    @State var crateWashPaused = false
    @State var suggestedCollection: MusicCollection? = MusicCollection(id: "a")
    @State var nowPlayingCollection: MusicCollection?
    @State var browseAutoplayID: String?
    @State var homeTimelineMiniSnapshot: HomeTimelineMiniSnapshot?
    @State var suggestID: String?
    @State var suggestSongs: [Song]?
""" + "\n".join(production(library, marker) for marker in [
        "private struct HomeTimelineMiniSnapshot",
        "private var idleHomeAlbum:",
        "private var miniUsesCurrentTrack:",
        "private var resumablePlayback:",
        "private var cratePlaybackSelection:",
        "private var resolvedPlayingCollection:",
        "private var miniAlbum:",
        "private func playStationFromHome(",
        "private var miniSuggestion:",
        "private func miniHomeCoverURL(",
        "private var miniCover:",
        "private func hidesCurrentPlayback(",
        "private var miniBarTitle:",
        "private var miniBarArtist:",
        "private var homeTimelineMiniContent:",
        "private var miniSuggestedCollection:",
        "private var miniSuggestionRequestID:",
        "private func captureHomeTimelineMiniSnapshot()",
        "private func releaseHomeTimelineMiniSnapshotIfSettled()",
        "private func releaseHomeMiniPlaybackLocks()",
    ]) + r"""
    func completeSuggestion(requestID: String, songs: [Song]) {
""" + response_guard + r"""
        suggestID = requestID; suggestSongs = songs
    }
    var display: Display {
        Display(music: music, previewingSelection: !miniUsesCurrentTrack,
                lockedTitle: zm.closeBarLockedTitle, lockedArtist: zm.closeBarLockedArtist,
                frozenContent: homeTimelineMiniContent, suggestion: miniSuggestion,
                coverArtwork: miniCover.0, coverOfficial: miniCover.1,
                homeCoverURL: miniHomeCoverURL(for: miniCover.1), onNext: releaseHomeMiniPlaybackLocks)
    }
}
struct Display {
    let music: AppleMusicStore
    var previewingSelection = false
    var lockedTitle: String?
    var lockedArtist: String?
    var frozenContent: MiniPlayerContentSnapshot?
    var suggestion: MiniSuggestion?
    var coverArtwork: Artwork?
    var coverOfficial: OfficialCoverQuery?
    var homeCoverURL: URL?
    @State var homeCover: (url: URL, image: UIImage?)?
    var onNext: () -> Void = {}
    var nextDisabled: Bool {
""" + next_disabled + r"""
    }
    func tapPlay()
""" + play[play.index("{"):] + r"""
    func tapNext()
""" + next_button[next_button.index("{"):] + "\n" + "\n".join(production(mini, marker) for marker in [
        "private var usesCurrentTrack:",
        "private var sug:",
        "private var displaySnapshot:",
        "private var title:",
        "private var artist:",
        "private var durationValue:",
        "private var discCoverName:",
        "private var discOfficial:",
        "private var discArtwork:",
        "private func homeImage(",
        "private func resolveHomeCover(",
    ]) + r"""
}
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { fatalError(message) }
}
@MainActor func expectAction(_ home: Home, _ action: String) async {
    for _ in 0..<1000 {
        if !home.music.actions.isEmpty { break }
        await Task.yield()
    }
    check(home.music.actions == [action], "Expected \(action), got \(home.music.actions)")
    home.music.actions.removeAll()
}
@MainActor func run() async {
let a = MusicCollection(id: "a"), b = MusicCollection(id: "b")
let aSong = Song(id: .init(rawValue: "a1"), title: "A song", artistName: "A artist", duration: 90, artwork: a.artwork)
let bSong = Song(id: .init(rawValue: "b1"), title: "B song", artistName: "B artist", duration: 180, artwork: b.artwork)
let bNext = Song(id: .init(rawValue: "b2"), title: "B next", artistName: "B artist", duration: 210, artwork: b.artwork)
var unavailable = aSong
unavailable.playParameters = nil
let bSongs = [unavailable, bSong, bNext]
var queue = QueueFixture(queueOwnerCollection: b, queueOwner: b)
queue.queueOwnerSongIDs = [bSong.id, bNext.id]
queue.currentSongID = aSong.id
check(queue.currentQueueCollection == nil, "An unrelated song cannot inherit the old owner")
queue.currentSongCatalogID = bNext.id
check(queue.currentQueueCollection?.id == b.id, "A catalog alias must retain the queued library album")
queue.currentSongID = nil
queue.currentSongCatalogID = nil
queue.currentCatalogID = .init(rawValue: "queue-item")
queue.queueOwnerEntryIDs = ["queue-item"]
check(queue.currentQueueCollection?.id == b.id, "A known queue entry is sufficient before Song resolves")
queue.demoAudio.active = true
check(queue.currentQueueCollection == nil, "Preview playback cannot reuse a retired MusicKit entry")
let radio = MusicCollection.station("station-1")
var radioQueue = QueueFixture(queueOwnerCollection: radio, queueOwner: radio)
check(radioQueue.currentQueueCollection == nil, "An old station cannot reclaim the queue")
radioQueue.isStationQueue = true
radioQueue.currentSongID = bSong.id
check(radioQueue.currentQueueCollection?.id == radio.id, "A station retains ownership across songs")
let stationHome = Home()
stationHome.suggestedCollection = radio
check(stationHome.miniSuggestion?.title == radio.title && stationHome.miniSuggestion?.canPlayNext == false,
      "The radio preview must not promise a first track or a second track")
stationHome.miniSuggestion?.play(0)
await expectAction(stationHome, radio.id)
let home = Home()
let cache = ArtworkCache.shared
var firstBar = home.display
let urlA = firstBar.homeCoverURL!
let urlB = HomeCrateCoverSession.shared.appleURL(for: b, sessionID: home.homeCrateCoverSessionID)!
cache.bitmaps[urlA] = "red A"
check(firstBar.homeImage(for: urlA) == "red A", "Use the shelf bitmap on the very first frame")
await firstBar.resolveHomeCover()
cache.bitmaps.removeAll()
check(cache.requests.isEmpty && firstBar.homeImage(for: urlA) == "red A",
      "A prewarmed cover must survive eviction without a second request")
firstBar.homeCoverURL = urlB
check(firstBar.homeImage(for: urlB) == nil, "Do not reuse A while waiting for B")
await firstBar.resolveHomeCover()
check(cache.requests == [urlB] && firstBar.homeImage(for: urlB) == "loaded \(urlB.absoluteString)",
      "A cold cover must join the matching shelf request")
firstBar.homeCoverURL = urlA
let stale = Task { @MainActor [firstBar] in await firstBar.resolveHomeCover() }
stale.cancel()
await stale.value
check(firstBar.homeImage(for: urlB) != nil && firstBar.homeImage(for: urlA) == nil,
      "A cancelled response cannot overwrite the newer cover")
// A bookmark may represent a song with no artwork or a single with its own
// artwork. Keep the selected album's cover while resuming the saved track.
for savedArtwork in [nil, Artwork(id: "old-single")] {
    let cold = Home()
    cold.suggestedCollection = a
    let saved = Song(id: .init(rawValue: "a4"), title: "Saved song", artistName: "Guest",
                     duration: 123, artwork: savedArtwork)
    cold.music.rememberedPlayback = PlaybackBookmark(context: .init(collection: a), song: saved)
    check(cold.display.discArtwork == a.artwork && cold.display.discOfficial == a.officialQuery
          && cold.display.homeCoverURL == urlA && cold.miniHomeCoverURL(for: b.officialQuery) == nil,
          "Cold launch must use the focused album cover and official query when saved artwork is \(savedArtwork?.id ?? "nil")")
    check(cold.display.title == saved.title && cold.display.artist == saved.artistName
          && cold.display.durationValue == 123 && cold.miniSuggestionRequestID == nil,
          "Choosing album artwork must not replace the saved song with the first track")
    cold.display.tapPlay()
    await expectAction(cold, "resume")
    check(cold.nowPlayingCollection?.id == a.id && cold.music.request == 0,
          "Cold launch must resume the remembered queue without starting a new one")
}
let resumeHome = Home()
resumeHome.music.rememberedPlayback = PlaybackBookmark(context: .init(collection: a), song: aSong)
resumeHome.suggestedCollection = b
check(resumeHome.resumablePlayback == nil && resumeHome.miniSuggestionRequestID == b.id
      && resumeHome.miniAlbum?.id == b.id && resumeHome.display.title == b.title
      && resumeHome.display.discArtwork == b.artwork,
      "Last played album must not override the focused album before the first play")
resumeHome.completeSuggestion(requestID: b.id, songs: bSongs)
check(resumeHome.display.title == "B song", "The selected song replaces only its own album placeholder")
resumeHome.suggestedCollection = a
check(resumeHome.miniSuggestionRequestID == nil,
      "a resume suggestion must not fetch an unrelated focused album's first song")
resumeHome.captureHomeTimelineMiniSnapshot()
resumeHome.suggestedCollection = b
check(resumeHome.homeTimelineMiniSnapshot?.collection?.id == a.id,
      "a held resume entry must open its remembered collection rather than the focused album")
resumeHome.display.tapPlay()
await expectAction(resumeHome, "resume")
home.completeSuggestion(requestID: a.id, songs: [aSong])
home.captureHomeTimelineMiniSnapshot()
home.homeTimelineScrubbing = true
let held = home.homeTimelineMiniSnapshot!.content
check(held.title == "A song" && held.duration == 90, "capture the visible song and duration")
check(home.miniSuggestionRequestID == nil, "press-begin must suspend song requests")
home.suggestedCollection = b
check(home.display.homeCoverURL == urlA, "The held mini disc must keep A while the shelf scrolls past B")
home.completeSuggestion(requestID: "a", songs: [bSong])
check(home.suggestSongs?.first?.title == "A song", "a response arriving during scrubbing must be rejected")
home.releaseHomeTimelineMiniSnapshotIfSettled()
check(home.homeTimelineMiniSnapshot != nil, "the rack resting under a held finger must stay frozen")
home.homeTimelineScrubbing = false
home.crateWashPaused = true
home.releaseHomeTimelineMiniSnapshotIfSettled()
check(home.miniBarTitle == "A song", "lifting during inertia must not update metadata")
home.captureHomeTimelineMiniSnapshot()
check(home.miniBarTitle == "A song", "re-grabbing during inertia must retain the first snapshot")
home.crateWashPaused = false
home.releaseHomeTimelineMiniSnapshotIfSettled()
check(home.homeTimelineMiniSnapshot == nil && home.miniSuggestionRequestID == "b",
      "only the fully settled album may restart its song request")
home.completeSuggestion(requestID: "a", songs: [bSong])
check(home.suggestSongs?.first?.title == "A song", "an old album response must not overwrite the settled album")
home.completeSuggestion(requestID: "b", songs: [bSong])
check(home.suggestID == "b" && home.suggestSongs?.first?.title == "B song", "accept the final album response")
let player = home.music
player.hasCurrentTrack = true
player.demoCoverName = "later cover"
var display = Display(music: player, frozenContent: held)
check(display.title == "A song" && display.artist == "A artist" && display.durationValue == 90,
      "live playback changes must not replace held metadata")
check(display.discArtwork == Artwork(id: "a") && display.discOfficial == OfficialCoverQuery(id: "a")
      && display.discCoverName == "Demo cover", "all cover identity inputs must stay held")
check(display.sug == nil, "an accepted real queue must supersede the suggested playback action")
display.frozenContent = MiniPlayerContentSnapshot(playbackID: nil, title: "Empty", artist: "", duration: 0,
    coverName: "empty", artwork: nil, official: nil, suggestion: nil)
check(display.discArtwork == nil && display.discOfficial == nil,
      "nil held artwork must not fall through to a later live cover")
display.frozenContent = nil
check(display.title == "Live title" && display.durationValue == 200,
      "releasing the snapshot must restore live playback metadata")
home.captureHomeTimelineMiniSnapshot()
home.crateWashPaused = true
home.zm.closeBarLockedTitle = "held close title"
home.zm.closeBarLockedArtist = "held close artist"
home.releaseHomeMiniPlaybackLocks()
check(home.homeTimelineMiniSnapshot == nil && home.zm.closeBarLockedTitle == nil
      && home.zm.closeBarLockedArtist == nil,
      "Next must immediately discard browsing and close locks even while the rack moves")
display.frozenContent = held
player.currentSongID = MusicItemID(rawValue: "accepted-track")
player.isPlaying = true
check(display.title == "Live title" && display.artist == "Live artist"
      && display.discArtwork == Artwork(id: "live") && display.durationValue == 200,
      "starting a real track must supersede an idle browsing snapshot")
home.captureHomeTimelineMiniSnapshot()
let playingHold = home.homeTimelineMiniSnapshot!.content
check(playingHold.playbackID == "accepted-track", "capture the real playing identity")
display.frozenContent = playingHold
player.currentTitle = "Next song"
player.currentArtistDisplay = "Next artist"
player.duration = 240
player.currentArtwork = Artwork(id: "next-album")
player.currentSongID = MusicItemID(rawValue: "next-track")
check(display.title == "Next song" && display.artist == "Next artist"
      && display.discArtwork == Artwork(id: "next-album") && display.durationValue == 240,
      "Next must refresh all metadata before the rack settles")
check(home.homeTimelineMiniContent == nil && home.miniBarTitle == "Next song",
      "the home bar's content and close-copy title must reject an old track snapshot")

// A live queue wins throughout browsing. A paused queue yields to the
// selection without discarding its position, even if it has no next track.
func queuedHome() -> Home {
    let h = Home()
    h.music.hasCurrentTrack = true
    h.music.currentSongID = .init(rawValue: "live")
    h.music.currentAlbumTitle = a.title
    h.music.currentArtist = a.artist
    h.nowPlayingCollection = a
    h.suggestedCollection = b
    return h
}
let browsing = queuedHome()
let mix = MusicCollection.mix("favorites")
let personal = queuedHome()
let updated = MusicCollection.mix("favorites", Date(timeIntervalSince1970: 123))
check(updated.id == mix.id && updated.cdContentID != mix.cdContentID,
      "A refreshed mix retains the same focus but replaces its printed content")
let previewMix = Home()
previewMix.suggestedCollection = mix
previewMix.completeSuggestion(requestID: mix.cdContentID, songs: [aSong])
previewMix.suggestedCollection = updated
check(previewMix.miniSuggestionRequestID == updated.cdContentID && previewMix.display.title == mix.title,
      "The previous week's first song cannot be reused after the mix changes")
personal.music.currentQueueCollection = mix
personal.music.currentSong = Song(id: .init(rawValue: "live"), title: "Track", artistName: "Artist",
                                  duration: 200, artwork: a.artwork, albums: [Album(id: .init(rawValue: a.id))])
personal.music.isPlaying = true
check(personal.miniAlbum?.id == mix.id && personal.display.discArtwork == mix.artwork,
      "An original album must not replace its weekly mix on the mini player")
check(personal.cratePlaybackSelection?.index(in: [a, mix]) == 1 &&
      personal.cratePlaybackSelection?.index(in: [a]) == nil,
      "Queue follow selects the mix, never the original release even when filtered")
check(!personal.hidesCurrentPlayback(a) && personal.hidesCurrentPlayback(mix),
      "Hiding a song's source album must leave its mix playing")
personal.music.isPlaying = false
personal.suggestedCollection = mix
check(personal.miniUsesCurrentTrack && personal.miniAlbum?.id == mix.id && personal.display.discArtwork == mix.artwork,
      "A paused mix retains its CD and queue")
personal.music.currentQueueCollection = nil
personal.music.rememberedPlayback = PlaybackBookmark(context: .init(collection: mix), song: personal.music.currentSong)
check(personal.resolvedPlayingCollection?.id == mix.id, "A restored mix beats the song's original album metadata")
browsing.music.isPlaying = true
browsing.music.hasNextTrack = true
let grouped = queuedHome()
grouped.music.isPlaying = true
grouped.music.collections = [a]
grouped.music.currentQueueCollection = b
check(grouped.miniAlbum?.id == b.id && grouped.display.discArtwork == b.artwork,
      "A filtered or grouped queue owner outranks a stale same-title release for both tap and print")
grouped.music.isPreparing = true
grouped.music.isPlaying = false
grouped.suggestedCollection = a
check(grouped.miniUsesCurrentTrack && grouped.miniAlbum?.id == b.id && grouped.display.discArtwork == b.artwork,
      "Transient playback preparation cannot switch an existing queue to the focused cover")
check(browsing.idleHomeAlbum == nil && browsing.miniUsesCurrentTrack && browsing.miniSuggestionRequestID == nil
      && browsing.display.title == "Live title" && browsing.display.discArtwork == a.artwork
      && browsing.display.discOfficial == a.officialQuery,
      "Swiping to B during live playback must retain A's song and cover")
let transitioning = queuedHome()
transitioning.suggestedCollection = a
transitioning.music.isPlaying = true
transitioning.music.currentAlbumTitle = b.title
transitioning.music.currentArtist = b.artist
transitioning.music.currentArtwork = b.artwork
check(transitioning.display.discArtwork == b.artwork && transitioning.display.discOfficial?.title == b.title
      && transitioning.display.homeCoverURL == nil,
      "Neither the old queue owner nor the focused album may override a new playing album's artwork")
browsing.display.tapNext()
await expectAction(browsing, "skip")
browsing.music.isPlaying = false
browsing.music.hasNextTrack = false
check(browsing.idleHomeAlbum?.id == b.id && browsing.miniSuggestionRequestID == b.id
      && browsing.display.title == b.title && browsing.display.artist == b.artist && browsing.display.durationValue == 0,
      "Pending song details must not leak A's title, artist or duration")
DemoLibrary.tracks[b.id] = bSongs
check(browsing.display.title == "B song" && browsing.display.durationValue == 180,
      "Bundled music must display the first playable song immediately, without an async placeholder")
DemoLibrary.tracks.removeAll()
browsing.completeSuggestion(requestID: b.id, songs: bSongs)
let selected = browsing.display
check(!selected.usesCurrentTrack && selected.title == "B song" && selected.artist == "B artist"
      && selected.durationValue == 180 && selected.discArtwork == b.artwork && selected.discOfficial == b.officialQuery
      && browsing.miniBarTitle == selected.title && browsing.miniBarArtist == selected.artist
      && browsing.miniAlbum?.id == b.id && !selected.nextDisabled,
      "The focused album must own all preview metadata and enable Next independently of A")
browsing.suggestedCollection = a
check(browsing.miniUsesCurrentTrack && browsing.display.title == "Live title" && browsing.display.nextDisabled
      && browsing.music.request == 0 && browsing.miniAlbum?.id == a.id, "Returning to A must keep its paused queue")
check(browsing.display.discArtwork == a.artwork && browsing.display.discOfficial == a.officialQuery,
      "A paused track must show its focused album cover even if its song artwork differs")
browsing.display.tapPlay()
await expectAction(browsing, "toggle")
browsing.suggestedCollection = b
browsing.captureHomeTimelineMiniSnapshot()
browsing.homeTimelineScrubbing = true
browsing.suggestedCollection = a
check(browsing.display.title == "B song" && browsing.miniAlbum?.id == b.id && !browsing.miniUsesCurrentTrack,
      "Dragging over the paused album must retain the preview until settling")
browsing.music.isPlaying = true
check(browsing.homeTimelineMiniContent == nil && browsing.display.title == "Live title"
      && browsing.display.discArtwork == a.artwork && browsing.display.sug == nil,
      "Resuming the same queue ID must invalidate a held preview immediately")
browsing.homeTimelineScrubbing = false
browsing.releaseHomeTimelineMiniSnapshotIfSettled()
for next in [false, true] {
    let preview = queuedHome()
    if next {
        preview.completeSuggestion(requestID: b.id, songs: bSongs)
        preview.captureHomeTimelineMiniSnapshot()
        preview.suggestedCollection = a
        preview.display.tapNext()
        check(preview.homeTimelineMiniSnapshot == nil, "Next must immediately release the preview hold")
    } else {
        TrackPrefetch.shared.cache[b.id] = bSongs
        preview.display.tapPlay()
    }
    await expectAction(preview, next ? "b/b2" : "b/b1")
    check(preview.nowPlayingCollection?.id == b.id, "The accepted song must hand ownership to its album")
}
let other = queuedHome()
other.nowPlayingCollection = nil
check(!other.miniUsesCurrentTrack, "An ownerless paused queue must not hide a different focused album")
other.suggestedCollection = a
check(other.miniUsesCurrentTrack, "An ownerless paused queue must recognize its own album and artist")
check(other.display.discArtwork == a.artwork && other.display.discOfficial == a.officialQuery,
      "A paused restored queue without an owner must also use its focused album cover")
other.suggestedCollection = b
other.zm.tab = .favorites
check(other.idleHomeAlbum == nil && other.miniUsesCurrentTrack, "Favorites must preserve the paused queue")
other.zm.tab = .library
other.zm.inlineSearch = true
check(other.miniUsesCurrentTrack, "Inline search must preserve the paused queue")
other.zm.inlineSearch = false
other.music.isRestoringPlayback = true
check(other.miniUsesCurrentTrack, "Restoration must not be interrupted by a transient home selection")
print("PASS: cold resume artwork, live/paused selection, play and next, bookmark priority, timeline hold, stale responses")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-timeline-mini-hold-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
