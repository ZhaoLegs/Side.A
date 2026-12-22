#!/usr/bin/env python3
"""Run the merged-CD display and selection logic with two identically named recordings."""
import importlib.util
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
block = blocks.block
detail = (root / "Views/AlbumDetailView.swift").read_text()
row = block(detail, "private func realRow(")
row_selection = row[row.index("let pending ="):row.index("return Button")]
methods = "\n".join(block(detail, marker).removeprefix("private ") for marker in (
    "private var currentVersionID:", "private var actionCollection:", "private var lyricsSong:",
    "private func versionTitle(", "private var backTracks:",
))
helpers = "\n".join(block((root / file).read_text(), marker) for file, marker in (
    ("Model.swift", "enum HomeFeed"),
    ("Model.swift", "enum SongTitle"),
    ("LyricsData.swift", "enum LyricsTarget"),
    ("Components/SleeveArtwork.swift", "struct CaseTrackPage:"),
    ("Components/PlayerBars.swift", "struct PlaybackButtonFeedback"),
))
is_current = block((root / "AppleMusicStore.swift").read_text(), "func isCurrent(_ song: Song)")
swift = "import Foundation\n" + helpers + r"""
typealias MusicItemID = String
struct Song {
    let id: MusicItemID
    let title: String
    let artistName = "Swedish House Mafia"
    var duration: Double? = 180
    var playParameters: Bool? = true
}
enum DemoLibrary {
    static func lyricsDuration(for song: Song) -> Double? { song.duration }
}
struct MusicCollection { let title: String }
struct Music {
    var currentSongID: MusicItemID? = "library-id"
    var currentCatalogID: MusicItemID?
    var currentSongCatalogID: MusicItemID? = "mix"
    var currentTitle = "Moth To A Flame"
    var currentArtist = "Swedish House Mafia"
    var duration = 180.0
    var hasCurrentTrack = true
    var isPlaying = true
    let demoCoverName = ""
    let demoTrack = 0
""" + is_current + r"""
}
struct Detail {
    var music = Music()
    var canMatchCurrentSong = true
    var pendingTrackID: MusicItemID?
    var coverPlaybackFeedback = PlaybackButtonFeedback()
    let coverName = "cover"
    let collection: MusicCollection? = MusicCollection(title: "Moth To A Flame - Single")
    let songs: [Song]? = [
        Song(id: "original", title: "Moth To A Flame"),
        Song(id: "mix", title: "Moth To A Flame"),
        Song(id: "extended", title: "Moth To A Flame (Extended Mix)")
    ]
    var singleVersionAlbums = [
        "original": MusicCollection(title: "Moth To A Flame - Single"),
        "mix": MusicCollection(title: "Moth To A Flame (Adriatique Remix) - Single"),
        "extended": MusicCollection(title: "Moth To A Flame (Extended Mix) - Single")
    ]
    func active(_ song: Song) -> Bool {
        let pendingID = pendingTrackID
""" + row_selection + "\nreturn displayActive\n}\n" + methods + r"""
}
var page = Detail()
let tracks = page.songs!
precondition(tracks.compactMap(page.versionTitle) == [
    "Moth To A Flame", "Moth To A Flame (Adriatique Remix)", "Moth To A Flame (Extended Mix)"
])
precondition(tracks[1].title == tracks[0].title, "Display labels must not rewrite MusicKit metadata")
precondition(tracks.filter(page.active).map(\.id) == ["mix"])
precondition(page.lyricsSong?.id == "mix" && page.backTracks?.playingIndex == 1)
precondition(page.actionCollection?.title == page.singleVersionAlbums["mix"]?.title)

// The player can report the previous state until a tap completes. Pausing
// changes the row's appearance without losing the exact remix or its lyrics.
page.pendingTrackID = "mix"
page.coverPlaybackFeedback.begin(isPlaying: page.music.isPlaying)
precondition(page.music.isPlaying && tracks.filter(page.active).isEmpty,
             "Pending pause must hide the equalizer immediately")
page.music.isPlaying = false
page.pendingTrackID = nil
page.coverPlaybackFeedback.finish(accepted: true)
page.coverPlaybackFeedback.confirm(actual: false, generation: page.coverPlaybackFeedback.generation)
precondition(tracks.filter(page.active).isEmpty, "The paused remix must use the idle row style")
precondition(page.lyricsSong?.id == "mix" && page.actionCollection?.title == page.singleVersionAlbums["mix"]?.title)

page.pendingTrackID = "mix"
page.coverPlaybackFeedback.begin(isPlaying: page.music.isPlaying)
precondition(!page.music.isPlaying && tracks.filter(page.active).map(\.id) == ["mix"],
             "Pending resume must light only the tapped remix")
page.music.isPlaying = true
page.pendingTrackID = nil
page.coverPlaybackFeedback.finish(accepted: true)
page.coverPlaybackFeedback.confirm(actual: true, generation: page.coverPlaybackFeedback.generation)
precondition(tracks.filter(page.active).map(\.id) == ["mix"], "Resuming must preserve the selected version")

page.pendingTrackID = "extended"
precondition(tracks.filter(page.active).map(\.id) == ["extended"], "A pending selection survives expired feedback")
page.coverPlaybackFeedback.begin(isPlaying: false)
precondition(tracks.filter(page.active).map(\.id) == ["extended"], "Pending play must replace the outgoing row")
precondition(page.actionCollection?.title == page.singleVersionAlbums["extended"]?.title)
precondition(page.lyricsSong?.id == "mix", "Wait for actual playback before moving the lyrics")
page.pendingTrackID = nil
page.music.currentSongID = "extended"
precondition(page.lyricsSong?.id == "extended" && page.backTracks?.playingIndex == 2)
page.music.hasCurrentTrack = false
precondition(page.lyricsSong?.id == "original" && page.actionCollection?.title == page.collection?.title)
page.singleVersionAlbums = [:]
precondition(page.versionTitle(tracks[1]) == nil, "Unmerged albums keep their normal row formatting")
print("PASS: merged single titles, exact current row, pause, resume, pending selection, lyrics, disc and source release")
"""
subprocess.run(["swift", "-"], input=swift, text=True, check=True)
