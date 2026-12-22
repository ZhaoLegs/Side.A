#!/usr/bin/env python3
"""Check the printed sleeve and retain offline parser coverage for motion artwork."""
from pathlib import Path
from runpy import run_path
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]
parser = block(source, "enum AlbumMotionPage")
canvas = (root / "Side.A/Side.A/Views/WallCanvas.swift").read_text()
index = block(canvas, "struct WallCanvasIndex: Sendable")
wall = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
single = block(wall, "struct SingleAlbumWall: View")
sleeve = block(wall, "private struct PrintedSleeve: View")
pages = block(wall, "var pages: some View")
art = (root / "Side.A/Side.A/Components/SleeveArtwork.swift").read_text()
page = block(art, "struct CaseTrackPage: Equatable")
line = block(page, "struct Line: Identifiable")
title = block((root / "Side.A/Side.A/Model.swift").read_text(), "enum SongTitle") + "\n"
title += "struct CaseTrackPage {\n" + line + "\n" + block(page, "static func sideBStart(") + "\n}\n"
tokens = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
assert ".sideATextStyle(.sleeveTrack, weight: .semibold)" in sleeve
assert "case .sleeveTrack:" in tokens and "ScaledMetric(wrappedValue: 34, relativeTo: .largeTitle)" in tokens
assert "@ScaledMetric(relativeTo: .largeTitle)" in sleeve
assert ".fontWidth(" not in sleeve and "sleeveLine(row.title, number: i + 1, duration: row.duration" in sleeve
printed_line = block(sleeve, "private func sleeveLine(")
assert ".minimumScaleFactor(" not in sleeve and ".scaleEffect(" not in printed_line
assert ".scaleEffect(" not in sleeve and "sleevePress" not in sleeve, "Playback taps leave the full sleeve stationary"
assert ".clipped()" in sleeve.split(".overlay { pages }", 1)[1]
assert 'Text(verbatim: String(format: "%02d", number)).fixedSize()' in printed_line
assert "Text(verbatim: title) .lineLimit(1) .truncationMode(.tail)" in " ".join(printed_line.split())
assert "Text(verbatim: duration).fixedSize()" in printed_line
assert "return (song, line.title.uppercased(), line.durationText)" in sleeve
layout = block(wall, "enum SleeveTrackLine: Hashable")
spacing = "enum DS {\n" + "\n".join(
    line for line in tokens.splitlines()
    if line.strip().startswith(("static let albumHeadingGap:", "static let coverGap:"))
) + "\n}\n"
assert "CaseTrackPage.sideBStart(count: count)" in layout
assert "music.isPlaying" not in block(sleeve, "private var currentIndex:")
assert "let playing = music.isPlaying ? current : nil" in sleeve and "music.isCurrent(" in sleeve
assert "SleeveTrackLine.visible(count: rows.count, current: current" in sleeve
assert 'case black = "contrast"' in block(wall, "enum SleeveTrackStyle:")
tracklist = block(sleeve, "private var tracklist: some View")
assert "let text = trackStyle == .dots ? Color.white : Color.black" in tracklist
assert "let playingText = trackStyle == .dots ? dotsInk : Color.black.opacity(0.48)" in tracklist
headers, tracks = tracklist.split("case .track(let i):")
assert ".foregroundStyle(text)" in headers and "trackTextColor" not in sleeve
assert ".foregroundStyle(i == playing ? playingText : text)" in tracks
printed = block(wall, "private var printedTracks: some View")
assert "tracklist.frame(width: size.width, height: size.height)" in printed
assert "sleeveContrast" not in wall and ".colorEffect(" not in printed
assert "foregroundColor" not in printed_line
assert "foregroundStyle" not in printed_line.split("} else {")[-1]
assert "if trackStyle.typeface == .dotMatrix { glyphs.sideATextStyle(.sleeveDots)" in " ".join(printed_line.split())
assert "ShaderLibrary.sleeveDots" not in sleeve
bridge = block(printed_line, ".background {")
assert "if trackStyle == .dots, number != nil" in bridge and "Capsule()" in bridge and ".fill(.black)" in bridge
assert printed_line.index(".frame(height: lineHeight)") < printed_line.index(bridge) < printed_line.index(".offset(y: visible"), \
    "Fill spaces across the measured row before its reveal, keeping A/B headers separate"
assert "var gapBrightness = DS.sleeveGapBrightness" in wall and "(1 + DS.sleeveGapBrightness) / 2" in wall
assert "static let sleeveGapBrightness = 0.90" in tokens and "static let bookletGapBrightness = 0.84" in tokens
assert "DetailTheme.playback(for: collection" in source and "DetailTheme.playback(for: item" in sleeve
ink_task = block(sleeve, ".task(id: cover.map(ObjectIdentifier.init))")
assert "trackStyle" not in ink_task and "DetailTheme.playback(" in ink_task
assert single.index("SleeveHalftone.paper(WallImages.ink(current.cdContentID") < single.index(".modifier(CoverWallZoom(")
assert sleeve.index(".modifier(SleeveHalftone(ink: dotsInk))") < sleeve.index(".background { SleeveHalftone.paper(dotsInk) }") < sleeve.index(".blur(radius: DS.sleeveLyricsBlur") < sleeve.index(".overlay { pages }")
assert "isEnabled: amount > 0" in block(wall, "struct SleeveHalftone: ViewModifier")
assert "let active = amount > 0" in block(wall, "private struct ZoomSleeveHalftone:")
settings = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
for retired in ("vinyl.sleeveHalftone", "SleeveHalftone.key", "settings.sleeveHalftone", "彩色网点背景"):
    assert retired not in wall and retired not in settings
assert "彩色网点背景" not in (root / "Side.A/Side.A/Localizable.xcstrings").read_text()
assert "resolvedInk = theme.ink" in sleeve and "trackStyle == .dots ? dotsInk" in sleeve
assert "WallImages.noteInk(theme.ink" in sleeve and "ZoomSleeveHalftone(item: items[pinch.pageIndex]" in wall
assert "tile: pinch.pageTile(in: frame), amount: pinch.halftoneProgress(in: frame)" in wall
assert "DS.accent" not in printed_line
assert "SideADotsLatin-Bold" in tokens and "SideADotsHan-Regular" in tokens
assert "SideADotsKana-Regular" in tokens and "SideADotsHangul-Regular" in tokens
assert "sampledInk" not in sleeve and "SleeveTrackStyle.black" in settings
assert "settled && (item.isStation || !rows.isEmpty)" in sleeve
assert "item.isStation ? [.side(item.title)]" in sleeve
exit_motion = block(sleeve, ".onChange(of: scrolling)")
assert "guard busy, revealed" in exit_motion
assert exit_motion.index("fadingDots = true") < exit_motion.index("withAnimation(Motion.poolClose") < exit_motion.index("completion:") < exit_motion.index("fadingDots = false")
assert "let visible = revealed || (trackStyle == .dots && fadingDots)" in printed_line
assert ".opacity(" not in block(sleeve, "var body: some View"), "Never fade out the cover"
assert ".opacity(visible ? 1 : 0)" in printed_line
assert ".offset(y: visible || reduceMotion ? 0 : 5)" in printed_line
assert "Motion.sleeveReveal(index: position, count: count)" in printed_line
assert "Motion.sleeveHold" in sleeve and ".overlay { pages }" in sleeve
assert "printedTracks" in pages and ".allowsHitTesting(settled && !lyricsMounted)" in pages
assert "songs.enumerated().map" in sleeve and ".prefix(" not in sleeve
assert "cover(at: index(position)" in single
assert "PrintedSleeve(" in single and "WallArtwork(" in sleeve
assert "PrintedSleeve(" not in block(wall, "struct HomeCoverWall: View")
for forbidden in ("AlbumScene", "MotionArtwork", "WallCanvasIndex", ".shadow(", "LinearGradient", "music.play("):
    assert forbidden not in single + sleeve
assert "playTappedAlbum(" in pages and "CoverWallZoom(" in single
tap = block(wall, "func playTappedAlbum(")
assert "sleevePress" not in tap and "AlbumPress" not in tap
assert tap.index("PlaybackHaptic.fire()") < tap.index("music.reservePlaybackRequest()") < tap.index("Task {")
assert "music.togglePlayback(" in tap and "music.playCollection(" in tap
detail_case = block(source, "private var sleeveView: some View")
assert "AlbumTapFeedback(trigger: sleeveTap)" in detail_case
assert detail_case.index("guard landed") < detail_case.index("sleeveTap = UUID()") < detail_case.index("coverTapped(user: true)")
cover = block(single, "private func cover(at slot:")
assert "scrolling: moving || !focused" in cover, "Opening an overlay must not restart the tracklist reveal"
assert "settled: focused && (isActive || covered) && !moving && !revealPending" in cover
assert "progress: focused ? swipe.progress : 0" in cover and "lyricsMounted: focused && lyricsMounted" in cover
assert "if focused && isActive && !moving" in block(cover, ".accessibilityActions"), \
    "Keeping the sleeve visible behind a sheet must not expose its actions"
assert "completedCatalog" in sleeve
assert 'lines.dropFirst().firstIndex(of: .side("B"))' in sleeve
assert "VStack(spacing: DS.coverGap)" in sleeve
side = block(sleeve, "ForEach(sides.indices")
assert "zip(sides[side].indices, sides[side])" in side, "Keep reveal indices across A and B"
assert "SleeveDotBacking(enabled: trackStyle == .dots" in side
assert side.index("SleeveDotBacking(") < side.index(".opacity(trackStyle == .dots && !revealed ? 0 : 1)"), "Fade the finished lettering only once"
assert "dotFade(" not in side
assert "glyphs.sideATextStyle(.sleeveDots)" in sleeve
assert "Motion.sleeveReveal" in sleeve and ".allowsHitTesting(settled && progress == 1)" in pages
assert "guard source == .three, density == .one" in block(wall, "var openedTile: CGRect?")
player = block(source, "struct MotionArtworkVideo: UIViewRepresentable")
assert "p.isMuted = true" in player and "v.clear()" in player
assert "timeControlStatus == .paused" in player and "v.url == url" in player

checks = r'''
for (input, expected) in [
    ("Song (Live at Home) [feat. Guest]", "SONG"),
    ("A+B - Track ft. Other", "TRACK"),
    ("月光（现场版）", "月光"),
    ("Live Forever", "LIVE FOREVER"),
    ("A Song (Part II) - A+B", "A SONG"),
    ("转眼 (2018 自传最终章)", "转眼"),
    ("转眼（2018 自传最终章）", "转眼"),
    ("转眼（2018（特別場）） (Live)", "转眼"),
    ("空白 ()", "空白"),
    ("(Intro) 曲名 (Finale)", "(INTRO) 曲名"),
    ("A (B) C", "A (B) C"),
    ("🎶（上） (下)  ", "🎶"),
    ("Song (Open", "SONG (OPEN"),
    ("Song )", "SONG )"),
    ("(Only)", "(ONLY)"),
    ("Live", "LIVE")
] {
    let track = CaseTrackPage.Line(id: 0, rawTitle: input, artist: "A+B", duration: 200)
    precondition(track.title.uppercased() == expected && track.durationText == "3:20", input)
}
let missingTime = CaseTrackPage.Line(id: 17, rawTitle: "Blue", artist: "A")
precondition(missingTime.title.uppercased() == "BLUE" && missingTime.durationText == nil)
print("PASS: printed sleeve titles and original artwork")

// Keep a song visible without reflowing a full page until the song crosses its edge.
func shown(_ n: Int, _ i: Int?, _ height: CGFloat, _ pitch: CGFloat = 20) -> [SleeveTrackLine] {
    SleeveTrackLine.visible(count: n, current: i, height: height, lineHeight: pitch)
}
precondition(shown(0, nil, 300).isEmpty)
precondition(shown(1, nil, 44) == [.side("A"), .track(0)])
precondition(shown(3, 2, 126) == [.side("A"), .track(0), .track(1), .side("B"), .track(2)])
let first = shown(8, nil, 186)
precondition(first == [.side("A"), .track(0), .track(1), .track(2), .track(3), .side("B"), .track(4), .track(5)])
for i in [-1, 0, 1, 5, 8] { precondition(shown(8, i, 186) == first) }
precondition(shown(8, 6, 186) == [.side("A"), .track(1), .track(2), .track(3), .side("B"), .track(4), .track(5), .track(6)])
precondition(shown(12, 5, 104) == [.side("A"), .track(2), .track(3), .track(4), .track(5)])
precondition(shown(12, 6, 104) == [.side("B"), .track(6), .track(7), .track(8), .track(9)])
precondition(shown(12, 11, 104) == [.side("B"), .track(8), .track(9), .track(10), .track(11)])
for n in [1, 2, 5, 13, 20, 25, 42, 73, 113] {
    for height: CGFloat in [120, 255, 420, 548, 712] {
        for pitch: CGFloat in [20, 28.5, 51] {
            for i in 0..<n {
                let lines = shown(n, i, height, pitch)
                let songs = lines.compactMap { if case .track(let index) = $0 { index } else { nil as Int? } }
                precondition(songs.contains(i) && songs == Array(songs.first!...songs.last!))
                precondition(songs.first! >= 0 && songs.last! < n)
                let labels = lines.count - songs.count
                let used = CGFloat(lines.count) * pitch + CGFloat(labels) * DS.albumHeadingGap
                    + (labels == 2 ? DS.coverGap : 0)
                precondition(used <= height)
                var expected = [SleeveTrackLine]()
                for song in songs {
                    if song == songs.first || song == (n + 1) / 2 {
                        expected.append(.side(song < (n + 1) / 2 ? "A" : "B"))
                    }
                    expected.append(.track(song))
                }
                precondition(lines == expected)
            }
        }
    }
}
print("PASS: sleeve playback, visible A/B headings, continuous track numbers, height and dynamic type")

let albumID = "1771105914"
let tall = "https://mvod.itunes.apple.com/fixture/tall/master.m3u8"
let square = "https://mvod.itunes.apple.com/fixture/square/master.m3u8"
let mv = "https://mvod.itunes.apple.com/fixture/music-video/master.m3u8"

func artwork(_ variant: String, _ url: String?) -> Any {
    guard let url else { return NSNull() }
    return ["dictionary": [variant: ["video": url, "previewFrame": ["textColor1":"000000"]]]]
}

func page(id: String = albumID, portrait: String? = nil, cover: String? = nil) -> Data {
    let header: [String: Any] = [
        "id": "album-detail-header - " + id,
        "videoArtwork": artwork("motionDetailSquare", cover),
        "tallVideoArtwork": artwork("motionDetailTall", portrait)
    ]
    // The same page can advertise a standalone music video even on a static album.
    let related: [String: Any] = [
        "id": "video-lockup-swoosh - " + id,
        "videoArtwork": artwork("motionDetailSquare", mv),
        "playAction": ["video": mv]
    ]
    let sections = [["items": [header]], ["items": [related]]]
    let payload = ["data": [["data": ["sections": sections]]]]
    let bytes = try! JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes])
    let json = String(decoding: bytes, as: UTF8.self)
    return Data("""
        <html><body>
        <script type="application/json" id="serialized-server-data">\(json)</script>
        </body></html>
        """.utf8)
}

func check(_ data: Data, _ expected: String?, _ reason: String) {
    let result = AlbumMotionPage.video(in: data, albumID: albumID)?.url.absoluteString
    precondition(result == expected, "\(reason): got \(String(describing: result))")
}

check(page(portrait: tall, cover: square), tall, "Prefer vertical artwork")
precondition(AlbumMotionPage.video(in: page(portrait: tall), albumID: albumID)?.lightBackground == true)
check(page(cover: square), square, "Fall back to the square cut")
check(page(), nil, "Do not substitute the related music video")
check(page(id: albumID + "0", portrait: tall, cover: square), nil, "Require the exact album ID")
check(page(portrait: "https://mvod.itunes.apple.com.example.org/master.m3u8"), nil,
      "A lookalike host is not an Apple CDN")
check(page(cover: "https://example.org/master.m3u8"), nil, "Reject external square artwork")
check(Data("<html></html>".utf8), nil, "Allow missing server data")
print("PASS: full-screen album motion selection, artwork identity, CDN and MV exclusion")

let vivi = try WallCanvasIndex(data: Data(#"""
{"items":[
  {"album":"Starboy","artist":"The Weeknd","song":"Attention","url":"https://vivimusicanvas.mkmdevilmi.workers.dev/Song/16.mp4"},
  {"album":"Starboy","artist":"The Weeknd","song":"Reminder","url":"https://vivimusicanvas.mkmdevilmi.workers.dev/Song/16.mp4"},
  {"album":"Other","artist":"One","song":"A","url":"https://vivimusicanvas-mtih.vercel.app/Song/1.m3u8"},
  {"album":"Other","artist":"One","song":"B","url":"https://vivimusicanvas-mtih.vercel.app/Song/2.mp4"}
]}
"""#.utf8), source: .vivi)
let hit = vivi.match(album: " Starboy\n", artist: "THE WEEKND", tracks: [])
precondition(hit == WallCanvasIndex.Source.vivi.root.appendingPathComponent("Song/16.mp4"))
precondition(vivi.match(album: "Starboy", artist: "Another artist", tracks: []) == nil)
precondition(vivi.match(album: "Other", artist: "The Weeknd", tracks: [("Attention", "The Weeknd")]) == nil)
precondition(vivi.match(album: "Other", artist: "One", tracks: []) == nil)
let echo = try WallCanvasIndex(data: Data(#"""
{"items":[{"artist":"Artist","song":"Track","url":"https://canvas.echomusic.fun/Song/31.m3u8"}]}
"""#.utf8), source: .echo)
precondition(echo.match(album: "Album", artist: "Artist", tracks: [("Track", "Artist")])?.lastPathComponent == "31.m3u8")
precondition(echo.match(album: "Album", artist: "Artist", tracks: [("Track", "Other")]) == nil)
precondition(echo.match(album: "Track", artist: "Artist", tracks: []) == nil)
for invalid in ["https://canvas.echomusic.app.invalid/Song/1.mp4", "https://user@canvas.echomusic.app/Song/1.mp4",
                "https://canvas.echomusic.app/Song/../file.mp4", "https://canvas.echomusic.app/Song/%2f1.mp4",
                "https://canvas.echomusic.app/Song/1.mp4?other", "file:///Song/1.mp4"] {
    precondition(WallCanvasIndex.Source.echo.file(invalid) == nil)
}
print("PASS: Canvas album and song matching, ambiguity, origin and path restrictions")
'''

with TemporaryDirectory(prefix="side-a-single-motion-") as tmp:
    swift = Path(tmp) / "main.swift"
    swift.write_text("import Foundation\n" + title + spacing + layout + "\n" + parser + "\n" + index + "\n" + checks)
    subprocess.run(["xcrun", "swift", "-swift-version", "6", str(swift)], check=True)
