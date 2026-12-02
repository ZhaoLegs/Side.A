import SwiftUI
import QuartzCore
import simd
import UIKit
import MusicKit

/// 461: home crate-dig preview. Camera, fil, pull and springs are a straight
/// port of Vinyle Stack (`config.js`, `scene.js` `creerRig` / `appliquer`,
/// `bac.js`). Only the sleeves are replaced with our existing jewel cases.
/// 481: a tap opens the detail as a native cover-vertical sheet (same class as the mini bar).

private struct CrateFocusFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next.width > 1 { value = next }
    }
}

private struct CrateFocusQuadKey: PreferenceKey {
    static var defaultValue: CrateOpenQuad? = nil
    static func reduce(value: inout CrateOpenQuad?, nextValue: () -> CrateOpenQuad?) {
        if let next = nextValue() { value = next }
    }
}

/// Booklet quad of the focused crate case, in global coordinates.
/// The open flight uses this so takeoff matches the isometric face, not the
/// CaseRow gallery pose or the case's axis-aligned bounds.
struct CrateOpenQuad: Equatable {
    var tl: CGPoint
    var tr: CGPoint
    var bl: CGPoint
    var br: CGPoint {
        CGPoint(x: tl.x + (tr.x - tl.x) + (bl.x - tl.x),
                y: tl.y + (tr.y - tl.y) + (bl.y - tl.y))
    }

    /// Square CoverFlight start: centre of the parallelogram, side = mean edge.
    var start: CGRect {
        let p = br
        let mid = CGPoint(x: (tl.x + tr.x + bl.x + p.x) / 4,
                          y: (tl.y + tr.y + bl.y + p.y) / 4)
        let side = max(8, (hypot(tr.x - tl.x, tr.y - tl.y) + hypot(bl.x - tl.x, bl.y - tl.y)) / 2)
        return CGRect(x: mid.x - side / 2, y: mid.y - side / 2, width: side, height: side)
    }

    static func apply(_ t: CATransform3D, _ p: CGPoint) -> CGPoint {
        CGPoint(x: t.m11 * p.x + t.m21 * p.y + t.m41,
                y: t.m12 * p.x + t.m22 * p.y + t.m42)
    }

    static func booklet(face: CATransform3D, caseW: CGFloat, origin: CGPoint) -> CrateOpenQuad {
        let k = caseW / JewelCase.caseWidth
        let bx = JewelCase.bookletLeft * k
        let by = (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k
        let bs = JewelCase.bookletSize * k
        func global(_ p: CGPoint) -> CGPoint {
            let q = apply(face, p)
            return CGPoint(x: q.x + origin.x, y: q.y + origin.y)
        }
        return CrateOpenQuad(tl: global(CGPoint(x: bx, y: by)),
                             tr: global(CGPoint(x: bx + bs, y: by)),
                             bl: global(CGPoint(x: bx, y: by + bs)))
    }

    /// Residual affine in end-sized booklet space: CoverFlight(start) ∘ T
    /// lands the booklet on this quad at amount 1, and is identity at 0.
    func residual(base: CGFloat, start: CGRect, amount a: CGFloat) -> CATransform3D {
        let s = max(start.width, 1)
        let k = base / s
        func mix(_ q: CGPoint, ident: CGPoint) -> CGPoint {
            let src = CGPoint(x: base / 2 + (q.x - start.midX) * k,
                              y: base / 2 + (q.y - start.midY) * k)
            return CGPoint(x: ident.x + (src.x - ident.x) * a,
                           y: ident.y + (src.y - ident.y) * a)
        }
        let ptl = mix(tl, ident: .zero)
        let ptr = mix(tr, ident: CGPoint(x: base, y: 0))
        let pbl = mix(bl, ident: CGPoint(x: 0, y: base))
        var t = CATransform3DIdentity
        let w = max(base, 1), h = max(base, 1)
        t.m11 = (ptr.x - ptl.x) / w
        t.m12 = (ptr.y - ptl.y) / w
        t.m21 = (pbl.x - ptl.x) / h
        t.m22 = (pbl.y - ptl.y) / h
        t.m41 = ptl.x
        t.m42 = ptl.y
        return t
    }
}

@MainActor enum CrateOpenTakeoff {
    static var quad: CrateOpenQuad?
}

/// Playback changes are separate from the CD the user is browsing.
struct CratePlaybackSelection: Equatable, Codable {
    let trackID: String
    let collectionID: String?
    let albumTitle: String
    let artist: String

    func index(in items: [MusicCollection]) -> Int? {
        if let collectionID, let index = items.firstIndex(where: { $0.id == collectionID }) {
            return index
        }
        func normalized(_ text: String) -> String {
            text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let title = normalized(albumTitle)
        guard !title.isEmpty else { return nil }
        let matches = items.indices.filter { normalized(items[$0].title) == title }
        if matches.count == 1 { return matches.first }
        let name = normalized(artist)
        guard !name.isEmpty else { return nil }
        let exact = matches.filter { normalized(items[$0].artist) == name }
        return exact.count == 1 ? exact.first : nil
    }
}

/// A shelf position request never changes or impersonates the playback selection.
struct CrateBrowseRequest: Equatable {
    let collectionID: String
    let token = UUID()
}

struct CratePlaybackFollowState {
    private var applied: CratePlaybackSelection?
    private var appliedIndex: Int?

    mutating func target(for selection: CratePlaybackSelection?, in items: [MusicCollection],
                         dragging: Bool) -> Int? {
        guard let selection else {
            applied = nil
            appliedIndex = nil
            return nil
        }
        guard !dragging else { return nil }
        guard let index = selection.index(in: items) else {
            applied = nil
            appliedIndex = nil
            return nil
        }
        guard selection != applied || index != appliedIndex else { return nil }
        applied = selection
        appliedIndex = index
        return index
    }
}

/// Tunables copied from https://vinyle-stack.vercel.app/js/config.js
private enum VS {
    static let pochetteH: CGFloat = 200
    static let pitch: CGFloat = 47
    static let avant: CGFloat = 1150
    static let arriere: CGFloat = 1450
    static var total: CGFloat { avant + arriere }
    static let yawBase: Double = -90
    static let el: Double = 30
    static let az: Double = -45
    static let fov: Double = 0.6
    static let decalageX: CGFloat = 40
    static let decalageY: CGFloat = 60
    static let pullCote: CGFloat = 190
    static let pullLift: CGFloat = 13
    static let straighten: Double = 0.12
    static let entrainement: [CGFloat] = [1, 0.10, 0.05]
    static let aleaYaw = 1.7, aleaLean = 1.4
    static let aleaCote: CGFloat = 3.5, aleaPas: CGFloat = 2.4
    static let friction: CGFloat = 0.90
    static let drag: CGFloat = 2.2
    static let sortieK: CGFloat = 0.14, sortieD: CGFloat = 0.64
    static let retourK: CGFloat = 0.04, retourD: CGFloat = 0.66
    static let seuil: CGFloat = 0.95
    static let frameDt: CFTimeInterval = 1.0 / 60.0
    /// 462: zoom the same isometric view a bit so our jewel cases read larger.
    /// Does not change el / az / fov — those stay the site's 30° / -45° / 0.6°.
    static let taille: CGFloat = 1.28
    /// 471: lift the whole file in screen space (y down, so negative is up).
    /// Applied after projection so el / az / fov, case size and +Z pull stay put.
    /// 473: ease the row down 16pt from that 56pt lift — a small nudge, not
    /// back to the pre-471 height.
    static let rowLiftY: CGFloat = -8   // 480: drop 32pt after titles return under the tabs

    static func echelleEcran(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
        max(0.62, min(1.25, min(w, h * 1.45) / 1180))
    }

    /// Deterministic `bruit(graine)` from bac.js: `sin(seed*12.9898)*43758.5453` folded to [-1, 1].
    static func bruit(_ seed: Double) -> Double {
        let x = sin(seed * 12.9898) * 43758.5453
        return (x - floor(x)) * 2 - 1
    }

    static func smooth(_ a: CGFloat, _ b: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Conservative interval, expanded for the deterministic pitch jitter.
    /// The original exact visibility tests still run on every candidate.
    static func visibleIndices(count: Int, scroll: CGFloat) -> Range<Int> {
        let lower = max(0, min(count, Int(floor((-scroll - aleaPas) / pitch))))
        let upper = max(lower, min(count, Int(ceil((total - scroll + aleaPas) / pitch)) + 1))
        return lower..<upper
    }
}

/// These four values depend on the slot index, never on an animation frame.
private struct CrateVariation {
    let stepOffset: CGFloat
    let sideOffset: CGFloat
    let yaw: Double
    let lean: Float

    init(index: Int) {
        stepOffset = CGFloat(VS.bruit(Double(index + 307))) * VS.aleaPas
        sideOffset = CGFloat(VS.bruit(Double(index + 211))) * VS.aleaCote
        yaw = VS.bruit(Double(index + 1)) * VS.aleaYaw
        lean = Float(VS.bruit(Double(index + 101)) * VS.aleaLean * .pi / 180)
    }
}

/// Perspective camera matching `creerRig().appliquer()`: Euler YXZ, elevation
/// taken negative, azimuth taken as stored (az = -45 → yaw -45°), fov 0.6°,
/// view offset `setViewOffset(W, H, -dx, -dy, W, H)` with decalage [40, 60].
private struct VinyleCamera {
    let W: CGFloat
    let H: CGFloat
    let base: CGFloat
    let D: CGFloat
    let cam: SIMD3<Float>
    let qInv: simd_quatf
    let m00, m08, m11, m19: Float
    /// Unit screen direction of world +X (the fil), y down. Used as the drag axis.
    let filAxis: CGVector
    /// World-to-camera rotation (Y-up), then converted to a UIKit (Y-down) 3×3.
    let camRotation: simd_quatf

    init(width W: CGFloat, height H: CGFloat) {
        let W = max(W, 1), H = max(H, 1)
        self.W = W
        self.H = H
        let base = VS.echelleEcran(W, H) * VS.taille
        self.base = base
        let hauteurVisible = H / base
        let D = hauteurVisible / (2 * tan(VS.fov * Double.pi / 180 / 2))
        self.D = D

        // Three.js Quaternion.setFromEuler(Euler(-el, az, 0, "YXZ"))
        let q = Self.quatYXZ(x: Float(-VS.el * .pi / 180),
                             y: Float(VS.az * .pi / 180),
                             z: 0)
        self.camRotation = q
        self.qInv = q.inverse
        let forward = q.act(SIMD3<Float>(0, 0, 1))
        self.cam = forward * Float(D)

        let near = max(D * 0.3, D - 6000)
        let top0 = near * tan(VS.fov * Double.pi / 180 / 2)
        let height = 2 * top0
        let width = Double(W / H) * height
        var left = -0.5 * width
        var top = top0
        left += Double(-VS.decalageX) * width / Double(W)
        top  -= Double(-VS.decalageY) * height / Double(H)
        let right = left + width
        let bottom = top - height
        let m00 = Float(2 * near / (right - left))
        let m08 = Float((right + left) / (right - left))
        let m11 = Float(2 * near / (top - bottom))
        let m19 = Float((top + bottom) / (top - bottom))
        self.m00 = m00
        self.m08 = m08
        self.m11 = m11
        self.m19 = m19

        // Inline two projections so we never capture `self` before filAxis is set.
        let camPos = cam, inv = qInv
        let pa = inv.act(SIMD3<Float>(0, 0, 0) - camPos)
        let pb = inv.act(SIMD3<Float>(100, 0, 0) - camPos)
        let wa = -pa.z, wb = -pb.z
        let ax0 = CGFloat((m00 * pa.x + m08 * pa.z) / wa + 1) / 2 * W
        let ay0 = CGFloat(1 - (m11 * pa.y + m19 * pa.z) / wa) / 2 * H
        let ax1 = CGFloat((m00 * pb.x + m08 * pb.z) / wb + 1) / 2 * W
        let ay1 = CGFloat(1 - (m11 * pb.y + m19 * pb.z) / wb) / 2 * H
        let ax = ax1 - ax0, ay = ay1 - ay0
        let len = max(hypot(ax, ay), 0.0001)
        self.filAxis = CGVector(dx: ax / len, dy: ay / len)
    }

    /// Three.js YXZ: x = s1 c2 c3 + c1 s2 s3, etc.
    static func quatYXZ(x: Float, y: Float, z: Float) -> simd_quatf {
        let c1 = cos(x / 2), s1 = sin(x / 2)
        let c2 = cos(y / 2), s2 = sin(y / 2)
        let c3 = cos(z / 2), s3 = sin(z / 2)
        let qx = s1 * c2 * c3 + c1 * s2 * s3
        let qy = c1 * s2 * c3 - s1 * c2 * s3
        let qz = c1 * c2 * s3 - s1 * s2 * c3
        let qw = c1 * c2 * c3 + s1 * s2 * s3
        return simd_quatf(ix: qx, iy: qy, iz: qz, r: qw)
    }

    func worldToCam(_ p: SIMD3<Float>) -> SIMD3<Float> {
        qInv.act(p - cam)
    }

    /// CSS pixels, y down, matching `rig.projeter`.
    func project(_ p: SIMD3<Float>) -> CGPoint {
        let c = worldToCam(p)
        let w = -c.z
        guard abs(w) > 1e-8 else { return .zero }
        let ndcX = (m00 * c.x + m08 * c.z) / w
        let ndcY = (m11 * c.y + m19 * c.z) / w
        return CGPoint(x: CGFloat(ndcX + 1) / 2 * W,
                       y: CGFloat(1 - ndcY) / 2 * H)
    }

    func depth(_ p: SIMD3<Float>) -> Float {
        worldToCam(p).z
    }

    /// Fil `s` that places the focused rest a little left of centre, so a
    /// +Z pull (bac.js, same heading and cote) lands nearer the horizontal
    /// mid-point instead of the right edge. The whole file shifts with it.
    func sampleFocal() -> CGFloat {
        let rest = project(SIMD3<Float>(0, Float(VS.pochetteH * 0.45), 0))
        let pulled = project(SIMD3<Float>(0, Float(VS.pochetteH * 0.45 + VS.pullLift), Float(VS.pullCote)))
        // ~65% of the pull's screen-x: noticeably more central, not enough to
        // drag the left of the row off-screen or change the pull direction.
        let cx = W / 2 - (pulled.x - rest.x) * 0.65
        let cy = H / 2
        var best = CGFloat.greatestFiniteMagnitude
        var sFocal: CGFloat = VS.total / 2
        var s: CGFloat = 0
        while s <= VS.total {
            let p = project(SIMD3<Float>(Float(s - VS.avant), Float(VS.pochetteH * 0.45), 0))
            let d = (p.x - cx) * (p.x - cx) + (p.y - cy) * (p.y - cy)
            if d < best { best = d; sFocal = s }
            s += 8
        }
        return sFocal
    }

    /// Object-local → world, Euler YZX as in bac.js `rotation.set(0, yaw, lean, "YZX")`.
    static func rotationYZX(yaw: Float, lean: Float) -> simd_quatf {
        let qy = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qz = simd_quatf(angle: lean, axis: SIMD3<Float>(0, 0, 1))
        return qz * qy
    }

    /// Pure 2D affine: map a view rectangle onto a screen parallelogram.
    /// Translation lives in m41/m42 (Core Animation's tx/ty). m14, m24 and m34
    /// stay 0 so there is no perspective divide — 462 put tx into m14/m24 and
    /// stretched cases into white strips; 463's 3D RotY/RotX still produced a
    /// vanishing point (near-large, far-small). This stays isometric.
    static func affineMap(size: CGSize, tl: CGPoint, tr: CGPoint, bl: CGPoint) -> CATransform3D {
        let w = max(size.width, 1), h = max(size.height, 1)
        var t = CATransform3DIdentity
        t.m11 = (tr.x - tl.x) / w
        t.m12 = (tr.y - tl.y) / w
        t.m21 = (bl.x - tl.x) / h
        t.m22 = (bl.y - tl.y) / h
        t.m41 = tl.x
        t.m42 = tl.y
        t.m13 = 0; t.m14 = 0
        t.m23 = 0; t.m24 = 0
        t.m31 = 0; t.m32 = 0; t.m33 = 1; t.m34 = 0
        t.m43 = 0; t.m44 = 1
        return t
    }
}

private struct CratePose {
    var index: Int
    var s: CGFloat
    var visible: Bool
    var world: SIMD3<Float>
    var screen: CGPoint
    var depth: Float
    var caseW: CGFloat
    var caseH: CGFloat
    var thickness: CGFloat
    var face: CATransform3D
    var right: CATransform3D
    var left: CATransform3D
    var back: CATransform3D
    var bottom: CATransform3D
    var top: CATransform3D
    var bounds: CGRect
}

/// 60 Hz stepper for scroll (friction 0.90, catch-up 0.17) and the two pull springs.
private final class VinyleCrateEngine: ObservableObject {
    @Published private(set) var generation: UInt64 = 0
    @Published private(set) var chosen: Int? = nil

    var scrollCible: CGFloat = 200
    var scrollValeur: CGFloat = 200
    var vitesse: CGFloat = 0
    private var pulls: [CGFloat] = []
    private var vits: [CGFloat] = []
    private var engages: [Bool] = []
    private var variations: [CrateVariation] = []
    private var activeSprings: Set<Int> = []
    private var albumIDs: [String] = []
    var sFocal: CGFloat = VS.total / 2
    private var count: Int = 0
    private var acc: CFTimeInterval = 0
    private var link: CADisplayLink?
    private var proxy: Tick?
    var reduceMotion = false
    /// A short touch that only stops a coasting bac is not a tap (entrees.js).
    var wasCoasting = false

    private final class Tick: NSObject {
        weak var owner: VinyleCrateEngine?
        @objc func step(_ l: CADisplayLink) { owner?.onFrame(l) }
    }

    func prepare(count n: Int) {
        if n != count || pulls.count != n {
            count = n
            pulls = Array(repeating: 0, count: n)
            vits = Array(repeating: 0, count: n)
            engages = Array(repeating: false, count: n)
            variations = (0..<n).map { CrateVariation(index: $0) }
            activeSprings.removeAll(keepingCapacity: true)
        }
    }

    /// Library refreshes replace metadata and may append/reorder albums.
    /// Keep each surviving CD's pull and velocity instead of replaying its entrance.
    @discardableResult
    func prepare(ids: [String]) -> Bool {
        guard ids != albumIDs else { return true }
        let oldIDs = albumIDs
        let oldPulls = pulls, oldVits = vits, oldEngages = engages
        let oldVariations = variations
        let oldActive = activeSprings
        let oldChosen = chosen
        let indices = Dictionary(ids.enumerated().map { ($0.element, $0.offset) },
                                 uniquingKeysWith: { first, _ in first })
        let selectedID = oldChosen.flatMap { oldIDs.indices.contains($0) ? oldIDs[$0] : nil }
        let retainedSelection = selectedID.flatMap { indices[$0] } != nil
        prepare(count: ids.count)
        pulls = Array(repeating: 0, count: count)
        vits = Array(repeating: 0, count: count)
        engages = Array(repeating: false, count: count)
        variations = (0..<count).map { CrateVariation(index: $0) }
        activeSprings.removeAll(keepingCapacity: true)
        for (old, id) in oldIDs.enumerated() {
            guard let new = indices[id], oldPulls.indices.contains(old) else { continue }
            pulls[new] = oldPulls[old]
            vits[new] = oldVits[old]
            engages[new] = oldEngages[old]
            variations[new] = oldVariations[old]
            if oldActive.contains(old) { activeSprings.insert(new) }
        }
        albumIDs = ids
        if let oldChosen, let selectedID, let new = indices[selectedID] {
            let shift = CGFloat(oldChosen - new) * VS.pitch
            scrollValeur += shift
            scrollCible += shift
            chosen = new
        } else {
            // The cached list was replaced. A numerical index has no identity
            // in the fresh list, so never clamp it to the first or last CD.
            chosen = nil
        }
        clampScroll()
        generation &+= 1
        wake()
        return oldChosen == nil || retainedSelection
    }

    func variation(_ i: Int) -> CrateVariation {
        // The first SwiftUI layout can precede onAppear / prepare.
        variations.indices.contains(i) ? variations[i] : CrateVariation(index: i)
    }

    func start() {
        guard link == nil else { wake(); return }
        let p = Tick()
        p.owner = self
        proxy = p
        let l = CADisplayLink(target: p, selector: #selector(Tick.step(_:)))
        // 474: springs already step at 60 Hz; don't wake the crate twice per
        // frame on ProMotion. Motion curves themselves are unchanged.
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        l.add(to: .main, forMode: .common)
        link = l
    }

    func stop() {
        link?.invalidate()
        link = nil
        proxy = nil
        acc = 0
    }

    /// A settled rack has no display callbacks. Inputs resume the same physics
    /// from its retained pose; elapsed hidden time never advances the springs.
    func wake() {
        guard let link, link.isPaused else { return }
        acc = 0
        link.isPaused = false
    }

    func onFrame(_ l: CADisplayLink) {
        #if targetEnvironment(simulator)
        MainActor.assumeIsolated {
            CrateScrollProfile.tick(l, engine: self, count: count)
        }
        #endif
        // `duration` describes the screen's native refresh interval; on a
        // 120Hz screen it can remain 1/120 while our callbacks run at 60Hz.
        // Use the scheduled callback interval so physics does not halve its
        // speed or publish on only every second callback on ProMotion.
        acc += l.targetTimestamp - l.timestamp
        var dirty = false
        var didStep = false
        // Fixed 60 Hz, matching bac.js / entrees.js (springs are per-frame, not dt-scaled).
        // 471: do not republish when the file is at rest — that was rebuilding every
        // jewel case (and their offscreen edge rasters) sixty times a second.
        while acc + 1e-8 >= VS.frameDt {
            acc = max(0, acc - VS.frameDt)
            didStep = true
            if step() { dirty = true }
        }
        if dirty {
            generation &+= 1
        } else if didStep {
            link?.isPaused = true
            acc = 0
        }
    }

    /// True while the file is still coasting, catching up, or a sleeve is mid-spring.
    var isBusy: Bool {
        abs(vitesse) > 0.02 || abs(scrollCible - scrollValeur) > 0.05
            || activeSprings.contains { abs(vits[$0]) > 1e-4 }
    }

    @discardableResult
    private func step() -> Bool {
        let n = count
        let prevValeur = scrollValeur
        scrollCible += vitesse
        vitesse *= VS.friction
        if abs(vitesse) < 0.05 { vitesse = 0 }
        clampScroll()
        scrollValeur += (scrollCible - scrollValeur) * 0.17

        var pick: Int? = nil
        if n > 0 {
            // Jitter is only ±2.4 against a 47-unit pitch. Only the two
            // nominal slots bracketing the focal point can be nearest.
            let lower = min(n - 1, max(0, Int(floor((sFocal - scrollValeur) / VS.pitch))))
            let upper = min(n - 1, lower + 1)
            var best = CGFloat.greatestFiniteMagnitude
            for i in lower...upper {
                let s = CGFloat(i) * VS.pitch + scrollValeur + variations[i].stepOffset
                let d = abs(s - sFocal)
                if d < best { best = d; pick = i }
            }
        }
        let chosenChanged = chosen != pick
        if chosenChanged { chosen = pick }

        var springs = false
        guard n > 0, pulls.count == n else {
            return chosenChanged || abs(scrollValeur - prevValeur) > 0.05 || abs(vitesse) > 0.02
        }
        if let pick { activeSprings.insert(pick) }
        // Keep every previously engaged sleeve until its return spring has
        // completely settled, including sleeves that have left the viewport.
        for i in activeSprings {
            if i == pick { engages[i] = true }
            else if engages[i] && pulls[i] >= VS.seuil { engages[i] = false }
            let sort = (i == pick) || engages[i]
            let k = sort ? VS.sortieK : VS.retourK
            let d = sort ? VS.sortieD : VS.retourD
            let p0 = pulls[i], v0 = vits[i]
            if reduceMotion {
                pulls[i] = sort ? 1 : 0
                vits[i] = 0
            } else {
                vits[i] = (vits[i] + ((sort ? 1 : 0) - pulls[i]) * k) * d
                pulls[i] += vits[i]
                if abs(vits[i]) < 1e-4 && abs(pulls[i] - (sort ? 1 : 0)) < 1e-4 {
                    pulls[i] = sort ? 1 : 0
                    vits[i] = 0
                }
            }
            if pulls[i] != p0 || vits[i] != v0 { springs = true }
            if i != pick && !engages[i] && pulls[i] == 0 && vits[i] == 0 {
                activeSprings.remove(i)
            }
        }
        return chosenChanged || springs || abs(scrollValeur - prevValeur) > 0.05 || abs(vitesse) > 0.02
    }

    func clampScroll() {
        let n = count
        guard n > 0 else { return }
        let minS = sFocal - CGFloat(n - 1) * VS.pitch
        let maxS = sFocal
        if scrollCible < minS {
            scrollCible = minS
            if vitesse < 0 { vitesse = 0 }
        } else if scrollCible > maxS {
            scrollCible = maxS
            if vitesse > 0 { vitesse = 0 }
        }
    }

    func recenterOnMiddle() {
        let n = count
        guard n > 0 else { return }
        let mid = n / 2
        let v = sFocal - CGFloat(mid) * VS.pitch
        scrollCible = v
        scrollValeur = v
        vitesse = 0
        clampScroll()
        scrollCible = scrollValeur
    }

    /// Resolve the entrance album before the first frame; only its pull animates.
    func positionInitially(on index: Int) {
        guard (0..<count).contains(index) else { return }
        vitesse = 0
        scrollCible = sFocal - CGFloat(index) * VS.pitch
        clampScroll()
        scrollValeur = scrollCible
        chosen = index
        if reduceMotion { step() }
        generation &+= 1
        wake()
    }

    /// Use the same catch-up and pull springs as a finger scroll.
    func focus(on index: Int) {
        guard (0..<count).contains(index) else { return }
        vitesse = 0
        scrollCible = sFocal - CGFloat(index) * VS.pitch
        clampScroll()
        if reduceMotion {
            scrollValeur = scrollCible
            step()
            generation &+= 1
        }
        wake()
    }

    func pull(_ i: Int) -> CGFloat {
        guard pulls.indices.contains(i) else { return 0 }
        return pulls[i]
    }

    func neighborPull(_ i: Int) -> CGFloat {
        let n = count
        guard n > 0 else { return 0 }
        func tire(_ j: Int) -> CGFloat {
            let k = ((j % n) + n) % n
            return pulls.indices.contains(k) ? pulls[k] : 0
        }
        let E = VS.entrainement
        return E[0] * tire(i) + E[1] * (tire(i - 1) + tire(i + 1)) + E[2] * (tire(i - 2) + tire(i + 2))
    }

    func noteCoastAtDown() {
        wasCoasting = abs(vitesse) > 1 || abs(scrollCible - scrollValeur) > 12
        vitesse = 0
        wake()
    }
}

struct HomeCrateStackView: View {
    let items: [MusicCollection]
    /// Identity belongs to the input snapshot, not to each engine-driven render.
    private let itemIDs: [String]
    var itemsRevision: Int = 0
    var coverSessionID: UUID
    var playbackSelection: CratePlaybackSelection? = nil
    var lastPlayedAlbum: CratePlaybackSelection? = nil
    @Binding var playbackFollow: CratePlaybackFollowState
    var browseRequest: CrateBrowseRequest? = nil
    var timelineScrubbing = false
    var isActive = true
    var titlesVisible = true
    var onInitialCrateSettled: () -> Void = {}
    var onFocus: ((MusicCollection) -> Void)? = nil
    /// 471: true while the file is dragging, coasting or mid-spring, so the
    /// full-screen wash can pause its blob timeline during a scroll.
    var onMotion: ((Bool) -> Void)? = nil
    let onOpen: (MusicCollection, CGRect) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var engine = VinyleCrateEngine()
    @State private var camera = VinyleCamera(width: 390, height: 640)
    /// 506: not @State — writing the moving booklet frame every scroll
    /// frame was invalidating this view a second time per tick.
    @State private var openTarget = CrateOpenTarget()
    @State private var dragging = false
    @State private var dragState = CrateDragState()
    @State private var didLayout = false
    @State private var didPositionInitialAlbum = false
    @State private var didObserveInitialMotion = false
    @State private var didReportInitialCrateSettled = false
    @State private var lastReportedBusy = false
    @State private var browseTargetID: String?
    @State private var appliedBrowseToken: UUID?

    init(items: [MusicCollection], itemsRevision: Int = 0, coverSessionID: UUID,
         playbackSelection: CratePlaybackSelection? = nil,
         lastPlayedAlbum: CratePlaybackSelection? = nil,
         playbackFollow: Binding<CratePlaybackFollowState>,
         browseRequest: CrateBrowseRequest? = nil, timelineScrubbing: Bool = false,
         isActive: Bool = true, titlesVisible: Bool = true,
         onInitialCrateSettled: @escaping () -> Void = {},
         onFocus: ((MusicCollection) -> Void)? = nil,
         onMotion: ((Bool) -> Void)? = nil,
         onOpen: @escaping (MusicCollection, CGRect) -> Void) {
        self.items = items
        self.itemIDs = items.map(\.id)
        self.itemsRevision = itemsRevision
        self.coverSessionID = coverSessionID
        self.playbackSelection = playbackSelection
        self.lastPlayedAlbum = lastPlayedAlbum
        self._playbackFollow = playbackFollow
        self.browseRequest = browseRequest
        self.timelineScrubbing = timelineScrubbing
        self.isActive = isActive
        self.titlesVisible = titlesVisible
        self.onInitialCrateSettled = onInitialCrateSettled
        self.onFocus = onFocus
        self.onMotion = onMotion
        self.onOpen = onOpen
    }

    private var count: Int { items.count }
    private var current: Int { engine.chosen ?? 0 }
    private var shouldRunEngine: Bool { isActive && scenePhase == .active }

    /// Match the renderer's initial camera and culling, including partially
    /// visible cases at the edges. The focused case gets first priority.
    static func initialArtworkIndices(count: Int, focusedIndex: Int, viewport: CGSize) -> [Int] {
        let camera = VinyleCamera(width: viewport.width, height: viewport.height)
        let scroll = camera.sampleFocal() - CGFloat(focusedIndex) * VS.pitch
        let worldHeight = VS.pochetteH
        let caseHeight = worldHeight * camera.base
        let caseWidth = caseHeight * JewelCase.caseWidth / JewelCase.caseHeight
        return VS.visibleIndices(count: count, scroll: scroll).filter { index in
            let variation = CrateVariation(index: index)
            let slot = CGFloat(index) * VS.pitch + scroll + variation.stepOffset
            guard slot > 1, slot < VS.total - 1 else { return false }
            if abs(index - focusedIndex) <= 2 { return true }
            let center = camera.project(SIMD3<Float>(Float(slot - VS.avant), Float(worldHeight / 2),
                                                     Float(variation.sideOffset)))
            let y = center.y + VS.rowLiftY
            return center.x >= -caseWidth && center.x <= viewport.width + caseWidth
                && y >= -caseHeight && y <= viewport.height + caseHeight
        }.sorted { abs($0 - focusedIndex) < abs($1 - focusedIndex) }
    }

    var body: some View {
        GeometryReader { g in
            let _ = engine.generation
            let poses = didLayout ? poses(in: g.size) : []
            let origin = g.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                ForEach(poses, id: \.index) { pose in
                    // bac.js never changes c.x during a pull; the depth buffer
                    // keeps occlusion along the fil. Sort 2D layers by fil `s`
                    // only, so a retracting sleeve goes back behind the two in
                    // front. Do not boost by pull — that is what cut through covers.
                    HomeCrateCase(collection: items[pose.index], pose: pose,
                                  coverSessionID: coverSessionID)
                        // Pitch exceeds twice the slot jitter, so this has
                        // exactly the same order without re-sorting each frame.
                        .zIndex(-Double(pose.index + 1))
                }
                if let focus = poses.first(where: { $0.index == engine.chosen }) {
                    Color.clear
                        .preference(key: CrateFocusFrameKey.self,
                                    value: focus.bounds.offsetBy(dx: origin.x, dy: origin.y))
                        .preference(key: CrateFocusQuadKey.self,
                                    value: CrateOpenQuad.booklet(face: focus.face, caseW: focus.caseW, origin: origin))
                        .allowsHitTesting(false)
                }
                if items.indices.contains(current) {
                    // Album title above the artist, 32pt under the tabs.
                    // A focus change replaces this whole pair immediately; only
                    // the first home reveal gets the separate visibility fade.
                    HomeCrateTitles(collection: items[current],
                                    width: g.size.width,
                                    height: g.size.height,
                                    visible: titlesVisible)
                        .id(items[current].id)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .contentShape(Rectangle())
            .highPriorityGesture(crateDrag)
            .onChange(of: engine.generation) { _, _ in reportMotion() }
            .onChange(of: dragging) { _, active in
                if !active { followPlayback() }
                reportMotion()
            }
            .onAppear {
                engine.reduceMotion = reduceMotion
                applySize(g.size)
                if shouldRunEngine { engine.start() }
                reportFocus()
            }
            .onDisappear {
                engine.stop()
                cancelCrateDrag()
                lastReportedBusy = false
                onMotion?(false)
            }
            .onChange(of: g.size) { _, size in applySize(size) }
        }
        .onPreferenceChange(CrateFocusFrameKey.self) { openTarget.frame = $0 }
        .onPreferenceChange(CrateFocusQuadKey.self) { openTarget.quad = $0 }
        .onChange(of: engine.chosen) { _, _ in
            reportFocus()
        }
        // 484: one selection haptic per focused album change, not per scroll frame.
        .sensoryFeedback(.selection, trigger: engine.chosen) { _, _ in
            !timelineScrubbing && browseTargetID == nil
        }
        .onChange(of: browseRequest) { _, _ in followBrowseRequest() }
        .onChange(of: timelineScrubbing) { _, _ in reportMotion() }
        .onChange(of: itemIDs) { _, _ in refreshItems() }
        .onChange(of: itemsRevision) { _, _ in refreshItems() }
        .onChange(of: playbackSelection) { _, _ in followPlayback() }
        .onChange(of: shouldRunEngine) { _, active in
            if active {
                engine.start()
                followPlayback()
                reportMotion()
            } else {
                cancelCrateDrag()
                engine.stop()
            }
        }
        .onChange(of: isActive) { _, active in
            guard active else { return }
            // The crate remains mounted beneath 收藏. Keep its follow record so
            // returning to the same song preserves the user's browsed position;
            // a song that changed while hidden still produces a new target below.
            followPlayback()
            reportFocus()
        }
        .onChange(of: reduceMotion) { _, v in
            engine.reduceMotion = v
            engine.wake()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L("打开专辑"))
        .accessibilityAction(.default) {
            guard isActive else { return }
            openCurrent()
        }
        .accessibilityAdjustableAction { direction in
            guard isActive else { return }
            switch direction {
            case .increment: jump(to: current + 1)
            case .decrement: jump(to: current - 1)
            @unknown default: break
            }
        }
    }

    private var accessLabel: String {
        guard items.indices.contains(current) else { return "" }
        return "\(items[current].title)，\(items[current].artist)"
    }

    private func applySize(_ size: CGSize) {
        let cam = VinyleCamera(width: size.width, height: size.height)
        camera = cam
        engine.sFocal = cam.sampleFocal()
        didLayout = true
        refreshItems()
    }

    private func refreshItems() {
        let retainedSelection = engine.prepare(ids: itemIDs)
        if !retainedSelection {
            // Cached data no longer contains the focused album. Resolve the
            // fresh entry from live playback, listening history, or the middle.
            didPositionInitialAlbum = false
            playbackFollow = CratePlaybackFollowState()
        }
        engine.clampScroll()
        positionInitialAlbum()
        followPlayback()
        reportFocus()
    }


    private func positionInitialAlbum() {
        guard didLayout, !didPositionInitialAlbum, !items.isEmpty else { return }
        let live = playbackFollow.target(for: playbackSelection, in: items, dragging: false)
        let index = live ?? lastPlayedAlbum?.index(in: items) ?? count / 2
        engine.positionInitially(on: index)
        didPositionInitialAlbum = true
        reportMotion()
        if reduceMotion { reportInitialCrateSettled() }
    }

    private func poses(in size: CGSize) -> [CratePose] {
        #if targetEnvironment(simulator)
        let profileStart = CrateScrollProfile.measuring ? CACurrentMediaTime() : 0
        defer { CrateScrollProfile.recordPose(since: profileStart) }
        #endif
        let cam = camera
        let n = count
        guard n > 0 else { return [] }
        // World height matches the original 200-unit sleeve so pitch 47 stays 1:1;
        // width and thickness follow our jewel-case aspect.
        let worldH = VS.pochetteH
        let worldW = worldH * JewelCase.caseWidth / JewelCase.caseHeight
        let worldT = worldH * JewelCase.caseDepth / JewelCase.caseHeight
        let caseH = worldH * cam.base
        let caseW = worldW * cam.base
        let thickness = worldT * cam.base
        var out: [CratePose] = []
        out.reserveCapacity(min(n, 64))
        for i in VS.visibleIndices(count: n, scroll: engine.scrollValeur) {
            let variation = engine.variation(i)
            let s = CGFloat(i) * VS.pitch + engine.scrollValeur + variation.stepOffset
            let visible = s > 1 && s < VS.total - 1
            guard visible else { continue }
            let x = s - VS.avant
            let ge = engine.neighborPull(i)
            let g = engine.pull(i)
            let lift = VS.pullLift * VS.smooth(0, 0.12, g)
            // World yaw as in bac.js; straighten eases the pulled case a little toward the camera.
            let yaw = Float((VS.yawBase + 45 * Double(g) * VS.straighten + variation.yaw) * .pi / 180)
            // groupe.position.set(c.x, C.h/2 + lift, ge * cote + alea.cote)
            let world = SIMD3<Float>(Float(x), Float(worldH / 2 + lift), Float(ge * VS.pullCote + variation.sideOffset))
            var screen = cam.project(world)
            screen.y += VS.rowLiftY
            if screen.x < -caseW || screen.x > size.width + caseW { continue }
            if screen.y < -caseH || screen.y > size.height + caseH { continue }
            let hw = Float(worldW / 2), hh = Float(worldH / 2), ht = Float(worldT / 2)
            let rotation = VinyleCamera.rotationYZX(yaw: yaw, lean: variation.lean)
            func corner(_ lx: Float, _ ly: Float, _ lz: Float) -> CGPoint {
                var p = cam.project(world + rotation.act(SIMD3<Float>(lx, ly, lz)))
                p.y += VS.rowLiftY
                return p
            }
            // Cover (+Z), right edge (+X) and left/back edge (−X, both strips'
            // x goes back −Z), bottom (−Y) and top (+Y). The left strip shares
            // topTL / botTL / topBL with the top and bottom so the edges meet.
            // Affine only (near-ortho).
            let faceTL = corner(-hw, hh, ht), faceTR = corner(hw, hh, ht), faceBL = corner(-hw, -hh, ht)
            // Shared vertices are projected once, then reused by adjoining
            // faces. All six affines and the original open bounds stay exact.
            let rightTL = faceTR, rightTR = corner(hw, hh, -ht), rightBL = corner(hw, -hh, ht)
            let leftTL = faceTL, leftTR = corner(-hw, hh, -ht), leftBL = faceBL
            let botTL = faceBL, botTR = rightBL, botBL = corner(-hw, -hh, -ht)
            let topTL = faceTL, topTR = faceTR, topBL = leftTR
            let face = VinyleCamera.affineMap(size: CGSize(width: caseW, height: caseH), tl: faceTL, tr: faceTR, bl: faceBL)
            let right = VinyleCamera.affineMap(size: CGSize(width: thickness, height: caseH), tl: rightTL, tr: rightTR, bl: rightBL)
            let left = VinyleCamera.affineMap(size: CGSize(width: thickness, height: caseH), tl: leftTL, tr: leftTR, bl: leftBL)
            let bottom = VinyleCamera.affineMap(size: CGSize(width: caseW, height: thickness), tl: botTL, tr: botTR, bl: botBL)
            let top = VinyleCamera.affineMap(size: CGSize(width: caseW, height: thickness), tl: topTL, tr: topTR, bl: topBL)
            // Back face (−Z): the tray of the jewel case, sharing the back-top
            // and back-bottom corners with the left, right, top and bottom edges.
            let backTL = leftTR, backTR = rightTR, backBL = botBL
            let back = VinyleCamera.affineMap(size: CGSize(width: caseW, height: caseH), tl: backTL, tr: backTR, bl: backBL)
            let backTopR = backTR
            let backBotL = backBL
            let xs = [faceTL.x, faceTR.x, faceBL.x, rightBL.x, leftTR.x, botBL.x, topBL.x, backTopR.x, backBotL.x]
            let ys = [faceTL.y, faceTR.y, faceBL.y, rightBL.y, leftTR.y, botBL.y, topBL.y, backTopR.y, backBotL.y]
            let bounds = CGRect(x: xs.min()!, y: ys.min()!,
                                width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            out.append(CratePose(index: i, s: s, visible: true, world: world,
                                 screen: screen, depth: cam.depth(world),
                                 caseW: caseW, caseH: caseH, thickness: thickness,
                                 face: face, right: right, left: left, back: back, bottom: bottom, top: top, bounds: bounds))
        }
        return out
    }

    private var crateDrag: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { v in
                if dragState.origin == nil {
                    dragState.origin = v.startLocation
                    dragState.scrollBase = engine.scrollCible
                    dragState.previousAlong = 0
                    dragState.lastAlongDelta = 0
                    dragState.lastTime = CACurrentMediaTime()
                    engine.noteCoastAtDown()
                    browseTargetID = nil
                    dragging = true
                    // Publish touch-down immediately, before an idle refresh task
                    // can commit during the next SwiftUI observation pass.
                    reportMotion()
                }
                let dx = v.translation.width
                let dy = v.translation.height
                let axis = camera.filAxis
                // entrees.js: along = (dx*ux + dy*uy) * drag; cible += along.
                let along = (dx * axis.dx + dy * axis.dy) * VS.drag
                let now = CACurrentMediaTime()
                let frames = max((now - dragState.lastTime) / VS.frameDt, 0.5)
                dragState.lastAlongDelta = (along - dragState.previousAlong) / CGFloat(frames)
                dragState.previousAlong = along
                dragState.lastTime = now
                engine.vitesse = 0
                engine.scrollCible = (dragState.scrollBase ?? engine.scrollCible) + along
                engine.clampScroll()
                engine.wake()
            }
            .onEnded { v in
                let travel = hypot(v.translation.width, v.translation.height)
                let axis = camera.filAxis
                if let base = dragState.scrollBase {
                    let along = (v.translation.width * axis.dx + v.translation.height * axis.dy) * VS.drag
                    engine.scrollCible = base + along
                    engine.clampScroll()
                }
                // entrees.js relacher: vitesse = last move's along * 1.6
                engine.vitesse = dragState.lastAlongDelta * 1.6
                let coasting = engine.wasCoasting
                dragState.origin = nil
                dragState.scrollBase = nil
                dragging = false
                dragState.lastAlongDelta = 0
                if travel < 10 {
                    engine.vitesse = 0
                    if !coasting { openCurrent() }
                }
                engine.wake()
            }
    }

    private func cancelCrateDrag() {
        dragging = false
        dragState.origin = nil
        dragState.scrollBase = nil
        dragState.lastAlongDelta = 0
    }

    private func jump(to index: Int) {
        guard count > 0 else { return }
        let i = min(max(index, 0), count - 1)
        engine.focus(on: i)
        reportMotion()
    }

    private func followPlayback() {
        guard isActive, didLayout, !timelineScrubbing,
              let index = playbackFollow.target(for: playbackSelection, in: items, dragging: dragging) else { return }
        engine.prepare(ids: items.map(\.id))
        engine.focus(on: index)
        reportMotion()
    }

    private func followBrowseRequest() {
        guard isActive, didLayout, !dragging,
              let request = browseRequest, appliedBrowseToken != request.token,
              let index = items.firstIndex(where: { $0.id == request.collectionID }) else { return }
        appliedBrowseToken = request.token
        browseTargetID = request.collectionID
        engine.focus(on: index)
        reportMotion()
    }

    private func openCurrent() {
        guard items.indices.contains(current) else { return }
        let c = items[current]
        // 478: fly from the on-screen booklet parallelogram, not the case AABB
        // treated as a flat CaseRow slot (that was the takeoff jump).
        if let quad = openTarget.quad {
            CrateOpenTakeoff.quad = quad
            onOpen(c, quad.start)
            return
        }
        var rect = openTarget.frame
        if rect.width < 8 || rect.height < 8 {
            let screen = UIScreen.main.bounds
            let w: CGFloat = 160
            let h = w * JewelCase.caseHeight / JewelCase.caseWidth
            rect = CGRect(x: screen.midX - w / 2, y: screen.midY - h / 2, width: w, height: h)
        }
        let k = rect.width / JewelCase.caseWidth
        let cover = CGRect(x: rect.minX + JewelCase.bookletLeft * k,
                           y: rect.minY + (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k,
                           width: JewelCase.bookletSize * k,
                           height: JewelCase.bookletSize * k)
        CrateOpenTakeoff.quad = nil
        onOpen(c, cover)
    }

    private func reportFocus() {
        guard items.indices.contains(current) else { return }
        onFocus?(items[current])
    }

    private func reportInitialCrateSettled() {
        guard !didReportInitialCrateSettled else { return }
        didReportInitialCrateSettled = true
        Task { @MainActor in
            await Task.yield()
            onInitialCrateSettled()
        }
    }

    private func reportMotion() {
        let busy = dragging || timelineScrubbing || engine.isBusy
        if !busy { browseTargetID = nil }
        if !didReportInitialCrateSettled {
            if busy {
                didObserveInitialMotion = true
            } else if didObserveInitialMotion {
                reportInitialCrateSettled()
            }
        }
        guard busy != lastReportedBusy else { return }
        lastReportedBusy = busy
        onMotion?(busy)
    }
}

/// 506: holds the focused booklet rect/quad for takeoff without a SwiftUI
/// @State write on every scroll frame.
private final class CrateOpenTarget {
    var frame: CGRect = .zero
    var quad: CrateOpenQuad? = nil
}

/// Touch bookkeeping is consumed by the engine, not by the view layout.
/// Only drag start/end invalidate SwiftUI; position publishes at display rate.
private final class CrateDragState {
    var origin: CGPoint?
    var scrollBase: CGFloat?
    var lastAlongDelta: CGFloat = 0
    var previousAlong: CGFloat = 0
    var lastTime: CFTimeInterval = 0
}

/// 506: title chrome only depends on the focused album and the crate size.
private struct HomeCrateTitles: View, Equatable {
    let collection: MusicCollection
    let width: CGFloat
    let height: CGFloat
    let visible: Bool
    @State private var theme = DetailTheme.onColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct ThemeRequest: Equatable {
        let id: String
        let artwork: Artwork?
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.collection.id == rhs.collection.id
            && lhs.collection.title == rhs.collection.title
            && lhs.collection.artist == rhs.collection.artist
            && lhs.collection.artwork == rhs.collection.artwork
            && lhs.width == rhs.width && lhs.height == rhs.height && lhs.visible == rhs.visible
    }

    var body: some View {
        let _ = CrateScrollProfile.record("titles")
        VStack(spacing: 4) {
            // Hard cut: the focused album's name / artist replace each other with no word float.
            Text(collection.title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(collection.artist)
                .font(.system(size: 12))
                .foregroundStyle(theme.dim)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, DS.contentInset)
        // 480: back under the 关注/收藏 tabs, 32pt below the tab bar
        // (the crate GeometryReader already starts under that bar).
        .padding(.top, 32)
        .frame(width: width, height: height, alignment: .top)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(!visible)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: visible)
        .task(id: ThemeRequest(id: collection.id, artwork: collection.artwork)) { await loadTheme() }
    }

    /// Same Apple hue, 92% perceptual lightness and secondary opacity as detail.
    /// Sampling only happens on album/artwork changes, never on scroll frames.
    private func loadTheme() async {
        guard !Task.isCancelled else { return }
        if let (ink, _) = PlayheadColor.inkRGB(for: collection) {
            theme = .tinted(ThemeColor.color(ThemeColor.uniformPlaybackInk(ink)))
            return
        }
        if let image = OfficialCoverStore.shared.cachedImage(for: collection.officialQuery.id) {
            await applyCoverTheme(image)
            return
        }
        theme = .onColor
        var image = ArtworkCache.shared.preview(for: collection.artwork)
        if image == nil, let url = collection.artwork?.url(width: 160, height: 160),
           ["http", "https", "vinyl-demo"].contains(url.scheme ?? "") {
            image = await ArtworkCache.shared.image(for: url, pixelSize: 160)
        }
        guard !Task.isCancelled else { return }
        if let image { await applyCoverTheme(image) }
        // The case may replace its Apple image with official artwork later.
        // Reuse that lookup so the fallback hue follows the final displayed cover.
        guard !Task.isCancelled,
              let official = await OfficialCoverStore.shared.image(for: collection.officialQuery, pixelSize: 160),
              !Task.isCancelled else { return }
        await applyCoverTheme(official)
    }

    private func applyCoverTheme(_ image: UIImage) async {
        guard let cg = image.cgImage else { return }
        let sampled = await Task.detached(priority: .utility) { ThemeColor.fromCoverPixels(cg) }.value
        guard !Task.isCancelled else { return }
        theme = sampled.map { .tinted(ThemeColor.color(ThemeColor.uniformPlaybackInk($0))) } ?? .onColor
    }
}

private enum HomeCrateCoverSource: Hashable {
    case official
    case apple(URL)
    case local
    case placeholder
}

/// Keeps a browsing pass on the first source selected for each CD. A later
/// official-cover download can warm the next visit, but never replaces a cover
/// already shown in the active crate.
final class HomeCrateCoverSession: @unchecked Sendable {
    static let shared = HomeCrateCoverSession()

    private let lock = NSLock()
    private var activeSessionID: UUID?
    private var eligibleOfficialIDs = Set<String>()
    private var sources = [String: HomeCrateCoverSource]()

    private init() {}

    func begin(id: UUID, collections: [MusicCollection]) {
        let eligible = Set(collections.compactMap { collection in
            OfficialCoverStore.shared.cachedImage(for: collection.officialQuery.id) == nil ? nil : collection.id
        })
        lock.withLock {
            activeSessionID = id
            eligibleOfficialIDs = eligible
            sources.removeAll()
        }
    }

    fileprivate func source(for collection: MusicCollection, sessionID: UUID) -> HomeCrateCoverSource {
        if let existing = lock.withLock({ () -> HomeCrateCoverSource? in
            guard activeSessionID == sessionID else { return nil }
            return sources[collection.id]
        }) {
            return existing
        }
        let resolved: HomeCrateCoverSource
        if lock.withLock({ activeSessionID == sessionID && eligibleOfficialIDs.contains(collection.id) }) {
            resolved = .official
        } else if let artwork = collection.artwork,
                  let url = artwork.url(width: ArtworkCache.homeCrateCoverPixelSize,
                                        height: ArtworkCache.homeCrateCoverPixelSize),
                  ["http", "https", "vinyl-demo"].contains(url.scheme ?? "") {
            resolved = .apple(url)
        } else if collection.artwork != nil {
            resolved = .local
        } else {
            resolved = .placeholder
        }
        lock.withLock {
            guard activeSessionID == sessionID else { return }
            sources[collection.id] = resolved
        }
        return resolved
    }
}

/// One jewel case as all six faces of the real-depth box: front cover, back
/// tray, left and right vertical edges, top and bottom. Affine only.
private struct HomeCrateCase: View {
    let collection: MusicCollection
    let pose: CratePose
    var coverSessionID: UUID

    var body: some View {
        let _ = CrateScrollProfile.record("case")
        let w = pose.caseW, h = pose.caseH, d = pose.thickness
        let spine = CaseEdgeStyle.spine(collection)
        // Camera sits in −X / +Z, yaw −90° sends the case's right face (+X)
        // toward +Z — that vertical side is the nearest face, not the
        // horizontal bottom, and not the cover (which faces −X).
        // 478 put the cover in front of every edge, so it hid the nearest
        // vertical side. 479 keeps that upright side in front, and tucks the
        // horizontal bottom behind both it and the cover so the black lip
        // cannot sit on the bottom of the nearest vertical face or on the art.
        // Thickness and affines are unchanged; only painter / CA z-order.
        // 506: the cover compositingGroup is a stable Equatable child, so a
        // pose change only updates projectionEffect — not artwork / grain / chrome.
        return ZStack(alignment: .topLeading) {
            JewelCase.trayColor
                .overlay(Color.black.opacity(0.18))
                .frame(width: w, height: h)
                .projectionEffect(ProjectionTransform(Self.withZ(pose.back, -2)))
                .zIndex(0)
            CaseEdgeStyle.right(spine: spine)
                .frame(width: d, height: h)
                .projectionEffect(ProjectionTransform(Self.withZ(pose.left, -1)))
                .zIndex(1)
            CaseEdgeStyle.bottom
                .frame(width: w, height: d)
                .projectionEffect(ProjectionTransform(Self.withZ(pose.bottom, -2)))
                .zIndex(2)
            HomeCrateCoverFace(collection: collection, width: w, height: h, coverSessionID: coverSessionID)
                .id("\(collection.id)|\(coverSessionID.uuidString)")
                .projectionEffect(ProjectionTransform(pose.face))
                .zIndex(3)
            // 469: reuse the existing bottom-edge section (same transparency),
            // just posed as the top face — no separate invented top gradient.
            CaseEdgeStyle.bottom
                .frame(width: w, height: d)
                .projectionEffect(ProjectionTransform(Self.withZ(pose.top, 1)))
                .zIndex(4)
            CaseEdgeStyle.right(spine: spine)
                .frame(width: d, height: h)
                .projectionEffect(ProjectionTransform(Self.withZ(pose.right, 2)))
                .zIndex(5)
        }
        .frame(width: 0, height: 0, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// tz only — m34 stays 0, so screen position and thickness do not change.
    private static func withZ(_ t: CATransform3D, _ z: CGFloat) -> CATransform3D {
        var t = t
        t.m43 = z
        return t
    }
}

/// Cover + jewel chrome + grain, isolated from the per-frame pose.
private struct HomeCrateCoverFace: View, Equatable {
    let collection: MusicCollection
    let width: CGFloat
    let height: CGFloat
    let coverSessionID: UUID
    @Environment(\.scenePhase) private var scenePhase
    @State private var source: HomeCrateCoverSource
    @State private var displayedArtwork: UIImage?

    init(collection: MusicCollection, width: CGFloat, height: CGFloat, coverSessionID: UUID) {
        self.collection = collection
        self.width = width
        self.height = height
        self.coverSessionID = coverSessionID
        let source = HomeCrateCoverSession.shared.source(for: collection, sessionID: coverSessionID)
        _source = State(initialValue: source)
        _displayedArtwork = State(initialValue: Self.cachedArtwork(for: source, collection: collection))
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.collection.id == rhs.collection.id
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.coverSessionID == rhs.coverSessionID
            && lhs.collection.artwork?.url(width: 1, height: 1) == rhs.collection.artwork?.url(width: 1, height: 1)
            && lhs.collection.officialQuery.id == rhs.collection.officialQuery.id
    }

    var body: some View {
        let _ = CrateScrollProfile.record("cover")
        let bookletSide = width / JewelCase.caseWidth * JewelCase.bookletSize
        JewelCaseCell(cover: Group {
            if let displayedArtwork {
                Image(uiImage: displayedArtwork)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            } else if let artwork = collection.artwork {
                ArtworkImage(artwork, width: bookletSide, height: bookletSide)
            } else {
                Rectangle().fill(DS.paper)
            }
        }
        .frame(width: bookletSide, height: bookletSide)
        .clipped()
        .overlay { PaperGrainOverlay() },
                      large: true)
            .frame(width: width, height: height)
            .compositingGroup()
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await loadMissingArtwork()
            }
    }

    private func loadMissingArtwork() async {
        guard displayedArtwork == nil, !Task.isCancelled else { return }
        let pixelSize = ArtworkCache.homeCrateCoverPixelSize
        let image: UIImage?
        switch source {
        case let .apple(url):
            image = await ArtworkCache.shared.homeCrateImage(for: url, pixelSize: pixelSize)
        case .official:
            await OfficialCoverStore.shared.warmCached([collection.officialQuery], pixelSize: pixelSize)
            guard !Task.isCancelled else { return }
            if let cached = OfficialCoverStore.shared.cachedImage(for: collection.officialQuery.id,
                                                                  pixelSize: pixelSize) {
                image = cached
            } else if let url = collection.artwork?.url(width: pixelSize, height: pixelSize),
                      ["http", "https", "vinyl-demo"].contains(url.scheme ?? "") {
                image = await ArtworkCache.shared.homeCrateImage(for: url, pixelSize: pixelSize)
            } else {
                image = nil
            }
        case .local, .placeholder:
            return
        }
        guard let image, !Task.isCancelled, displayedArtwork == nil else { return }
        displayedArtwork = image
    }

    private static func cachedArtwork(for source: HomeCrateCoverSource,
                                      collection: MusicCollection) -> UIImage? {
        switch source {
        case .official:
            return OfficialCoverStore.shared.cachedImage(for: collection.officialQuery.id)
        case let .apple(url):
            return ArtworkCache.shared.cached(for: url, pixelSize: ArtworkCache.homeCrateCoverPixelSize)
                ?? ArtworkCache.shared.cachedPreview(for: url)
        case .local, .placeholder:
            return nil
        }
    }
}

/// Opt-in, simulator-only comparison with the same 240-album localhost fixture.
/// Launch with --profile-grid --profile-crate -homeVinyleCratePreview YES.
/// The first eight seconds warm the same path; the next twelve are measured.
@MainActor private enum CrateScrollProfile {
    static func record(_ name: String) {
        #if targetEnvironment(simulator)
        guard measuring else { return }
        bodies[name, default: 0] += 1
        #endif
    }

    #if targetEnvironment(simulator)
    static let enabled = ProcessInfo.processInfo.arguments.contains("--profile-crate")
    static var measuring = false
    private static var started: Double = 0
    private static var previous: Double = 0
    private static var cpu: Double = 0
    private static var finished = false
    private static var samples: [Double] = []
    private static var budgets: [Double] = []
    private static var poseTimes: [Double] = []
    private static var bodies: [String: Int] = [:]

    static func recordPose(since start: Double) {
        guard start > 0 else { return }
        poseTimes.append(CACurrentMediaTime() - start)
    }

    static func tick(_ link: CADisplayLink, engine: VinyleCrateEngine, count: Int) {
        guard enabled, !finished, count > 0 else { return }
        let now = CACurrentMediaTime()
        if started == 0 { started = now }
        let elapsed = now - started
        // Same middle 36 albums in both directions; never hits a library end.
        engine.scrollCible = engine.sFocal - CGFloat(count / 2) * VS.pitch
            + CGFloat(sin(elapsed * .pi / 3)) * min(18, CGFloat(count - 1) / 2) * VS.pitch
        engine.vitesse = 0
        engine.clampScroll()
        guard elapsed >= 8 else { return }
        if !measuring {
            measuring = true
            previous = now
            cpu = DiscProfile.threadCPU()
            GridScrollProfile.viewUpdates = [:]
            GridScrollProfile.measuring = true
            return
        }
        samples.append(now - previous)
        budgets.append(link.targetTimestamp - link.timestamp)
        previous = now
        guard elapsed >= 20 else { return }
        let cpuSeconds = DiscProfile.threadCPU() - cpu
        measuring = false
        finished = true
        GridScrollProfile.measuring = false
        let seconds = samples.reduce(0, +)
        let sorted = samples.sorted()
        let budget = budgets.sorted()[budgets.count / 2]
        let poses = poseTimes.sorted()
        let result: [String: Any] = [
            "seconds": seconds, "callbacks": samples.count,
            "callbackFPS": Double(samples.count) / seconds,
            "frameBudgetMS": budget * 1000,
            "p95CallbackMS": sorted[Int(Double(sorted.count - 1) * 0.95)] * 1000,
            "lateCallbackPercent": Double(samples.filter { $0 > budget * 1.5 }.count) / Double(samples.count) * 100,
            "mainThreadCPUPercent": cpuSeconds / seconds * 100,
            "poseCalls": poses.count, "poseTotalMS": poses.reduce(0, +) * 1000,
            "poseP95MS": poses.isEmpty ? 0 : poses[Int(Double(poses.count - 1) * 0.95)] * 1000,
            "viewBodies": bodies, "artworkBodies": GridScrollProfile.viewUpdates,
            "collectionCount": count,
            "note": "Simulator CADisplayLink scheduling and CPU proxy; not device compositor FPS."
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]) {
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            try? data.write(to: documents.appendingPathComponent("crate-profile.json"), options: .atomic)
            print("[perf-crate] \(String(decoding: data, as: UTF8.self))")
        }
    }
    #endif
}

/// 474: crate-preview wash. While the file is moving the colour stays put
/// (no retarget on each sleeve). After it settles, cross-fade with the
/// existing 1.0s easeInOut onto the focused album. Playback-page backdrop
/// and all other motion are unchanged.
struct CrateLaggedWash: View {
    let collection: MusicCollection?
    var busy: Bool
    var reduceMotion: Bool

    /// The colour locked on screen when a scroll starts. The only other
    /// colour that may appear is `to`, after the file has settled.
    @State private var from: MusicCollection?
    /// Frozen mid-fade target, only if a scroll interrupted a transition.
    @State private var mid: MusicCollection?
    @State private var midBlend: Double = 0
    /// The album we fade to after settle — never an in-between album.
    @State private var to: MusicCollection?
    @State private var blend: Double = 1
    @State private var isFading = false
    @State private var didSnap = false
    @State private var settleTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            ForEach(layers, id: \.id) { c in
                wash(c, drifting: drifting && c.id == solidID)
                    // Keep backdrop internals from inheriting the blend
                    // animation (that was flashing other colours mid-fade).
                    .transaction { txn in
                        txn.animation = nil
                        txn.disablesAnimations = true
                    }
                    .opacity(opacity(for: c.id))
                    .zIndex(zIndex(for: c.id))
            }
        }
        .onAppear {
            if !didSnap {
                snap(to: collection)
                didSnap = true
            }
        }
        .onChange(of: collection?.id) { _, _ in
            if busy {
                if let c = collection { AlbumColorBackdrop.prefetch(c) }
                return
            }
            if !isFading { scheduleSettle() }
        }
        .onChange(of: busy) { _, now in
            if now {
                freezeDisplayed()
            } else {
                scheduleSettle()
            }
        }
        .onDisappear {
            settleTask?.cancel()
            settleTask = nil
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Bottom = locked from-colour; optional frozen mid layer; top = settle target.
    private var layers: [MusicCollection] {
        var out: [MusicCollection] = []
        if let from { out.append(from) }
        if let mid, mid.id != from?.id { out.append(mid) }
        if let to, to.id != from?.id, to.id != mid?.id { out.append(to) }
        return out
    }

    private var solidID: String? { from?.id }
    private var drifting: Bool { !busy && !isFading && mid == nil && (to == nil || to?.id == from?.id) }

    private func opacity(for id: String) -> Double {
        if id == to?.id { return blend }
        if id == mid?.id { return midBlend }
        return 1
    }

    private func zIndex(for id: String) -> Double {
        if id == to?.id { return 2 }
        if id == mid?.id { return 1 }
        return 0
    }

    @ViewBuilder private func wash(_ c: MusicCollection, drifting: Bool) -> some View {
        AlbumColorBackdrop(key: c.id,
                           collection: c,
                           coverName: "",
                           animate: drifting && !reduceMotion,
                           videoActive: false,
                           ignoreEdges: .all,
                           crateWash: true)
    }

    private func snap(to c: MusicCollection?) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            from = c
            mid = nil
            midBlend = 0
            to = c
            blend = 1
            isFading = false
        }
    }

    /// Keep whatever is already on screen. Do not snap a mid-fade to either
    /// end — that flash was showing a third colour. Just stop the animation.
    private func freezeDisplayed() {
        settleTask?.cancel()
        settleTask = nil
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            if isFading, let dest = to, dest.id != from?.id, blend > 0.02, blend < 0.99 {
                mid = dest
                midBlend = blend
            }
            to = nil
            blend = 1
            isFading = false
        }
    }

    private func scheduleSettle() {
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            // A brief pause mid-flick must not start a fade through another album.
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, !busy else { return }
            if let c = collection { AlbumColorBackdrop.prefetch(c) }
            await fade(to: collection)
        }
    }

    @MainActor
    private func fade(to next: MusicCollection?) async {
        guard let next else { snap(to: nil); return }
        if reduceMotion {
            snap(to: next)
            return
        }
        // Already on this colour (solid, or an interrupted fade that was heading here).
        if next.id == from?.id && mid == nil {
            snap(to: next)
            return
        }
        if next.id == mid?.id, mid != nil {
            isFading = true
            withAnimation(Self.fade) { midBlend = 1 }
            settleTask?.cancel()
            settleTask = Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                promote(mid)
            }
            return
        }
        AlbumColorBackdrop.prefetch(next)
        for _ in 0..<25 {
            if AlbumColorBackdrop.isReady(next) || Task.isCancelled || busy { break }
            try? await Task.sleep(for: .milliseconds(16))
        }
        guard !Task.isCancelled, !busy else { return }
        if next.id == from?.id && mid == nil { return }
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            to = next
            blend = 0
            isFading = true
        }
        withAnimation(Self.fade) { blend = 1 }
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            promote(next)
        }
    }

    /// The finished target becomes the only layer, keeping the same view id
    /// so the colour does not reload and flash.
    private func promote(_ c: MusicCollection?) {
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            from = c
            mid = nil
            midBlend = 0
            to = c
            blend = 1
            isFading = false
        }
    }

    /// Same settle curve already used by 472 — duration and easing unchanged.
    private static let fade: Animation = .easeInOut(duration: 1.0)
}
