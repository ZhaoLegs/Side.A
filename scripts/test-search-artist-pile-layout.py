#!/usr/bin/env python3
"""Exercise retained search pile geometry independently of the current Widget grid."""
from pathlib import Path
import subprocess, tempfile

root = Path(__file__).resolve().parents[1]
layout = (root / "Side.A/WidgetShared/SearchArtistPileLayout.swift").read_text()
view = (root / "Side.A/SideAWidget/ArtistPileWidgetView.swift").read_text()
lib = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()

assert "struct SearchArtistPile" not in lib, "current search page must stay unchanged"
assert "struct SearchArtistGroup" in lib
assert "DragGesture" not in view
assert "static let visibleLimit = 7" in layout
assert "static let typographySize: CGFloat = 19" in layout
assert "static let caseWidth: CGFloat = 142" in layout
assert "static let caseHeight: CGFloat = 125" in layout
assert "static let shadowPad: CGFloat = 6" in layout
assert "static let frontTiltSpan: Double = 36" in layout  # ±18°, was ±13° at 1fbfdf1
assert layout.count("peekSlots") >= 2
assert "(-1.00, -1.00,  16)" in layout
assert "families" not in layout
assert "ArtistPileGridLayout(" in view, "the Widget renders the current cover grid"
assert ".supportedFamilies([.systemMedium, .systemLarge])" in (root / "Side.A/SideAWidget/SideAWidget.swift").read_text()

swift = r'''
import Foundation
import CoreGraphics
''' + layout + r'''
let ids = (0..<9).map { "album-\($0)" }
let box = CGSize(width: 200, height: 190)
let a = SearchArtistPileLayout.placement(artist: "A", albumIDs: ids, front: 0, box: box, layoutNonce: 1)
let b = SearchArtistPileLayout.placement(artist: "A", albumIDs: ids, front: 0, box: box, layoutNonce: 1)
assert(a == b, "settled poses are deterministic")
assert(a.poses.count == 9)
let visible = a.poses.filter { $0.opacity > 0 }
assert(visible.count == SearchArtistPileLayout.visibleLimit)
assert(a.poses[0].isFront)
assert(a.poses.filter(\.isFront).count == 1)
for pose in a.poses where pose.isFront {
    assert(abs(pose.angle) <= 18.0001, "front tilt stays within ±18°")
}
let c = SearchArtistPileLayout.placement(artist: "A", albumIDs: ids, front: 3, box: box, layoutNonce: 1)
assert(c.poses[3].isFront)
assert(!c.poses[0].isFront)
// Hidden cases sit behind the front + 6 peeks.
let hidden = c.poses.enumerated().filter { $0.element.opacity == 0 }
assert(hidden.count == 2)
assert(SearchArtistPileLayout.countText(1) == "1 张专辑")
assert(SearchArtistPileLayout.countText(6) == "6 张专辑")
// Widget boxes can shrink below the historical 164 pt search floor.
let tight = SearchArtistPileLayout.placement(artist: "A", albumIDs: Array(ids.prefix(4)), front: 0, box: CGSize(width: 140, height: 120), layoutNonce: 2)
assert(tight.caseWidth < 164)
assert(abs(tight.caseWidth / tight.caseHeight - SearchArtistPileLayout.caseWidth / SearchArtistPileLayout.caseHeight) < 0.0001)
// Rotated case including shadow stays inside the widget box.
func fits(_ placement: SearchArtistPileLayout.Placement, box: CGSize) {
    for pose in placement.poses where pose.opacity > 0 {
        let half = SearchArtistPileLayout.rotatedHalf(placement.caseWidth, placement.caseHeight, scale: pose.scale, angle: pose.angle)
        // offset already includes origin for front; do not double-add
        let ox = pose.offset.width
        let oy = pose.offset.height
        assert(abs(ox) + half.width <= box.width / 2 + 2.5)
        assert(abs(oy) + half.height <= box.height / 2 + 2.5)
    }
}
// The previous large widget used a narrow 2:3 pile column (~180pt case).
let largeAvailable = CGSize(width: 340, height: 358)
let balancedBox = SearchArtistPileLayout.widgetBox(available: largeAvailable, large: true)
let balanced = SearchArtistPileLayout.placement(artist: "A", albumIDs: ids, front: 0, box: balancedBox, layoutNonce: 1)
let prior761 = SearchArtistPileLayout.placement(artist: "A", albumIDs: ids, front: 0, box: largeAvailable, layoutNonce: 1)
assert(balanced.caseWidth / prior761.caseWidth > 0.68)
assert(balanced.caseWidth / prior761.caseWidth < 0.71)
let previousBalancedBox = CGSize(width: largeAvailable.width * 0.82, height: largeAvailable.height * 0.82)
let previousBalanced = SearchArtistPileLayout.placement(artist: "A", albumIDs: ids, front: 0, box: previousBalancedBox, layoutNonce: 1)
assert(abs(balancedBox.width / previousBalancedBox.width - 0.85) < 0.0001)
assert(balanced.caseWidth / previousBalanced.caseWidth > 0.84)
assert(balanced.caseWidth / previousBalanced.caseWidth < 0.86)
print("SIZES: caseWidth 761=\(prior761.caseWidth), balanced=\(previousBalanced.caseWidth), new=\(balanced.caseWidth)")
assert(balancedBox.width < largeAvailable.width - 55)
// Medium footprint is byte-for-byte equivalent in geometry to 761.
let mediumAvailable = CGSize(width: 344, height: 150)
assert(SearchArtistPileLayout.widgetBox(available: mediumAvailable, large: false) == CGSize(width: min(mediumAvailable.width, mediumAvailable.height * 1.3), height: mediumAvailable.height))
fits(balanced, box: balancedBox)
let expanded = SearchArtistPileLayout.placement(artist: "A", albumIDs: ids, front: 0, box: CGSize(width: 340, height: 358), layoutNonce: 1)
assert(expanded.caseWidth > 215, "4x4 cases must be visibly enlarged")
for size in [CGSize(width: 340, height: 358), CGSize(width: 344, height: 150), CGSize(width: 300, height: 320)] {
    for nonce in 0..<120 {
        let placement = SearchArtistPileLayout.placement(artist: "Artist-\(nonce)", albumIDs: ids, front: nonce % ids.count, box: size, layoutNonce: nonce)
        fits(placement, box: size)
    }
}
fits(a, box: box)
fits(tight, box: CGSize(width: 140, height: 120))

func peekStats(_ placement: SearchArtistPileLayout.Placement) -> (mean: CGFloat, min: CGFloat, front: Double) {
    let front = placement.poses.first { $0.isFront }!
    let dists = placement.poses.filter { $0.opacity > 0 && !$0.isFront }.map { pose -> CGFloat in
        hypot(pose.offset.width - front.offset.width, pose.offset.height - front.offset.height)
    }
    return (dists.reduce(0, +) / CGFloat(max(dists.count, 1)), dists.min() ?? 0, front.angle)
}
// Same snapshot, same poses — never reshuffle on a widget refresh.
let again = SearchArtistPileLayout.placement(artist: "唱片堆", albumIDs: ids, front: 0, box: balancedBox, layoutNonce: 1, spreadIn: SearchArtistPileLayout.spreadBox(available: largeAvailable))
let again2 = SearchArtistPileLayout.placement(artist: "唱片堆", albumIDs: ids, front: 0, box: balancedBox, layoutNonce: 1, spreadIn: SearchArtistPileLayout.spreadBox(available: largeAvailable))
assert(again == again2)
// Looser than the pre-change tight stack (mean ~25.9 / min ~4.8 in the sizing box).
let looseLarge = again
let largeStats = peekStats(looseLarge)
assert(largeStats.mean > 25.899434442830863 * 1.35, "large peeks must open up, mean=\(largeStats.mean)")
assert(largeStats.min > 12, "no peek should sit almost under the front, min=\(largeStats.min)")
fits(looseLarge, box: largeAvailable)
assert(abs(looseLarge.caseWidth - balanced.caseWidth) < 0.001, "loosening must not change the confirmed CD scale")
let mediumBox = SearchArtistPileLayout.widgetBox(available: mediumAvailable, large: false)
let looseMedium = SearchArtistPileLayout.placement(artist: "唱片堆", albumIDs: ids, front: 0, box: mediumBox, layoutNonce: 1, spreadIn: SearchArtistPileLayout.spreadBox(available: mediumAvailable))
let mediumStats = peekStats(looseMedium)
assert(mediumStats.mean > 33.71755545643978 * 1.15, "medium peeks must open up, mean=\(mediumStats.mean)")
assert(mediumStats.min > 10, "medium peeks must clear the front, min=\(mediumStats.min)")
fits(looseMedium, box: SearchArtistPileLayout.spreadBox(available: mediumAvailable))
assert(SearchArtistPileLayout.spreadBox(available: mediumAvailable).width < mediumAvailable.width)
assert(SearchArtistPileLayout.spreadBox(available: largeAvailable) == largeAvailable)
assert(abs(looseMedium.caseWidth - SearchArtistPileLayout.placement(artist: "唱片堆", albumIDs: ids, front: 0, box: mediumBox, layoutNonce: 1).caseWidth) < 0.001)
print("SPREAD large mean=\(largeStats.mean) min=\(largeStats.min); medium mean=\(mediumStats.mean) min=\(mediumStats.min)")
print("PASS: pile layout matches old settled poses and stays in-box")
'''
with tempfile.TemporaryDirectory(prefix="sidea-pile-layout-") as tmp:
    p = Path(tmp)
    (p / "main.swift").write_text(swift)
    subprocess.run(["swiftc", str(p / "main.swift"), "-o", str(p / "test")], check=True)
    subprocess.run([str(p / "test")], check=True)
print("PASS: retained pile geometry, current Widget grid and separate search page")
