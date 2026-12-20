#!/usr/bin/env python3
"""Exercise the one-cover swipe using the Swift that drives both text layers and the cover."""
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
import subprocess

root = Path(__file__).resolve().parents[1]
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
wall = (root / "Vinyl/Vinyl/Views/HomeCrateStackView.swift").read_text()
detail = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
lyrics = (root / "Vinyl/Vinyl/LyricsData.swift").read_text()
single = block(wall, "struct SingleAlbumWall: View")
sleeve = block(wall, "private struct PrintedSleeve: View") + block(wall, "private extension PrintedSleeve")
panel = block(detail, "struct LyricsPanel: View")
reader = block(wall, "struct SleeveLyricsReader: View")

swift = "import Foundation\nenum Lyrics {\n" + block(detail, "static func isHorizontalDrag(") + "\n}\n"
swift += block(wall, "struct SleeveLyricsSwipe") + "\n"
swift += block(lyrics, "enum LyricsTarget") + "\n"
swift += r"""
var slide = SleeveLyricsSwipe()
for width: CGFloat in [320, 402, 844] {
    func move(_ x: CGFloat, _ y: CGFloat = 0) {
        slide.update(translation: CGSize(width: x, height: y), width: width)
    }
    func release(_ x: CGFloat) {
        slide.settle(open: slide.target(predictedX: x, width: width))
    }
    precondition(!slide.isOpen && slide.progress == 0 && !slide.locksPaging)
    move(2, -16)
    precondition(!slide.locksPaging)
    move(width, -21)
    release(width)
    precondition(!slide.isOpen && slide.progress == 0, "Vertical album drag stays vertical")
    move(width / 4)
    precondition(slide.locksPaging)
    slide.settle(open: slide.isOpen)
    precondition(!slide.locksPaging && !slide.hasTouch, "An interrupted swipe releases the pager")
    move(-30)
    release(-width)
    precondition(!slide.isOpen)
    move(width / 4, 5)
    precondition(slide.progress == 0.25)
    move(width / 2, 2 * width)
    precondition(slide.progress == 0.5, "Do not switch axes after the first sample")
    move(width / 8)
    precondition(slide.isDragging && !slide.locksPaging, "Prepare for an immediate vertical swipe during a rebound")
    release(width / 8)
    precondition(!slide.isOpen && slide.progress == 0, "Short drag returns to the list")
    move(width / 4)
    release(width * 0.82)
    precondition(slide.isOpen && slide.progress == 1 && slide.locksPaging, "Right flick reveals lyrics")
    move(-3, 40)
    move(-width, 50)
    precondition(slide.locksPaging, "A vertical lyric gesture always owns scrolling")
    release(-width)
    precondition(slide.isOpen && slide.progress == 1, "Manual reading cannot turn a page")
    move(-width / 4)
    precondition(slide.progress == 0.75)
    slide.settle(open: slide.isOpen)
    precondition(slide.isOpen && slide.progress == 1 && slide.locksPaging, "Cancellation returns to lyrics")
    move(-width * 0.8)
    precondition(!slide.locksPaging && slide.isDragging, "Arm the pager before a fast vertical touch follows the return")
    move(-2 * width)
    precondition(slide.progress == 0)
    release(-width)
    precondition(!slide.isOpen && slide.progress == 0 && !slide.locksPaging, "Do not wait for the closing animation")
    move(2 * width)
    precondition(slide.progress == 1)
    slide.settle(open: slide.isOpen)
    precondition(!slide.isOpen && slide.progress == 0)

    // Keep the same wall state across consecutive swipes, including diagonal
    // starts, direction reversals and the first gesture after closing lyrics.
    for i in 0..<80 {
        let dy: CGFloat = i.isMultiple(of: 2) ? 15 : -15
        move(10, dy)
        move(2, dy * 25)
        precondition(!slide.isDragging && !slide.locksPaging && slide.progress == 0)
        release(0)
        precondition(!slide.hasTouch && !slide.locksPaging)
        if i.isMultiple(of: 5) {
            move(20, 3)
            move(width * 0.7)
            release(width)
            move(-20, 3)
            move(-width * 0.7)
            release(-width)
        }
    }
}
func selected(_ count: Int, _ current: Int?, _ playable: Int?) -> Int? {
    LyricsTarget.index(count: count, isCurrent: { $0 == current }, playable: { $0 == playable })
}
precondition(selected(0, nil, nil) == nil)
precondition(selected(1, nil, nil) == 0)
precondition(selected(6, nil, 2) == 2)
precondition(selected(6, 5, 2) == 5)
print("PASS: cover swipe progress, direction lock, cancellation, flicks and lyric song selection")
"""
with TemporaryDirectory(prefix="sleeve-lyrics-") as directory:
    path = Path(directory) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True)

assert "LyricsTarget.index(" in sleeve and "SleeveLyricsReader(" in sleeve and "LyricsPanel(song: song" in reader
assert "AlbumColorBackdrop(" not in sleeve and "ultraThinMaterial" not in sleeve
assert ".blur(radius: DS.sleeveLyricsBlur * progress, opaque: true)" in sleeve
assert ".offset(x: progress * size.width)" in sleeve and ".offset(x: (progress - 1) * size.width)" in sleeve
assert ".scrollDisabled(items.count == 1 || swipe.locksPaging)" in single
assert ".simultaneousGesture(lyricsSwipe(width: size.width))" in single and "DragGesture(" not in sleeve, \
    "The album scroll view must see vertical pans even as the tracklist arrives"
assert "if !live, swipe.hasTouch" in single
assert r".environment(\.isScrollEnabled, true)" in sleeve, "Plain lyrics must scroll inside a locked album pager"
assert "Lyrics.isHorizontalDrag(" in panel and "guard dragging else" in panel
seek = block(panel, "private func seek(to line:")
assert "dragging" in seek and "dragAxis" in seek.split("let target =", 1)[0], "An interrupted sleeve drag must not start a lyric seek"
assert ".id(generation)" in reader and "Lyrics.songChangeFade" in reader
settling = block(single, "private func settleLyrics(")
assert "withAnimation(reduceMotion ? nil : Motion.retract" in settling
assert "if lyricsMounted {" in sleeve and "if let song = sleeveLyricsSong" in sleeve
assert settling.index("swipe.settle(") < settling.index("completion:") < settling.index("lyricsMounted = false")
assert "presentation: preview ? .sleevePreview : .sleeve" in reader
assert "presentation != .sleevePreview" in panel, "A preview is browsable before the first play"
assert "LyricsPanel(" not in block(wall, "struct HomeCoverWall: View")
print("PASS: current cover, shared lyrics panel, guarded gestures and song transitions")

# The mini player opens the album supplied by the successful playback action.
# Browsing, a failed request or a late response must not change that album.
action = block(sleeve, "func playTappedAlbum(")
assert "playTappedAlbum(single: hitTitle && songs.count == 1 ? songs.first : nil)" in sleeve
assert action.index("reservePlaybackRequest()") < action.index("Task {")
assert "await music.togglePlayback(request: request)" in action
for play in ("await music.play(", "await music.playCollection("):
    assert action.index(play) < action.index("isCurrentPlaybackRequest(request)") < action.index("onPlayedAlbum(item)")
assert "music.playbackRequestAccepted" in action
assert seek.index("guard accepted, music.isCurrentPlaybackRequest(request)") < seek.rindex("onPlayedAlbum(collection)"), \
    "A rejected lyric request must leave the previous playing album in the mini player"
print("PASS: album, single-song and lyric playback hand off the accepted album to the mini player")
