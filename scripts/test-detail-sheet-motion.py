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
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
container = blocks.block(library, "struct DetailSheetContainer")
page_size = blocks.block(container, "private func pageSize(")
modifiers = container.split("content()", 1)[1].split("\n        }", 1)[0]
modifiers = modifiers.replace("(y: offset)", "(y: zm.sheetDrag)")
assert "DetailSheetContainer(viewport: zm.sheetViewport, offset: zm.sheetDrag)" in library
overlay = library.split("if overlayMode {\n            detailLayer", 1)[1].split(".fullScreenCover(", 1)[0]
# During a Duo rotation the old stacked layout can be taller than the new
# window. It must not feed its height back into the measured safe-area insets.
assert ".frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)" in overlay
viewport = blocks.block(library, "struct DetailSheetViewport")
entrance = blocks.block(detail, "private var barEntranceOffset:") if "private var barEntranceOffset:" in detail else (
    "private var barEntranceOffset: CGFloat { closing ? 0 : (1 - barIn) * barTravel }"
)
page = blocks.block(library, "private func detailPage(native:")
top_inset = re.search(r"^\s*topInset:\s*(.*?),\s*(?://.*)?$", page, re.MULTILINE).group(1)
bottom_inset = re.search(r"^\s*bottomInset:\s*(.*?),\s*(?://.*)?$", page, re.MULTILINE).group(1)
capture = blocks.block(library, "func captureSheetViewport()")
window_init = blocks.block(library, "extension DetailSheetViewport").replace("@MainActor ", "")
sheet_sides = blocks.block(detail, "private var sheetSides:").replace("private ", "")
page_width = blocks.block(detail, "private var pageWidth:").replace("private ", "")
backdrop_side = blocks.block(detail, "private var innerBackdropSide:").replace("private ", "")
assert ".frame(width: innerBackdropSide, height: innerBackdropSide)" in detail
assert "SheetTopClip(radius: sheet && innerBackdropSide == nil ? 12 : 0)" in detail
split_detail = blocks.block(detail, "private var splitDetail:").replace("private ", "")
cover_width = blocks.block(detail, "private var coverColumnWidth:").replace("private ", "")
artwork_width = blocks.block(detail, "private var artworkPageWidth:").replace("private ", "")
case_scale = blocks.block(detail, "private var detailCaseScale:").replace("private ", "")
bar_scale = blocks.block(library, "var detailCaseScale:")
case_width = blocks.block(library, "func casePageWidth(")
panel_modifiers = detail.split(blocks.block(detail, "panelLayout {"), 1)[1].split("waveform", 1)[0]
panel_leading = re.search(r"\.padding\(\.leading, (.*)\)", panel_modifiers).group(1)
tokens = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
sleeve = next(line for line in tokens.splitlines() if "static let sleeve:" in line)
content_inset = next(line for line in tokens.splitlines() if "static let contentInset:" in line)
scale_tokens = "\n".join(line for line in tokens.splitlines() if "static let duo" in line and "DetailCaseScale:" in line)
header_layout = detail[detail.index("        let columnTop ="):detail.index("        ZStack(alignment: .top) {", detail.index("        let columnTop ="))]
artwork_top = blocks.block(detail, "private var artworkTopInset:").replace("private ", "")
outer_detail = blocks.block(detail, "private var duoOuterDetail:").replace("private ", "")
jewel = blocks.block(library, "enum JewelCase {")
case_size = "\n".join(line for line in jewel.splitlines() if line.strip().startswith(
    ("static let caseWidth:", "static let detailScale:", "static var detailK:")))
case_rect = blocks.block(jewel, "static var detailCaseRect:")
portrait_tokens = "\n".join(line for line in tokens.splitlines() if "static let duoPortrait" in line)
assert "topInset: artworkTopInset" in detail and "content.padding(.top, topInset)" in detail
assert "crateCase && !splitDetail && !bars.portraitTools ? -JewelCase.detailLift : 0" in detail
header = detail.split('DetailPullGeometryProbe(label: "header")', 1)[1].split(".padding(.bottom,", 1)[0]
header_offset = re.search(r"\.offset\(y: (.*)\)", header).group(1)
assert ".padding(.top, columnTop)" in detail
assert "openingViewport: zm.sheetViewport" in page
assert ".transaction(value: coverColumnWidth) { $0.animation = nil }" in detail
assert library.count(".background(DetailWindowReader(model: zm))") == 2
assert "model.captureSheetViewport()" in blocks.block(library, "private struct DetailWindowReader")
assert detail.count(".padding(sheetSides)") == 2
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
struct UIWindow {
    var bounds: CGRect
    var safeAreaInsets: (top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat)
}
struct Transaction { var disablesAnimations = false }
func withTransaction(_ t: Transaction, _ perform: () -> Void) {
    precondition(t.disablesAnimations); perform()
}
""" + blocks.block(tokens, "func withoutAnimation(") + r"""
enum LayoutDirection { case leftToRight, rightToLeft }
struct EdgeInsets {
    var top, leading, bottom, trailing: CGFloat
    init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) {
        self.top = top; self.leading = leading; self.bottom = bottom; self.trailing = trailing
    }
}
""" + viewport + "\n" + window_init + r"""
enum JewelCase {
""" + case_size + "\n" + case_rect + r"""
}
enum DS {
""" + sleeve + "\n" + content_inset + "\n" + scale_tokens + "\n" + portrait_tokens + r"""
}
struct Row {
    struct Bars {
        var insets = EdgeInsets()
        var width: CGFloat?
        var sideTools = false
        var portraitTools = false
        var tabTop: CGFloat = 0
""" + case_width + "\n" + bar_scale + r"""
    }
    var openingViewport: DetailSheetViewport?
    var bars: Bars
    var measuredPageWidth: CGFloat?
    var crateCase = true
    var sheet = true
""" + backdrop_side + r"""
    var panelLeading: CGFloat { """ + panel_leading + """ }
""" + page_width + "\n" + split_detail + "\n" + cover_width + "\n" + artwork_width + "\n" + case_scale + r"""
""" + outer_detail + "\n" + artwork_top + r"""
}
final class Model {
    var sheetDrag: CGFloat = 0
    var slideChrome = false
    var detailWindow: UIWindow?
    var refreshes = 0
    var layoutDirection = LayoutDirection.leftToRight
    var sheetViewport: DetailSheetViewport? = .init(size: CGSize(width: 402, height: 874), topInset: 62, bottomInset: 34) {
        didSet { refreshes += 1 }
    }
""" + capture + "\n" + sheet_sides + r"""
}
final class Host {
    let zm = Model()
    var proposal = CGSize(width: 402, height: 874)
    var viewport: DetailSheetViewport? { zm.sheetViewport }
""" + page_size + r"""
    var pageTopInset: CGFloat = 62
    var pageBottomInset: CGFloat = 34
    func detailPage(native: Bool) -> MockView {
        MockView(width: proposal.width, height: proposal.height,
                 topInset: TOP_INSET, bottomInset: BOTTOM_INSET)
    }
    func render() -> MockView {
        let size = pageSize(in: proposal)
        return detailPage(native: true)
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
typealias HeaderBars = Row.Bars
func headerPosition(_ bars: HeaderBars, topInset: CGFloat, crateCase: Bool = true) -> CGFloat {
""" + header_layout + """
    return columnTop + (""" + header_offset + r""")
}
let portrait = HeaderBars(width: 444, portraitTools: true, tabTop: 28)
let landscape = HeaderBars(width: 444, sideTools: true, tabTop: 20)
let outer = HeaderBars(sideTools: true, tabTop: 20)
extension Row {
    func gap(topInset: CGFloat) -> CGFloat {
""" + header_layout.split("let alignHeader")[0] + r"""
        return columnTop - bars.tabTop + artworkTopInset + (DS.sleeve - DS.duoPortraitClosedCaseSize.height) / 2
    }
}
let phone = Row(bars: HeaderBars())
let folded = Row(bars: outer)
check(phone.artworkTopInset == 20 && Row(bars: portrait, crateCase: false).artworkTopInset == 20, "Preserve the ordinary inset")
// On the outer display the case shrinks around its centre. Measure the
// visible top edge relative to the unscaled phone case in the same slot.
let foldedEdgeShift = (1 - folded.detailCaseScale) * JewelCase.detailCaseRect.height / 2
check(abs(folded.artworkTopInset + foldedEdgeShift - 20) < 0.001,
      "The outer display must preserve the phone's visible 20pt inset after scaling")
for top: CGFloat in [0, 8, 28, 62, 82] {
    check(Row(bars: portrait).gap(topInset: top) == 56, "Portrait case sits 56pt below the visible heading")
    check(headerPosition(portrait, topInset: top) == portrait.tabTop, "Inner portrait header aligns with the status row")
    check(headerPosition(landscape, topInset: top) == landscape.tabTop, "Inner landscape header aligns with the side rail")
    check(headerPosition(outer, topInset: top) == max(top, outer.tabTop), "Outer display retains its safe area")
    check(headerPosition(HeaderBars(tabTop: 6), topInset: top) == top, "Standard phone keeps the window inset")
    check(headerPosition(HeaderBars(width: 444, tabTop: 6), topInset: top) == top, "Narrow split window stays safe")
}
let host = Host()
// Check the first rendered width before the geometry callback catches up.
let widths: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
    (402, 0, 0, 0, 402), (669, 0, 0, 0, 669), (951, 0, 84, 84, 783),
    (951, 84, 0, 84, 783), (951, 60, 0, 60, 831), (466, 0, 84, 0, 382)
]
for (width, left, right, extra, measured) in widths {
    let view = DetailSheetViewport(size: CGSize(width: width, height: width == 669 ? 951 : 669), topInset: 0, bottomInset: 34,
                                   leftInset: left, rightInset: right)
    let mirrored = EdgeInsets(leading: right > left ? extra : 0, trailing: left > right ? extra : 0)
    var row = Row(openingViewport: view, bars: .init(insets: mirrored))
    let first = row.pageWidth
    row.measuredPageWidth = measured
    check(first == measured && first == row.pageWidth, "Controls must not spread on entry")
    row.bars.width = width >= 669 ? 444 : nil
    row.bars.sideTools = left > 0 || right > 0
    let expectedBackdrop: CGFloat? = width >= 669 ? 951 : nil
    check(row.innerBackdropSide == expectedBackdrop, "A single backdrop must cover both inner screen orientations")
    row.sheet = false
    check(row.innerBackdropSide == nil, "Zoom entry should keep its existing background sizing")
    row.sheet = true
    let split = width == 951
    check(row.splitDetail == split, "Only the inner landscape display uses two columns")
    if split {
        let caseStart = left + mirrored.leading + row.panelLeading
        check(caseStart + row.coverColumnWidth / 2 == width / 4, "The case must center in the physical left half with either side rail")
        check(caseStart + row.coverColumnWidth == width / 2, "The song list begins at the fold")
        check(row.artworkPageWidth == measured / 2, "Scaling must leave the projector's input width unchanged")
        // The open lid is fitted to the artwork width minus two content insets before scaleEffect.
        let fitted = row.artworkPageWidth - 2 * DS.contentInset
        let scaled = fitted * row.detailCaseScale
        let margin = (row.coverColumnWidth - scaled) / 2
        check(row.detailCaseScale > row.bars.detailCaseScale, "Landscape CD must grow beyond the portrait size")
        check(margin >= DS.contentInset - 0.001, "The open CD must clear both column edges")
        if extra == 84 {
            check(row.detailCaseScale == 1.2 && abs(scaled - 417) < 0.001, "Use the larger case with either full-width rail")
        } else {
            check(row.detailCaseScale < 1.2 && abs(margin - DS.contentInset) < 0.001, "Limit the open CD at the column inset")
        }
    } else {
        check(row.panelLeading == 0 && row.coverColumnWidth == measured, "Keep the full page when stacked")
        check(row.artworkPageWidth == row.bars.casePageWidth(measured), "Keep the standard stacked case size")
        let expectedScale: CGFloat = width == 669 ? 0.9 : width == 466 ? 0.81 : 1
        check(abs(row.detailCaseScale - expectedScale) < 0.001, "Portrait, outer display and phone keep their existing scale")
    }
    row.crateCase = false
    check(row.detailCaseScale == 1, "The landscape enlargement is specific to CD cases")
    check(row.artworkPageWidth == (split ? measured / 2 : measured), "Sleeves use the available artwork width")
    if width == 669 {
        row.bars.sideTools = true
        check(!row.splitDetail, "A stale horizontal rail must not split the upright window")
    }
    row.measuredPageWidth = 510
    check(row.pageWidth == 510, "Live geometry takes over after an actual resize")
    check(!row.splitDetail && row.coverColumnWidth == 510, "A narrow window must fit the case and song list vertically")
}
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
// The new cover host can lay out one frame before the async window capture.
let rotating = Host()
let upright = CGSize(width: 669, height: 951)
let wide = CGSize(width: 951, height: 669)
for (previous, next) in [(upright, wide), (wide, upright)] {
    rotating.zm.sheetViewport = .init(size: previous, topInset: 28, bottomInset: 34)
    rotating.proposal = next
    for drag: CGFloat in [0, 40] {
        rotating.zm.sheetDrag = drag
        let firstFrame = rotating.render()
        check(firstFrame.width == next.width && firstFrame.height == next.height,
              "The entire first rotated frame must be covered before window capture")
        check(firstFrame.y == drag, "Rotation must not add a second drag offset")
    }
    rotating.proposal = .zero
    check(rotating.render().width == previous.width && rotating.render().height == previous.height,
          "Ignore empty transition proposals")
}
// Window bounds, unlike a sheet's transient proposal, do change on a fold.
for (index, size) in [CGSize(width: 780, height: 550), CGSize(width: 550, height: 780),
                      CGSize(width: 396, height: 582)].enumerated() {
    let side: CGFloat = index == 1 ? 0 : 61
    host.proposal = size
    host.zm.detailWindow = UIWindow(bounds: CGRect(origin: .zero, size: size), safeAreaInsets: (8, 0, 21, side))
    host.zm.captureSheetViewport()
    host.zm.captureSheetViewport()
    let frame = host.render()
    check(frame.width == size.width && frame.height == size.height, "Use the new window bounds")
    check(frame.topInset == 8 && frame.bottomInset == 21 && frame.y == 40, "Resize must keep the active drag")
    check(host.zm.refreshes == index + 1, "Identical viewport must not republish")
    host.zm.layoutDirection = .leftToRight
    check(host.zm.sheetSides.trailing == side && host.zm.sheetSides.leading == 0, "Avoid physical right edge in LTR")
    host.zm.layoutDirection = .rightToLeft
    check(host.zm.sheetSides.leading == side && host.zm.sheetSides.trailing == 0, "Avoid physical right edge in RTL")
}
host.zm.detailWindow?.bounds = .zero
host.zm.captureSheetViewport()
check(host.zm.refreshes == 3, "Ignore transient empty bounds on display handoff")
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
print("PASS: Duo header alignment, first rotation frame, window resize, physical safe-area edges, stable drag and preserved zoom entrance")
"""
swift = swift.replace("TOP_INSET", top_inset).replace("BOTTOM_INSET", bottom_inset)
with tempfile.TemporaryDirectory(prefix="vinyl-sheet-motion-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swift", str(path / "main.swift")], check=True)
