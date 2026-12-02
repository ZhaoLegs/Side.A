#!/usr/bin/env python3
"""Exercise production sheet sizing against changing presentation proposals.

This checks viewport/inset arithmetic. Real SwiftUI safe-area behavior is
covered separately by test-detail-sheet-safe-area.py.
The bottom control and header must retain their relative positions as the
presenter's safe area changes during a pull or dismissal.
"""
import importlib.util
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
library = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()
detail = (root / "Vinyl/Vinyl/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
container = blocks.block(library, "struct DetailSheetContainer")
modifiers = container.split("content()", 1)[1].split("\n        }", 1)[0]
modifiers = modifiers.replace("viewport?", "zm.sheetViewport?").replace("(y: offset)", "(y: zm.sheetDrag)")
assert "DetailSheetContainer(viewport: zm.sheetViewport, offset: zm.sheetDrag)" in library
viewport = blocks.block(library, "struct DetailSheetViewport") if "struct DetailSheetViewport" in library else r"""
struct DetailSheetViewport {
    let size: CGSize
    let topInset: CGFloat
    let bottomInset: CGFloat
}
"""
entrance = blocks.block(detail, "private var barEntranceOffset:") if "private var barEntranceOffset:" in detail else (
    "private var barEntranceOffset: CGFloat { closing ? 0 : (1 - barIn) * barTravel }"
)
page = blocks.block(library, "private func detailPage(native:")
top_inset = re.search(r"^\s*topInset:\s*(.*?),\s*(?://.*)?$", page, re.MULTILINE).group(1)
bottom_inset = re.search(r"^\s*bottomInset:\s*(.*?),\s*(?://.*)?$", page, re.MULTILINE).group(1)
if "private func captureSheetViewport" in library:
    opening = blocks.block(library, "private func open()")
    assert opening.index("captureSheetViewport()") < opening.index("commitPresentedOpen"), \
        "Capture viewport before the native cover is presented"
    assert "@Published var sheetViewport: DetailSheetViewport?" in blocks.block(library, "final class LibraryZoomModel"), \
        "The home opener and overlay presenter must share one viewport"
swift = r"""
import Foundation
import CoreGraphics
enum Alignment { case top }
struct MockView {
    var width: CGFloat
    var height: CGFloat
    var y: CGFloat = 0
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
    func frame(maxWidth: CGFloat, maxHeight: CGFloat) -> Self { self }
    func frame(width: CGFloat?, height: CGFloat?, alignment: Alignment) -> Self {
        var result = self
        result.width = width ?? result.width
        result.height = height ?? result.height
        return result
    }
    func offset(y: CGFloat) -> Self { var result = self; result.y += y; return result }
    func ignoresSafeArea() -> Self { self }
}
""" + viewport + r"""
final class Model {
    var sheetDrag: CGFloat = 0
    var slideChrome = false
    var sheetViewport: DetailSheetViewport? = .init(size: CGSize(width: 402, height: 874), topInset: 62, bottomInset: 34)
}
final class Host {
    let zm = Model()
    var proposal = CGSize(width: 402, height: 874)
    var pageTopInset: CGFloat = 62
    var pageBottomInset: CGFloat = 34
    func detailPage(native: Bool) -> MockView {
        MockView(width: proposal.width, height: proposal.height,
                 topInset: TOP_INSET, bottomInset: BOTTOM_INSET)
    }
    func render() -> MockView {
        detailPage(native: true)
""" + modifiers + r"""
    }
}
final class Bar {
    var sheet = false
    var closing = false
    var barIn: CGFloat = 0
    var barTravel: CGFloat = 86
""" + entrance + r"""
    var offset: CGFloat { barEntranceOffset }
}
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { print("FAIL: \(message)"); exit(1) }
}
let host = Host()
let initial = host.render()
let firstHeaderY = initial.y + initial.topInset
let firstControlY = initial.y + initial.height - initial.bottomInset - 52
for (proposedHeight, drag) in [(908.0, 24.0), (840.0, 58.0), (874.0, 105.0), (908.0, 0.0)] {
    host.proposal.height = proposedHeight
    host.pageTopInset = drag == 0 ? 62 : 0
    host.pageBottomInset = drag == 0 ? 34 : 0
    host.zm.sheetDrag = drag
    let frame = host.render()
    let headerDelta = frame.y + frame.topInset - firstHeaderY
    let controlDelta = frame.y + frame.height - frame.bottomInset - 52 - firstControlY
    check(headerDelta == drag, "Header must follow the one page offset")
    check(controlDelta == headerDelta,
          "Changing presentation safe area must not move the time control ahead of the header")
}
host.proposal.height = 874
host.pageTopInset = 0
host.pageBottomInset = 0
host.zm.sheetDrag = 40
host.zm.slideChrome = true
let chrome = host.detailPage(native: false)
check(chrome.bottomInset == 34, "Overlay slide chrome must keep the captured bottom inset")
check(chrome.y + chrome.height - chrome.bottomInset - 52 - firstControlY == 0,
      "Installing slide chrome must not drop the time bar by the safe-area height")
let bar = Bar()
bar.sheet = true
for progress in [0.0, 0.35, 1.0] {
    bar.barIn = progress
    check(bar.offset == 0, "Native sheet controls must not retain a separate entrance offset")
}
bar.sheet = false
bar.barIn = 0.35
check(abs(bar.offset - 55.9) < 0.001, "Zoom entry keeps its existing control entrance")
bar.closing = true
check(bar.offset == 0, "Shrink closing does not slide the control independently")
print("PASS: stable sheet viewport, matching header/control displacement, cancel return and preserved zoom entrance")
"""
swift = swift.replace("TOP_INSET", top_inset).replace("BOTTOM_INSET", bottom_inset)
with tempfile.TemporaryDirectory(prefix="vinyl-sheet-motion-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swift", str(path / "main.swift")], check=True)
