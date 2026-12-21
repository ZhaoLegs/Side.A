#!/usr/bin/env python3
"""Render the wall and live pinch plane over red to detect gaps between covers."""
from pathlib import Path
import subprocess

app = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
source = (app / "Views/HomeCrateStackView.swift").read_text()
tokens = (app / "DesignTokens.swift").read_text()
assert ".modifier(WallTileClip(side: side))" in source
swift = "import SwiftUI\nimport AppKit\n"
swift += source[source.index("enum CoverWallDensity:"):source.index("struct HomeCoverWall: View")]
swift += source[source.index("private struct WallTileClip:"):source.index("private struct WallLocalCover:")]
swift += source[source.index("struct CoverWallRow<"):source.index("/// 461: home crate")]
swift += tokens[tokens.rindex("extension View {", 0, tokens.index("func animationsDisabled()")):
                tokens.index("\n}", tokens.index("func animationsDisabled()")) + 2] + "\n"
swift += source[source.index("final class ZoomPresentation"):source.index("private struct CoverWallZoom:")]
swift += source[source.index("struct ZoomCovers:"):source.index("private struct ZoomCover:")]
swift += r"""
// Keep the live window, IDs, offsets, blend and transform. Substitute solid blue
// artwork and leave the optional print effect off so it cannot hide red gaps.
struct MusicCollection { let id: String }
private struct ZoomSleeveHalftone: ViewModifier {
    let item: MusicCollection
    let sessionID: UUID
    let tile: CGRect
    let amount: CGFloat
    func body(content: Content) -> some View {
        precondition((0...1).contains(amount) && !tile.isEmpty && tile.width == tile.height)
        return content
    }
}
private struct ZoomCover: View, Equatable {
    let item: MusicCollection
    let sessionID: UUID
    let side: CGFloat
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.item.id == rhs.item.id }
    static let blue = ImageRenderer(content: Color.blue.frame(width: 32, height: 32)).cgImage!
    var body: some View { Image(decorative: Self.blue, scale: 1).wallFill }
}
@MainActor func check(_ view: some View, scale: CGFloat, label: String) {
    autoreleasepool {
        let renderer = ImageRenderer(content: view.clipped().background(Color.red).environment(\.displayScale, scale))
        renderer.scale = scale
        let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
        // Two scanlines cross tile edges, including the three-row group boundary.
        func sample(_ x: Int, _ y: Int) {
            let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
            precondition(color.redComponent < 0.08, "\(label) gap at \(x),\(y)")
        }
        for x in 0..<bitmap.pixelsWide { sample(x, 12) }
        for y in 0..<bitmap.pixelsHigh { sample(12, y) }
    }
}
MainActor.assumeIsolated {
    let cover = Image(decorative: ZoomCover.blue, scale: 1)
    for (width, scale): (CGFloat, CGFloat) in [(402, 3), (669, 2), (669, 3), (951, 3)] {
        for density in [CoverWallDensity.three, .five, .seven] {
            let columns = CGFloat(density.columns)
            for zoom: CGFloat in [1, 0.712, 1.035] {
                let base = zoom == 1 ? width : ceil(width / columns) * columns
                let grid = VStack(spacing: 0) {
                    ForEach(0..<2) { group in
                        VStack(spacing: 0) {
                            ForEach(0..<3) { row in
                                let band = HomeCoverWallBand.layout(group * 3 + row, count: 80, density: density)
                                CoverWallRow(band: band, width: base) { _, side in
                                    cover.wallFill.modifier(WallTileClip(side: side, zoomScale: zoom == 1 ? nil : zoom))
                                }
                            }
                        }
                        .frame(height: density.groupHeight(width: base))
                    }
                }
                .scaleEffect(zoom * width / base, anchor: .topLeading)
                .offset(y: -7.19)
                // Keep the sample inside the wall even at minimum zoom.
                .frame(width: floor(width * 0.68), height: floor(4 * width / columns), alignment: .topLeading)
                check(grid, scale: scale, label: "\(width)@\(scale)x \(density) zoom \(zoom)")
            }
        }
    }
    let session = UUID()
    let items = (0..<175).map { MusicCollection(id: String($0)) }
    var frames = 0
    for (w, h, scale): (CGFloat, CGFloat, CGFloat) in [(402, 874, 3), (669, 951, 2), (951, 669, 3)] {
        for level in [CoverWallDensity.one, .three, .five] {
            let pinch = CoverWallPinch(from: level, at: CGPoint(x: w * 0.15, y: h * 0.405),
                                       size: CGSize(width: w, height: h), count: items.count,
                                       first: 0, scrollY: 32.25, maximum: .seven)!
            let rates: [CGFloat] = level == .one
                ? [1, 0.982, 0.84, 0.615, 0.459, 0.224, 0.145, 0.102, 0.08]
                : [1, 0.921, 0.712, 0.602, 0.582, 0.415, 1.049, 1.345, 1.657, 1.887, 2.551, 4.578]
            for rate in rates {
                let frame = pinch.frame(scale: rate)
                let target = pinch.landing(for: frame)
                let dest = target?.density == .one ? nil : target?.density
                let end = target?.toFrame ?? pinch.fromFrame
                for t: CGFloat in [0, 0.5, 1] {
                    func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a * (1 - t) + b * t }
                    let side = blend(frame.width, end.width)
                    let rect = CGRect(x: blend(frame.minX, end.minX), y: blend(frame.minY, end.minY),
                                      width: side, height: side)
                    let plane = ZoomCovers(items: items, sessionID: session, pinch: pinch, frame: rect,
                                           presentation: ZoomPresentation(), landing: t == 0 ? nil : dest,
                                           mix: dest == nil ? 0 : t, baseSide: max(pinch.fromFrame.width, w / 3))
                    check(plane, scale: scale, label: "\(w)@\(scale)x \(level) zoom \(rate) settle \(t)")
                    frames += 1
                }
            }
        }
    }
    print("PASS: 36 wall seam renders and \(frames) live pinch frames, 1/3/5/7 columns at 2x/3x")
}
"""
subprocess.run(["xcrun", "swift", "-"], input=swift, text=True, check=True, timeout=90)
