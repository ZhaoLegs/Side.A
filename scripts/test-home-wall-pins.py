#!/usr/bin/env python3
"""Check artwork lifetime through density remounts and overlapping pinch callbacks."""
from pathlib import Path
import subprocess

app = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
source = (app / "Views/HomeCrateStackView.swift").read_text()
zoom = source.split("private struct CoverWallZoom: ViewModifier {", 1)[1].split("\n}", 1)[0]
state = zoom[zoom.index("@State private var presentation"):zoom.index("private var enabled:")]
swift = """
import AppKit
import SwiftUI

// WallImages caches both artwork and ink. Bridge the UIKit colour on macOS.
typealias UIColor = NSColor
extension Color {
    init(uiColor: UIColor) { self.init(nsColor: uiColor) }
}
"""
swift += source[source.index("enum CoverWallDensity:"):source.index("struct HomeCoverWall: View")]
swift += source[source.index("@MainActor private enum WallImages"):source.index("private struct WallTileClip:")]
swift += source[source.index("final class ZoomPresentation"):source.index("private struct CoverWallZoom:")]
swift += r"""
final class UIImage {}
struct MusicCollection { let id: String; var cdContentID: String { id } }
@MainActor enum FrameRamp {
    static var jobs = [() -> Void]()
    static func nextFrame(_ body: @escaping () -> Void) { jobs.append(body) }
    static func afterFrames(_ frames: Int, _ body: @escaping () -> Void) {
        if frames == 0 { body(); return }
        nextFrame { afterFrames(frames - 1, body) }
    }
    static func advance(_ count: Int) {
        for _ in 0..<count {
            let callbacks = jobs
            jobs.removeAll()
            callbacks.forEach { $0() }
        }
    }
}
@MainActor final class HomeCrateCoverSession {
    static let shared = HomeCrateCoverSession()
    var lookups = 0
    func source(for item: MusicCollection, sessionID: UUID) -> String {
        lookups += 1
        return item.id
    }
}
@MainActor enum WallArtwork {
    static func cachedPreview(for item: MusicCollection, source: String, sessionID: UUID) -> UIImage? {
        WallImages.image(item.cdContentID, in: sessionID) ?? UIImage()
    }
}
func withoutAnimation(_ body: () -> Void) { body() }
@MainActor final class Gesture {
    let sessionID: UUID
    let density: CoverWallDensity
    let items = (0..<175).map { MusicCollection(id: String($0)) }
    let size = CGSize(width: 402, height: 874)
    let maximum = CoverWallDensity.five
    let returnTile: CGRect? = nil
    let enabled = true
    func position() -> (first: Int, scrollY: CGFloat) { (0, 0) }
    func onPinch(_ pinch: CoverWallPinch) {}
    init(_ density: CoverWallDensity, session: UUID) {
        self.density = density
        sessionID = session
    }
    func begin() { begin(at: CGPoint(x: 201, y: 430)) }
    func commit(_ scale: CGFloat) {
        let pinch = start!.landing(for: start!.frame(scale: scale))!
        pinPlane(for: pinch, at: pinch.toFrame, targetLanding: pinch.density == .one ? nil : pinch.density)
        apply(pinch)
    }
    func cancel() { apply(nil) }
    func unmount() { reset() }
    """ + state.replace("@State ", "") + zoom[zoom.index("private func begin(at point:"):zoom.index("private func track(")] + zoom[zoom.index("private func apply("):] + r"""
}
MainActor.assumeIsolated {
    let id = UUID()
    WallImages.noteInk(.blue, id: "15", in: id)
    precondition(WallImages.ink("15", in: id) != nil && WallImages.ink("15", in: UUID()) == nil,
                 "The cached ink must remain scoped to its own cover session")
    weak var image: UIImage?
    for (source, rate, target) in [(CoverWallDensity.three, 0.62, CoverWallDensity.five),
                                    (.five, 1.65, .three), (.one, 0.55, .three), (.three, 1.4, .one)] {
        let gesture = Gesture(source, session: id)
        gesture.begin()
        gesture.commit(rate)
        image = WallImages.image("15", in: id)
        precondition(image != nil)
        gesture.unmount() // The new density replaces the old ScrollView.
        precondition(image != nil && WallImages.pausesRefinement, "Source unmount released handoff artwork")
        FrameRamp.advance(2)
        precondition(image != nil, "Two-frame destination handoff lost its bitmap")
        let next = Gesture(target, session: id)
        next.begin()
        FrameRamp.advance(2)
        precondition(WallImages.pausesRefinement && image != nil, "Stale callback released the new pinch's pins")
        next.unmount()
        precondition(!WallImages.pausesRefinement && image == nil, "Aborted pinch leaked artwork")
    }
    let gesture = Gesture(.three, session: id)
    gesture.begin()
    gesture.cancel()
    gesture.begin() // Restart before the cancellation removes the old plane.
    FrameRamp.advance(4)
    precondition(WallImages.pausesRefinement && WallImages.image("15", in: id) != nil)
    gesture.cancel()
    FrameRamp.advance(4)
    precondition(!WallImages.pausesRefinement && WallImages.image("15", in: id) == nil)
    HomeCrateCoverSession.shared.lookups = 0
    gesture.begin()
    gesture.commit(0.62)
    precondition(HomeCrateCoverSession.shared.lookups <= gesture.items.count, "Repeated source lookups")
    gesture.unmount()
    FrameRamp.advance(4)
    precondition(!WallImages.pausesRefinement && WallImages.image("15", in: id) == nil)
    print("PASS: 1/3/5 wall remounts, overlapping pinches, cancellation and artwork release")
}
"""
subprocess.run(["xcrun", "swift", "-"], input=swift, text=True, check=True, timeout=60)
