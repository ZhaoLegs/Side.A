#!/usr/bin/env python3
"""Exercise production sheet-open ordering with deterministic display frames.

This checks transaction isolation and stale callbacks; native slide rendering
still needs a simulator/device check.
"""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
opening = source.split("    private func commitPresentedOpen(token: Int)", 1)[1]
opening = "    private func commitPresentedOpen(token: Int)" + opening.split(
    "    private func beginOpenSprings(token: Int)", 1
)[0]

support = r"""
import Foundation
import CoreGraphics

func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    if !condition() {
        print("FAIL: \(name)")
        exit(1)
    }
}
struct Transaction {
    var disablesAnimations = false
    static var current = Transaction()
}
func withTransaction(_ transaction: Transaction, _ body: () -> Void) {
    let saved = Transaction.current
    Transaction.current = transaction
    defer { Transaction.current = saved }
    body()
}
enum FrameRamp {
    static var frame = 0
    static var pending: [() -> Void] = []
    static func nextFrame(_ body: @escaping () -> Void) { pending.append(body) }
    static func advance() {
        frame += 1
        let callbacks = pending
        pending = []
        callbacks.forEach { $0() }
        DispatchQueue.drain()
    }
    static func reset() {
        frame = 0
        pending = []
        DispatchQueue.pending = []
    }
}
// Main-queue work can run before the current display frame is committed.
struct DispatchQueue {
    static let main = DispatchQueue()
    static var pending: [() -> Void] = []
    func async(_ body: @escaping () -> Void) { Self.pending.append(body) }
    static func drain() {
        while !pending.isEmpty {
            let callbacks = pending
            pending = []
            callbacks.forEach { $0() }
        }
    }
}
class UIResponder: NSObject {
    @objc func resignFirstResponder() {}
}
final class UIApplication {
    static let shared = UIApplication()
    var resignations = 0
    func sendAction(_ selector: Selector, to: Any?, from: Any?, for: Any?) {
        resignations += 1
    }
}
enum Motion {
    static func setFlight(start: CGRect, end: CGRect) {}
}
final class Model {
    var sheetEntry = true
    var searchSheetPresent = false
    var fromFavorites = false
    var openFromMini = false
    var externalOrigin: CGRect? = nil
    var rowEntry = false
    var extTileHideArmed = false
    var mergeHold = false
}
final class Harness {
    let zm = Model()
    var openToken = 1
    var closing = false
    var presented = false {
        didSet {
            if presented && !oldValue {
                presentations.append((FrameRamp.frame, Transaction.current.disablesAnimations))
            }
        }
    }
    var presentations: [(frame: Int, disabled: Bool)] = []
    var springFrames: [Int] = []
    var resetFrames: [Int] = []
    var autoplay = false, lyricsMode = false, lyricsParked = false, landed = false
    var pull = 0.0, flip = 0.0
    var motionStart = Date.distantPast
    var wipe = 1.0 {
        didSet {
            if Transaction.current.disablesAnimations { resetFrames.append(FrameRamp.frame) }
        }
    }
    let flightStart = CGRect.zero, flightEnd = CGRect.zero
    func open() { commitPresentedOpen(token: openToken) }
    private func beginOpenSprings(token: Int) { springFrames.append(FrameRamp.frame) }
"""

checks = r"""
}

for entry in ["favorites", "mini", "search", "home-sheet"] {
    for disabled in [false, true] {
        let h = Harness()
        h.zm.fromFavorites = entry == "favorites"
        h.zm.openFromMini = entry == "mini"
        h.zm.searchSheetPresent = entry == "search"
        for _ in 0..<20 {
            FrameRamp.reset()
            h.presented = false
            h.openToken += 1
            h.presentations = []
            h.resetFrames = []
            h.springFrames = []
            let resignations = UIApplication.shared.resignations
            var incoming = Transaction()
            incoming.disablesAnimations = disabled
            withTransaction(incoming) { h.open() }
            DispatchQueue.drain()
            check(!h.presented, "\(entry): preparation must commit before native presentation")
            check(h.wipe == 0 && h.resetFrames == [0], "\(entry): reset before presenting")
            check(h.springFrames.isEmpty, "\(entry): no spring work in preparation frame")
            check(UIApplication.shared.resignations - resignations == (entry == "search" ? 1 : 0),
                  "\(entry): only search dismisses the keyboard")
            FrameRamp.advance()
            check(h.presentations.count == 1, "\(entry): present once")
            check(!h.presentations[0].disabled, "\(entry): native animation explicitly enabled")
            check(h.presentations[0].frame > h.resetFrames[0], "\(entry): isolated presentation frame")
            check(h.springFrames.isEmpty, "\(entry): no follow-up work in presentation frame")
            FrameRamp.advance()
            check(h.springFrames == [2], "\(entry): follow-up work after presentation commits")
            check(h.resetFrames == [0], "\(entry): no reset may swallow presentation")
            check(!h.zm.extTileHideArmed, "\(entry): source surface stays visible")
            FrameRamp.advance()
            check(h.presentations.count == 1 && h.springFrames.count == 1, "\(entry): no duplicate work")
        }
    }
}

for cancellation in ["new-open", "closing", "changed-entry", "already-presented"] {
    FrameRamp.reset()
    let h = Harness()
    h.zm.fromFavorites = true
    h.open()
    switch cancellation {
    case "new-open": h.openToken += 1
    case "closing": h.closing = true
    case "changed-entry": h.zm.sheetEntry = false
    default: h.presented = true
    }
    let count = h.presentations.count
    FrameRamp.advance()
    FrameRamp.advance()
    check(h.presentations.count == count && h.springFrames.isEmpty,
          "\(cancellation): obsolete presentation callbacks must do nothing")
}

FrameRamp.reset()
let replaced = Harness()
replaced.open()
FrameRamp.advance()
replaced.openToken += 1
FrameRamp.advance()
check(replaced.springFrames.isEmpty, "obsolete follow-up must not affect a later open")

FrameRamp.reset()
let zoom = Harness()
zoom.zm.sheetEntry = false
zoom.zm.externalOrigin = CGRect(x: 10, y: 20, width: 80, height: 80)
zoom.open()
check(zoom.presented && zoom.zm.extTileHideArmed, "zoom entry still hides its source in the presentation frame")
check(FrameRamp.pending.isEmpty && DispatchQueue.pending.isEmpty, "zoom does not enter native-sheet scheduling")
print("PASS: 160 sheet opens, transaction isolation, cancellation, stale callbacks and zoom routing")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-sheet-open-") as tmp:
    swift = Path(tmp) / "main.swift"
    swift.write_text(support + opening + checks)
    subprocess.run(["xcrun", "swift", str(swift)], check=True)
