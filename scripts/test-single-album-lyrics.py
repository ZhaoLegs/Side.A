#!/usr/bin/env python3
"""Exercise the one-cover swipe using the Swift that drives both text layers and the cover."""
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory
import subprocess

root = Path(__file__).resolve().parents[1]
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
wall = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
lyrics = (root / "Side.A/Side.A/LyricsData.swift").read_text()
single = block(wall, "struct SingleAlbumWall: View")
sleeve = block(wall, "private struct PrintedSleeve: View") + block(wall, "private extension PrintedSleeve")
panel = block(detail, "struct LyricsPanel: View")
reader = block(wall, "struct SleeveLyricsReader: View")
menu = block(library, "private var homeAlbumSortMenu: some View")
assert ".onPreferenceChange(SleeveLyricsVisible.self) { sleeveLyrics = $0 }" in library
assert "private var showingSleeveLyrics: Bool { sleeveLyrics.visible }" in library
assert "let hidden = showingSleeveLyrics || homeCrateFreePlay" in menu
assert ".opacity(hidden ? 0 : 1)" in menu
assert ".animation(reduceMotion ? nil : Motion.poolClose, value: showingSleeveLyrics)" in menu
assert ".allowsHitTesting(!hidden)" in menu and ".accessibilityHidden(hidden)" in menu
visibility = single.split(".preference(key: SleeveLyricsVisible.self, value: ", 1)[1].splitlines()[0].removesuffix(")")

zoom = block(wall, "private struct CoverWallZoom: ViewModifier")
assert "including: enabled ? .all : .subviews" in zoom, "Disabling wall zoom must leave lyric gestures enabled"
assert "isActive &&" in block(zoom, "private var enabled:")
zoom_active = single.split(".modifier(CoverWallZoom(", 1)[1].split("isActive: ", 1)[1].split(",", 1)[0]
on_drag = block(block(single, "private func lyricsSwipe("), ".onChanged").removeprefix(".onChanged")
settling = block(single, "private func settleLyrics(")
assert "covered: covered" in block(single, "private func cover(at slot:")
prefetch_target = next(line for line in sleeve.splitlines() if "let prefetchSong =" in line)
prefetch_task = block(sleeve, ".task(id: prefetchSong?.id, priority: .utility)").split(")", 1)[1]
assert "Task.sleep(for: Motion.sleeveHold)" in prefetch_task

swift = "import Foundation\nenum Lyrics {\n" + block(detail, "static func isHorizontalDrag(") + "\n}\n"
swift += block(wall, "struct SleeveLyricsSwipe") + "\n"
swift += block(wall, "struct SleeveLyricsFollow") + "\n"
swift += block(wall, "struct SleeveLyricsVisible: PreferenceKey").replace(": PreferenceKey, Equatable", ": Equatable") + "\n"
swift += "func visibility(_ swipe: SleeveLyricsSwipe) -> SleeveLyricsVisible { " + visibility + " }\n"
swift += "func hidesMenu(_ swipe: SleeveLyricsSwipe) -> Bool { visibility(swipe).visible }\n"
swift += block(lyrics, "enum LyricsTarget") + "\n"
swift += r"""
// Drive the actual drag, settling code and zoom binding. Hold the SwiftUI
// completion separately so a zero-progress closing frame is still tested.
func checkLyricPinch() {
    struct Drag { let translation: CGSize }
    enum Motion { static let retract = 1 }
    enum Criteria { case removed }
    let width: CGFloat = 402, moving = false, reduceMotion = false
    var isActive = true, revealPending = false, lyricsMounted = false
    var swipe = SleeveLyricsSwipe(), lyricsFollow = SleeveLyricsFollow()
    var committedPages: [Bool] = []
    func onLyricsPageChange(_ open: Bool) { committedPages.append(open) }
    var finish: (() -> Void)?
    func withAnimation(_ curve: Int?, completionCriteria: Criteria,
                       _ update: () -> Void, completion: @escaping () -> Void) {
        update()
        finish = completion
    }
    var canPinch: Bool { """ + zoom_active + r""" }
    let drag: (Drag) -> Void = """ + on_drag + "\n" + settling.removeprefix("private ") + r"""
    precondition(canPinch)
    revealPending = true
    precondition(!canPinch)
    revealPending = false
    isActive = false
    precondition(!canPinch)
    isActive = true
    drag(Drag(translation: CGSize(width: 65, height: 0)))
    precondition(!canPinch, "Entering lyrics must disable pinch immediately")
    precondition(visibility(swipe).dragging)
    settleLyrics(false)
    precondition(committedPages.isEmpty && !visibility(swipe).dragging)
    precondition(!canPinch, "A cancelled drag still has to slide back")
    finish!()
    precondition(canPinch)
    settleLyrics(true)
    finish!()
    precondition(!canPinch, "Lyrics opened without a drag must also block pinch")
    drag(Drag(translation: CGSize(width: -width, height: 0)))
    precondition(!swipe.locksPaging && !canPinch, "Paging can unlock before zoom")
    settleLyrics(true)
    finish!()
    precondition(!canPinch, "Cancelling the return keeps lyrics active")
    lyricsFollow.advance(from: "A", to: "B", shown: "A", open: swipe.isOpen) { _ in true }
    precondition(lyricsFollow.destination == "B")
    precondition(committedPages == [true], "A cancelled return must not consume the left-swipe tip")
    settleLyrics(false)
    precondition(lyricsFollow.destination == nil && !canPinch, "Ending song follow must not unlock pinch early")
    finish!()
    precondition(canPinch, "The restored cover accepts pinch again")
    precondition(committedPages == [true, false])
}
checkLyricPinch()
print("PASS: pinch stays unavailable until lyrics finish sliding off the cover")

// Run the pager's actual teardown with a pending cross-album lyric transition.
func checkDisappearance(covered: Bool) {
    var swipe = SleeveLyricsSwipe(), lyricsFollow = SleeveLyricsFollow()
    var lyricsMounted = true, paging = true
    var moving: Bool { paging && !swipe.isOpen }
    func onMotion(_ busy: Bool) { precondition(!busy) }
    swipe.settle(open: true)
    lyricsFollow.advance(from: "A", to: "B", shown: "A", open: true) { _ in true }
    func disappear() """ + block(single, ".onDisappear").removeprefix(".onDisappear") + r"""
    disappear()
    precondition(!paging)
    precondition(lyricsMounted == covered && swipe.isOpen == covered && hidesMenu(swipe) == covered)
    precondition(lyricsFollow.destination == (covered ? "B" : nil))
}
checkDisappearance(covered: true)
checkDisappearance(covered: false)
var slide = SleeveLyricsSwipe()
precondition(!SleeveLyricsVisible.defaultValue.visible, "Removing the sleeve restores the layout menu")
var visible = SleeveLyricsVisible.defaultValue
for child in [false, true, false] {
    SleeveLyricsVisible.reduce(value: &visible, nextValue: { .init(visible: child, dragging: child) })
}
precondition(visible.visible && visible.dragging, "An inactive sibling cannot expose the menu above lyrics")
for width: CGFloat in [320, 402, 844] {
    func move(_ x: CGFloat, _ y: CGFloat = 0) {
        slide.update(translation: CGSize(width: x, height: y), width: width)
        precondition(visibility(slide).dragging == slide.isDragging)
        precondition(hidesMenu(slide) == (slide.progress > 0), "Hide the menu while any lyrics are visible")
    }
    func release(_ x: CGFloat) {
        slide.settle(open: slide.target(predictedX: x, width: width))
        precondition(hidesMenu(slide) == slide.isOpen, "Restore the menu after returning to the tracklist")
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

// Run the actual sleeve task with an in-memory spy, without MusicKit or network access.
struct Song { let title: String, albumTitle: String?, artistName = "Artist"; var isSpotify = false }
enum Phase { case active, background }
enum Motion { static let sleeveHold = Duration.milliseconds(20) }
enum FlipProbe { static let fakeLyrics = false }
enum DemoLibrary { static func lyricsDuration(for song: Song) -> Double? { 123 } }
@MainActor final class LyricsStore {
    static let shared = LyricsStore()
    var calls = [String]()
    func lyrics(title: String, artist: String, album: String?, duration: Double?, foreground: Bool) async throws {
        precondition(!foreground && artist == "Artist" && duration == 123)
        calls.append(title + "/" + (album ?? ""))
    }
}
@MainActor func checkPrefetch() async {
    let item = (title: "Sleeve", id: "A", isStation: false)
    let first = Song(title: "First", albumTitle: nil)
    let current = Song(title: "Current", albumTitle: "Original")
    func target(_ sleeveLyricsSong: Song?, settled: Bool = true, covered: Bool = false,
                lyricsMounted: Bool = false, scenePhase: Phase = .active) -> Song? {
""" + prefetch_target + r"""
        return prefetchSong
    }
    func prefetch(_ prefetchSong: Song?) async """ + prefetch_task + r"""
    precondition(target(nil) == nil && target(first, settled: false) == nil)
    precondition(target(first, covered: true) == nil && target(first, lyricsMounted: true) == nil)
    precondition(target(first, scenePhase: .background) == nil)
    let cancelled = Task { await prefetch(target(first)) }
    await Task.yield()
    cancelled.cancel()
    await cancelled.value
    await prefetch(nil)
    await prefetch(target(Song(title: "First", albumTitle: nil, isSpotify: true)))
    precondition(LyricsStore.shared.calls.isEmpty)
    await prefetch(target(first))
    await prefetch(target(current))
    precondition(LyricsStore.shared.calls == ["First/Sleeve", "Current/Original"])
}
await checkPrefetch()
print("PASS: only a settled, visible sleeve warms one matching lyric query, with cancellation")
"""
with TemporaryDirectory(prefix="sleeve-lyrics-") as directory:
    path = Path(directory) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True)

assert "LyricsTarget.index(" in sleeve and "SleeveLyricsReader(" in sleeve and "LyricsPanel(song: song" in reader
assert "trackStyle.typeface" not in reader and "trackStyle.typeface" not in panel
assert r".environment(\.detailTheme, .onColor)" in block(sleeve, "var pages: some View")
assert ".system(size: fontSizeOverride ?? Lyrics.fontSize, weight: .bold)" in block(panel, "private var lyricFont:")
assert "glyphs.sideATextStyle(.sleeveDots)" in sleeve
assert "Text(text) .font(lyricFont)" in " ".join(panel.split())
assert ".font(lyricFont)" in block(panel, "private func synced(")
assert "AlbumColorBackdrop(" not in sleeve and "ultraThinMaterial" not in sleeve
assert ".blur(radius: DS.sleeveLyricsBlur * progress, opaque: true)" in sleeve
assert ".offset(x: progress * size.width)" in sleeve and ".offset(x: (progress - 1) * size.width)" in sleeve
assert ".scrollDisabled(items.count == 1 || swipe.locksPaging || covered)" in single
assert "guard isActive, !moving, !revealPending" in block(single, "private func lyricsSwipe(")
assert "if !active, swipe.hasTouch { settleLyrics(swipe.isOpen) }" in block(single, ".onChange(of: isActive)")
assert r".environment(\.detailLive, settled)" in sleeve
assert ".simultaneousGesture(lyricsSwipe(width: size.width))" in single and "DragGesture(" not in sleeve, \
    "The album scroll view must see vertical pans even as the tracklist arrives"
assert "if !live, swipe.hasTouch" in single
assert r".environment(\.isScrollEnabled, true)" in sleeve, "Plain lyrics must scroll inside a locked album pager"
assert "Lyrics.isHorizontalDrag(" in panel and "guard dragging else" in panel
seek = block(panel, "private func seek(to line:")
assert "dragging" in seek and "dragAxis" in seek.split("let target =", 1)[0], "An interrupted sleeve drag must not start a lyric seek"
assert ".id(generation)" in reader and "Lyrics.songChangeFade" in reader
assert "withAnimation(reduceMotion ? nil : Motion.retract" in settling
assert "if lyricsMounted {" in sleeve and "if let song = sleeveLyricsSong" in sleeve
assert settling.index("swipe.settle(") < settling.index("completion:") < settling.index("lyricsMounted = false")
assert "presentation: preview ? .sleevePreview : .sleeve" in reader
assert "presentation != .sleevePreview" in panel, "A preview is browsable before the first play"
assert "LyricsPanel(" not in block(wall, "struct HomeCoverWall: View")
print("PASS: layout menu fade, covered lyrics, shared panel, guarded gestures and song transitions")

# The mini player opens the album supplied by the successful playback action.
# Browsing, a failed request or a late response must not change that album.
action = block(sleeve, "func playTappedAlbum(")
assert "playTappedAlbum(startingAt: row.song)" in sleeve
assert "in: [song]" not in action
assert action.index("reservePlaybackRequest()") < action.index("Task {")
assert "await music.togglePlayback(request: request)" in action
for play in ("await music.playHomeTrack(", "await music.playCollection("):
    assert action.index(play) < action.index("isCurrentPlaybackRequest(request)") < action.index("onPlayedAlbum(item)")
assert "music.playbackRequestAccepted" in action
assert seek.index("guard accepted, music.isCurrentPlaybackRequest(request)") < seek.rindex("onPlayedAlbum(collection)"), \
    "A rejected lyric request must leave the previous playing album in the mini player"
print("PASS: album, single-song and lyric playback hand off the accepted album to the mini player")
