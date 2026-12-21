#!/usr/bin/env python3
"""Exercise production row motion across remounts, metadata refresh and page epochs."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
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
art = (root / "Side.A/Side.A/Components/SleeveArtwork.swift").read_text()
make_inlay = blocks.block(art, "private func trackInlay(onDisc: Bool)")
assert "accent: backInlayAccent" in make_inlay and "cover: onDisc ? nil" in make_inlay
inlay = blocks.block(art, "struct CaseBackTrackInlay:")
paper = blocks.block(inlay, "if let cover {")
assert "SleeveHalftone(ink: accent, gapBrightness: DS.bookletGapBrightness)" in paper, \
    "Keep the booklet's original contrast when the single-cover background changes"
assert inlay.count("SleeveHalftone(") == 1 and ".blur(" not in paper
assert ".scaleEffect(geo.size.width / DS.sleeve)" in paper, "Fit the full cover to the smaller paper before screening"
assert paper.index(".clipped()") < paper.index("SleeveHalftone(") < paper.index("Color.black.opacity(")
assert "TrackLines(" not in paper and "CaseInlayBarcode(" not in paper
lines = blocks.block(inlay, "ForEach(tracks.lines)")
assert "cover" not in lines and "cover == nil ? Color.black" not in inlay
assert ".foregroundStyle(playing ? accent : Color.white.opacity(0.95))" in lines
assert "line.feature" not in lines, "Do not reprint trailing artist parentheses beside the duration"
columns = lines
titles = columns.split("Text(line.title)", 1)[1].split("Spacer(", 1)[0]
assert ".foregroundStyle(accent)" in titles and ".opacity(" not in titles, "Keep every printed song title at full opacity"
assert "weight: playing ? .bold : .semibold" in titles
assert columns.count(".sideATextStyle(.footnote,") == 3 and ".minimumScaleFactor(" not in columns
assert 'Text(line.durationText ?? "")' in columns, "The time shares the number and title size"
assert ".lineLimit(1)" in titles and ".truncationMode(.tail)" in titles
assert "reduceMotion ? nil" in inlay and ".id(tracks.sideStart)" in inlay
page = blocks.block((root / "Side.A/Side.A/Model.swift").read_text(), "enum SongTitle") + "\n"
page += blocks.block(art, "struct CaseTrackPage:")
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
enum DemoLibrary {
    static func lyricsDuration(for song: Song) -> Double? { song.duration }
}
enum ArtistNames { static func display(id: String, raw: String) -> String { raw } }
enum TracklistProfile { static func count(_ label: String) {} }
func musicTime(_ seconds: Double) -> String { "\(seconds)" }
@MainActor enum FrameRamp {
    static var pending = [() -> Void]()
    static func nextFrame(_ callback: @escaping () -> Void) { pending.append(callback) }
    static func commitFrame() { let work = pending; pending = []; work.forEach { $0() } }
}
""" + state + "\n@MainActor " + history + "\n" + model + "\n" + page + "\n@MainActor " + rows + r"""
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
    check(CaseTrackPage(nil, playingIndex: 0) == nil && CaseTrackPage([], playingIndex: 1) == nil,
          "a pending or empty album must not reuse the previous insert")
    for (raw, artist, expected) in [
        ("驚嘆號（Live）", "周杰倫", "驚嘆號"),
        ("蓝 (2024Ver.) [现场版]", "表情银行", "蓝"),
        ("Starboy (feat. Daft Punk)", "The Weeknd", "Starboy"),
        ("Closer feat. Halsey", "The Chainsmokers", "Closer"),
        ("Cold Heart (PNAU Remix)", "Elton John & Dua Lipa", "Cold Heart"),
        ("Die For You (Remix) [ft. Ariana Grande]", "The Weeknd", "Die For You"),
        ("Don't Stop Believin'  (2022 Remaster)", "Journey", "Don't Stop Believin'"),
        ("São Paulo (Live From São Paulo)", "The Weeknd", "São Paulo"),
        ("All Too Well (Taylor’s Version) (From The Vault)", "Taylor Swift", "All Too Well"),
        ("晴天 - 周杰伦 (Live)", "周杰伦", "晴天"),
        ("周杰伦 - 七里香【演唱会版】", "周杰伦", "七里香"),
        ("Who (Jimin)", "Jimin", "Who"),
        ("Die For You (Ariana Grande) - (Remix)", "The Weeknd & Ariana Grande", "Die For You"),
        ("Numb / Jay-Z", "Jay-Z", "Numb"),
        ("晴天（演唱：周杰伦）现场版", "周杰伦", "晴天"),
        ("Song - feat.Guest", "Artist", "Song"),
        ("Sunflower (Spider-Man: Into the Spider-Verse)", "Post Malone & Swae Lee", "Sunflower"),
        ("Re-Live", "Artist", "Re-Live"),
        ("Wake Up – Radio Edit", "Artist", "Wake Up"),
        ("Song - Live at Wembley - 2011 Remaster", "Artist", "Song"),
        ("🎧 春天 (with Guest)", "甲", "🎧 春天"),
        ("I'm Good (Blue)", "David Guetta & Bebe Rexha", "I'm Good"),
        ("(I Can't Get No) Satisfaction", "The Rolling Stones", "(I Can't Get No) Satisfaction"),
        ("BIRDS OF A FEATHER", "Billie Eilish", "BIRDS OF A FEATHER"),
        ("Long Live", "Taylor Swift", "Long Live"),
        ("Love - Part II (Live)", "Artist", "Love - Part II"),
        ("(Live)", "Artist", "(Live)")
    ] {
        let song = Song(id: MusicItemID(rawValue: "cd"), title: raw, artistName: artist)
        let page = CaseTrackPage([song], playingIndex: nil)!
        check(page.lines.first?.title == expected, "CD insert title: \(raw) → \(expected)")
    }
    let example = Song(id: MusicItemID(rawValue: "demo"), title: "转眼 (2018 自传最终章)", artistName: "五月天")
    let display = TrackRows()
    display.prepare([example], pageID: "normal")
    check(display.rows.first?.title == "五月天 - 转眼", "hide suffix in detail, retain artist")
    check(display.rows.first?.song == example, "keep full playback metadata")
    display.prepare([example], pageID: "versions", versionTitle: { $0.title })
    check(display.rows.first?.title == "转眼" && display.rows.first?.spokenTitle == example.title,
          "keep merged version accessible without printing the suffix")
    for n in [1, 2, 5, 12, 16, 17, 18, 33, 79, 160] {
        let tracks = (0..<n).map { Song(id: MusicItemID(rawValue: "\($0)"), title: "Track \($0 + 1)") }
        let table = TrackRows()
        table.prepare(tracks, pageID: "album-\(n)")
        let split = (n + 1) / 2
        check(table.rows.firstIndex { $0.side == "B" } ?? n == split, "wrong table boundary")
        let initial = CaseTrackPage(tracks, playingIndex: nil)!
        check(initial.lines.map(\.id) == Array(0..<min(split, 8)), "default to the first eight of side A")
        check(initial == CaseTrackPage(tracks, playingIndex: n), "stale indices must not select another page")
        check(initial == CaseTrackPage(tracks, playingIndex: -1), "ignore negative playback indices")
        for i in Array(0..<n) + (0..<n).reversed() {
            let page = CaseTrackPage(tracks, playingIndex: i)!
            let side = i < split ? 0..<split : split..<n
            let expected = Array(side.prefix(max(8, i - side.lowerBound + 1)).suffix(8))
            check(page.sideStart == side.lowerBound && page.lines.map(\.id) == expected,
                  "slide one line at a time within each side, including backwards")
            check(page.numberTemplate == String(format: "%02d.", n), "keep a stable number column")
            check(page.lines.count <= 8 && page.lines.allSatisfy {
                ($0.id < split) == (i < split) && $0.title == tracks[$0.id].title
            }, "a printed page must not cross sides or renumber songs")
            check(page.playingIndex == i && page.lines.contains { $0.id == i }, "current row must remain visible")
        }
    }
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
    check(!waitingRows.isReady(for: nil, pageID: "waiting-playlist"),
          "pending songs must not expose a blank table")
    check(!waitingRows.isReady(for: [firstSong], pageID: "waiting-playlist"),
          "received songs must wait for the current page's prepared rows")
    check(waitingRows.isReady(for: [], pageID: "waiting-playlist"),
          "a completed empty request must show the empty state")
    waitingRows.prepare([firstSong], pageID: "waiting-playlist")
    check(waitingRows.isReady(for: [firstSong], pageID: "waiting-playlist"),
          "prepared tracks must release the header and list together")
    check(!waitingRows.isReady(for: nil, pageID: "waiting-playlist"),
          "pending songs must not reuse rows from an earlier visit")
    check(!waitingRows.isReady(for: [firstSong], pageID: "next-playlist"),
          "another album cannot display stale rows, even for matching song IDs")
    let waiting = Row(waitingRows.motion, pageID: "waiting-playlist")
    waiting.shown = false
    waiting.prepareEntrance()
    FrameRamp.commitFrame(); FrameRamp.commitFrame()
    waiting.recordEntrance(waiting.rowShown)
    let unreleased = Row(waitingRows.motion, pageID: "waiting-playlist")
    check(!unreleased.hasEntered && unreleased.rowShown && unreleased.rowOffsetX == 0,
          "a remounted in-flight row must settle in place rather than replay its first entrance")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: eight-line A/B inserts, first-row remounts, playback/metadata refresh, both directions and stale page epochs")
}
Task { @MainActor in run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-first-row-motion-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
