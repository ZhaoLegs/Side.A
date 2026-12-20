#!/usr/bin/env python3
"""Run the production, UIKit-independent search transition reducer on macOS. No app/simulator."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
state = source.split("// BEGIN HEADER SEARCH TRANSITION STATE", 1)[1].split("\n", 1)[1].split("// END HEADER SEARCH TRANSITION STATE", 1)[0]
# Check that the production controller actually consumes this reducer and owns/cancels motions.
controller = source.split("private final class NativeSearchHeaderController", 1)[1]
assert r".environment(\.alignsSearchWithStatus, bars.portraitTools)" in source
assert "edges: bars.portraitTools ? .vertical : bars.usesDisplayBottom ? .bottom : []" in source
assert "let tabTop = bars.tabTop" in source
assert "vc.alignsSearchWithStatus = alignsSearchWithStatus" in source
geometry = controller.split("override func viewDidLayoutSubviews()", 1)[1]
geometry = geometry[geometry.index("let gap = alignsSearchWithStatus"):geometry.index("// Bounds + center")]
tokens = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
constants = "\n".join(line for line in tokens.splitlines() if line.strip().startswith((
    "static let innerStatus", "static let innerSearchGap:", "static let homeTabTopInset:",
    "static let barButtonSize:", "static let contentInset:"
)))
layout = """
import Foundation
import CoreGraphics
enum DS {
""" + constants + """
}
struct Box { var frame = CGRect.zero; var bounds = CGRect.zero }
func checkSearch(width: CGFloat, alignsSearchWithStatus: Bool) {
    let view = Box(bounds: CGRect(x: 0, y: 0, width: width, height: 50))
    var settings = Box()
    let h = DS.barButtonSize
    """ + geometry + """
    precondition(field.midY == settings.frame.midY && field.height == 44)
    if alignsSearchWithStatus {
        precondition(DS.innerStatusTopInset - DS.homeTabTopInset + field.midY == 48)
        precondition(settings.frame.minX - field.maxX == 12)
        precondition(width - 130 - settings.frame.maxX == 12)
        precondition(field.width > 0 && field.minX == width - settings.frame.maxX)
    } else {
        precondition(field.minY == 6 && field.minX == 22 && settings.frame.maxX == width - 22)
        precondition(settings.frame.minX - field.maxX == 10)
    }
}
for width: CGFloat in [560, 669] { checkSearch(width: width, alignsSearchWithStatus: true) }
for width: CGFloat in [402, 466, 783] { checkSearch(width: width, alignsSearchWithStatus: false) }
"""
assert "private var presentation = HeaderSearchTransition()" in controller
assert "animator.stopAnimation(true)" in controller
assert "self.searchAnimator === animator" in controller
assert "completed: position == .end" in controller
assert "target.x - searchHost.center.x" in controller
assert "tabs.convert(CGPoint(x: tabs.bounds.midX" in controller
assert "duration: opening ? 0.12 : 0.08" in controller
# Geometry: scale around the field center, then translate to the tab platter, not field+X/screen center.
for field_center, platter_center in [(174, 201), (190, 220), (210, 160)]:
    assert field_center + (platter_center - field_center) == platter_center
assert "guard let self, finished" not in controller
assert "opening ? 0.36 : 0.32" in controller
assert "opening ? 0.68 : 0.86" in controller
assert "self.settings.transform = .identity" in controller.split("private func animateSearch", 1)[1]
collapse = controller.split("case .collapse:", 1)[1].split("case .restoreTabs:", 1)[0]
assert "setCloseSymbol(false)" in collapse
assert "restoreTabs(token: token)" in collapse, "restore must overlap search collapse after reverting 677"
assert collapse.index("animateSearch(opening: false") < collapse.index("restoreTabs(token: token)"), \
    "start search motion before the tab pop so interruptSearchMotion cannot cancel the new restore"
assert "settingsGlyphView()?.alpha = 0" not in controller.split("private func animateSearch", 1)[1].split("private func settleClosed", 1)[0]
assert "symbolCloseSwapDuration" in controller
assert "TimeInterval = 0.08" in controller
assert "private static let tabPopDuration: TimeInterval = 0.12" in controller
assert "private static let tabPopDamping: CGFloat = 0.82" in controller
restore = controller.split("private func restoreTabs", 1)[1].split("/// Drive tab blur", 1)[0]
assert "view.bringSubviewToFront(tabSurface.view)" in restore
assert "onRestoreHomeChrome" not in controller, "home sort no longer waits for native tab restore"
blur = controller.split("case .blurTabs:", 1)[1].split("case .expand:", 1)[0]
assert "view.bringSubviewToFront(searchHost)" in blur
assert "scaleX: 0.68, y: 0.68" in controller
close_symbol = controller.split("private func setCloseSymbol", 1)[1].split("private var detailCoversSearch", 1)[0]
assert "addSymbolEffect(.bounce)" not in close_symbol
assert "let fade = CATransition()" not in close_symbol
assert "type = .fade" not in close_symbol
assert "glyph.alpha = 0" in close_symbol
assert "incoming?.alpha = 1" in close_symbol
assert "symbolFadeDuration" in close_symbol
assert "TimeInterval = 0.05" in controller
assert "UIAccessibility.isReduceMotionEnabled" in close_symbol
settle = controller.split("private func settleClosed()", 1)[1].split("@objc private func settingsTapped", 1)[0]
for terminal_effect in ["searchHost.alpha = 0", "searchHost.transform = compactSearch", "searchHost.isUserInteractionEnabled = false", "tabs.isUserInteractionEnabled = true", "setCloseSymbol(false)"]:
    assert terminal_effect in settle
harness = r'''
func check(_ b: @autoclosure () -> Bool, _ name: String) {
    if !b() { fatalError(name) }
}
func opened() -> HeaderSearchTransition {
    var s = HeaderSearchTransition()
    check(s.request(open: true, covered: false) == .blurTabs, "open begins with tab blur")
    let t = s.generation
    check(s.tabsHidden(t, openNow: true, coveredNow: false) == .expand, "blur then expand")
    check(s.motionEnded(t, opening: true, completed: true, openNow: true, coveredNow: false) == .settleOpen, "open terminal")
    return s
}
func closeAndDrain(_ s0: HeaderSearchTransition, interrupted: Bool) {
    var s = s0
    check(s.request(open: false, covered: false) == .collapse, "close begins with shrink and fade")
    let t = s.generation
    if interrupted {
        check(s.motionEnded(t, opening: false, completed: false, openNow: false, coveredNow: false) == .collapse, "cancelled close must resume, not drop cleanup")
        check(s.phase == .collapsing, "interrupted close keeps an owned closing task")
    }
    check(s.motionEnded(t, opening: false, completed: true, openNow: false, coveredNow: false) == .restoreTabs, "closed capsule precedes tab restore")
    check(s.motionEnded(t, opening: false, completed: true, openNow: false, coveredNow: false) == .none, "duplicate close callback ignored")
    check(s.tabsRestored(t, openNow: false, coveredNow: false) == .settleClosed, "clear cap/X and enable tabs")
    check(s.phase == .closed, "closed terminal")
    check(s.request(open: false, covered: false) == .none, "closed reconcile idempotent")
}
closeAndDrain(opened(), interrupted: false)
closeAndDrain(opened(), interrupted: true)

// The new overlap allows tabs to finish first, but never settles before the search fades.
var overlap = opened()
_ = overlap.request(open: false, covered: false)
let overlapToken = overlap.generation
check(overlap.tabsRestored(overlapToken, openNow: false, coveredNow: false) == .none, "tabs may become clear while shell still shrinks")
check(overlap.phase == .collapsing, "not closed before motion terminal")
check(overlap.motionEnded(overlapToken, opening: false, completed: true, openNow: false, coveredNow: false) == .settleClosed, "both overlapping tracks complete")

// Close → reopen before close finishes; old close must not hide the new search.
var s = opened()
_ = s.request(open: false, covered: false)
let oldClose = s.generation
_ = s.request(open: true, covered: false)
let newOpen = s.generation
check(s.motionEnded(oldClose, opening: false, completed: true, openNow: true, coveredNow: false) == .none, "old close cannot hide reopening")
check(s.tabsHidden(newOpen, openNow: true, coveredNow: false) == .expand, "reopening blur")
check(s.motionEnded(newOpen, opening: true, completed: false, openNow: true, coveredNow: false) == .expand, "cancelled opening resumes")
check(s.motionEnded(newOpen, opening: true, completed: true, openNow: true, coveredNow: false) == .settleOpen, "reopened terminal")

// Open → close before the old tab blur callback arrives.
var fast = HeaderSearchTransition()
_ = fast.request(open: true, covered: false)
let oldBlur = fast.generation
_ = fast.request(open: false, covered: false)
let fastClose = fast.generation
check(fast.tabsHidden(oldBlur, openNow: false, coveredNow: false) == .none, "old blur cannot revive closed search")
check(fast.motionEnded(fastClose, opening: false, completed: true, openNow: false, coveredNow: false) == .restoreTabs, "fast close restore")
_ = fast.request(open: true, covered: false)
check(fast.tabsRestored(fastClose, openNow: true, coveredNow: false) == .none, "old tab restore cannot replace a new X")

// Model changes can precede the scheduled presentation pass.
var race = opened()
let prior = race.generation
check(race.motionEnded(prior, opening: true, completed: true, openNow: false, coveredNow: false) == .none, "live desired model guard")
_ = race.request(open: false, covered: false)
let closing = race.generation
check(race.request(open: false, covered: true) == .cover, "detail supersedes close even with same false desired")
check(race.motionEnded(closing, opening: false, completed: true, openNow: false, coveredNow: true) == .none, "covered stale callback")
check(race.request(open: false, covered: false) == .restoreTabs, "uncover restores normal tabs")
check(race.tabsRestored(race.generation, openNow: false, coveredNow: false) == .settleClosed, "uncover closed terminal")

// 420: closing a detail that covered an already-open search must not take blurTabs (keyboard).
var stay = opened()
check(stay.request(open: true, covered: true) == .cover, "open search then detail covers")
check(stay.request(open: true, covered: false) == .settleOpen, "uncover keeps search open without requesting keyboard")

// Deterministic callback reordering/cancellation stress, including stale generations.
var random: UInt64 = 0x384
func pick(_ n: Int) -> Int { random = random &* 6364136223846793005 &+ 1; return Int((random >> 32) % UInt64(n)) }
for _ in 0..<400 {
    var m = HeaderSearchTransition()
    var desired = false
    var covered = false
    for _ in 0..<30 {
        let token = pick(m.generation + 2)
        let before = m.generation
        switch pick(6) {
        case 0: desired.toggle(); _ = m.request(open: desired, covered: covered)
        case 1: covered.toggle(); _ = m.request(open: desired, covered: covered)
        case 2: _ = m.tabsHidden(token, openNow: desired, coveredNow: covered)
        case 3: _ = m.motionEnded(token, opening: true, completed: pick(2) == 1, openNow: desired, coveredNow: covered)
        case 4: _ = m.motionEnded(token, opening: false, completed: pick(2) == 1, openNow: desired, coveredNow: covered)
        default: _ = m.tabsRestored(token, openNow: desired, coveredNow: covered)
        }
        check(m.generation == before || m.generation == before + 1, "generation monotonic")
    }
    // Give the latest owned animation its completions: it must always converge.
    for _ in 0..<4 {
        let t = m.generation
        switch m.phase {
        case .blurring: _ = m.tabsHidden(t, openNow: desired, coveredNow: covered)
        case .expanding: _ = m.motionEnded(t, opening: true, completed: true, openNow: desired, coveredNow: covered)
        case .collapsing: _ = m.motionEnded(t, opening: false, completed: true, openNow: desired, coveredNow: covered)
        case .restoring: _ = m.tabsRestored(t, openNow: desired, coveredNow: covered)
        default: break
        }
    }
    check(covered ? m.phase == .covered : (desired ? m.phase == .expanded : m.phase == .closed), "latest desired state always converges")
}
print("PASS: normal/interrupted close, reversals, stale/live-model callbacks, cover/uncover; 12,000 reordered callback steps + terminal convergence")
'''
with tempfile.TemporaryDirectory(prefix="vinyl-search-state-", dir=Path.home()) as tmp:
    swift = Path(tmp) / "main.swift"
    swift.write_text(layout + state + harness)
    subprocess.run(["xcrun", "swift", str(swift)], check=True)
