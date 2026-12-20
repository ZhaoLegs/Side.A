import Foundation
import CoreGraphics

/// Settled poses from `SearchArtistPile` at commit 1fbfdf1 (687).
/// Drag, throw and landing animation are intentionally omitted for WidgetKit.
enum SearchArtistPileLayout {
    struct Pose: Equatable {
        var offset: CGSize
        var angle: Double
        var scale: CGFloat
        var isFront: Bool
        var z: Double
        var opacity: Double
    }

    struct Placement: Equatable {
        var caseWidth: CGFloat
        var caseHeight: CGFloat
        var origin: CGSize
        var poses: [Pose]
    }

    static let caseWidth: CGFloat = 142
    static let caseHeight: CGFloat = 125
    static let shadowPad: CGFloat = 6
    static let typographySize: CGFloat = 19
    static let visibleLimit = 7
    /// Historical 1fbfdf1 slots hugged ±0.90…0.97 of a tight box. These sit
    /// farther toward the corners and carry a slightly wider base tilt.
    static let peekSlots: [(x: CGFloat, y: CGFloat, angle: Double)] = [
        (-1.00, -1.00,  16),
        ( 1.00, -0.62, -19),
        (-1.00, -0.18,  22),
        ( 1.00,  0.28, -15),
        (-1.00,  0.68,  18),
        ( 1.00,  1.00, -14)
    ]
    /// 1fbfdf1 front tilt was ±13°. Widget piles use a slightly wider settled range.
    static let frontTiltSpan: Double = 36
    static let peekJitterSpan: Double = 36
    static let pileSpinSpan: Double = 24

    static func countText(_ n: Int) -> String {
        n == 1 ? "1 张专辑" : "\(n) 张专辑"
    }

    /// Large footprint: 761 × 0.82 (balanced) × 0.85. Medium retains its original geometry.
    static func widgetBox(available: CGSize, large: Bool) -> CGSize {
        if large {
            return CGSize(width: available.width * 0.697, height: available.height * 0.697)
        }
        return CGSize(width: min(available.width, available.height * 1.3), height: available.height)
    }

    /// Cap extremely wide/tall containers so peeks stay one pile, not two islands.
    static func spreadBox(available: CGSize) -> CGSize {
        let w = max(available.width, 1)
        let h = max(available.height, 1)
        let cap: CGFloat = 1.7
        if w / h > cap { return CGSize(width: h * cap, height: h) }
        if h / w > cap { return CGSize(width: w, height: w * cap) }
        return CGSize(width: w, height: h)
    }

    static func placement(artist: String, albumIDs: [String], front: Int, box: CGSize, layoutNonce: Int = 0, spreadIn: CGSize? = nil) -> Placement {
        let count = albumIDs.count
        let boxW = box.width > 1 ? box.width : 1
        let boxH = box.height > 1 ? box.height : 1
        // Case size still comes from the sizing box (the confirmed scale).
        // Poses may use a larger spread box so the stack can open up without growing CDs.
        let spread = CGSize(width: max(spreadIn?.width ?? boxW, 1),
                            height: max(spreadIn?.height ?? boxH, 1))
        // Cover-only widgets use the full space released by labels and controls.
        // Fit every historical resting rotation, not only the ±13° front case.
        var w = min(boxW * 0.82, boxH * 0.92 * caseWidth / caseHeight)
        var h = w * caseHeight / caseWidth
        let maxHalf = (0...40).map { rotatedHalf(w, h, scale: 1, angle: Double($0)) }
        let fit = min(1, min((boxW - 8) / max(1, 2 * (maxHalf.map(\.width).max() ?? 1)),
                             (boxH - 8) / max(1, 2 * (maxHalf.map(\.height).max() ?? 1))))
        w *= max(0.01, fit)
        h = w * caseHeight / caseWidth
        let seed = pileSeed(artist: artist, albumIDs: albumIDs, layoutNonce: layoutNonce)
        func unit(_ albumIndex: Int, _ salt: Int) -> CGFloat {
            let idHash = albumIDs.indices.contains(albumIndex)
                ? albumIDs[albumIndex].utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
                : 0
            let v = abs(seed &* 16777619 &+ idHash &* 33 &+ salt &* 9749)
            return CGFloat(v % 10_000) / 10_000
        }
        var frontHalf = rotatedHalf(w, h, scale: 1, angle: 13)
        if frontHalf.width * 2 > boxW || frontHalf.height * 2 > boxH {
            let sx = (boxW - 4) / max(frontHalf.width * 2, 1)
            let sy = (boxH - 4) / max(frontHalf.height * 2, 1)
            let s = min(1, max(0.35, min(sx, sy)))
            w *= s
            h *= s
            frontHalf = rotatedHalf(w, h, scale: 1, angle: 13)
        }
        let maxFrontX = max(0, spread.width / 2 - frontHalf.width)
        let maxFrontY = max(0, spread.height / 2 - frontHalf.height)
        // Keep the front near center so peeks have room on every side.
        let origin = CGSize(
            width: min(1, max(-1, spreadShift(unit(-1, 21)))) * maxFrontX * 0.42,
            height: slightShift(unit(-1, 22)) * maxFrontY * 0.42
        )
        let order = peekOrder(seed: seed)
        let safeFront = count == 0 ? 0 : ((front % count) + count) % count
        var poses: [Pose] = []
        poses.reserveCapacity(count)
        for i in 0..<count {
            let d = (i - safeFront + count) % count
            if d >= min(max(count, 0), visibleLimit) {
                poses.append(Pose(offset: .zero, angle: 0, scale: 1, isFront: false, z: 0, opacity: 0))
                continue
            }
            let rest = restPose(i, d, width: w, height: h, box: spread, origin: origin, albumIDs: albumIDs, seed: seed, order: order)
            poses.append(Pose(offset: rest.offset, angle: rest.angle, scale: rest.scale, isFront: d == 0, z: Double(100 - d), opacity: 1))
        }
        return Placement(caseWidth: w, caseHeight: h, origin: origin, poses: poses)
    }

    static func pileSeed(artist: String, albumIDs: [String], layoutNonce: Int) -> Int {
        var h = 5381
        h = (h &* 33) &+ layoutNonce
        for byte in artist.utf8 { h = (h &* 33) &+ Int(byte) }
        for id in albumIDs {
            for byte in id.utf8 { h = (h &* 33) &+ Int(byte) }
        }
        return abs(h)
    }

    static func peekOrder(seed: Int) -> [Int] {
        var idx = Array(0..<peekSlots.count)
        var s = seed &* 1103515245 &+ 12345
        for i in stride(from: idx.count - 1, through: 1, by: -1) {
            s = s &* 1103515245 &+ 12345
            idx.swapAt(i, abs(s) % (i + 1))
        }
        return idx
    }

    static func restPose(_ i: Int, _ d: Int, width w: CGFloat, height h: CGFloat, box: CGSize, origin: CGSize, albumIDs: [String], seed: Int, order: [Int]) -> (offset: CGSize, angle: Double, scale: CGFloat) {
        if d <= 0 {
            return (origin, frontTilt(i, albumIDs: albumIDs, seed: seed), 1)
        }
        return slotPose(i, d, width: w, height: h, box: box, origin: origin, lift: 0, albumIDs: albumIDs, seed: seed, order: order)
    }

    static func slotPose(_ i: Int, _ d: Int, width w: CGFloat, height h: CGFloat, box: CGSize, origin: CGSize, lift: CGFloat, albumIDs: [String], seed: Int, order: [Int]) -> (offset: CGSize, angle: Double, scale: CGFloat) {
        func unit(_ albumIndex: Int, _ salt: Int) -> CGFloat {
            let idHash = albumIDs.indices.contains(albumIndex)
                ? albumIDs[albumIndex].utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
                : 0
            let v = abs(seed &* 16777619 &+ idHash &* 33 &+ salt &* 9749)
            return CGFloat(v % 10_000) / 10_000
        }
        let slot = peekSlots[order[(max(d, 1) - 1) % peekSlots.count]]
        let pileSpin = (unit(-1, 31) - 0.5) * pileSpinSpan
        let ja = (unit(i, 3) - 0.5) * peekJitterSpan
        var angle = slot.angle + ja + pileSpin
        let scale: CGFloat = 1
        if lift > 0 { angle *= (1 - Double(lift)) }
        let half = rotatedHalf(w, h, scale: scale, angle: angle)
        let maxX = max(0, box.width / 2 - half.width)
        let maxY = max(0, box.height / 2 - half.height)
        let wx = (unit(-1, 33) - 0.5) * 0.48
        let wy = (unit(-1, 35) - 0.5) * 0.42
        let tx = outward(slot.x + wx + (unit(i, 1) - 0.5) * 0.62)
        let ty = outward(slot.y + wy + (unit(i, 2) - 0.5) * 0.52)
        let roomX = tx < 0 ? (origin.width + maxX) : (maxX - origin.width)
        let roomY = ty < 0 ? (origin.height + maxY) : (maxY - origin.height)
        var x = origin.width + (tx < 0 ? -1 : 1) * abs(tx) * max(0, roomX)
        var y = origin.height + (ty < 0 ? -1 : 1) * abs(ty) * max(0, roomY)
        if lift > 0 {
            x += (origin.width - x) * lift
            y += (origin.height - y) * lift
        }
        x = min(max(x, -maxX), maxX)
        y = min(max(y, -maxY), maxY)
        let minSep = min(w, h) * 0.22
        let dx = x - origin.width
        let dy = y - origin.height
        let dist = hypot(dx, dy)
        if dist > 0, dist < minSep {
            let s = minSep / dist
            x = min(max(origin.width + dx * s, -maxX), maxX)
            y = min(max(origin.height + dy * s, -maxY), maxY)
        }
        return (CGSize(width: x, height: y), angle, scale)
    }

    static func frontTilt(_ i: Int, albumIDs: [String], seed: Int) -> Double {
        func unit(_ albumIndex: Int, _ salt: Int) -> CGFloat {
            let idHash = albumIDs.indices.contains(albumIndex)
                ? albumIDs[albumIndex].utf8.reduce(0) { ($0 &* 31) &+ Int($1) }
                : 0
            let v = abs(seed &* 16777619 &+ idHash &* 33 &+ salt &* 9749)
            return CGFloat(v % 10_000) / 10_000
        }
        return (unit(i, 0) - 0.5) * frontTiltSpan
    }

    static func rotatedHalf(_ w: CGFloat, _ h: CGFloat, scale: CGFloat, angle: Double) -> CGSize {
        let pad = shadowPad * (w / caseWidth) * scale
        let r = angle * .pi / 180
        let aw = w * scale + 2 * pad
        let ah = h * scale + 2 * pad
        return CGSize(
            width: (aw * abs(cos(r)) + ah * abs(sin(r))) / 2 + 2,
            height: (aw * abs(sin(r)) + ah * abs(cos(r))) / 2 + 2
        )
    }

    static func outward(_ v: CGFloat) -> CGFloat {
        // Keep peeks from collapsing under the front case while staying in-box.
        let sign: CGFloat = v < 0 ? -1 : 1
        return min(max(sign * max(abs(v), 0.70), -1), 1)
    }

    static func slightShift(_ u: CGFloat) -> CGFloat {
        let signed = u * 2 - 1
        let mag = 0.18 + abs(signed) * 0.55
        return (signed >= 0 ? 1 : -1) * mag
    }

    static func spreadShift(_ u: CGFloat) -> CGFloat {
        let signed = u * 2 - 1
        let mag = 0.40 + abs(signed) * 0.70
        return (signed >= 0 ? 1 : -1) * mag
    }
}
