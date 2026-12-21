#!/usr/bin/env python3
"""Exercise the actual passive gesture guide and persist only deliberate navigation."""
from pathlib import Path
from runpy import run_path
import json
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
app = root / "Side.A/Side.A"
detail = (app / "Views/AlbumDetailView.swift").read_text()
home = (app / "Views/LibraryView.swift").read_text()
guide = (app / "Views/AlbumGestureHint.swift").read_text()
block = run_path(str(root / "scripts/check-crate-motion.py"))["block"]

assert "DetailHintHistory.reset()" in (app / "SideAApp.swift").read_text()
assert "coverTapped(user: false)" not in detail and "simulatedPress" not in detail
assert "music.play" not in guide and "onToggleArtwork" not in guide
assert ".allowsHitTesting(false)" in guide and ".task(id: target)" in guide
overlay = block(guide, "struct AlbumGestureHint: View")
assert overlay.count("Task.sleep(") == 1 and ".milliseconds(550)" in overlay
# The shelf tip is shown once. Detail tips still require actual navigation.
assert "DetailHintHistory.completed(" in overlay
assert overlay.count("DetailHintHistory.complete(") == 1
assert "DetailHintHistory.complete(.shelf, scope: target.scope)" in block(overlay, "if target.step == .shelf")
assert "parkedLeft: duoOuterDetail" in detail
assert "AlbumHintCard(step: visible, parkedLeft: parkedLeft)" in overlay
assert "Text(step.text(parkedLeft: parkedLeft))" in guide
assert "argument: target.step.text(parkedLeft: parkedLeft)" in overlay
assert "scene == .active" in guide and "accessibilityReduceMotion" in guide
assert "AlbumGestureHint(step: homeHint(scope)" in home
assert "motionActive" not in block(home, "private func homeHint(")
assert "userInteracted" not in detail and "dismissed" not in guide and "shown.insert" not in guide
assert "lyricsMode == lyricsParked" in detail
assert "hintSession.arrived(.openCase" in block(detail, ".onChange(of: lidOpenSettled)")
assert "DetailHintHistory.complete(" not in block(home, "private func openFromCrate(")
sheet = block(home, "private func openAsSheet(")
assert "DetailHintHistory.complete(" in block(sheet, "if homeCoverTap {")
timeline = block(home, "private var homeSortTimeline: some View")
assert "DetailHintHistory.complete(.timeline" in block(timeline, "onSelect: {")
assert "DetailHintHistory.complete" not in block(timeline, "onActiveChange: {")
assert "homeTimelineNodes.count > 1" in block(home, "private func homeHint(")
home_hint = block(home, "private func homeHint(")
assert "if homeLayout == .wall" in home_hint and "DetailHintHistory.wallStep(" in home_hint
assert "!sleeveLyrics.dragging" in home_hint and "showingLyrics: showingSleeveLyrics" in home_hint
assert "DetailHintHistory.complete(opened ? .sleeveLyrics : .sleeveTracks, scope: scope)" in block(home, "onLyricsPageChange: {")
assert "let right = (phase >= 2) == (step == .sleeveLyrics)" in guide
assert "dot.offset(x: right ? 38 : -38)" in guide
# The layout menu remains available in both positions without a tutorial.
for placement in ("private func header(sideTools:", "private func sideTools(on"):
    assert "homeAlbumSortMenu" in block(home, placement)
assert "HomeLayoutHint" not in home and "guide.layoutMenu" not in guide
vertical = block(home_hint, "if homeLayout == .vertical")
assert "DetailHintHistory.verticalStep(showingBack: showingVerticalBack, scope: scope)" in vertical
flip = block(home, "onBackChange: {")
assert "showingVerticalBack = showing" in flip
assert "DetailHintHistory.complete(.flipCase, scope: scope)" in block(flip, "if showing {")
assert home.count("DetailHintHistory.complete(.flipCase") == 1
assert "step == .flipCase && !reduceMotion" in guide and "dot.phaseAnimator([false, true])" in guide
dot = guide.split("let dot = Circle()", 1)[1].split("if step == .spread", 1)[0]
assert ".strokeBorder(.white, lineWidth: 2)" in dot and ".fill(" not in dot
assert ".frame(width: 32, height: 32)" in dot
assert "isPresented, landed, !closing" in block(detail, "private var hintScope:")
for term in ["!swipeBusy", "coverControlsReady", "trackRowsReady", "rowsShown", "lyricsParked",
             "!lyricsClosePending", "!flipBusy", "lidOpenSettled", "canPage(1) || canPage(-1)"]:
    assert term in block(detail, "private var currentHint:"), term
assert detail.count("hintSession.swipeOrigin =") == 1
assert "hintSession.swipeOrigin = collection?.id" in block(detail, "if canPage(dir) && (abs(dx) > 70 || flick)")
assert "hintSession.settled(on: collection?.id)" in block(detail, ".onChange(of: swipeBusy)")
strings = json.loads((app / "Localizable.xcstrings").read_text())["strings"]
for key in guide.split('L("')[1:]:
    localized = strings[key.split('"')[0]]["localizations"]
    for lang in ("en", "zh-Hans", "zh-Hant", "ja", "ko", "es", "de", "fr"):
        assert localized[lang]["stringUnit"]["value"].strip()

wall = (app / "Views/HomeCrateStackView.swift").read_text()
assert "completeWallPinch(from: source, to: pinch.density)" in block(home, "let resize: (CoverWallPinch)")
assert home.count("completeWallPinch(") == 2
assert "target.columns < source.columns ? .spread : .pinch" in block(home, "private func completeWallPinch(")
layout = "\n".join(block(wall, name) for name in ("enum CoverWallDensity:", "enum HomeCoverWallBand:"))
swift = """
import Foundation
func L(_ s: String) -> String { s }
""" + layout + "\n" + guide[guide.index("enum AlbumHint:"):guide.index("struct AlbumGestureHint:")] + r"""
let id = "vinyl.guide.test." + UUID().uuidString
let store = UserDefaults(suiteName: id)!
defer { store.removePersistentDomain(forName: id) }
typealias History = DetailHintHistory
precondition(AlbumHint.tracks.text(parkedLeft: true) == "轻点左上角 CD 盒，返回曲目")
precondition(AlbumHint.tracks.text(parkedLeft: false) == "轻点右上角 CD 盒，返回曲目")
for step in AlbumHint.allCases where step != .tracks {
    precondition(step.text(parkedLeft: true) == step.text)
}
precondition(History.scope(authorized: false, isDemo: false) == .preview)
precondition(History.scope(authorized: true, isDemo: true) == .preview)
precondition(History.scope(authorized: true, isDemo: false) == .connected)
// Old connected presentation counters and auto-completed timeline are not actions.
store.set(true, forKey: "vinyl.albumHints.v4.connected.done.timeline")
let relaunched = UserDefaults(suiteName: id)!
precondition(DetailHintSession().next(lyrics: false, closed: false, canPage: true) == nil)
for scope in History.Scope.allCases {
    for tip in AlbumHint.allCases {
        store.set(9, forKey: "vinyl.albumHints.v4.\(scope.rawValue).\(tip.rawValue)")
        precondition(!History.completed(tip, scope: scope, defaults: relaunched))
    }
    var page = DetailHintSession(scope: scope, defaults: store)
    for _ in 0..<5 {
        precondition(page.next(lyrics: false, closed: false, canPage: true) == .swipe)
        page.settled(on: "jump", defaults: store)
        page.swipeOrigin = "a"
        page.settled(on: "a", defaults: store)
        precondition(!History.completed(.swipe, scope: scope, defaults: relaunched))
    }
    precondition(page.next(lyrics: false, closed: true, canPage: true) == .swipe)
    precondition(page.next(lyrics: false, closed: false, canPage: false) == .lyrics)
    page.swipeOrigin = "a"
    page.settled(on: "b", defaults: store)
    precondition(page.swipeOrigin == nil)
    precondition(History.completed(.swipe, scope: scope, defaults: relaunched))
    page = DetailHintSession(scope: scope, defaults: relaunched)
    for tip in [AlbumHint.openCase, .lyrics, .tracks] {
        let lyrics = tip == .tracks, closed = tip == .openCase
        precondition(page.next(lyrics: lyrics, closed: closed, canPage: true) == tip)
        page.arrived(tip, album: "b", defaults: store)
        page.tapped(album: "a", lyrics: lyrics, closed: closed)
        page.arrived(tip, album: "b", defaults: store)
        precondition(!History.completed(tip, scope: scope, defaults: store))
        page.tapped(album: "b", lyrics: lyrics, closed: closed)
        page.arrived(.shelf, album: "b", defaults: store)
        precondition(!History.completed(tip, scope: scope, defaults: store))
        page.arrived(tip, album: "b", defaults: store)
        precondition(History.completed(tip, scope: scope, defaults: relaunched))
    }
    func wallStep(_ density: CoverWallDensity, lyrics: Bool = false) -> AlbumHint? {
        History.wallStep(density, scope: scope, showingLyrics: lyrics, defaults: relaunched)
    }
    precondition(wallStep(.random) == .wall)
    // Detail taps and the two directions on the single cover have independent histories.
    precondition(wallStep(.one) == .sleeveLyrics)
    precondition(wallStep(.one, lyrics: true) == .sleeveTracks)
    History.complete(.sleeveLyrics, scope: scope, defaults: store)
    precondition(wallStep(.one, lyrics: true) == .sleeveTracks)
    precondition(wallStep(.one) == .pinch && wallStep(.five) == .spread)
    History.complete(.sleeveTracks, scope: scope, defaults: store)
    precondition(wallStep(.one, lyrics: true) == nil)
    precondition(wallStep(.one) == .pinch)
    precondition(wallStep(.three) == .spread)
    let first: AlbumHint = scope == .preview ? .pinch : .spread
    History.complete(first, scope: scope, defaults: store)
    precondition(wallStep(.three) == (first == .pinch ? .spread : .pinch))
    precondition(first == .pinch ? wallStep(.one) == nil : wallStep(.five) == .wall)
    if first == .spread {
        precondition(History.wallStep(.five, scope: scope, maximum: .seven, defaults: relaunched) == .pinch)
        precondition(History.wallStep(.seven, scope: scope, maximum: .seven, defaults: relaunched) == .wall)
    }
    History.complete(first == .pinch ? .spread : .pinch, scope: scope, defaults: store)
    for level in CoverWallDensity.fixed(upTo: .seven) {
        precondition(History.wallStep(level, scope: scope, maximum: .seven, defaults: relaunched) == (level == .one ? nil : .wall))
    }
    func verticalStep(back: Bool = false) -> AlbumHint? {
        History.verticalStep(showingBack: back, scope: scope, defaults: relaunched)
    }
    precondition(verticalStep() == .flipCase)
    if scope == .preview {
        History.complete(.flipCase, scope: scope, defaults: store)
        precondition(verticalStep(back: true) == nil)
        precondition(verticalStep() == .shelf)
    }
    for tip in [AlbumHint.timeline, .shelf, .wall] {
        precondition(!History.completed(tip, scope: scope, defaults: store))
        History.complete(tip, scope: scope, defaults: store)
        precondition(History.completed(tip, scope: scope, defaults: relaunched))
    }
    if scope == .connected {
        // A tap on the diagonal rack must not consume the vertical long press.
        precondition(verticalStep() == .flipCase)
        History.complete(.flipCase, scope: scope, defaults: store)
        precondition(verticalStep(back: true) == nil)
    }
}
History.reset(defaults: store)
for scope in History.Scope.allCases {
    for tip in AlbumHint.allCases { precondition(!History.completed(tip, scope: scope, defaults: store)) }
}
print("PASS: gesture-driven guide, vertical flip, canceled swipes, open/closed lid, lyrics, persistence and reset")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-guide-") as tmp:
    test = Path(tmp) / "guide.swift"
    test.write_text(swift)
    subprocess.run(["xcrun", "swift", str(test)], check=True)
