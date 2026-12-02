import SwiftUI
import QuartzCore
import CoreMotion
import MusicKit

/// 黑胶唱片。t392u / Build 211：外观移植自 Podium（https://github.com/mateuszlomni/podium,
/// Podium/Views/VinylView.swift，MIT License，Copyright (c) 2026 Podium contributors，见 THIRD_PARTY_NOTICES.md）：
/// 纯色近黑盘面 Color(white: 0.05) + 26 道细沟槽（每第 5 道稍亮）+ 圆形封面标签 + 小深色主轴孔，
/// 上面叠一层不随盘转的锥形反光（AngularGradient，-30°），外加较重的软投影。
/// 尺寸 / 旋转角 / 标签尺寸（DS.discLabel）/ 所有动画保持不变：只替换绘制。
struct VinylDiscView: View {
    let angle: Angle
    var pull: CGFloat = 0
    var coverName: String = DS.coverName(AlbumData.featuredIndex)
    var artwork: Artwork? = nil
    /// t204u：与首页格子 / 飞行封面同一张（官方封面优先）
    var official: OfficialCoverQuery? = nil
    var snapshot: MiniArtworkSnapshot? = nil
    /// t397u: when set, the disc drives its own rotation (TimelineView scoped to the rotating face only), so the
    /// per-frame work is one rotationEffect instead of re-evaluating the whole detail sleeve every frame. `angle` is ignored.
    var spinClock: DiscSpinClock? = nil

    /// Podium AppTheme.background — 主轴孔颜色
    static let holeColor = Color(red: 0.025, green: 0.03, blue: 0.04)
    /// t292: the settings footer record has no drop shadow
    var showsShadow: Bool = true

    var body: some View {
        let _ = DiscProfile.count("VinylDiscView.body")
        ZStack {
            // t397u: the shadow is cast by a static disc-sized circle under the face (same silhouette: the face is an
            // opaque circle of the same size) — the rotating layer no longer feeds the shadow pass
            Circle()
                .fill(Color(white: 0.05))
                .shadow(color: .black.opacity(showsShadow ? Double(0.35 + 0.20 * pull) : 0),
                        radius: 18 + 8 * pull, y: 8 + 6 * pull)

            // ① 随盘旋转：盘面 + 沟槽（静态 Canvas）+ 标签 + 主轴孔 —— t397u: Equatable face, skipped while only the angle changes
            if let spinClock {
                // 343 perf: 60 Hz cap (45°/s spin = 0.75° per frame)
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: spinClock.paused)) { tl in
                    let a = Self.shown(spinClock.angle(tl.date), pull: pull)
                    face.rotationEffect(.degrees(a))
                        .onChange(of: a, initial: true) { _, v in spinClock.onAngle(v) }
                }
            } else {
                face.rotationEffect(.degrees(Self.shown(angle.degrees, pull: pull)))
            }

            // ② Podium：反光固定不动，唱片在其下转动
            Circle()
                .fill(AngularGradient(colors: [.clear, .white.opacity(0.07), .clear, .clear, .white.opacity(0.05), .clear],
                                      center: .center, angle: .degrees(-30)))
                .allowsHitTesting(false)
        }
        .frame(width: DS.disc, height: DS.disc)
        // Podium 投影 black 0.55 / r26 / y14；这里在抽出（pull = 1）时达到 Podium 值，收在封套里时更轻（见上方静态圆）
    }

    /// t580u: while the disc sits in the sleeve (pull 0) the label seen through the hole stays upright;
    /// it turns into its spin angle as the disc slides out (pull 0 → 1), so there is no jump.
    static func shown(_ degrees: Double, pull: CGFloat) -> Double {
        let k = Double(min(1, max(0, pull)))
        guard k > 0 else { return 0 }
        return degrees.truncatingRemainder(dividingBy: 360) * k
    }

    private var face: some View {
        DiscFace(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot).equatable()
    }
}

/// t397u: time source for a self-spinning disc (detail page). `angle(date)` is evaluated only inside the disc's TimelineView.
struct DiscSpinClock {
    var paused: Bool
    var angle: (Date) -> Double
    var onAngle: (Double) -> Void = { _ in }
}

/// t397u: the rotating part of the disc (grooves + label + spindle hole), Equatable so a new angle never re-evaluates it.
struct DiscFace: View, Equatable {
    var coverName: String
    var artwork: Artwork?
    var official: OfficialCoverQuery?
    var snapshot: MiniArtworkSnapshot?
    /// Mini player hides only the label during a flight; grooves and the spindle stay.
    var showsLabel: Bool = true
    var labelKey: String? = nil
    var onResolved: ((MiniArtworkSnapshot) -> Void)? = nil
    var animatesOfficial: Bool = true
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.coverName == rhs.coverName && lhs.artwork == rhs.artwork && lhs.official == rhs.official
            && lhs.snapshot?.cacheKey == rhs.snapshot?.cacheKey && lhs.snapshot?.image === rhs.snapshot?.image
            && lhs.showsLabel == rhs.showsLabel && lhs.labelKey == rhs.labelKey
            && lhs.animatesOfficial == rhs.animatesOfficial
    }
    var body: some View {
        let _ = DiscProfile.count("DiscFace.body")
        ZStack {
            VinylGrooves().equatable()
            if showsLabel {
                DiscLabel(coverName: coverName, artwork: artwork, official: official, size: DS.discLabel,
                          snapshot: snapshot, key: labelKey, onResolved: onResolved, animatesOfficial: animatesOfficial)
            }
            Circle()
                .fill(VinylDiscView.holeColor)
                .frame(width: DS.disc * 0.022, height: DS.disc * 0.022)
        }
        .clipShape(Circle())
    }
}

/// Podium 盘面 + 沟槽，一次性画在静态 Canvas 里：26 道 1pt 同心环，
/// 半径 = side/2 − side·(0.05 + i·0.012)，每第 5 道 white 0.07，其余 white 0.03。
struct VinylGrooves: View, Equatable {
    /// Default 1pt stroke, matching the detail disc. The mini bar scales the whole face instead of thinning the rings.
    var lineWidth: CGFloat = 1
    static func == (a: VinylGrooves, b: VinylGrooves) -> Bool { a.lineWidth == b.lineWidth }
    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            context.fill(Path(ellipseIn: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)),
                         with: .color(Color(white: 0.05)))
            for i in 0..<26 {
                let r = side / 2 - side * (0.05 + CGFloat(i) * 0.012)
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(Path(ellipseIn: rect),
                               with: .color(.white.opacity(i.isMultiple(of: 5) ? 0.07 : 0.03)),
                               lineWidth: lineWidth)
            }
        }
    }
}

/// 唱片中心标签：封面等比填充（scaledToFill）后裁成正圆，不拉伸。
struct DiscLabel: View {
    var coverName: String
    var artwork: Artwork? = nil
    /// t204u：与首页格子 / 飞行封面同一张（官方封面优先）
    var official: OfficialCoverQuery? = nil
    let size: CGFloat
    var snapshot: MiniArtworkSnapshot? = nil
    /// Mini player only: identity for the 0.25s cover crossfade. Nil on the detail disc.
    var key: String? = nil
    var onResolved: ((MiniArtworkSnapshot) -> Void)? = nil
    var animatesOfficial: Bool = true
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let _ = DiscProfile.count("DiscLabel.body")
        let art = Group {
            if let snapshot {
                snapshot.content
            } else if artwork != nil || official != nil {
                ArtworkFill(artwork: artwork, render: 160, official: official,
                            animatesOfficial: animatesOfficial, onResolved: { image in
                    guard let onResolved else { return }
                    var resolved = MiniArtworkSnapshot(coverName: coverName, artwork: artwork,
                                                       official: official, scale: displayScale)
                    resolved.image = image
                    onResolved(resolved)
                })
            } else {
                Image(coverName)
                    .resizable()
                    .scaledToFill()
                    .onAppear { reportAsset() }
                    .onChange(of: coverName) { _, _ in reportAsset() }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        if let key {
            art
                .id(snapshot?.cacheKey ?? key)
                .transition(.opacity)
                .animation(snapshot == nil ? .easeInOut(duration: 0.25) : nil, value: key)
        } else {
            art
        }
    }

    private func reportAsset() {
        onResolved?(MiniArtworkSnapshot(coverName: coverName, artwork: nil, official: nil, scale: displayScale))
    }
}

/// 封套中心圆孔后的「星球」：静止为蓝色星空，抽出唱片后变为黑白半月（原片 f52–f91）。
struct PlanetView: View {
    let moon: CGFloat
    var isBack = false

    var body: some View {
        ZStack {
            Image(isBack ? "planet_back" : "planet")
                .resizable()
            Circle()
                .fill(LinearGradient(stops: [
                    .init(color: Color(hex: 0xF0EBE0), location: 0),
                    .init(color: Color(hex: 0xF0EBE0), location: 0.5),
                    .init(color: Color(hex: 0x0A0A0C), location: 0.5),
                    .init(color: Color(hex: 0x0A0A0C), location: 1)
                ], startPoint: .leading, endPoint: .trailing))
                .opacity(Double(moon))
        }
        .clipShape(Circle())
        .overlay(Circle().stroke(.white.opacity(0.12), lineWidth: 1))
    }
}

/// 封套 + 唱片的完整组合动效。自身尺寸固定为 sleeve×sleeve（306），位置由父视图决定。
/// 层次（从下到上）：唱片 → 圆孔星球 → 挖孔封套。
struct SleeveArtwork: View, Animatable {
    /// 封套图：默认原片挖孔素材；点其它专辑时传入该封面，用同一比例的遮罩挖孔
    var coverName: String = "sleeve_cutout"
    /// 真实 Apple Music 封面；有值时替代 coverName 位图，同一套挖孔遮罩。
    var artwork: Artwork? = nil
    /// t204u：与首页格子 / 飞行封面同一张（官方封面优先）
    var official: OfficialCoverQuery? = nil
    var snapshot: MiniArtworkSnapshot? = nil
    var pull: CGFloat
    var flip: Double
    let spin: Angle
    /// t397u: detail page passes its spin clock here; the disc rotates itself (see VinylDiscView.spinClock)
    var spinClock: DiscSpinClock? = nil
    /// 页面宽度：用来让「抽出状态的封套 + 露出的唱片」整体落在左右 DS.contentInset 之内
    var pageWidth: CGFloat = 402
    /// t356u: lyrics merge / flip keeps the sleeve at its pulled-out size (0.85) instead of growing back to 1.0
    var holdPulledScale = false
    var onCoverResolved: ((UIImage?) -> Void)? = nil
    @Environment(\.crateCase) private var crateCase   // 313
    var animatableData: AnimatablePair<CGFloat, Double> {
        get { AnimatablePair(pull, flip) }
        set { pull = newValue.first; flip = newValue.second }
    }

    /// t360u: on-screen rect of the pulled-out sleeve (pull = 1, scale 0.85) in this view's own DS.sleeve × DS.sleeve
    /// frame coordinates (frame centred on the page). 402pt page → x -27…233.1, y 22.95…283.05 (screen x 21…281.1).
    static func pulledSleeveRect(pageWidth: CGFloat) -> CGRect {
        let side = DS.sleeve * (1 - DS.pullScale)
        let restLeft = (pageWidth - DS.sleeve) / 2
        let pullX = restLeft + DS.sleeve * DS.pullScale / 2 - DS.contentInset
        let inset = DS.sleeve * DS.pullScale / 2
        return CGRect(x: inset - pullX, y: inset, width: side, height: side)
    }

    /// t361u: on-screen sleeve rect for any pull (same formulas as body: scale 1 - pullScale·pull, or 0.85 when held;
    /// centre shifted by -sleevePullX·pull). Linear in pull, so an offset/frame driven by it under the same
    /// transaction moves exactly with the sleeve. pull 1 → x -27…233.1; pull 0 + hold → x 22.95…283.05 = screen 70.95…331.05 (402pt page).
    static func sleeveRect(pageWidth: CGFloat, pull: CGFloat, hold: Bool) -> CGRect {
        let scale = hold ? 1 - DS.pullScale : 1 - DS.pullScale * pull
        let side = DS.sleeve * scale
        let restLeft = (pageWidth - DS.sleeve) / 2
        let pullX = restLeft + DS.sleeve * DS.pullScale / 2 - DS.contentInset
        let inset = (DS.sleeve - side) / 2
        return CGRect(x: inset - pullX * pull, y: inset, width: side, height: side)
    }

    private var discInset: CGFloat { (DS.sleeve - DS.disc) / 2 }
    private var sleeveRestLeft: CGFloat { (pageWidth - DS.sleeve) / 2 }
    /// 抽出时封套左移量：缩放后的封套左缘正好落在 contentInset
    private var sleevePullX: CGFloat { sleeveRestLeft + DS.sleeve * DS.pullScale / 2 - DS.contentInset }
    /// 抽出时唱片右移量：唱片右缘正好落在 pageWidth - contentInset
    private var discPullX: CGFloat { (pageWidth - DS.contentInset) - (sleeveRestLeft + discInset + DS.disc) }

    var body: some View {
        let _ = DiscProfile.count("SleeveArtwork.body")
        let _ = FlipProbe.note(flip, pull)
        Group { if crateCase { caseBody } else {   // 315: jewel case (every detail entry)
        ZStack(alignment: .topLeading) {
            // 唱片在封套之后，抽出时向右位移并旋转
            VinylDiscView(angle: spin, pull: pull, coverName: coverName, artwork: artwork, official: official, snapshot: snapshot,
                          spinClock: spinClock)
                .offset(x: discInset + discPullX * pull, y: discInset)
                // t176u：翻到背面（过 90° 侧立的那一帧）唱片不再渲染 → 背面的孔是干净的透明挖孔，只透出页面背景；
                // 翻回正面时（同样在 90° 处）唱片重新出现在正面孔后
                .opacity(flip > 90 ? 0 : 1)

            // 封套缩小 + 左移，制造景深（对应原片 f44–f51）
            ZStack(alignment: .topLeading) {
                // t584u: solid sleeve (no hole) — the disc behind it only shows once it is pulled out to the right.
                // t144u：挖孔封套是静态的（只随 pull / flip 做变换），抽成 Equatable 子视图，转盘每帧不再重算它
                // t186u：翻过 90° 后背面 = 完整封面（无孔、无唱片）；翻回正面时恢复挖孔 + 唱片
                SleeveCutout(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot, solid: flip > 90,
                             onCoverResolved: onCoverResolved).equatable()
            }
            .scaleEffect(holdPulledScale ? 1 - DS.pullScale : 1 - DS.pullScale * pull, anchor: .center)   // 以中心缩放，封套中线不动 → 唱片始终上下居中
            .offset(x: -sleevePullX * pull)
        }
        } }
        .frame(width: DS.sleeve, height: DS.sleeve, alignment: .topLeading)
        // 原片 f116–f119 的绕 Y 轴 3D 翻转；转到侧面时受光变暗
        // t161u：静止（0° / 180°）时亮度严格为 0，不让一个 ~1e-17 的滤镜常驻在挖孔封套上
        .brightness(abs(sin(flip * .pi / 180)) < 0.001 ? 0 : -0.16 * abs(sin(flip * .pi / 180)))
        .rotation3DEffect(.degrees(flip > 90 ? flip - 180 : flip),
                          axis: (x: 0, y: 1, z: 0), perspective: 0.55)
    }
}

extension SleeveArtwork {
    /// 315: the sleeve as Discography's jewel case — `pull` is the case's open amount; the booklet is the solid cover,
    /// the disc (spinning while this album plays) lies in the tray
    var caseBody: some View {
        ZStack(alignment: .topLeading) {
            caseFront
                .opacity(TempBackCover.enabled && flip > 90 ? 0 : 1)
            // TEMP (332, user test 17:44): the flipped side shows a sample back-cover image for every album. Revert = set
            // TempBackCover.enabled = false (or delete TempBackCover + this branch + the back_cover_sample asset).
            // 333 (flip regression): 332 inserted this view at the 90° crossing and drew the 1024 px PNG with Image("…"),
            // decoded on the main thread right then — the simulator probe showed body updates stopping for 0.2–1.3 s
            // across 90° (flip 5.7° → 129.7°), so the visible half of the turn was skipped. Now it is always in the tree
            // (opacity only, no insertion) and draws a pre-decoded, booklet-sized bitmap (TempBackCover.image).
            if TempBackCover.enabled {
                TempBackCover()
                    .opacity(flip > 90 ? 1 : 0)
            }
        }
        .frame(width: DS.sleeve, height: DS.sleeve, alignment: .topLeading)
    }

    private var caseFront: some View {
        JewelCaseOpen(open: flip > 90 ? 0 : pull, pageWidth: pageWidth,
                      booklet: SleeveCutout(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot, solid: true, square: true,
                                           onCoverResolved: onCoverResolved).equatable(),
                      // 318: the disc spins with the lid's opening (pull 0 → 1) — 315 passed pull 0, and VinylDiscView.shown()
                      // turns any angle into 0 at pull 0, so the disc never visibly rotated
                      // 319: the CD as the site prints it (CaseCD), turned by its seed in the tray (discTurn)
                      disc: CaseCD(open: flip > 90 ? 0 : pull, turn: DiscographySeed.discTurn(official?.id ?? coverName),
                                   coverName: coverName, artwork: artwork, official: official, snapshot: snapshot,
                                   spinClock: spinClock, angle: spin))
    }
}

/// TEMP (332, user test 17:44) — sample back cover on the case's flipped side, all albums. Seen from the back the
/// booklet slot is mirrored (hinge on the right), so the image sits in the mirrored booklet rect over a clear case back.
struct TempBackCover: View {
    static let enabled = true   // TEMP: false → the flipped side is the case again (pre-332 behaviour)
    /// 333: decoded once, downsampled to ~3× the detail booklet (≈ 690 px), off the flip's critical frame
    nonisolated static let image: UIImage = {
        guard let src = UIImage(named: "back_cover_sample") else { return UIImage() }
        return src.preparingThumbnail(of: CGSize(width: 720, height: 720)) ?? src.preparingForDisplay() ?? src
    }()
    /// call when a detail page opens (decodes in the background)
    static func prewarm() { guard enabled else { return }; DispatchQueue.global(qos: .userInitiated).async { _ = image } }
    var body: some View {
        let slot = CGRect(x: 0, y: 0, width: DS.sleeve, height: DS.sleeve)
        let b = JewelCase.bookletRect(inCaseSlot: slot)
        let k = DS.sleeve * JewelCase.detailScale / JewelCase.caseWidth
        let caseRect = CGRect(x: slot.midX - JewelCase.caseWidth * k / 2, y: slot.midY - JewelCase.caseHeight * k / 2,
                              width: JewelCase.caseWidth * k, height: JewelCase.caseHeight * k)
        let mirrored = CGRect(x: caseRect.minX + caseRect.maxX - b.maxX, y: b.minY, width: b.width, height: b.height)
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Color.white.opacity(0.06))
                .overlay(Rectangle().stroke(Color.white.opacity(0.18), lineWidth: 0.75))
                .frame(width: caseRect.width, height: caseRect.height)
                .offset(x: caseRect.minX, y: caseRect.minY)
            Image(uiImage: Self.image).resizable().interpolation(.high).scaledToFill()
                .frame(width: mirrored.width, height: mirrored.height).clipped()
                .offset(x: mirrored.minX, y: mirrored.minY)
        }
        .frame(width: DS.sleeve, height: DS.sleeve, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// 挖孔封套本体（外观与原内联实现一致）
struct SleeveCutout: View, Equatable {
    var coverName: String
    var artwork: Artwork?
    var official: OfficialCoverQuery? = nil
    var snapshot: MiniArtworkSnapshot? = nil
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.coverName == rhs.coverName && lhs.artwork == rhs.artwork && lhs.official == rhs.official
            && lhs.solid == rhs.solid && lhs.square == rhs.square && lhs.snapshot?.cacheKey == rhs.snapshot?.cacheKey
            && lhs.snapshot?.image === rhs.snapshot?.image
            && (lhs.onCoverResolved == nil) == (rhs.onCoverResolved == nil)
    }
    /// t186u：true = 背面，完整封面不挖孔
    var solid: Bool = false
    /// 318: the booklet inside the jewel case is square-cornered (like the grid / flight booklet)
    var square: Bool = false
    var onCoverResolved: ((UIImage?) -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        Group {
            if let snapshot {
                snapshot.content
                    .onChange(of: snapshot.image, initial: true) { _, image in onCoverResolved?(image) }
            } else if let artwork {
                ArtworkFill(artwork: artwork, official: official, onResolved: onCoverResolved)
            } else {
                Image(coverName).resizable()
                    .onChange(of: coverName, initial: true) { _, name in onCoverResolved?(UIImage(named: name)) }
            }
        }
            .frame(width: DS.sleeve, height: DS.sleeve)
            // 311: rounded like the grid tile / flight cover (was square → the zoom ended on a hard 90° corner)
            .clipShape(RoundedRectangle(cornerRadius: square ? 0 : DS.detailCoverCorner(scale: displayScale), style: .continuous))
            // t584u: no cut-out hole / rim strokes any more — the sleeve is the solid, opaque cover
            // t231u：歌词面（solid）去掉硬阴影，改由歌词层顶部的高斯渐变模糊做溶开过渡
            .shadow(color: .black.opacity(solid ? 0 : 0.12), radius: solid ? 0 : 8, y: solid ? 0 : 5)
    }
}


// MARK: - t593u gyro tilt

/// t593u: CoreMotion device-motion source for the detail artwork tilt. Lives in its own small ObservableObject (owned
/// by GyroTilt as @StateObject) so 60 Hz updates only re-evaluate the tilt modifier, never the detail page / zoom model.
@MainActor
final class GyroTiltMotion: ObservableObject {
    /// smoothed tilt in degrees (x: rotation about the horizontal axis, y: about the vertical axis), clamped to ±maxTilt
    @Published private(set) var tilt: CGSize = .zero
    static let maxTilt: Double = 7
    /// artwork degrees per degree of phone tilt (20° of phone tilt ≈ 7°, the cap)
    private static let gain: Double = 0.35
    /// low-pass factor per 60 Hz sample (≈ 0.1 s smoothing)
    private static let smoothing: Double = 0.15
    /// the rest pose slowly follows the phone (≈ 2 s), so holding it at a new angle drifts back to flat
    private static let recentre: Double = 0.008
    private let manager = CMMotionManager()
    private var base: (pitch: Double, roll: Double)?
    private var raw: CGSize = .zero
    private(set) var running = false

    /// 335: `--handoff-probe` (simulator) — a fixed sensor reading instead of CoreMotion
    static var injected: CGSize? = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--inject-tilt") ? CGSize(width: 6, height: -5) : nil
        #else
        return nil
        #endif
    }()
    func start() {
        if let inj = Self.injected, !running { running = true; tilt = inj; return }
        guard !running, manager.isDeviceMotionAvailable else { return }
        running = true
        base = nil
        manager.deviceMotionUpdateInterval = 1.0 / 60
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let a = motion?.attitude else { return }
            MainActor.assumeIsolated { self.ingest(pitch: a.pitch, roll: a.roll) }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        manager.stopDeviceMotionUpdates()
        base = nil
        raw = .zero
        if tilt != .zero { tilt = .zero }
    }

    private func ingest(pitch: Double, roll: Double) {
        let p = pitch * 180 / .pi, r = roll * 180 / .pi
        guard var b = base else { base = (p, r); return }   // reference = pose when the page settled
        b.pitch += (p - b.pitch) * Self.recentre
        b.roll += (r - b.roll) * Self.recentre
        base = b
        let m = Self.maxTilt
        let tx = min(m, max(-m, (p - b.pitch) * Self.gain))
        let ty = min(m, max(-m, (r - b.roll) * Self.gain))
        raw.width += (tx - raw.width) * Self.smoothing
        raw.height += (ty - raw.height) * Self.smoothing
        // 343 perf: skip publishes below 0.06° (was 0.02°). Sensor noise of a phone lying still / held steady crossed
        // 0.02° almost every 60 Hz sample, so the home row (7 cases in 3D) or the detail sleeve re-rendered ~60×/s
        // for as long as the page was on screen — sustained GPU load → heat → the whole phone throttles. 0.06° of
        // artwork tilt is invisible; real tilts still update every sample.
        if abs(raw.width - tilt.width) > 0.06 || abs(raw.height - tilt.height) > 0.06 { tilt = raw }
    }
}

/// t593u: subtle 3D tilt of the settled detail sleeve + disc following the phone's attitude. Only runs while `active`
/// (landed, not closing, page shown) and the app is in the foreground; off with Reduce Motion. Fades in over 0.6 s after
/// the open has landed and snaps back to flat (no animation) when the page starts closing, so the open / close flight
/// and the hand-off geometry are untouched.
struct GyroTilt: ViewModifier {
    let active: Bool
    @StateObject private var motion = GyroTiltMotion()
    @State private var strength: Double = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var running: Bool { active && !reduceMotion && scenePhase == .active }

    func body(content: Content) -> some View {
        let t = motion.tilt, k = strength
        content
            .rotation3DEffect(.degrees(-t.width * k), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
            .rotation3DEffect(.degrees(t.height * k), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .onAppear { update(running) }
            .onChange(of: running) { _, on in update(on) }
            .onDisappear { motion.stop() }
    }

    private func update(_ on: Bool) {
        if on {
            motion.start()
            withAnimation(.easeOut(duration: 0.6)) { strength = 1 }
        } else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { strength = 0 }
            motion.stop()
        }
    }
}


// MARK: - 315 detail jewel case (Discography port — see Licenses/ThirdPartyNotices.md)

/// The open motion of Discography's case (scene.ts, per frame): `open` 0…1 (linear tween), face =
/// power3InOut(open / 0.6) turns the case square to the camera, tips it back `openTilt` and scales it to fit the width
/// (openFit, `openFitPadding` a side); swing = power3InOut((open − 0.3) / 0.7) swings the lid to `lidOpenAngleNarrow`
/// (110°, a phone) while the body turns back by rise = (180° − 110°) / 2 · swing about the hinge and the hinge slides
/// to the middle — an open book, the booklet's back page in the lid, the disc in the tray. Each half is one
/// projective transform (shared camera), so the per-frame cost is two layer transforms.
struct JewelCaseOpen<Booklet: View, Disc: View>: View {
    let open: CGFloat
    let pageWidth: CGFloat
    let booklet: Booklet
    let disc: Disc

    static func transform(theta: Double, height: CGFloat, hingeX: CGFloat, tilt: Double, scale: CGFloat,
                          cx: CGFloat, cy: CGFloat) -> CATransform3D {
        var m = CATransform3DMakeTranslation(0, -height / 2, 0)
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(-theta), 0, 1, 0))   // free edge toward the viewer
        m = CATransform3DConcat(m, CATransform3DMakeTranslation(hingeX, 0, 0))
        m = CATransform3DConcat(m, CATransform3DMakeRotation(CGFloat(tilt), 1, 0, 0))      // top tips away
        m = CATransform3DConcat(m, CATransform3DMakeScale(scale, scale, scale))
        var p = CATransform3DIdentity; p.m34 = -1 / Self.camera
        m = CATransform3DConcat(m, p)
        return CATransform3DConcat(m, CATransform3DMakeTranslation(cx, cy, 0))
    }

    /// 320: the detail case is flat (straight-on) again — the 318 perspective
    static var camera: CGFloat { 900 }

    typealias Fit = JewelCaseFit

    /// 321: the case's lowest visible point (sleeve-frame y) over the closed and the fully open pose — the cover
    /// buttons sit 12 pt under it
    static func lowestY(pageWidth: CGFloat) -> CGFloat {
        let k = JewelCase.detailK
        let w = (JewelCase.caseWidth - JewelCase.hingeInset) * k, h = JewelCase.caseHeight * k
        let hinge = (-JewelCase.caseWidth / 2 + JewelCase.hingeInset) * k
        let f = openPlacement(pageWidth: pageWidth)
        let lidAngle = JewelCase.lidOpenAngleNarrow * .pi / 180
        let rise = (Double.pi - lidAngle) / 2
        let tilt = JewelCase.openTilt * .pi / 180
        var poses = [transform(theta: 0, height: h, hingeX: hinge, tilt: 0, scale: 1, cx: DS.sleeve / 2, cy: DS.sleeve / 2)]
        for theta in [rise, rise + lidAngle] {
            poses.append(transform(theta: theta, height: h, hingeX: 0, tilt: tilt, scale: f.scale,
                                   cx: DS.sleeve / 2 + f.dx, cy: DS.sleeve / 2 + f.dy))
        }
        var low = -CGFloat.infinity
        for m in poses {
            for (x, y) in [(-JewelCase.hingeInset * k, 0), (w, 0), (-JewelCase.hingeInset * k, h), (w, h)] as [(CGFloat, CGFloat)] {
                let Y = x * m.m12 + y * m.m22 + m.m42, W = x * m.m14 + y * m.m24 + m.m44
                low = max(low, Y / W)
            }
        }
        return low
    }
    /// 318: the scale at which the fully open case (both halves risen, lidOpenAngleNarrow apart, tipped openTilt, under
    /// this perspective) spans exactly the page's width less DS.contentInset each side — measured on the projected
    /// corners, iterated because perspective depends on the scale. Hinge at the centre, so it is centred too.
    static func openFit(pageWidth: CGFloat) -> CGFloat { openPlacement(pageWidth: pageWidth).scale }
    /// 319: with the row pose the open case's projection is no longer symmetric → also the shift that centres its
    /// projected bounds on the page (dx) and keeps its vertical middle where the closed case's is (dy)
    static func openPlacement(pageWidth raw: CGFloat) -> Fit {
        // 325: an unmeasured page (0) gave avail = −44 → a negative fit scale (a mirrored, mis-centred open case)
        let pageWidth = raw > 100 ? raw : UIScreen.main.bounds.width
        if let f = JewelFitCache.value, f.0 == pageWidth { return f.1 }
        let f = computeFit(pageWidth: pageWidth)
        JewelFitCache.value = (pageWidth, f)
        return f
    }
    private static func computeFit(pageWidth: CGFloat) -> Fit {
        let k = JewelCase.detailK
        let lidAngle = JewelCase.lidOpenAngleNarrow * .pi / 180
        let rise = (Double.pi - lidAngle) / 2
        let w = (JewelCase.caseWidth - JewelCase.hingeInset) * k, h = JewelCase.caseHeight * k
        let tilt = JewelCase.openTilt * .pi / 180
        let avail = pageWidth - 2 * DS.contentInset
        func bounds(_ s: CGFloat) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
            var lo = CGFloat.infinity, hi = -CGFloat.infinity, top = CGFloat.infinity, bottom = -CGFloat.infinity
            for theta in [rise, rise + lidAngle] {
                let m = transform(theta: theta, height: h, hingeX: 0, tilt: tilt, scale: s, cx: 0, cy: 0)
                for (x, y) in [(-JewelCase.hingeInset * k, 0), (w, 0), (-JewelCase.hingeInset * k, h), (w, h)] as [(CGFloat, CGFloat)] {
                    let X = x * m.m11 + y * m.m21 + m.m41, Y = x * m.m12 + y * m.m22 + m.m42, W = x * m.m14 + y * m.m24 + m.m44
                    lo = min(lo, X / W); hi = max(hi, X / W); top = min(top, Y / W); bottom = max(bottom, Y / W)
                }
            }
            return (lo, hi, top, bottom)
        }
        var s: CGFloat = 1
        for _ in 0..<6 { let b = bounds(s); s *= avail / max(1, b.1 - b.0) }
        s = min(1, s)
        let b = bounds(s)
        // the closed case's own vertical middle (projected), so opening doesn't drift up or down
        let closed = transform(theta: 0, height: h, hingeX: (-JewelCase.caseWidth / 2 + JewelCase.hingeInset) * k, tilt: 0, scale: 1, cx: 0, cy: 0)
        var ct = CGFloat.infinity, cb = -CGFloat.infinity
        for (x, y) in [(-JewelCase.hingeInset * k, 0), (w, 0), (-JewelCase.hingeInset * k, h), (w, h)] as [(CGFloat, CGFloat)] {
            let Y = x * closed.m12 + y * closed.m22 + closed.m42, W = x * closed.m14 + y * closed.m24 + closed.m44
            ct = min(ct, Y / W); cb = max(cb, Y / W)
        }
        return Fit(scale: s, dx: -(b.0 + b.1) / 2, dy: (ct + cb) / 2 - (b.2 + b.3) / 2)
    }

    var body: some View {
        let k = JewelCase.detailK                                         // 318: pt per mm (the whole case = the sleeve's width)
        let t = JewelCase.clamp01(Double(open))
        let face = JewelCase.power3InOut(JewelCase.clamp01(t / 0.6))
        let swing = JewelCase.power3InOut(JewelCase.clamp01((t - 0.3) / 0.7))
        let lidAngle = JewelCase.lidOpenAngleNarrow * .pi / 180
        let rise = (Double.pi - lidAngle) / 2 * swing
        let span = JewelCase.caseWidth - JewelCase.hingeInset             // hinge → free edge, mm
        let w = span * k, h = JewelCase.caseHeight * k
        let hinge = (-JewelCase.caseWidth / 2 + JewelCase.hingeInset) * k  // CASE.hingeX
        let fit = Self.openPlacement(pageWidth: pageWidth)   // 318: the open case's projected bounds inside the content margins
        let scale = 1 + (fit.scale - 1) * CGFloat(face)
        // 318: the case centred on the page; 319: the open, posed case's projected bounds centred (dx / dy with the opening)
        let cx = DS.sleeve / 2 + fit.dx * CGFloat(face)
        let cy = DS.sleeve / 2 + fit.dy * CGFloat(face)
        let tilt = JewelCase.openTilt * face * .pi / 180
        let hx = hinge * CGFloat(1 - swing)
        let lidTheta = rise + lidAngle * swing
        let bodyT = Self.transform(theta: rise, height: h, hingeX: hx, tilt: tilt, scale: scale, cx: cx, cy: cy)
        let lidT = Self.transform(theta: lidTheta, height: h, hingeX: hx, tilt: tilt, scale: scale, cx: cx, cy: cy)
        let discU = JewelCase.caseWidth / 2 + JewelCase.discOffsetX - JewelCase.hingeInset
        let discSide = 118 * k
        let bookletX = (JewelCase.bookletLeft - JewelCase.hingeInset) * k, bookletY = (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k
        // 319: softReflection for each half's actual pose (SheenBand), camera = this perspective (900 pt)
        let bodyRot = SheenBand.rotation([(CGFloat(-rise), 0, 1, 0), (CGFloat(tilt), 1, 0, 0)])
        let lidRot = SheenBand.rotation([(CGFloat(-lidTheta), 0, 1, 0), (CGFloat(tilt), 1, 0, 0)])
        let cam = Double(Self.camera)
        let bodyBand = SheenBand.strengths(rotation: bodyRot, camera: cam, halfHeight: Double(h * scale / 2))
        let discBand = SheenBand.strengths(rotation: bodyRot, camera: cam, halfHeight: Double(discSide * scale / 2))
        let lidBand = SheenBand.strengths(rotation: lidRot, camera: cam, halfHeight: Double(h * scale / 2))
        ZStack(alignment: .topLeading) {
            // body: clear base, black tray with the raised ring round the well, ribbed hinge strip, clips, the disc
            ZStack(alignment: .topLeading) {
                // 318: the body as the site builds it (base shell, insert, tray + rosette / well / clips, ribbed hinge
                // strip), drawn once (JewelCaseArt.detailBody) — the frame starts at the hinge line
                Image(uiImage: JewelCaseArt.detailBody).resizable().interpolation(.high)
                    // 319: drawn with a transparent JewelCaseArt.detailPad border → the posed edges are filtered, not jagged
                    .frame(width: (JewelCase.caseWidth + 2 * JewelCaseArt.detailPad) * k, height: h + 2 * JewelCaseArt.detailPad * k)
                    .offset(x: -(JewelCase.hingeInset + JewelCaseArt.detailPad) * k, y: -JewelCaseArt.detailPad * k)
                disc
                    .frame(width: DS.disc, height: DS.disc)
                    .scaleEffect(discSide / DS.disc)
                    .position(x: discU * k, y: h / 2)
                // discClosedShade: the disc in the closed case is lit 10%, brightening as the lid opens
                Circle().fill(Color.black.opacity((1 - JewelCase.discClosedShade) * (1 - swing)))
                    .frame(width: discSide, height: discSide)
                    .position(x: discU * k, y: h / 2)
                    .allowsHitTesting(false)
                // the disc print's soft band (discSheen 0.18, a part-metal print: its own colour ≈ white here) and the
                // base shell's (caseSheen 0.12)
                if let g = SheenBand.gradient(discBand, peak: JewelCase.discSheen * swing) {
                    Circle().fill(g).frame(width: discSide, height: discSide)
                        .position(x: discU * k, y: h / 2).allowsHitTesting(false)
                }
                if let g = SheenBand.gradient(bodyBand, peak: JewelCase.caseSheen) {
                    // 334: 1 pt clear border, rasterized → the tilted edge is filtered (as the case art's detailPad)
                    Rectangle().fill(g).frame(width: w, height: h).padding(1).drawingGroup().padding(-1).allowsHitTesting(false)
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .projectionEffect(ProjectionTransform(bodyT))

            // lid: the booklet's cover outside; past 90° its back page (paper) — then the clear plate, sheen, tabs
            ZStack(alignment: .topLeading) {
                // 318: the lid's half-round tabs sit just behind the booklet (makeLidShellGeometry)
                Image(uiImage: JewelCaseArt.detailTabs).resizable().interpolation(.high)
                    // 319: drawn with a transparent JewelCaseArt.detailPad border → the posed edges are filtered, not jagged
                    .frame(width: (JewelCase.caseWidth + 2 * JewelCaseArt.detailPad) * k, height: h + 2 * JewelCaseArt.detailPad * k)
                    .offset(x: -(JewelCase.hingeInset + JewelCaseArt.detailPad) * k, y: -JewelCaseArt.detailPad * k)
                if lidTheta > .pi / 2 && TempBackCover.enabled {
                    // TEMP (333, user 18:06): the open lid's inside (left half) shows the sample back cover too. Seen past
                    // 90° the lid is mirrored by its own turn → the image is pre-mirrored so it reads the right way round.
                    Image(uiImage: TempBackCover.image).resizable().interpolation(.high).scaledToFill()
                        .frame(width: JewelCase.bookletSize * k, height: JewelCase.bookletSize * k).clipped()
                        .scaleEffect(x: -1, y: 1)
                        .offset(x: bookletX, y: bookletY)
                } else if lidTheta > .pi / 2 {
                    RoundedRectangle(cornerRadius: 0.6 * k, style: .continuous)
                        .fill(JewelCase.paper)
                        .overlay(LinearGradient(colors: [.black.opacity(0.10), .clear, .black.opacity(0.06)],
                                                startPoint: .leading, endPoint: .trailing))
                        .frame(width: JewelCase.bookletSize * k, height: JewelCase.bookletSize * k)
                        .offset(x: bookletX, y: bookletY)
                } else {
                    booklet
                        .frame(width: DS.sleeve, height: DS.sleeve)
                        .scaleEffect(JewelCase.bookletSize * k / DS.sleeve, anchor: .topLeading)   // 318: booklet 120 of the 142 mm
                        .frame(width: JewelCase.bookletSize * k, height: JewelCase.bookletSize * k, alignment: .topLeading)
                        .overlay { MotionCoverOverlay() }   // 333: Apple Music motion cover, when the album has one
                        .overlay { PaperGrainOverlay() }
                        .mask(FeatherMask.view)   // 334: filtered booklet edge under the tilt (same mask as the flight booklet)
                        .offset(x: bookletX, y: bookletY)
                }
                // 318: the clear lid plate, flanges, stop ribs, sheen band + wear (JewelCaseArt.detailLid)
                Image(uiImage: JewelCaseArt.detailLid).resizable().interpolation(.high)
                    // 319: drawn with a transparent JewelCaseArt.detailPad border → the posed edges are filtered, not jagged
                    .frame(width: (JewelCase.caseWidth + 2 * JewelCaseArt.detailPad) * k, height: h + 2 * JewelCaseArt.detailPad * k)
                    .offset(x: -(JewelCase.hingeInset + JewelCaseArt.detailPad) * k, y: -JewelCaseArt.detailPad * k)
                    .allowsHitTesting(false)
                if let g = SheenBand.gradient(lidBand, peak: JewelCase.caseSheen) {
                    Rectangle().fill(g).frame(width: w, height: h).padding(1).drawingGroup().padding(-1).allowsHitTesting(false)   // 334
                }
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .projectionEffect(ProjectionTransform(lidT))
        }
        .frame(width: DS.sleeve, height: DS.sleeve, alignment: .topLeading)
    }
}

/// clear lid plate (casePlasticOpacity), one long soft sheen band, cut edges, the spine flange line, booklet tabs
struct JewelLidPlate: View {
    let k: CGFloat
    var body: some View {
        let w = (JewelCase.caseWidth - JewelCase.hingeInset) * k, h = JewelCase.caseHeight * k
        let shape = RoundedRectangle(cornerRadius: 1.2 * k, style: .continuous)
        let top = (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k
        ZStack(alignment: .topLeading) {
            shape.fill(Color.white.opacity(JewelCase.casePlasticOpacity))
            LinearGradient(stops: [.init(color: .white.opacity(0), location: 0.18),
                                   .init(color: .white.opacity(JewelCase.caseSheen + 0.04), location: 0.31),
                                   .init(color: .white.opacity(0), location: 0.44)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(shape)
            shape.strokeBorder(Color.white.opacity(JewelCase.caseEdgeAlpha + 0.2), lineWidth: 0.6)
            Rectangle().fill(Color.white.opacity(0.30)).frame(width: 0.6, height: h).offset(x: JewelCase.hingeStrip * k)
            Path { p in
                for x in [JewelCase.bookletLeft + JewelCase.lidTabInset, JewelCase.bookletLeft + JewelCase.bookletSize - JewelCase.lidTabInset] {
                    let u = (x - JewelCase.hingeInset) * k, r = JewelCase.lidTabRadius * k
                    p.addArc(center: CGPoint(x: u, y: top), radius: r, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
                    p.move(to: CGPoint(x: u - r, y: h - top))
                    p.addArc(center: CGPoint(x: u, y: h - top), radius: r, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
                }
            }
            .stroke(Color.white.opacity(0.26), lineWidth: 0.6)
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

/// the tray's full-height ribbed hinge strip (hingeRibs ribs, knuckles at the corners); static Canvas
struct JewelHingeStrip: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.05)))
            let n = JewelCase.hingeRibs
            for i in 0..<n {
                let y = size.height * (CGFloat(i) + 0.5) / CGFloat(n)
                ctx.fill(Path(CGRect(x: size.width * 0.14, y: y - 0.4, width: size.width * 0.72, height: 0.8)), with: .color(.white.opacity(0.14)))
            }
            let knuckle = size.height * 0.03
            ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: knuckle)), with: .color(.white.opacity(0.12)))
            ctx.fill(Path(CGRect(x: 0, y: size.height - knuckle, width: size.width, height: knuckle)), with: .color(.white.opacity(0.12)))
        }
        .allowsHitTesting(false)
    }
}


// MARK: - 319: Discography's soft reflection, CD face, paper grain, per-album disc turn

/// scene.ts seedFrom: FNV-1a over the id's UTF-16 code units → 0…1 (each case's own wear / disc turn)
enum DiscographySeed {
    static func from(_ text: String) -> Double {
        var h: UInt32 = 2166136261
        for u in text.utf16 { h = (h ^ UInt32(u)) &* 16777619 }
        return Double(h) / 4294967295
    }
    /// makeCase: disc.group.rotation.z = (seed·2 − 1)·discTurn (25°) — the disc lies a little turned in its tray
    static func discTurn(_ id: String) -> Double { (from(id) * 2 - 1) * 25 }
}

/// scene.ts softReflection(): the plastic's (and the disc print's) only highlight is a soft band —
/// band = exp(−(asin(reflect(−view, normal) · plane) / caseSheenWidth)²), plane = (1,0,0) × caseSheenDir (0, 0.75, 0.66),
/// added as white · caseSheen (0.12; the disc print discSheen 0.18). Evaluated here along the face's vertical centre line
/// for its actual pose (the same CATransform3D rotation the view is drawn with) and drawn as a vertical gradient →
/// a face-on case (grid) gets none, the row's 22° tilt / the open detail case get it where the source would.
enum SheenBand {
    /// plane normal in y-down view space (three.js (0, −0.661, 0.751) with y flipped)
    private static let plane: (Double, Double, Double) = {
        let x = 0.0, y = 0.66, z = 0.75; let l = (x * x + y * y + z * z).squareRoot()
        return (x / l, y / l, z / l)
    }()
    static let width = 0.1   // caseSheenWidth

    /// rotation: the face's rotation (no perspective / translation); center: the face centre in view space relative
    /// to the projection centre (pt); camera: the perspective distance (pt); halfHeight: half the face's on-screen height (pt)
    static func strengths(rotation m: CATransform3D, center: (Double, Double, Double) = (0, 0, 0), camera: Double,
                          halfHeight: Double, samples: Int = 9) -> [Double] {
        let n = (Double(m.m31), Double(m.m32), Double(m.m33))
        let u = (Double(m.m21), Double(m.m22), Double(m.m23))
        return (0..<samples).map { i in
            let v = Double(i) / Double(samples - 1) * 2 - 1
            let p = (center.0 + u.0 * v * halfHeight, center.1 + u.1 * v * halfHeight, center.2 + u.2 * v * halfHeight)
            var V = (-p.0, -p.1, camera - p.2)
            let l = (V.0 * V.0 + V.1 * V.1 + V.2 * V.2).squareRoot(); V = (V.0 / l, V.1 / l, V.2 / l)
            let nv = n.0 * V.0 + n.1 * V.1 + n.2 * V.2
            let r = (-V.0 + 2 * nv * n.0, -V.1 + 2 * nv * n.1, -V.2 + 2 * nv * n.2)
            let s = max(-1, min(1, r.0 * plane.0 + r.1 * plane.1 + r.2 * plane.2))
            let a = asin(s) / width
            return exp(-a * a)
        }
    }

    static func gradient(_ k: [Double], peak: Double) -> LinearGradient? {
        guard (k.max() ?? 0) * peak > 0.004 else { return nil }
        let stops = k.enumerated().map { i, v in
            Gradient.Stop(color: .white.opacity(v * peak), location: CGFloat(i) / CGFloat(k.count - 1))
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    /// rotation part of a CA transform built from axis rotations
    static func rotation(_ steps: [(CGFloat, CGFloat, CGFloat, CGFloat)]) -> CATransform3D {
        steps.reduce(CATransform3DIdentity) { CATransform3DConcat($0, CATransform3DMakeRotation($1.0, $1.1, $1.2, $1.3)) }
    }
}

/// procedural.ts paperGrain(): LeafThrough's paper grain — LCG seed 7, gaussian specks through GRAIN_KERNEL, a slow
/// 32-period value-noise clouding (GRAIN_CLOUD 0.07 of the spread), grey by rank through GRAIN_LEVELS; 384 px square.
/// Drawn on the booklet as its deviation from the median grey (white above, black below) — how LeafThrough mixes it into
/// the page colour isn't in this repo, that mix is ours.
enum PaperGrain {
    static let size = 384
    nonisolated(unsafe) private static var cached: UIImage?
    private static let lock = NSLock()
    static var image: UIImage? { lock.lock(); defer { lock.unlock() }; return cached }
    /// t82u: return the cached texture, building it if prewarm has not finished. Safe off the main thread.
    static func ensureImage() -> UIImage? {
        if let img = image { return img }
        let img = make()
        lock.lock()
        if cached == nil { cached = img }
        let out = cached
        lock.unlock()
        return out
    }
    static func prewarm() {
        guard image == nil else { return }
        Task.detached(priority: .utility) { _ = ensureImage() }
    }
    private static func make() -> UIImage? {
        let n = size
        var seed: UInt32 = 7
        func random() -> Double { seed = seed &* 1664525 &+ 1013904223; return Double(seed) / 4294967296 }
        var noise = [Double](repeating: 0, count: n * n)
        for i in 0..<noise.count { let a = random(), b = random(); noise[i] = (-2 * log(1 - a)).squareRoot() * cos(2 * .pi * b) }
        let kernel: [[Double]] = [[1, 0.108, -0.049, 0.022], [0.131, 0.016, -0.014, 0.008], [-0.039, -0.018, 0, 0.009], [0.021, 0.005, 0.004, 0.009]]
        let reach = kernel.count - 1
        var grain = [Double](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n {
            var v = 0.0
            for dy in -reach...reach { let row = kernel[abs(dy)]; let yy = (y + dy + n) % n
                for dx in -reach...reach { v += row[abs(dx)] * noise[yy * n + (x + dx + n) % n] } }
            grain[y * n + x] = v
        } }
        let period = 32
        var grid = [Double](repeating: 0, count: period * period)
        for i in 0..<grid.count { grid[i] = random() }
        func cell(_ x: Int, _ y: Int) -> Double { grid[((y % period + period) % period) * period + ((x % period + period) % period)] }
        func spread(_ a: [Double]) -> Double {
            let m = a.reduce(0, +) / Double(a.count)
            let v = a.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(a.count)
            return v > 0 ? v.squareRoot() : 1
        }
        var cloud = [Double](repeating: 0, count: n * n)
        for y in 0..<n { for x in 0..<n {
            let X = Double(x) / Double(n) * Double(period), Y = Double(y) / Double(n) * Double(period)
            let xi = Int(floor(X)), yi = Int(floor(Y)), fx = X - Double(xi), fy = Y - Double(yi)
            let sx = fx * fx * (3 - 2 * fx), sy = fy * fy * (3 - 2 * fy)
            let a = cell(xi, yi) + (cell(xi + 1, yi) - cell(xi, yi)) * sx
            let b = cell(xi, yi + 1) + (cell(xi + 1, yi + 1) - cell(xi, yi + 1)) * sx
            cloud[y * n + x] = a + (b - a) * sy
        } }
        let cs = 0.07 * spread(grain) / spread(cloud)
        for i in 0..<grain.count { grain[i] += cloud[i] * cs }
        let order = grain.indices.sorted { grain[$0] < grain[$1] }
        let levels: [(Double, Double)] = [(0, 0.537), (0.001, 0.624), (0.01, 0.675), (0.05, 0.714), (0.1, 0.733), (0.25, 0.761), (0.5, 0.788),
                                          (0.75, 0.816), (0.9, 0.835), (0.95, 0.847), (0.99, 0.867), (0.999, 0.89), (1, 0.914)]
        var px = [UInt8](repeating: 0, count: n * n * 4)   // premultiplied RGBA
        var level = 1
        let median = 0.788
        for (rank, pixel) in order.enumerated() {
            let share = Double(rank) / Double(order.count - 1)
            while levels[level].0 < share { level += 1 }
            let (fs, f) = levels[level - 1], (ts, t) = levels[level]
            let g = f + (t - f) * (share - fs) / (ts - fs)
            let d = g - median
            let a = min(1, abs(d) * 1.4)
            let o = pixel * 4
            let c: UInt8 = d > 0 ? UInt8(255 * a) : 0
            px[o] = c; px[o + 1] = c; px[o + 2] = c; px[o + 3] = UInt8(255 * a)
        }
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let cg = ctx.makeImage() else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// scene.ts makeArtTexture + makeDisc, front (label) side as it lies in the tray: the cover cover-fitted across the
/// whole disc, printed from hubSize 0.31 out; the mirror band hubSize…labelInner 0.345 darkened rgba(6,6,10,0.2)
/// (mirrorBandShade); the print stops at discPrintEdge 0.978, discFallback #0c0c0e outside; the clear hub 0.127…0.31 is
/// plasticTint #b9bcc0 at plasticOpacity 0.08 with plasticRings [0.2, 0.0035, 0.1] / [0.14, 0.004, 0.12] (so the tray's
/// rosette shows through it), the centre hole holeSize 0.127. The CD's rainbow (cdDiffract) is on its data side (the
/// back), which faces down in the tray, so the visible face's only highlight is the soft band (discSheen).
struct CaseCD: View {
    let open: CGFloat
    let turn: Double
    let coverName: String
    let artwork: Artwork?
    let official: OfficialCoverQuery?
    let snapshot: MiniArtworkSnapshot?
    let spinClock: DiscSpinClock?
    let angle: Angle
    /// Mini bar hides the print during a cover flight; the jewel-case tray leaves this on.
    var showsPrint: Bool = true
    var onResolved: ((MiniArtworkSnapshot) -> Void)? = nil

    var body: some View {
        ZStack {
            // Keep the resolved artwork mounted through source/flight handoffs.
            Group {
                if let spinClock {
                    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: spinClock.paused)) { tl in   // 343 perf
                        let a = VinylDiscView.shown(spinClock.angle(tl.date), pull: open)
                        print.rotationEffect(.degrees(a + turn))
                            .onChange(of: a, initial: true) { _, v in spinClock.onAngle(v) }
                    }
                } else {
                    print.rotationEffect(.degrees(VinylDiscView.shown(angle.degrees, pull: open) + turn))
                }
            }
            .opacity(showsPrint ? 1 : 0)
            .animation(nil, value: showsPrint)
            Image(uiImage: CaseCDArt.chrome).resizable().allowsHitTesting(false)
        }
        .frame(width: DS.disc, height: DS.disc)
    }

    private var print: some View {
        CaseCDPrint(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot,
                    onResolved: onResolved).equatable()
    }
}

struct CaseCDPrint: View, Equatable {
    var coverName: String
    var artwork: Artwork?
    var official: OfficialCoverQuery?
    var snapshot: MiniArtworkSnapshot?
    var onResolved: ((MiniArtworkSnapshot) -> Void)? = nil
    @Environment(\.displayScale) private var displayScale
    static func == (a: Self, b: Self) -> Bool {
        a.coverName == b.coverName && a.artwork == b.artwork && a.official == b.official
            && a.snapshot?.cacheKey == b.snapshot?.cacheKey && a.snapshot?.image === b.snapshot?.image
    }
    var body: some View {
        ZStack {
            Color(red: 0x0c / 255, green: 0x0c / 255, blue: 0x0e / 255)
            Group {
                // 494: a snapshot without a bitmap must not hide ArtworkFill,
                // or the disc stays on the dark substrate and never reloads.
                if let snapshot, snapshot.image != nil { snapshot.content }
                else if let artwork {
                    ArtworkFill(artwork: artwork, official: official, onResolved: { image in
                        guard let onResolved else { return }
                        var resolved = MiniArtworkSnapshot(coverName: coverName, artwork: artwork,
                                                           official: official, scale: displayScale)
                        resolved.image = image
                        onResolved(resolved)
                    })
                }
                else if let snapshot { snapshot.content }
                else {
                    Image(coverName).resizable()
                        .onAppear { reportAsset() }
                        .onChange(of: coverName) { _, _ in reportAsset() }
                }
            }
            .frame(width: DS.disc, height: DS.disc)
        }
        .frame(width: DS.disc, height: DS.disc)
        .clipShape(CDRing(inner: 0.31), style: FillStyle(eoFill: true))
    }

    private func reportAsset() {
        onResolved?(MiniArtworkSnapshot(coverName: coverName, artwork: nil, official: nil, scale: displayScale))
    }
}

struct CDRing: Shape {
    let inner: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path(ellipseIn: r)
        p.addEllipse(in: r.insetBy(dx: r.width * (1 - inner) / 2, dy: r.height * (1 - inner) / 2))
        return p
    }
}

/// the disc's static parts (they don't change as it turns), drawn once at DS.disc
enum CaseCDArt {
    static let chrome: UIImage = {
        let side = DS.disc
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = UIScreen.main.scale; fmt.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: fmt).image { ctx in
            let c = ctx.cgContext, R = side / 2, o = CGPoint(x: R, y: R)
            func ring(_ a: CGFloat, _ b: CGFloat, _ color: UIColor) {
                let p = UIBezierPath(arcCenter: o, radius: R * b, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
                p.append(UIBezierPath(arcCenter: o, radius: R * a, startAngle: 0, endAngle: 2 * .pi, clockwise: false))
                p.usesEvenOddFillRule = true
                color.setFill(); p.fill()
            }
            let tint = UIColor(red: 0xb9 / 255, green: 0xbc / 255, blue: 0xc0 / 255, alpha: 1)
            ring(0.31, 0.345, UIColor(red: 6 / 255, green: 6 / 255, blue: 10 / 255, alpha: 0.2))     // mirror band shade
            ring(0.978, 1, UIColor(red: 0x0c / 255, green: 0x0c / 255, blue: 0x0e / 255, alpha: 1))  // past discPrintEdge
            ring(0.127, 0.31, tint.withAlphaComponent(0.08))                                           // clear hub
            for (r, w, a) in [(0.2, 0.0035, 0.1), (0.14, 0.004, 0.12)] as [(CGFloat, CGFloat, CGFloat)] {   // plasticRings
                ring(r - w, r + w, UIColor(white: 1, alpha: a))
            }
            // the hub's and the disc's cut edges (plasticEdge 0.45 fresnel at grazing → a hairline)
            c.setLineWidth(0.5)
            for (r, a) in [(0.127, 0.45 * 0.5), (0.31, 0.45 * 0.35), (0.997, 0.45 * 0.3)] as [(CGFloat, CGFloat)] {
                c.setStrokeColor(tint.withAlphaComponent(a).cgColor)
                c.strokeEllipse(in: CGRect(x: R - R * r, y: R - R * r, width: 2 * R * r, height: 2 * R * r))
            }
        }
    }()
}

/// 319: the booklet's paper grain (PaperGrain), a static image over the printed cover
/// t82u: `PaperGrain.image` is filled asynchronously. A static `if let` did not invalidate
/// SwiftUI, so a quiet view (收藏 CascadeCase) could stay grainless after 361 added this overlay.
/// Hold the image in `@State` and load it in `.task` so the layer appears once the texture is ready.
/// Mapping (stretch-to-fill the booklet) is unchanged — same as the detail booklet.
struct PaperGrainOverlay: View {
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let img = image {
                Image(uiImage: img).resizable().interpolation(.medium).allowsHitTesting(false)
            }
        }
        .task {
            if let img = PaperGrain.image { image = img; return }
            image = await Task.detached(priority: .utility) { PaperGrain.ensureImage() }.value
        }
    }
}

struct JewelCaseFit { let scale: CGFloat; let dx: CGFloat; let dy: CGFloat }
enum JewelFitCache { nonisolated(unsafe) static var value: (CGFloat, JewelCaseFit)? }

/// 333: simulator-only flip probe (perf harness `--flip-probe`) — logs the flip / pull values SleeveArtwork renders
@MainActor enum FlipProbe {
    static var on = false
    static let fakeLyrics: Bool = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.contains("--fake-lyrics")
        #else
        return false
        #endif
    }()
    static let fakeMotion: URL? = {
        #if targetEnvironment(simulator)
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--fake-motion=") }.map { URL(fileURLWithPath: String($0.dropFirst("--fake-motion=".count))) }
        #else
        return nil
        #endif
    }()
    static func note(_ flip: Double, _ pull: CGFloat) {
        guard on else { return }
        NSLog("%@", String(format: "[flip333] body flip=%.1f pull=%.3f t=%.3f", flip, pull, CACurrentMediaTime().truncatingRemainder(dividingBy: 100)))
    }
}

// MARK: - 333 motion cover on the detail booklet

private struct MotionCoverKey: EnvironmentKey { static let defaultValue: MotionCoverSpec? = nil }
/// the album whose booklet may play its motion cover + whether it may play now (landed, front side, not closing)
struct MotionCoverSpec: Equatable {
    let collection: MusicCollection
    let active: Bool
    static func == (a: Self, b: Self) -> Bool { a.collection.id == b.collection.id && a.active == b.active }
}
extension EnvironmentValues {
    var motionCover: MotionCoverSpec? { get { self[MotionCoverKey.self] } set { self[MotionCoverKey.self] = newValue } }
}

/// 333 (user): Apple Music's animated album cover (editorialVideo, square cut) as a muted loop on the detail booklet.
/// Static cover underneath; the video fades in on its first frame and is removed (paused + released) whenever the page
/// is not settled (flight, close, lyrics side, background) — so flights and snapshots always see the static cover.
struct MotionCoverOverlay: View {
    @Environment(\.motionCover) private var spec
    @Environment(\.scenePhase) private var scenePhase
    @State private var url: URL?
    @State private var key = ""
    @State private var shown = false
    var body: some View {
        let on = (spec?.active ?? false) && scenePhase == .active
        ZStack {
            if on, let url, key == spec?.collection.id {
                MotionArtworkVideo(url: url, active: true) { withAnimation(.easeInOut(duration: 0.5)) { shown = true } }
                    .opacity(shown ? 1 : 0)
                    .transition(.identity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: spec?.collection.id ?? "-") {
            guard let c = spec?.collection else { return }
            if key != c.id {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { url = nil; shown = false; key = c.id }
            }
            let u = await MotionArtwork.squareURL(for: c)
            guard !Task.isCancelled, spec?.collection.id == c.id else { return }
            url = u
        }
        // 350: one runloop later — a disablesAnimations write committed in the same update as the lyrics flip's
        // withAnimation could take the flip's animation with it (the video is gone already; `shown` only resets the fade)
        .onChange(of: on) { _, now in
            if !now { DispatchQueue.main.async { var t = Transaction(); t.disablesAnimations = true; withTransaction(t) { shown = false } } }
        }
    }
}
