#!/usr/bin/env python3
"""Keep the waveform's page-relative position fixed through pull and cancel."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
tokens = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

def extract(marker):
    return blocks.block(detail, marker).replace("private ", "")

entrance = extract("private var barEntranceOffset:")
hidden = extract("private var lyricsHidesBar:")
offset = extract("private var waveformVerticalOffset:") if "private var waveformVerticalOffset:" in detail else (
    "var waveformVerticalOffset: CGFloat { barEntranceOffset + (lyricsHidesBar ? barTravel : 0) }"
)
if "private func beginDismissDrag(" in detail:
    begin = extract("private func beginDismissDrag(")
else:
    # Run the existing blank-pull callback before the shared helper is introduced.
    callback = blocks.block(detail, "onBlankPull:").split("{ dy in", 1)[1].rsplit("}", 1)[0]
    begin = "func beginDismissDrag(_ dy: CGFloat) {" + callback + "\n}"
cancel = extract("private func cancelDismissDrag(") if "private func cancelDismissDrag(" in detail else (
    "func cancelDismissDrag() { pullDownY = 0; onDismissCancel {} }"
)

swift = r"""
import Foundation
struct Transaction { var disablesAnimations = false }
func withTransaction(_ transaction: Transaction, _ body: () -> Void) {
    precondition(transaction.disablesAnimations); body()
}
""" + blocks.block(tokens, "func withoutAnimation(") + r"""
func withAnimation(_ animation: Int, _ body: () -> Void) { body() }
enum Motion { static let poolOpen = 0 }
final class Press {
    var cancellations = 0
    func cancel() { cancellations += 1 }
}
final class Detail {
    let collapsePress = Press()
    var sheet = true
    var closing = false
    var barIn: CGFloat = 1
    var barTravel: CGFloat = 86
    var lyricsManual = false
    var lyricsMode = true
    var pullDownY: CGFloat = 0
    var dismissBarOffset: CGFloat?
    var onDismissDrag: (CGFloat) -> Void = { _ in }
    var onDismissCancel: (@escaping () -> Void) -> Void = { $0() }
""" + entrance + "\n" + hidden + "\n" + offset + "\n" + begin + "\n" + cancel + r"""
}
var failures = [String]()
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
for initiallyHidden in [false, true] {
    let page = Detail()
    page.lyricsManual = initiallyHidden
    let initialOffset = page.waveformVerticalOffset
    page.beginDismissDrag(24)
    // An overlapping lyric visibility update must not start another slide.
    page.lyricsManual = !initiallyHidden
    for distance in [58.0, 105.0, 180.0] {
        page.beginDismissDrag(distance)
        let headerDelta = page.pullDownY
        let controlDelta = page.pullDownY + page.waveformVerticalOffset - initialOffset
        check(controlDelta == headerDelta,
              "Visible and hidden controls must keep their initial position within the moving page")
    }
    check(page.collapsePress.cancellations == 1, "Only the initial pull cancels a pending collapse tap")
    var finishCancel: (() -> Void)?
    page.onDismissCancel = { finishCancel = $0 }
    page.cancelDismissDrag()
    check(page.waveformVerticalOffset == initialOffset,
          "The control lock must remain until the whole-page cancel spring finishes")
    check(finishCancel != nil, "Cancellation must release the control after the host page settles")
    finishCancel?()
    check(page.dismissBarOffset == nil, "A completed cancellation must restore normal control motion")
}
let zoom = Detail()
zoom.sheet = false
zoom.lyricsMode = false
zoom.barIn = 0.35
let entranceOffset = zoom.waveformVerticalOffset
zoom.onDismissDrag = { _ in zoom.sheet = true }
zoom.beginDismissDrag(30)
zoom.barIn = 1
check(zoom.waveformVerticalOffset == entranceOffset,
      "Installing slide chrome must not finish the player's own entrance ahead of the page")
zoom.closing = true
check(zoom.waveformVerticalOffset == entranceOffset,
      "An accepted close must keep the player lock through dismissal")
let normal = Detail()
normal.sheet = false
normal.barIn = 0.35
check(abs(normal.waveformVerticalOffset - 55.9) < 0.001,
      "Normal zoom opening must retain its existing player entrance")
normal.sheet = true
normal.lyricsManual = true
check(normal.waveformVerticalOffset == 86,
      "Normal manual lyric scrolling must retain its player visibility behavior")
if !failures.isEmpty {
    failures.forEach { print("FAIL: \($0)") }
    exit(1)
}
print("PASS: visible/hidden player locks, shared pull displacement, cancel completion and normal lyric/entrance motion")
"""
with tempfile.TemporaryDirectory(prefix="side-a-pull-player-") as temp:
    path = Path(temp) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True)
