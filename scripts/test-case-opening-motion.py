#!/usr/bin/env python3
"""Sample the detail lid's projected motion. This measures geometry, not device frame rate."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
block = blocks.block
case = block((root / "Views/LibraryView.swift").read_text(), "enum JewelCase {")
art = (root / "Components/SleeveArtwork.swift").read_text()
detail = (root / "Views/AlbumDetailView.swift").read_text()
optics = (root / "Components/JewelCaseOptics.swift").read_text()
view = block(art, "struct JewelCaseOpen<")
tokens = (root / "DesignTokens.swift").read_text()


def declarations(source, *prefixes):
    return "\n".join(line for line in source.splitlines() if line.strip().startswith(prefixes))


# Use the actual view's geometry up to the two projections. Skip its SwiftUI
# layers and bypass only the fit cache, since each simulated page has a known width.
body = block(view, "var body: some View")
pose = body[body.index("let k ="):body.index("let discU =")]
pose = "\n".join(line for line in pose.splitlines() if "let insideVisible =" not in line)
assert "JewelCase.openProgress(" in pose
assert r".environment(\.closedCaseAdjustment, closedCaseAdjustment)" in block(detail, "panelLayout {")
assert ".scaleEffect(Self.caseAdjustment(closed: closedCaseAdjustment, pull: pull, flip: flip))" in block(art, "var caseBody:")
render_scale = block(detail, "private var caseRenderScale:").replace("private ", "").replace(
    "JewelCaseOpen<EmptyView, EmptyView>.openPlacement(", "CasePose.computeFit(")
swift = f"""
import Foundation
import SwiftUI
import QuartzCore
import simd
enum DS {{
{declarations(tokens, "static let sleeve:", "static let contentInset:", "static let duoLandscapeDetailCaseScale:",
              "static let duoLandscapeClosedCaseSize", "static let duoPortraitClosedCaseSize", "static let duoPortraitOpenCaseSize",
              "static let duoDetailCaseScale:")}
}}
enum JewelCase {{
{declarations(case, "static let caseWidth:", "static let hingeInset:", "static let detailScale:",
              "static var detailK:", "static let openDuration:", "static let lidOpenAngleNarrow:",
              "static let basePlate:", "static var dataDepth:", "static let trayWidth:")}
{block(case, "static var detailCaseRect:")}
{block(case, "static func hingePose(")}
{block(case, "static func openProgress(")}
}}
{block(art, "struct JewelCaseFit ")}
{block(optics, "struct JewelCaseOrbit ")}
{block(optics, "struct JewelCaseTurn ")}
{block(optics, "struct JewelCaseModel ")}
struct DetailSizing {{
    var splitDetail = true
    var crateCase = true
    struct Bars {{
        var portraitTools = false
        var detailCaseScale: CGFloat {{ portraitTools ? DS.duoDetailCaseScale : 1 }}
    }}
    var bars = Bars()
    // 951pt unfolded window with 84pt reserved at each edge for the centered player.
    var coverColumnWidth: CGFloat = 951.0 / 2
    var artworkPageWidth: CGFloat = (951.0 - 2 * 84) / 2
    {block(detail, "private var detailCaseScale:").replace("private ", "")}
    {render_scale}
    {block(detail, "private var closedCaseAdjustment:").replace("private ", "")}
}}
enum SleeveArtwork {{
    {block(art, "static func caseAdjustment(")}
}}
struct CasePose {{
    typealias Fit = JewelCaseFit
    {block(view, "static var camera:")}
    {block(view, "static func transform(")}
    {block(view, "private static func computeFit(").replace("private ", "")}
    static func corners(_ open: CGFloat, pageWidth: CGFloat) -> [CGPoint] {{
        {pose.replace("Self.openPlacement(", "Self.computeFit(")}
""" + r"""
        var points = [CGPoint]()
        for m in [bodyT, lidT] {
            for x in [-JewelCase.hingeInset * k, w] {
                for y in [0, h] {
                    let z = x * m.m14 + y * m.m24 + m.m44
                    points.append(CGPoint(x: (x * m.m11 + y * m.m21 + m.m41) / z,
                                          y: (x * m.m12 + y * m.m22 + m.m42) / z))
                }
            }
        }
        return points
    }
}

// Validate the actual two rotating panels, including a retraced stroke.
var previous = (face: 0.0, swing: 0.0)
let radius = JewelCase.caseWidth / 2 - JewelCase.hingeInset
for frame in 0...1000 {
    let t = Double(frame) / 1000
    let progress = JewelCase.openProgress(t)
    let pose = JewelCase.hingePose(progress.swing)
    precondition(progress.face >= previous.face && progress.face <= 1)
    precondition(progress.swing >= previous.swing && progress.swing <= 1)
    precondition(abs(pose.lid - pose.tray - progress.swing * 110 * .pi / 180) < 1e-9)
    let trayCenter = pose.x + radius * CGFloat(cos(pose.tray))
    let coverCenter = pose.x + radius * CGFloat(cos(pose.lid))
    precondition(abs(trayCenter + coverCenter) < 1e-8)
    let reverse = JewelCase.hingePose(1 - JewelCase.openProgress(1 - t).swing)
    precondition(abs(reverse.x - pose.x) < 1e-8 && abs(reverse.lid - pose.lid) < 1e-9)
    previous = progress
}
print("PASS: centred hinge, monotonic angles and reversible travel")

for width: CGFloat in [320, 402, 430, 768] {
    for hz in [60, 120] {
        let count = Int((Double(hz) * JewelCase.openDuration).rounded())
        var prior = CasePose.corners(0, pageWidth: width)
        var speeds = [CGFloat]()
        for frame in 1...count {
            let t = CGFloat(frame) / CGFloat(count)
            let current = CasePose.corners(t, pageWidth: width)
            let mid = (CGFloat(frame) - 0.5) / CGFloat(count)
            if (0.30...0.70).contains(mid) {
                var sum: CGFloat = 0
                for (a, b) in zip(prior, current) {
                    let dx = b.x - a.x, dy = b.y - a.y
                    sum += dx * dx + dy * dy
                }
                speeds.append(sqrt(sum / CGFloat(current.count)) * CGFloat(hz))
            }
            prior = current
        }
        // The former staggered easing dipped to 6–16% of peak mid-flight.
        // Allow retuning the curve while rejecting a second apparent start.
        let ratio = speeds.min()! / speeds.max()!
        print("\(Int(width))pt @\(hz)Hz sampled middle speed floor \(String(format: "%.3f", ratio)) of peak")
        guard ratio >= 0.30 else { exit(1) }
    }
}
precondition(JewelCase.openProgress(-0.1) == (0, 0) && JewelCase.openProgress(0) == (0, 0))
precondition(JewelCase.openProgress(1) == (1, 1) && JewelCase.openProgress(1.1) == (1, 1))
print("PASS: the projected case keeps moving through the middle and preserves its end poses")

let unit = CGSize(width: 1, height: 1)
extension DetailSizing {
    func adjustment(_ pull: CGFloat, flip: Double = 0) -> CGSize {
        SleeveArtwork.caseAdjustment(closed: closedCaseAdjustment, pull: pull, flip: flip)
    }

    func projectedSize(_ pull: CGFloat, flip: Double = 0) -> CGSize {
        let scale = adjustment(pull, flip: flip)
        let points = CasePose.corners(flip > 90 ? 0 : pull, pageWidth: artworkPageWidth)
        let xs = points.map(\.x), ys = points.map(\.y)
        return CGSize(width: (xs.max()! - xs.min()!) * caseRenderScale.width * scale.width,
                      height: (ys.max()! - ys.min()!) * caseRenderScale.height * scale.height)
    }
}

func checkPose(_ sizing: DetailSizing, closed: CGSize, open: CGSize) {
    let front = sizing.projectedSize(0)
    let back = sizing.projectedSize(1, flip: 180)
    let spread = sizing.projectedSize(1)
    print("Duo \(sizing.splitDetail ? "landscape" : "portrait") closed \(front), open \(spread), back \(back)")
    for size in [front, back] {
        precondition(abs(size.width - closed.width) < 0.001 && abs(size.height - closed.height) < 0.001,
                     "Duo closed case must be \(closed), got \(size)")
    }
    // Landscape preserves its original subpixel projection. Portrait fits both axes exactly.
    let tolerance: CGFloat = sizing.splitDetail ? 0.5 : 0.001
    precondition(sizing.adjustment(1) == unit && abs(spread.width - open.width) < tolerance
                 && abs(spread.height - open.height) < tolerance,
                 "Duo open case must be \(open), got \(spread)")
    let start = sizing.closedCaseAdjustment
    let halfway = sizing.adjustment(0.5)
    precondition(halfway != start && halfway != unit)
    // Compare both sides of the midpoint to the actual lid's easing curve.
    // Integer sizing may require a small adjustment in either direction.
    for i in 0...200 {
        let pull = CGFloat(i) / 200
        let face = CGFloat(JewelCase.openProgress(Double(pull)).face)
        let actual = sizing.adjustment(pull)
        precondition(abs(actual.width - (start.width + (1 - start.width) * face)) < 0.00001)
        precondition(abs(actual.height - (start.height + (1 - start.height) * face)) < 0.00001)
        precondition(sizing.adjustment(pull, flip: 180) == start && sizing.adjustment(pull, flip: 91) == start,
                     "The back must stay closed even when the front was open")
    }
}
let landscape = DetailSizing()
let portrait = DetailSizing(splitDetail: false, bars: .init(portraitTools: true),
                            coverColumnWidth: 669, artworkPageWidth: 488)
checkPose(landscape, closed: CGSize(width: 281, height: 248), open: CGSize(width: 417, height: 242))
// The current portrait layout uses the same closed case as the phone.
checkPose(portrait, closed: JewelCase.detailCaseRect.size, open: CGSize(width: 440, height: 249))
let phone = DetailSizing(splitDetail: false, coverColumnWidth: 402, artworkPageWidth: 402)
var verticalSleeve = portrait
verticalSleeve.crateCase = false
for sizing in [phone, DetailSizing(crateCase: false), verticalSleeve] {
    precondition(sizing.caseRenderScale == unit)
    for i in 0...200 {
        precondition(sizing.adjustment(CGFloat(i) / 200) == unit, "Phone and sleeves must keep their original sizes")
    }
}
print("PASS: Duo closed and open projections in both orientations, smooth lid adjustment, unchanged back and phone")

func project(_ m: ProjectionTransform, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
    let w = x * m.m13 + y * m.m23 + m.m33
    return CGPoint(x: (x * m.m11 + y * m.m21 + m.m31) / w,
                   y: (x * m.m12 + y * m.m22 + m.m32) / w)
}
let rect = JewelCase.detailCaseRect
let depth = JewelCase.caseDepth * JewelCase.detailK
for i in 0...720 {
    let turn = JewelCaseTurn(degrees: Double(i) / 4)
    // Compare every corner of the shared renderer against the original
    // detail camera. Use the rear plane's own outside-facing coordinates.
    let model = JewelCaseModel(detail: turn)
    let side: JewelCaseOrbit.Face = turn.rear ? .back : .face
    let face = ProjectionTransform(model.plane(side))
    if turn.showsFace {
        for x in [CGFloat.zero, rect.width] {
            for y in [CGFloat.zero, rect.height] {
                let old = project(turn.face, x + rect.minX, y + rect.minY)
                let new = project(face, x, y)
                precondition(hypot(old.x - new.x, old.y - new.y) < 0.001, "Changed detail pose")
            }
        }
    }
    if i == 360 { precondition(model.visible(.left) && !model.visible(.face) && !model.visible(.back)) }
    if i == 0 || i == 720 { precondition(turn.face.isIdentity && !turn.showsSpine) }
    if i == 360 { precondition(!turn.showsFace && turn.showsSpine) }
    guard turn.showsFace else { precondition(turn.showsSpine); continue }
    if turn.showsSpine {
        for y in [rect.minY, rect.maxY] {
            let a = project(turn.face, turn.rear ? rect.maxX : rect.minX, y)
            let b = project(turn.spine, turn.rear ? 0 : depth, y - rect.minY)
            precondition(hypot(a.x - b.x, a.y - b.y) < 0.0001, "Open seam at \(turn.degrees)")
        }
    }
    // Trace the ray through the rendered hub. It must hit the exact bore centre.
    let shift = turn.trayParallax
    let x = turn.eyeX * shift - JewelCase.discOffsetX * (1 - shift)
    let hitX = x + (x - turn.eyeX) * turn.recess / turn.eyeZ
    precondition(abs(hitX + JewelCase.discOffsetX) < 0.0001)
}
// Exercise the shared box at shelf scale and a full free rotation.
for step in 0...360 {
    let q = simd_quatf(angle: Float(step) * .pi / 180, axis: SIMD3(0,1,0))
        * simd_quatf(angle: -0.48, axis: SIMD3(1,0,0))
    let center = CGPoint(x: 191.5, y: 341.25)
    let scale: CGFloat = 0.69
    let box = JewelCaseModel(width: rect.width, rotation: q, center: center, scale: scale, perspective: 0)
    let preview = JewelCaseModel(width: rect.width, rotation: q, center: center, perspective: 0.55 / rect.width)
    precondition(preview.contains(center))
    precondition(!preview.contains(CGPoint(x: center.x + rect.width, y: center.y)))
    for face in JewelCaseOrbit.Face.allCases where preview.visible(face) {
        let hit = project(ProjectionTransform(preview.plane(face)), preview.depth / 2, preview.depth / 2)
        precondition(preview.contains(hit), "Missed a visible case edge at \(step) degrees")
    }
    if step == 90 {
        precondition(!preview.contains(CGPoint(x: center.x + rect.width / 3, y: center.y)),
                     "Blank space beside an edge-on CD should dismiss the preview")
    }
    func checkEdge(_ a: JewelCaseOrbit.Face, _ x: CGFloat, _ y: CGFloat,
                   _ b: JewelCaseOrbit.Face, _ u: CGFloat, _ v: CGFloat) {
        let one = project(ProjectionTransform(box.plane(a)), x, y)
        let two = project(ProjectionTransform(box.plane(b)), u, v)
        precondition(hypot(one.x - two.x, one.y - two.y) < 0.0001, "Six-face shell seam")
    }
    for y in [CGFloat.zero, box.height] {
        checkEdge(.face, 0, y, .left, box.depth, y)
        checkEdge(.face, box.width, y, .right, 0, y)
        checkEdge(.back, 0, y, .right, box.depth, y)
        checkEdge(.back, box.width, y, .left, 0, y)
    }
    for x in [CGFloat.zero, box.width] {
        checkEdge(.face, x, 0, .top, x, box.depth)
        checkEdge(.face, x, box.height, .bottom, x, 0)
        checkEdge(.back, box.width - x, 0, .top, x, 0)
        checkEdge(.back, box.width - x, box.height, .bottom, x, box.depth)
    }
    let middle = project(ProjectionTransform(box.hinge), box.width / 2, box.height / 2)
    precondition(hypot(middle.x - center.x, middle.y - center.y) < 0.0001)
}
print("PASS: shared six-face shell, all detail camera angles and a full shelf rotation")
print("PASS: both faces join the spine and the hub stays centred in the bore")
"""
with tempfile.TemporaryDirectory(prefix="vinyl-lid-motion-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
