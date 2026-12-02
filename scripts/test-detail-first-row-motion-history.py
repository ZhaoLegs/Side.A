#!/usr/bin/env python3
"""Exercise production row motion across remounts, metadata refresh and page epochs."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
modifier = blocks.block(source, "struct TrackRowRise")
button = blocks.block(source, "private func realRow")
assert ".animation(" not in button, "playback changes must not retime a row's column offsets"
state = blocks.block(source, "private struct TrackRowEntrance").replace("private ", "")
history = (blocks.block(source, "final class TrackRowMotionHistory")
           if "final class TrackRowMotionHistory" in source else r"""
final class TrackRowMotionHistory {
    private(set) var generation = 0
    private var pageID: String?
    func begin(pageID: String) -> Bool {
        guard self.pageID != pageID else { return false }
        self.pageID = pageID
        generation += 1
        return true
    }
    func isCurrent(pageID: String, generation: Int) -> Bool {
        self.pageID == pageID && self.generation == generation
    }
    func hasEntered(index: Int, pageID: String, generation: Int) -> Bool { false }
    func record(index: Int, pageID: String, generation: Int) {}
}
""")
methods = "\n".join(blocks.block(modifier, marker).replace("private ", "")
                    for marker in ["private var slidesHorizontally", "private var rowShown",
                                   "private var rowOffsetX", "private var entranceAnimation",
                                   "private func prepareEntrance"])
has_entered = (blocks.block(modifier, "private var hasEntered").replace("private ", "")
               if "private var hasEntered" in modifier else "var hasEntered: Bool { false }")
has_claim = (blocks.block(modifier, "private var hasEntranceClaim").replace("private ", "")
             if "private var hasEntranceClaim" in modifier else "var hasEntranceClaim: Bool { false }")
record = (blocks.block(modifier, "private func recordEntrance").replace("private ", "")
          if "private func recordEntrance" in modifier else "func recordEntrance(_ visible: Bool) {}")
model = blocks.block(source, "struct TrackRowModel")
rows = blocks.block(source, "final class TrackRows").replace("@Published ", "")
if "pageID:" not in rows:
    rows = rows.replace("func prepare(_ songs: [Song]) {",
                        "let motion = TrackRowMotionHistory()\n"
                        "func prepare(_ songs: [Song], pageID: String) {\n"
                        "    _ = motion.begin(pageID: pageID)")
swift = r"""
import Foundation
struct Animation {
    enum Kind { case spring, easeOut }
    let kind: Kind
    static func easeOut(duration: Double) -> Self { Self(kind: .easeOut) }
    func delay(_ seconds: Double) -> Self { self }
}
protocol ObservableObject {}
struct MusicItemID: Hashable { var rawValue: String }
struct Song: Equatable {
    var id: MusicItemID
    var title: String
    var artistName = "Artist"
    var duration: Double? = 180
    var playParameters: Int? = 1
}
enum ArtistNames { static func display(id: String, raw: String) -> String { raw } }
enum TracklistProfile { static func count(_ label: String) {} }
func musicTime(_ seconds: Double) -> String { "\(seconds)" }
@MainActor enum FrameRamp {
    static var pending = [() -> Void]()
    static func nextFrame(_ callback: @escaping () -> Void) { pending.append(callback) }
    static func commitFrame() { let work = pending; pending = []; work.forEach { $0() } }
}
""" + state + "\n@MainActor " + history + "\n" + model + "\n@MainActor " + rows + r"""
@MainActor final class Row {
    static let visibleRows = 12
    static let maxSteps = 8
    static let slideX: CGFloat = 22
    static let duration = 0.3
    static let stagger = 0.035
    static let slideStagger = 0.030
    static let slideSpring = Animation(kind: .spring)
    let motion: TrackRowMotionHistory
    let pageID: String
    let motionGeneration: Int
    var entrance = TrackRowEntrance()
    var ownsEntranceClaim = false
    var singleTrack = false
    var index = 1
    var shown = true
    var slide = true
    var instant = false
    var reduceMotion = false
    var dir: CGFloat = 1
    init(_ motion: TrackRowMotionHistory, pageID: String) {
        self.motion = motion
        self.pageID = pageID
        self.motionGeneration = motion.generation
    }
""" + methods + "\n" + has_entered + "\n" + has_claim + "\n" + record + r"""
}
@MainActor func run() {
    var failures = [String]()
    func check(_ ok: Bool, _ message: String) { if !ok { failures.append(message) } }
    for direction: CGFloat in [-1, 1] {
        let rows = TrackRows()
        var songs = [Song(id: MusicItemID(rawValue: "library:first"), title: "First"),
                     Song(id: MusicItemID(rawValue: "second"), title: "Second")]
        rows.prepare(songs, pageID: "playlist-A")
        let generation = rows.motion.generation
        let first = Row(rows.motion, pageID: "playlist-A")
        first.dir = direction
        check(!first.rowShown && first.rowOffsetX == 22 * direction,
              "a new first row must retain exactly one directional entrance")
        check(first.entranceAnimation?.kind == .easeOut,
              "the first row's paging entrance must not bounce")
        first.prepareEntrance()
        FrameRamp.commitFrame()
        check(!first.rowShown, "a new row must commit its hidden pose before release")
        FrameRamp.commitFrame()
        check(first.rowShown && first.rowOffsetX == 0, "the first entrance must settle")
        first.recordEntrance(first.rowShown)
        for refresh in 0..<4 {
            songs[0].id = MusicItemID(rawValue: "catalog:first")
            songs[0].duration = Double(180 + refresh)
            rows.prepare(songs, pageID: "playlist-A")
            check(rows.motion.generation == generation, "same-page metadata must preserve the motion epoch")
            let rebuilt = Row(rows.motion, pageID: "playlist-A")
            rebuilt.dir = direction
            check(rebuilt.rowShown && rebuilt.rowOffsetX == 0,
                  "a rebuilt first slot must remain settled through playback and catalog updates")
            rebuilt.prepareEntrance()
            check(FrameRamp.pending.isEmpty, "a settled slot must not queue another entrance")
            rebuilt.shown = false
            check(rebuilt.rowOffsetX == 0, "temporary visibility changes must not return to the slide origin")
            rebuilt.shown = true
            check(rebuilt.rowShown && rebuilt.rowOffsetX == 0, "release must not replay an entered slot")
        }
        let second = Row(rows.motion, pageID: "playlist-A")
        second.index = 2
        check(second.entranceAnimation?.kind == .spring && !second.rowShown,
              "later unentered rows retain their staggered spring")
        second.prepareEntrance()
        let oldGeneration = rows.motion.generation
        rows.prepare(songs, pageID: "playlist-B")
        check(rows.motion.generation != oldGeneration, "a new page must reset motion even with identical tracks")
        FrameRamp.commitFrame(); FrameRamp.commitFrame()
        check(!second.entrance.ready, "a stale frame from another page must not commit")
        rows.motion.record(index: 1, pageID: "playlist-A", generation: oldGeneration)
        let next = Row(rows.motion, pageID: "playlist-B")
        check(!next.hasEntered && !next.rowShown, "stale playback callbacks must not skip the next entrance")
        rows.prepare(songs, pageID: "playlist-A")
        rows.motion.record(index: 1, pageID: "playlist-A", generation: oldGeneration)
        let returned = Row(rows.motion, pageID: "playlist-A")
        check(!returned.hasEntered && !returned.rowShown,
              "returning to a page must start a fresh entrance and reject its old epoch")
        returned.prepareEntrance()
        FrameRamp.commitFrame(); FrameRamp.commitFrame()
        returned.recordEntrance(returned.rowShown)
        let stable = Row(rows.motion, pageID: "playlist-A")
        check(stable.rowShown, "the newly entered return page must also survive row reconstruction")
    }
    let partial = TrackRows()
    let firstSong = Song(id: MusicItemID(rawValue: "partial:first"), title: "First")
    partial.prepare([firstSong], pageID: "partial-playlist")
    let single = Row(partial.motion, pageID: "partial-playlist")
    single.singleTrack = true
    single.prepareEntrance()
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    single.recordEntrance(single.rowShown)
    partial.prepare([firstSong, Song(id: MusicItemID(rawValue: "second"), title: "Second")],
                    pageID: "partial-playlist")
    let expanded = Row(partial.motion, pageID: "partial-playlist")
    check(expanded.rowShown && expanded.rowOffsetX == 0,
          "expanding a displayed single row into a full playlist must not restart its first slot")
    let waitingRows = TrackRows()
    waitingRows.prepare([firstSong], pageID: "waiting-playlist")
    let waiting = Row(waitingRows.motion, pageID: "waiting-playlist")
    waiting.shown = false
    waiting.prepareEntrance()
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    waiting.recordEntrance(waiting.rowShown)
    let unreleased = Row(waitingRows.motion, pageID: "waiting-playlist")
    check(!unreleased.hasEntered && unreleased.rowShown && unreleased.rowOffsetX == 0,
          "a remounted in-flight row must settle in place rather than replay its first entrance")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: first-row remounts, playback/metadata refresh, both directions and stale page epochs")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-first-row-motion-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
