#!/usr/bin/env python3
"""Exercise both shelf entrances and the vertical stack, hit testing and landing."""
from pathlib import Path
import importlib.util
import subprocess

root = Path(__file__).resolve().parents[1]
source = (root / 'Side.A/Side.A/Views/HomeCrateStackView.swift').read_text()
assert 'engine.dragToSlot(from - dy / rack.travel)' in source
assert 'translation: v.translation.height' in source and 'v.predictedEndTranslation.height' in source, \
    'vertical drag must agree with landing'
assert 'position: engine.verticalPosition' in source and 'vertical ? engine.dragStartSlot' in source
assert 'engine.edgeLanding ??' in source, 'an edge pull must take priority over projected momentum'
assert '.zIndex(pose.stackOrder)' in source and 'rack?.hit(at: v.startLocation, in: poses)' in source
spec = importlib.util.spec_from_file_location('motion', Path(__file__).with_name('check-crate-motion.py'))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

shelf = motion.block(source, 'struct HomeCrateStackView')
titles = motion.block(shelf, 'if !vertical, items.indices.contains(current)')
assert 'HomeCrateTitles(collection: items[current]' in titles
assert 'HomeCrateTitles(' not in shelf.replace(titles, '') and 'Text(album.' not in shelf, \
    'only the diagonal shelf displays standalone album titles'
drag = motion.block(shelf, 'private func crateDrag(')
assert 'dragState.tap = pressed.flatMap { engine.tap(at: $0.index) }' in motion.block(drag, '.onChanged {')
move = motion.block(drag, 'if dragState.tap != nil')
assert 'guard hypot(dx, dy) >= 10 else { return }' in move
assert 'casePress.cancel()' in move and 'dragState.cancelTap()' in move
assert 'tap = nil' in motion.block(source, 'func cancelTap()')
end = motion.block(drag, '.onEnded {')
assert 'finishCrateTap(tap)' in motion.block(end, 'if travel < 10, let tap = dragState.tap')
assert 'onOpen(' not in drag and 'openCurrent()' not in drag, 'blank space and drags cannot open an album'
assert 'casePress.target == itemIDs[pose.index]' in shelf
assert 'x: pose.bounds.midX * (1 - pressScale), y: pose.bounds.midY * (1 - pressScale)' in shelf
assert 'startW: pose.caseW * pressScale' in shelf
assert '.init(progress, startW)' in motion.block(source, 'private struct CrateFreePlayStage:')
assert 'vertical ? rack?.hit(at: v.startLocation, in: poses)' in drag
assert 'poses.first(where: { $0.contains(v.startLocation) })' in drag
hold = motion.block(drag, 'if let tap = dragState.tap, tap.canOpen')
assert 'casePress.begin(tap.albumID)' in hold and 'engine.tap(at: tap.index) == tap' in hold
assert 'turnPreview(at: tap.index)' in motion.block(hold, 'if vertical {')
assert 'freePlayAlbumID = tap.albumID' in hold and 'freePlayInertia.reset(showBack: true)' in hold
assert 'freePlayPhase = .presentingBack' in hold
turn = motion.block(shelf, 'if phase == .presentingBack')
feedback = 'dragState.feedback.play(.turning, duration: Motion.flipDuration)'
assert shelf.count(feedback) == 1 and feedback in motion.block(turn, 'if !reduceMotion')
assert turn.index(feedback) < turn.index('withAnimation(')
assert 'dragState.feedback.stop()' in motion.block(shelf, 'private func dismissFreePlay()')
assert 'dragState.feedback.stop()' in motion.block(shelf, 'private func clearPreview()')
assert end.index('if let held = dragState.heldIndex') < end.index('finishCrateTap(tap)')
assert 'MagnifyGesture(' not in shelf, 'spreading two fingers on the shelf must not start a preview'
assert 'guard freePlayPhase == .expanded' in motion.block(shelf, 'private func freePlayUIKitPinch(')
# A slot keeps its renderer and stacking order through the entire turn.
row = motion.block(shelf[shelf.index('let pinned = followTurn'):], 'ZStack(alignment: .topLeading)')
assert '.zIndex(pose.stackOrder)' in row and row.count('CrateFreePlayStage(') == 1
assert 'rigidIndex' not in row and 'if let shelf = rigidPose' not in row
assert 'progress: lifted ? freePlayProgress : 0' in row
assert 'inertia: lifted ? freePlayInertia : .resting' in row
assert 'lifted && freePlayPhase == .presentingBack' in row
assert 'if freePlayPhase == .expanded' in row and 'CrateOrbitControls(' in row
assert 'UIHostingController' not in motion.block(source, 'private final class CrateOrbitGestureView:')
assert 'let returning = freePlayPhase == .dismissing && pose.index != freePlayIndex && !reduceMotion' in row
assert 'returning ? Animation.spring(Motion.crateOpen)' in row
assert '.delay(CrateEntrance.delay(for: pose, focus: freePlayIndex ?? current))' in row
assert 'pose.index < focus ? rigidPush.left : rigidPush.right' in row
front_face = motion.block(source, 'private struct CrateFreePlayFrontFace:')
assert 'CrateSpineSide(' in front_face and '.opacity(1 - VS.smooth(0.15, 0.36, progress))' in front_face
stage = motion.block(source, 'private struct CrateFreePlayStage:')
detail = (root / 'Side.A/Side.A/Components/SleeveArtwork.swift').read_text()
shell = motion.block(motion.optics, 'struct JewelCaseShell<')
for view in (stage, motion.block(detail, 'var caseBody: some View')):
    assert 'JewelCaseShell(model: model' in view, 'Shelf and detail must share one six-face renderer'
assert 'CrateFreePlayRearFace(' in motion.block(stage, 'if lifted {')
assert 'JewelCaseHinge(width: w)' in shell and 'model.hinge' in shell
assert 'static let frontTabs = render([.tabs],' in motion.case_source
assert 'static let rearCarrier = render([.tray],' in motion.case_source
assert 'parts.contains(.spine) || parts.contains(.tray)' not in motion.case_source
projection = stage[stage.index('let sight ='):stage.index('JewelCaseShell(')]
assert 'dragState.cancelTap()' in motion.block(shelf, 'private func endCrateDrag()')
assert 'previewAngles[itemIDs[pose.index]]' in shelf and 'turnPreview(at: tap.index)' in shelf
assert '.modifier(VerticalCrateFade(enabled: vertical))' in shelf
turned = motion.block(shelf, 'if let angle {')
layers = motion.block(turned, 'ZStack(alignment: .topLeading)')
assert 'CaseEdgeStyle.horizontal' in layers and '.frame(width: pose.caseW, height: pose.thickness)' in layers
assert 'VerticalCasePreview(' in layers and 'ProjectionTransform(pose.rail)' in layers, \
    "the back and its much thinner rail must share a top-leading origin"
assert 'revealPending && !reduceMotion && !dragging && !timelineScrubbing' in shelf
assert 'finishEntrance()' in motion.block(motion.block(shelf, '.onChange(of: dragging)'), 'if active {')
assert 'revealAxis = nil' in motion.block(shelf, 'private func finishEntrance()')
assert 'Animation.spring(Motion.crateOpen)' in shelf
assert '.delay(CrateEntrance.delay(for: pose, focus: current))' in shelf
assert 'Motion.crateOpen.settlingDuration + 2 * CrateEntrance.stagger' in shelf
assert 'guard !Task.isCancelled, revealPending, !dragging, !timelineScrubbing else { return }' in shelf

swift = motion.SUPPORT + motion.extract(source, '') + '\n'
swift += motion.extract_vertical(source)
swift += 'import SwiftUI\n' + motion.block(source, 'private struct CrateEntrance:').replace('private var placement:', 'var placement:') + '\n'
tokens = (root / 'Side.A/Side.A/DesignTokens.swift').read_text()
spring = next(line for line in tokens.splitlines() if 'static let crateOpen =' in line)
swift += 'enum Motion { ' + spring + ' }\n'
swift += 'let engine = VinyleCrateEngine(), count = 10\nfunc reportMotion() {}\n'
swift += motion.block(source, 'private func jump(to index: Int,') + '\n'
swift += r"""
// The printed card must project to the shelf's back edge on the first frame,
// even for a case with a different resting angle.
for yaw: Float in [-0.85, -0.70, -0.55] {
    let shelfRotation = simd_quatf(angle: -0.52, axis: SIMD3<Float>(1, 0, 0))
        * simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
    """ + projection + r"""
    let lidPoint = CGPoint(x: 12, y: 160).applying(spine)
    let projected = shelfRotation.act(SIMD3<Float>(Float(lidPoint.x), Float(lidPoint.y), 0))
    let edge = shelfRotation.act(SIMD3<Float>(0, 160, -12))
    check(abs(edge.x - projected.x) < 0.001 && abs(edge.y - projected.y) < 0.001, "spine handoff")
}
"""
swift += r"""
for slot in 1...100 {
    let order = CratePose.shelfOrder(slot)
    check(CratePose.shelfOrder(slot - 1) > order && order > CratePose.shelfOrder(slot + 1),
          "the left case covers the live CD, which covers its right neighbour")
}
let spring = Motion.crateOpen
let samples = (0...60).map { spring.value(target: 1.0, time: Double($0) / 60) }
check((1.04...1.12).contains(samples.max()!), "visible but restrained spring overshoot")
check(samples.suffix(24).allSatisfy { abs($0 - 1) < 0.003 }, "no lingering wobble")
check(spring.value(target: 1.0, time: 2 * CrateEntrance.stagger) < 1,
      "outer pairs start before the center reaches its resting size")
func project(_ m: CATransform3D, x: CGFloat, y: CGFloat) -> CGPoint {
    let w = x * m.m14 + y * m.m24 + m.m44
    return CGPoint(x: (x * m.m11 + y * m.m21 + m.m41) / w,
                   y: (x * m.m12 + y * m.m22 + m.m42) / w)
}
func checkProjection(_ p: CratePose) {
    let dy = p.backTL.y - p.faceTL.y
    if p.showsRail {
        let below = (p.stackOffset ?? 0) > 0
        for (x, corner) in [(CGFloat.zero, below ? p.faceBL : p.faceTL),
                            (p.caseW, below ? p.faceBR : p.faceTR)] {
            let seam = project(p.rail, x: x, y: 0)
            let rim = project(p.rail, x: x, y: p.thickness)
            check(close(seam.x, corner.x) && close(seam.y, corner.y)
                  && close(rim.x, corner.x) && close(rim.y, below ? p.bounds.maxY : p.bounds.minY),
                  "the horizontal rail must extend outward from the visible edge, never across the disc")
        }
    }
    let tray = p.plane(atDepth: JewelCase.dataDepth, face: p.face, back: p.back)
    for (x,y,expected) in [(0.0,0.0,p.faceTL), (p.caseW,0,p.faceTR),
                           (0,p.caseH,p.faceBL), (p.caseW,p.caseH,p.faceBR)] {
        for (plate, depth) in [(p.face, CGFloat.zero), (tray, JewelCase.dataDepth),
                               (p.back, JewelCase.caseDepth)] {
            let point = project(plate, x: x, y: y)
            check(close(point.x, expected.x) && close(point.y, expected.y + dy * depth / JewelCase.caseDepth),
                  "all four corners of the cover, disc tray and back stay aligned")
        }
    }
}
let sizes = [CGSize(width: 320, height: 568), CGSize(width: 375, height: 667),
             CGSize(width: 402, height: 874), CGSize(width: 440, height: 956),
             CGSize(width: 670, height: 950), CGSize(width: 950, height: 670)]
for size in sizes {
    let leading: CGFloat = size.width > size.height ? 64 : 0
    let trailing: CGFloat = size.width == 670 ? 64 : 0
    let rack = VerticalCrate(size: size, leading: leading, trailing: trailing)
    let center = CGPoint(x: (size.width + leading - trailing) / 2, y: size.height / 2)
    check(rack.poses(count: 0, position: 0).isEmpty, "empty")
    for (count, slot) in [(1,0), (2,0), (2,1), (5000,0), (5000,4999)] {
        let end = rack.poses(count: count, position: CGFloat(slot))
        check(end.count <= 12 && Set(end.map(\.index)).count == end.count
              && end.allSatisfy { (0..<count).contains($0.index) }, "no duplicates or wrapping at the ends")
        check(rack.hit(at: center, in: end)?.index == slot, "first, last and single covers stay tappable")
    }
    let idle = rack.poses(count: 5000, position: 20)
    check(idle.count <= 12, "only visible and nearby cases")
    let front = idle.first { $0.index == 20 }!
    let near = idle.first { $0.index == 19 }!
    for var diagonal in idle {
        diagonal.stackOffset = nil
        let distance = abs(diagonal.index - front.index)
        let delay = CrateEntrance.delay(for: diagonal, focus: front.index)
        check((delay == 0) == (distance == 0) && delay <= 0.15, "focus leads the bounded shelf wave")
        check(delay == CrateEntrance.delay(for: diagonal, focus: diagonal.index + distance),
              "same beat on opposite sides")
        let x = diagonal.bounds.midX, y = diagonal.bounds.midY
        var opening = CrateEntrance(pose: diagonal, spacing: 0, center: center, progress: 0, takeover: 0)
        let start = project(opening.transform, x: x, y: y)
        check(abs(start.y - center.y) <= abs(y - center.y) + 0.00001, "start closer to the center")
        check(opening.transform.m11 > 0.75 && opening.transform.m11 < 1 &&
              close(opening.transform.m11, opening.transform.m22), "cached cases start visible and undistorted")
        var launch = opening
        launch.keepCaseSize = true
        for t in samples {
            launch.progress = t
            opening.progress = t
            for entry in [launch, opening] {
                let world = project(entry.transform, x: x + 22, y: y - 13)
                let local = project(entry.placement, x: 22, y: -13)
                check(close(world.x, local.x) && close(world.y, local.y), "translation must precede the opening transform")
            }
            let m = launch.transform
            check(m.m11 == 1 && m.m22 == 1, "Duo launch never scales a case, even on spring overshoot")
            let a = project(m, x: x, y: y)
            let b = project(opening.transform, x: x, y: y)
            check(close(a.x, b.x) && close(a.y, b.y), "Duo launch preserves the original fan-out")
        }
        launch.progress = 0
        launch.takeover = 1
        check(CATransform3DIsIdentity(launch.transform), "dragging takes over a full-size opening case")
        opening.progress = 0
        opening.takeover = 1
        check(CATransform3DIsIdentity(opening.transform), "touch and time scrub clear pending offsets")
        opening.takeover = 0
        opening.progress = 1
        check(CATransform3DIsIdentity(opening.transform), "exact original geometry at rest")
    }
    for t in samples {
        let motion = CrateEntrance(pose: front, spacing: rack.spacing, center: center, progress: t, takeover: 0)
        if t == 0 {
            check(motion.transform.m11 < 1 && motion.transform.m22 < motion.transform.m11,
                  "center CD starts tipped and scales up")
        }
        let pivot = project(motion.transform, x: center.x, y: center.y)
        check(close(pivot.x, center.x) && close(pivot.y, center.y), "turn around the projected center")
        let left = project(motion.transform, x: front.faceTL.x, y: front.faceTL.y)
        let right = project(motion.transform, x: front.faceTR.x, y: front.faceTR.y)
        check(abs(left.y - right.y) < front.caseH * 0.03, "keep perspective subtle")
    }
    for item in idle {
        var motion = CrateEntrance(pose: item, spacing: rack.spacing, center: center, progress: 0.4, takeover: 1)
        check(CATransform3DIsIdentity(motion.transform), "a drag removes even delayed entrance offsets")
        motion.takeover = 0
        if item.index != front.index {
            let point = project(motion.transform, x: item.bounds.midX, y: item.bounds.midY)
            check(close(point.x, center.x) && abs(point.y - center.y) < abs(item.bounds.midY - center.y),
                  "neighbors fan out vertically without lateral drift")
        }
        motion.progress = 1
        check(CATransform3DIsIdentity(motion.transform), "no residual transform at rest")
    }
    check(!front.showsRail && idle.filter { $0.index != 20 }.allSatisfy { $0.showsRail },
          "hide the zero-height rail on the front case and keep both side stacks")
    let beats = Set(idle.map { CrateEntrance.delay(for: $0, focus: front.index) }).sorted()
    check(beats.count == 3 && beats[0] == 0, "center first, two staggered pairs, no additional beats")
    for pose in idle {
        let beat = min(2, abs(pose.index - front.index))
        check(CrateEntrance.delay(for: pose, focus: front.index) == beats[beat], "equal delay on both sides")
    }
    let targetWidth = min((size.width - leading - trailing) * 0.85, size.height * 0.65, 500)
    check(close(front.bounds.width, targetWidth)
          && close(front.bounds.midX, center.x) && close(front.bounds.midY, center.y),
          "the full-size cover centers in the usable width")
    let visible = idle.filter { $0.opacity > 0 && $0.bounds.maxY > 0 && $0.bounds.minY < size.height }
    check(visible.count >= 5 && visible.count % 2 == 1, "at least two neighbors must appear on each side")
    check(close(front.bounds.height / front.bounds.width, JewelCase.caseHeight / JewelCase.caseWidth)
          && close(front.faceTL.y, front.faceTR.y) && close(front.faceBL.y, front.faceBR.y),
          "the focused CD is an undistorted rectangle")
    for p in idle where p.index < front.index && p.opacity > 0 {
        let other = idle.first { $0.index == 40 - p.index }!
        check(close(p.bounds.height, other.bounds.height) && close(p.bounds.width, other.bounds.width)
              && close(p.bounds.minY + other.bounds.maxY, size.height) && close(p.faceTL.x, other.faceBL.x),
              "upper and lower stacks have matching sizes and opposite perspectives")
        check(p.backTL.y < p.faceTL.y && other.backTL.y > other.faceTL.y, "show the outer lip of each case")
        for wing in [p,other] {
            let above = wing.index < front.index
            let y = above ? wing.bounds.minY + 1 : wing.bounds.maxY - 1
            if y > 4 && y < size.height - 4 {
                check(rack.hit(at: CGPoint(x: center.x, y: y), in: idle)?.index == wing.index,
                      "the visible edge targets the corresponding album for selection")
            }
            let cornerY = above ? wing.faceBL.y - 1 : wing.faceTL.y + 1
            check(!wing.contains(CGPoint(x: wing.bounds.minX + 1, y: cornerY))
                  && !wing.contains(CGPoint(x: wing.bounds.maxX - 1, y: cornerY)),
                  "empty corners of a tilted case are not tappable")
        }
    }
    for y in [front.bounds.minY + 1, front.bounds.maxY - 1] {
        check(rack.hit(at: CGPoint(x: center.x, y: y), in: idle)?.index == front.index
              && front.contains(CGPoint(x: front.bounds.minX + 1, y: y))
              && !front.contains(CGPoint(x: front.bounds.minX - 1, y: y)),
              "the focused cover wins overlapping taps right up to its edge")
    }
    check(idle.filter { $0.opacity == 0 }.allSatisfy { !$0.contains(CGPoint(x: center.x, y: $0.bounds.midY)) },
          "hidden covers never capture taps")
    var previous = front
    for frame in 0...120 {
        let progress = CGFloat(frame) / 120
        let poses = rack.poses(count: 5000, position: 20 + progress)
        let reverse = rack.poses(count: 5000, position: 20 - progress)
        let moving = poses.first { $0.index == 20 }!
        let incoming = poses.first { $0.index == 21 }!
        for p in [moving, incoming] {
            let mirror = reverse.first { $0.index == 40 - p.index }!
            check(close(p.faceTL.x, mirror.faceBL.x) && close(p.faceBL.x, mirror.faceTL.x)
                  && close(p.faceTL.y + mirror.faceBL.y, size.height)
                  && close(p.faceBL.y + mirror.faceTL.y, size.height),
                  "the reverse gesture must mirror both turning covers at frame \(frame)")
        }
        check(moving.faceBL.y >= incoming.faceTL.y - 0.001, "no gap between the turning covers")
        if frame == 60 {
            check(close(moving.faceBL.y, center.y) && close(incoming.faceTL.y, center.y)
                  && close(moving.faceBL.x, incoming.faceTL.x) && moving.stackOrder == incoming.stackOrder,
                  "the two edges must coincide when the draw order switches")
        } else {
            check(rack.hit(at: center, in: poses)?.index == (frame < 60 ? 20 : 21)
                  && rack.hit(at: center, in: reverse)?.index == (frame < 60 ? 20 : 19),
                  "the frontmost CD receives the tap during a flip")
        }
        let dy = previous.bounds.midY - moving.bounds.midY
        check(dy >= -0.001 && dy < front.caseH / 60, "continuous upward travel at frame \(frame)")
        check(abs(moving.bounds.width - previous.bounds.width) < front.caseW / 120,
              "no width jump during a flip")
        previous = moving
        for p in poses {
            let ratio = (p.faceTR.x - p.faceTL.x) / (p.faceBR.x - p.faceBL.x)
            check(p.bounds.minX >= leading && p.bounds.maxX <= size.width - trailing,
                  "rotating cases must clear both side insets")
            check((0.85...1.18).contains(ratio) && close(p.bounds.midX, center.x)
                  && close(p.caseH, front.caseH) && close(p.caseW, front.caseW),
                  "limit taper and preserve original case plane dimensions")
            checkProjection(p)
        }
        for p in reverse { checkProjection(p) }
    }
    check(previous.bounds == near.bounds, "a whole step joins the upper stack")
    let d = rack.travel
    for s: CGFloat in [-1,1] {
        check(rack.landing(from: 20, translation: s*d*0.1, predicted: s*d*0.1) == 20, "short drag returns")
        for distance in [0.55*d, 0.75*d, 0.95*d] {
            check(rack.landing(from: 20, translation: s*distance, predicted: s*(distance+40)) == 20-Int(s),
                  "a controlled drag advances one CD")
            for extra: CGFloat in [160,200,320,440] {
                let target = rack.landing(from: 20, translation: s*distance, predicted: s*(distance+extra))
                check((3...5).contains((20-target)*Int(s)), "a short flick should cover 3 to 5 albums")
            }
        }
        let end = rack.landing(from: 20, translation: s*80, predicted: s*10000)
        check(abs(20-end) <= 7, "even a fast release has bounded inertia")
    }
}
engine.vertical = true
engine.prepare(count: count)
for slot: CGFloat in [-3,0.25,2.48,2.05,5.8,11] {
    engine.dragToSlot(slot)
    let position = (engine.sFocal - engine.scrollValeur) / VS.pitch
    check(close(position, min(9,max(0,slot))), "drag follows the finger within bounds")
    jump(to: Int(slot.rounded()), glide: true)
    for _ in 0..<120 { if !engine.step() { break } }
    check(close(engine.scrollCible, engine.scrollValeur), "display link pauses on an exact slot")
    check(engine.chosen == Int(position.rounded()) && !engine.isBusy, "settles on the selected album")
}
let rack = VerticalCrate(size: CGSize(width: 402, height: 874), leading: 0, trailing: 0)
for n in [1, 2, 5000] {
    let ends = VinyleCrateEngine()
    ends.vertical = true
    ends.prepare(count: n)
    for sign: CGFloat in [-1, 1] {
        let index = sign < 0 ? 0 : n - 1
        let slot = CGFloat(index)
        ends.positionInitially(on: index)
        let rest = rack.poses(count: n, position: slot).first { $0.index == index }!
        var previous: CGFloat = 0
        var gain: CGFloat = 1
        for sample in 1...32 {
            ends.dragToSlot(slot + sign * CGFloat(sample) / 8)
            let visual = ends.verticalPosition
            let extra = sign * (visual - slot)
            check(extra > previous && extra < 0.5 && extra - previous < gain,
                  "edge resistance increases continuously without turning past the handoff")
            gain = extra - previous
            previous = extra
            let cards = rack.poses(count: n, position: visual)
            let pose = cards.first { $0.index == index }!
            check((pose.bounds.midY - rest.bounds.midY) * sign < 0 && pose.faceBL.y - pose.faceTL.y < rest.caseH,
                  "the original sleeve moves and tilts through the normal stack projection")
            check(rack.hit(at: CGPoint(x: rest.bounds.midX, y: rest.bounds.midY), in: cards)?.index == index,
                  "pulling at an end must not expose a different album at the center")
            ends.step()
            check(ends.chosen == index && ends.edgeLanding == index &&
                  close(ends.scrollValeur, ends.sFocal - slot * VS.pitch) && close(ends.verticalPosition, visual),
                  "the selection stays clamped and a stationary finger can hold the pull")
        }
        ends.focus(on: index, glide: true)
        for _ in 0..<3 { ends.step() }
        let interrupted = ends.verticalPosition
        ends.noteCoastAtDown()
        ends.dragToSlot(ends.dragStartSlot)
        check(ends.wasCoasting && close(ends.verticalPosition, interrupted),
              "touching during the rebound keeps the visible position without opening a case")
        for _ in 0..<8 { ends.step() }
        check(close(ends.verticalPosition, interrupted), "the second touch cancels the spring")
        ends.focus(on: index, glide: true)
        var crossed = false
        for _ in 0..<60 {
            if !ends.step() { break }
            let extra = sign * (ends.verticalPosition - slot)
            check(ends.chosen == index && extra > -0.04 && extra < previous, "restrained spring with no reselection")
            if extra < 0 { crossed = true }
        }
        check(crossed && ends.edgeLanding == nil && close(ends.verticalPosition, slot) && !ends.isBusy,
              "rebound ends on the original album and sleeps")
        ends.dragToSlot(slot + sign)
        ends.dragToSlot(slot)
        check(ends.edgeLanding == nil, "reversing into the shelf releases the edge immediately")
        ends.reduceMotion = true
        ends.dragToSlot(slot + sign)
        ends.focus(on: index, glide: true)
        check(ends.edgeLanding == nil && close(ends.verticalPosition, slot) && !ends.isBusy,
              "reduce motion bypasses edge animation")
        ends.reduceMotion = false
    }
}
for sign: CGFloat in [-1,1] {
    let from = sign < 0 ? 0 : count - 1
    let destination = rack.landing(from: CGFloat(from), translation: sign*80, predicted: sign*520)
    engine.positionInitially(on: from)
    engine.dragToSlot(CGFloat(from) - sign*80 / rack.travel)
    jump(to: destination, glide: true)
    var last = engine.scrollValeur
    var speed: CGFloat = .infinity
    var selected = [from]
    for tick in 1...120 {
        let dirty = engine.step()
        let distance = (engine.scrollValeur - last) * sign / VS.pitch
        check(distance >= 0 && distance <= 0.25, "a glide never reverses or skips over a cover")
        check(distance <= speed + 0.01, "smooth deceleration")
        speed = distance
        last = engine.scrollValeur
        if let index = engine.chosen, index != selected.last { selected.append(index) }
        if tick == 45 { check(close(last, engine.scrollCible), "flick settles within 750 ms") }
        if !dirty { break }
    }
    check(selected == Array(stride(from: from, through: destination, by: -Int(sign))),
          "every crossed CD becomes the selected CD in turn")
    check(close(last, engine.scrollCible) && !engine.isBusy, "glide stops without a running clock")
}
engine.dragToSlot(1)
jump(to: 7, glide: true)
engine.step()
engine.noteCoastAtDown()
check(engine.wasCoasting, "touch interrupts momentum rather than opening an album")
engine.dragToSlot(1.4)
for _ in 0..<5 { engine.step() }
check(close((engine.sFocal - engine.scrollValeur) / VS.pitch, 1.4), "a new touch arrests the glide")
engine.reduceMotion = true
jump(to: 7, glide: true)
check(engine.chosen == 7 && !engine.isBusy, "reduce motion bypasses inertia")
print("PASS: the vertical stack at \(sizes.count) sizes, mirrored CD flips, shell projections, depth handoff, taps, edge pull and rebound")
"""
subprocess.run(['swift', '-'], input=swift, text=True, check=True)
