#!/usr/bin/env python3
"""Exercise metadata retention, re-grabs, settling and stale song responses."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
bars = (root / "Vinyl/Vinyl/Components/PlayerBars.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
mini = blocks.block(bars, "struct MiniPlayer: View")
timeline = blocks.block(library, "private var homeSortTimeline:")
assert timeline.index("captureHomeTimelineMiniSnapshot()") < timeline.index("homeTimelineScrubbing = active")
assert "if !busy { releaseHomeTimelineMiniSnapshotIfSettled() }" in library
assert library.count("frozenContent: homeTimelineMiniContent") == 2
assert library.count("onNext: releaseHomeMiniPlaybackLocks") == 2
assert ".onChange(of: music.currentSongID)" in blocks.block(library, "private var homeBody:")
assert ".task(id: miniSuggestionRequestID)" in library
response_guard = "guard !Task.isCancelled, miniSuggestionRequestID == requestID else { return }"
assert response_guard in library
assert "guard homeTimelineMiniSnapshot == nil else { return }" in blocks.block(library, "private func preloadMiniAlbum()")
assert "if music.hasCurrentTrack {" in mini and "await music.togglePlayback()" in mini
assert "await music.skip(next: true)" in mini, "frozen display must retain the live playback actions"
assert mini.index("onNext()") < mini.index("await music.skip(next: true)")
cover = blocks.block(library, "private var miniCover:")
assert "c.title.caseInsensitiveCompare(album) == .orderedSame" in cover, \
    "a stale previous queue owner must not supply the new song's cover"

def production(text, marker):
    return blocks.block(text, marker).replace("private ", "")

swift = r"""
import Foundation
struct Artwork: Equatable { let id: String }
struct OfficialCoverQuery: Equatable { let id: String }
struct MusicCollection { let id: String }
struct PlaybackBookmark {
    struct Context { let collection: MusicCollection }
    let context: Context
}
struct MusicItemID { let rawValue: String }
enum DemoMode { static var enabled = false }
enum AlbumData { static let artist = "Demo artist" }
final class AppleMusicStore {
    static let demoDuration: Double = 100
    var hasCurrentTrack = false
    var currentSongID: MusicItemID?
    var currentTitle = "Live title"
    var currentArtistDisplay = "Live artist"
    var duration: Double = 200
    var demoMiniTitle = "Demo title"
    var demoCoverName = "Demo cover"
    var currentArtwork: Artwork? = Artwork(id: "live")
}
final class Zoom {
    var closeBarLockedTitle: String? = "old close title"
    var closeBarLockedArtist: String? = "old close artist"
}
""" + production(bars, "struct MiniSuggestion") + "\n" \
    + production(bars, "struct MiniPlayerContentSnapshot") + r"""
final class Home {
    let music = AppleMusicStore()
    let zm = Zoom()
    var homeTimelineScrubbing = false
    var crateWashPaused = false
    var suggestedCollection: MusicCollection? = MusicCollection(id: "a")
    var resumablePlayback: PlaybackBookmark?
    var suggestion: MiniSuggestion?
    var cover: (Artwork?, OfficialCoverQuery?) = (Artwork(id: "a"), OfficialCoverQuery(id: "a"))
    var homeTimelineMiniSnapshot: HomeTimelineMiniSnapshot?
    var suggestID: String?
    var suggestSongs = [String]()
    var miniSuggestion: MiniSuggestion? {
        if let content = homeTimelineMiniContent { return content.suggestion }
        return suggestion
    }
    var miniCover: (Artwork?, OfficialCoverQuery?) {
        if let content = homeTimelineMiniContent { return (content.artwork, content.official) }
        return cover
    }
""" + "\n".join(production(library, marker) for marker in [
        "private struct HomeTimelineMiniSnapshot",
        "private var miniBarTitle:",
        "private var miniBarArtist:",
        "private var homeTimelineMiniContent:",
        "private var miniSuggestedCollection:",
        "private var miniSuggestionRequestID:",
        "private func captureHomeTimelineMiniSnapshot()",
        "private func releaseHomeTimelineMiniSnapshotIfSettled()",
        "private func releaseHomeMiniPlaybackLocks()",
    ]) + r"""
    func completeSuggestion(requestID: String, songs: [String]) {
""" + response_guard + r"""
        suggestID = requestID; suggestSongs = songs
    }
}
struct Display {
    let music: AppleMusicStore
    var lockedTitle: String?
    var lockedArtist: String?
    var frozenContent: MiniPlayerContentSnapshot?
    var suggestion: MiniSuggestion?
    var coverArtwork: Artwork?
    var coverOfficial: OfficialCoverQuery?
""" + "\n".join(production(mini, marker) for marker in [
        "private var sug:",
        "private var displaySnapshot:",
        "private var title:",
        "private var artist:",
        "private var durationValue:",
        "private var discCoverName:",
        "private var discOfficial:",
        "private var discArtwork:",
    ]) + r"""
}
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { fatalError(message) }
}
let home = Home()
let resumeHome = Home()
resumeHome.resumablePlayback = PlaybackBookmark(context: .init(collection: MusicCollection(id: "remembered")))
check(resumeHome.miniSuggestionRequestID == nil,
      "a resume suggestion must not fetch an unrelated focused album's first song")
resumeHome.captureHomeTimelineMiniSnapshot()
check(resumeHome.homeTimelineMiniSnapshot?.collection?.id == "remembered",
      "a held resume entry must open its remembered collection rather than the focused album")
home.suggestion = MiniSuggestion(key: "a", title: "A song", artist: "A artist",
                                duration: 90, artwork: Artwork(id: "a"), play: { _ in })
home.captureHomeTimelineMiniSnapshot()
home.homeTimelineScrubbing = true
let held = home.homeTimelineMiniSnapshot!.content
check(held.title == "A song" && held.duration == 90, "capture the visible song and duration")
check(home.miniSuggestionRequestID == nil, "press-begin must suspend song requests")
home.suggestedCollection = MusicCollection(id: "b")
home.suggestion = MiniSuggestion(key: "b", title: "B song", artist: "B artist",
                                duration: 180, artwork: Artwork(id: "b"), play: { _ in })
home.cover = (Artwork(id: "b"), OfficialCoverQuery(id: "b"))
home.completeSuggestion(requestID: "a", songs: ["stale"])
check(home.suggestID == nil, "a response arriving during scrubbing must be rejected")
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
home.completeSuggestion(requestID: "a", songs: ["stale"])
check(home.suggestID == nil, "an old album response must not overwrite the settled album")
home.completeSuggestion(requestID: "b", songs: ["fresh"])
check(home.suggestID == "b" && home.suggestSongs == ["fresh"], "accept the final album response")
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
home.releaseHomeMiniPlaybackLocks()
check(home.homeTimelineMiniSnapshot == nil && home.zm.closeBarLockedTitle == nil
      && home.zm.closeBarLockedArtist == nil,
      "Next must immediately discard browsing and close locks even while the rack moves")
display.frozenContent = held
player.currentSongID = MusicItemID(rawValue: "accepted-track")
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
print("PASS: browsing hold, inertia/re-grab retention, stale response rejection and immediate playback updates")
"""
with tempfile.TemporaryDirectory(prefix="side-a-timeline-mini-hold-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
