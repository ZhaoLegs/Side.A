#!/usr/bin/env python3
"""Render rectangular covers through the wall's bitmap and MusicKit sizing paths."""
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
wall = source.split("struct CratePlaybackSelection:", 1)[0]
fill = wall[wall.index("private extension Image {"):wall.index("private struct WallArtwork: View")]
images = [line for line in wall.splitlines() if "Image(uiImage:" in line]
assert len(images) >= 4 and all(".wallFill" in line for line in images), \
    "Keep mounted, fallback, thumbnail and pinch images consistent"
assert "WallLocalCover(artwork: artwork, side: side)" in wall
assert "source == .local ? max(size.width, size.height)" in wall

# MusicKit is asynchronous. Substitute a fixture respecting its requested
# dimensions, then use the actual SwiftUI view, framing and clip on macOS.
swift = r"""
import AppKit
import SwiftUI

struct Artwork {
    let image: CGImage
    var maximumWidth: Int { image.width }
    var maximumHeight: Int { image.height }
}

struct ArtworkImage: View {
    let art: Artwork
    let w, h: CGFloat
    init(_ art: Artwork, width: CGFloat, height: CGFloat) {
        self.art = art
        self.w = width
        self.h = height
    }
    var body: some View {
        Image(decorative: art.image, scale: 1).resizable().scaledToFit().frame(width: w, height: h)
    }
}
""" + fill + r"""
MainActor.assumeIsolated {
    for (w, h) in [(200, 100), (100, 200), (100, 100), (101, 100), (100, 101)] {
        let canvas = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        // Red excess, white printed border, blue sleeve and a centered green square.
        let crop = CGRect(x: (w - 100) / 2, y: (h - 100) / 2, width: 100, height: 100)
        canvas.setFillColor(NSColor.red.cgColor)
        canvas.fill(CGRect(x: 0, y: 0, width: w, height: h))
        canvas.setFillColor(NSColor.white.cgColor)
        canvas.fill(crop)
        canvas.setFillColor(NSColor.blue.cgColor)
        canvas.fill(crop.insetBy(dx: 6, dy: 6))
        canvas.setFillColor(NSColor.green.cgColor)
        canvas.fill(crop.insetBy(dx: 40, dy: 40))
        let image = canvas.makeImage()!
        for (width, height) in [(100, 100), (60, 100), (100, 60)] {
            let side = CGFloat(max(width, height))
            let local = WallLocalCover(artwork: Artwork(image: image), side: side)
            let bitmap = Image(decorative: image, scale: 1).wallFill
            for view in [AnyView(local), AnyView(bitmap)] {
                let result = ImageRenderer(content: view.frame(width: CGFloat(width), height: CGFloat(height)).clipped())
                let frame = NSBitmapImageRep(cgImage: result.cgImage!)
                precondition(frame.pixelsWide == width && frame.pixelsHigh == height)
                for y in [2, height / 2, height - 3] {
                    for x in [2, width / 2, width - 3] {
                        let color = frame.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                        let distance = max(abs(x - width / 2), abs(y - height / 2))
                        precondition(color.alphaComponent > 0.99)
                        if distance >= 46 { precondition(color.greenComponent > 0.9 && color.blueComponent > 0.9) }
                        else if distance == 0 { precondition(color.greenComponent > 0.9 && color.blueComponent < 0.1) }
                        else { precondition(color.blueComponent > 0.9 && color.redComponent < 0.1) }
                    }
                }
            }
        }
    }
}
print("PASS: 30 centered wall renders, including portrait, landscape, square and printed borders")
"""
subprocess.run(["xcrun", "swift", "-"], input=swift, text=True, check=True, timeout=60)
