#!/usr/bin/env python3
"""Compile production capsule eligibility, label lifecycle and waveform-relative offsets."""
from pathlib import Path
import importlib.util, subprocess, tempfile, re
root = Path(__file__).resolve().parents[1]
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
bars = (root / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
b = importlib.util.module_from_spec(spec); spec.loader.exec_module(b)
identity = "\n".join(b.block(detail, marker).replace("private ", "") for marker in
                     ["private var canMatchCurrentSong:", "private var albumIsPlaying:"])
mix_match = b.block((root / "Side.A/Side.A/Views/LibraryView.swift").read_text(), "func matchesMixQueue(")
wave = b.block(detail, "private struct DetailWaveform:")

def eligibility(source, name):
    declarations = "\n".join(re.search(r"^\s*let " + variable + r" = .*", source, re.M).group(0).split("//", 1)[0] for variable in ["loaded", "browsing", "showsNowPlayingLabel"])
    pulse = re.search(r"labelPulse: (.*),", source).group(1)
    title = re.search(r"nowPlayingLabel: (.*),", source).group(1)
    return "func " + name + "(albumIsPlaying: Bool, music: Music, landed: Bool, songs: [Song]?) -> (show: Bool, pulse: Int, title: String?) {\n" + declarations + "\nreturn (showsNowPlayingLabel, " + pulse + ", " + title + ")\n}"

# The overlay still belongs to the waveform capsule and retains its 12pt gap / 24pt height.
capsule = b.block(bars, "struct WaveformBar:")
assert "UIScreen.main" not in capsule and "globalMinX" not in capsule
assert capsule.count(".overlay(alignment: .top) {") >= 2
assert ".offset(y: Self.bubbleOffset())" in capsule
assert ".offset(y: Self.bubbleOffset(hitSlop: NowPlayingGlassLabel.hitSlop))" in capsule
label = b.block((root / "Side.A/Side.A/DesignTokens.swift").read_text(), "struct NowPlayingGlassLabel:")
assert ".padding(Self.hitSlop)" in label
hit_slop = re.search(r"static let hitSlop: CGFloat = (\d+)", label).group(1)
height = re.search(r"\.frame\(height: (\d+)\)", label).group(1)
bubble_height = re.search(r"static let bubbleHeight: CGFloat = \d+", capsule).group(0)
bubble_offset = b.block(capsule, "private static func bubbleOffset(").replace("private ", "")
assert "action: onLabelTap" in bars
assert "onLabelTap: showsNowPlayingLabel ? onReturnToPlaying : nil" in wave
assert "nowPlayingArtist: showsNowPlayingLabel && !music.currentArtistDisplay.isEmpty ? music.currentArtistDisplay : nil" in wave
assert "labelPulse: showsNowPlayingLabel && landed && songs != nil ? 1 : 0" in wave
assert "nowPlayingLabel: showsNowPlayingLabel ? music.currentTitle : nil" in wave
routing = b.block(detail, "private func returnToPlaying()")
assert "let target = playingPage()" in routing
assert "commitJump(to: target.collection, dir:" in routing
assert "onJump(target.collection)" in routing

pulse = b.block(bars, "private func pulseLabel()").replace("private ", "")
swift = r"""
import Foundation
func withAnimation(_ a: Int, _ body: () -> Void) { body() }
struct Song { var id: String }
struct MusicCollection {
    var id: String
    var isPersonalMix = false
    var isStation = false
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }
""" + mix_match + r"""
}
final class Music {
    var currentQueueCollection: MusicCollection?
    var hasCurrentTrack = true
    var currentSongID: String? = "A-song"
    var currentTitle = "actual A title"
    var playFirstTrackOnAlbumSwipe = true
    func isCurrent(_ song: Song) -> Bool { currentSongID == song.id }
}
final class Album {
    var music: Music
    var collection: MusicCollection?
    var songs: [Song]?
    init(_ music: Music, _ id: String, _ songs: [Song]?) {
        self.music = music; collection = MusicCollection(id: id); self.songs = songs
    }
""" + identity + r"""
}
""" + eligibility(wave, "currentState") + r"""
final class Bubble {
    var nowPlayingLabel: String?
    var nowPlayingArtist: String?
    var displayedNowPlayingLabel: String?
    var displayedNowPlayingArtist: String?
    var labelVisible = false
""" + pulse + r"""
}
func check(_ b: @autoclosure () -> Bool, _ s: String) { if !b() { fatalError(s) } }
enum Geometry {
""" + bubble_height + "\n" + bubble_offset + r"""
}
let slop: CGFloat = """ + hit_slop + "\nlet labelHeight: CGFloat = " + height + r"""
let top = Geometry.bubbleOffset(hitSlop: slop)
check(top + slop + labelHeight == -12, "Glass must sit 12 pt above its waveform")
check(top + 2 * slop + labelHeight < 0, "Tap area must not overlap playback")
check(Geometry.bubbleOffset() == top + slop, "Scrub and song bubbles must share the same visible top")
let music = Music()
let a = Album(music, "A", [Song(id: "A-song")])
let browsedB = Album(music, "B", [Song(id: "B-song")])
let mix = Album(music, "weekly", a.songs)
let secondMix = Album(music, "energy", a.songs)
mix.collection?.isPersonalMix = true
secondMix.collection?.isPersonalMix = true
music.currentQueueCollection = mix.collection
check(mix.albumIsPlaying && !a.albumIsPlaying && !secondMix.albumIsPlaying, "Only the playing mix owns a shared song")
music.currentQueueCollection = a.collection
check(a.albumIsPlaying && !mix.albumIsPlaying, "Playing a source album must not highlight a mix")
music.currentQueueCollection = nil
for preference in [false, true] {
    music.playFirstTrackOnAlbumSwipe = preference
    let opened = currentState(albumIsPlaying: browsedB.albumIsPlaying, music: music, landed: true, songs: browsedB.songs)
    check(opened.show && opened.pulse == 1 && opened.title == "actual A title", "home browsing B must not hide or impersonate the still-playing A")
    let own = currentState(albumIsPlaying: a.albumIsPlaying, music: music, landed: true, songs: a.songs)
    check(!own.show && own.title == nil && own.pulse == 0, "own-album detail retains existing capsule behavior")
    let opening = currentState(albumIsPlaying: false, music: music, landed: false, songs: browsedB.songs)
    check(opening.pulse == 0, "keep existing presentation-ready pulse timing")
    let fetching = currentState(albumIsPlaying: false, music: music, landed: true, songs: nil)
    check(fetching.pulse == 0, "do not redesign the existing songs-ready appearance timing")
    let bubble = Bubble()
    bubble.nowPlayingLabel = opened.title; bubble.nowPlayingArtist = "actual A artist"
    if opened.pulse > 0 { bubble.pulseLabel() }
    check(bubble.labelVisible && bubble.displayedNowPlayingLabel == "actual A title", "opening completion retains actual track data")
    // Existing close/fade/remount semantics: no positioning state survives into another bar.
    bubble.labelVisible = false
    check(!bubble.labelVisible && bubble.displayedNowPlayingLabel == "actual A title", "exit retains cached content for its fade")
    let reopened = Bubble(); reopened.nowPlayingLabel = opened.title
    if opened.pulse > 0 { reopened.pulseLabel() }
    check(reopened.labelVisible, "reopening B must re-establish the same capsule above its own waveform anchor")
}
music.hasCurrentTrack = false; music.currentSongID = nil
let idle = currentState(albumIsPlaying: false, music: music, landed: true, songs: browsedB.songs)
check(!idle.show && idle.title == nil && idle.pulse == 0, "no fake current song when playback is absent")
music.hasCurrentTrack = true; music.currentSongID = "B-song"; music.currentTitle = "actual B title"
let switched = currentState(albumIsPlaying: browsedB.albumIsPlaying, music: music, landed: true, songs: browsedB.songs)
check(!switched.show, "only actual playback change, not a preference, hides a cross-album capsule")
print("PASS: A playing while browsing B under either swipe preference, own album, idle, ready/close/reopen, capsule anchor and tap routing")
"""
with tempfile.TemporaryDirectory(prefix="sidea-cross-album-capsule-") as folder:
    p = Path(folder); (p / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(p / "main.swift"), "-o", str(p / "check")], check=True)
    subprocess.run([str(p / "check")], check=True)
