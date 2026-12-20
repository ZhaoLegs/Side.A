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

    var body: some View {
        let _ = DiscProfile.count("VinylDiscView.body")
        ZStack {
            // t397u: the shadow is cast by a static disc-sized circle under the face (same silhouette: the face is an
            // opaque circle of the same size) — the rotating layer no longer feeds the shadow pass
            Circle()
                .fill(Color(white: 0.05))
                .shadow(color: .black.opacity(Double(0.35 + 0.20 * pull)),
                        radius: 18 + 8 * pull, y: 8 + 6 * pull)

            // ① 随盘旋转：盘面 + 沟槽（静态 Canvas）+ 标签 + 主轴孔 —— t397u: Equatable face, skipped while only the angle changes
            if let spinClock {
                // 343 perf: 60 Hz cap
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: spinClock.paused)) { tl in
                    let a = Self.shown(spinClock.angle(tl.date), pull: pull)
                    face.rotationEffect(.degrees(a))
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
}

/// Detail only. The front and rear sample the same curve, independent of the
/// playback position. Seeking and changing the rendered face cannot rewind it.
struct DetailDiscSpin {
    private var anchor: Date?
    private var startAngle = 0.0
    private var startSpeed = 0.0
    private var targetSpeed = 0.0

    var paused: Bool { anchor == nil }
    var coastEnd: Date? { targetSpeed == 0 ? anchor?.addingTimeInterval(Motion.spinCoast) : nil }
    func angle(at date: Date) -> Double { sample(at: date).angle }

    mutating func setPlaying(_ playing: Bool, naturalEnd: Bool, at date: Date) {
        guard playing != (targetSpeed > 0) else { return }
        (startAngle, startSpeed) = sample(at: date)
        targetSpeed = playing ? Motion.spinPeak : 0
        // A pause keeps the angle at rest. An incoming track can inherit a live coast.
        anchor = playing || (naturalEnd && startSpeed > 0) ? date : nil
    }

    mutating func finishCoast(at deadline: Date) {
        guard coastEnd == deadline else { return }
        startAngle = angle(at: deadline)
        startSpeed = 0
        anchor = nil
    }

    private func sample(at date: Date) -> (angle: Double, speed: Double) {
        guard let anchor else { return (startAngle, 0) }
        let elapsed = max(0, date.timeIntervalSince(anchor))
        // Only start from slow speed if the disc was actually at rest.
        let starting = targetSpeed > 0 && startSpeed == 0
        let from = starting ? Motion.spinSlow : startSpeed
        let lead = starting ? min(elapsed, Motion.spinLeadIn) : 0
        let base = startAngle + from * lead
        let t = elapsed - lead
        let span = targetSpeed > 0 ? Motion.spinRamp : Motion.spinCoast
        if t >= span {
            let ramp = (from + targetSpeed) * 0.5 * span
            return (base + ramp + targetSpeed * (t - span), targetSpeed)
        }
        // Integrate smoothstep velocity analytically so dropped frames never change the phase.
        let u = t / span
        let delta = targetSpeed - from
        let angle = base + from * t + delta * span * u * u * u * (1 - 0.5 * u)
        return (angle, from + delta * u * u * (3 - 2 * u))
    }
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

/// 封套 + 唱片的完整组合动效。自身尺寸固定为 sleeve×sleeve（306），位置由父视图决定。
/// 层次（从下到上）：唱片 → 圆孔星球 → 挖孔封套。
struct SleeveArtwork: View, Animatable {
    @Environment(\.discBackStyle) private var backStyle
    @Environment(\.jewelCaseColor) private var caseColor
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
    /// A clear insert until the real track list arrives.
    var backTracks: CaseTrackPage? = nil
    /// t1861u: album accent for inlay type; playing row uses it for index+title, idle rows for title only.
    var backInlayAccent: Color = .white
    /// t1862u: stable seed for the printed inlay barcode; footer lines from real album metadata.
    var backInlaySeed: String = ""
    var backInlayFooter: [String] = []
    /// Curved lettering for the clear-ring disc style (detail rear).
    var discLettering: DiscLettering = .init()
    @Environment(\.closedCaseAdjustment) private var closedCaseAdjustment
    @Environment(\.crateCase) private var crateCase   // 313
    var animatableData: AnimatablePair<CGFloat, Double> {
        get { AnimatablePair(pull, flip) }
        set { pull = newValue.first; flip = newValue.second }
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
        .rotation3DEffect(.degrees(crateCase ? 0 : (flip > 90 ? flip - 180 : flip)),
                          axis: (x: 0, y: 1, z: 0), perspective: 0.55)
    }
}

/// The disc rotates inside the carrier while the printed insert stays fixed to the case.
struct CaseRearPanel<Inlay: View>: View {
    let width: CGFloat
    let style: DiscBackStyle
    let turn: JewelCaseTurn
    var spinClock: DiscSpinClock? = nil
    var spin: Angle = .zero
    var lettering: DiscLettering = .init()
    @Environment(\.jewelCaseColor) private var caseColor
    @ViewBuilder var inlay: Inlay

    var body: some View {
        let k = width / JewelCase.caseWidth
        let side = JewelCase.discDiameter * k
        // Keep the hub and the disc in the same recessed plane behind the printed text.
        let shift = (style == .silver || style == .clearRing) ? turn.trayParallax : 0
        ZStack {
            Image(uiImage: JewelCaseArt.rearCarrier).resizable()
                .scaleEffect(x: shift - 1, y: 1 - shift)
                .offset(x: turn.eyeX * shift * k)
                .clipped()
                .jewelCaseShellTint(caseColor)
            if style == .clearRing {
                // The rear face is already seen through the case's 180° turn; an extra mirror flipped the arc lettering.
                ClearRingDisc(size: side, lettering: lettering, spinClock: spinClock, angle: spin, mirrored: false)
                    .offset(x: -JewelCase.discOffsetX * k)
            } else if style == .silver {
                OpticalDisc(turn: turn, clock: spinClock, angle: spin)
            } else {
                // Preserve non-silver inserts from previous releases.
                Image(uiImage: style.image).resizable()
                    .frame(width: side, height: side)
                    .modifier(CaseFaceRotation(clock: spinClock, angle: spin, open: 1,
                                               turn: 0, visible: true, mirrored: true))
                    .scaleEffect(x: -1, y: 1)
                    .offset(x: -JewelCase.discOffsetX * k)
            }
            // Rectangular paper inlay sits above foil styles; clear-ring prints its own arcs.
            if style != .clearRing {
                inlay.offset(x: -JewelCase.discOffsetX * k)
            }
            Image(uiImage: JewelCaseArt.rearPlate).resizable().scaleEffect(x: -1, y: 1)
                .jewelCaseShellTint(caseColor)
            AcrylicGlints(yaw: turn.yaw)
        }
        .frame(width: width, height: JewelCase.caseHeight * k)
    }
}

extension SleeveArtwork {
    /// Match the lid's easing so the open spread keeps its fitted size.
    static func caseAdjustment(closed: CGSize, pull: CGFloat, flip: Double) -> CGSize {
        let face = CGFloat(JewelCase.openProgress(flip > 90 ? 0 : Double(pull)).face)
        return CGSize(width: closed.width + (1 - closed.width) * face,
                      height: closed.height + (1 - closed.height) * face)
    }

    /// 315: the sleeve as Discography's jewel case — `pull` is the case's open amount; the booklet is the solid cover,
    /// the disc (spinning while this album plays) lies in the tray
    var caseBody: some View {
        let turn = JewelCaseTurn(degrees: flip)
        let model = JewelCaseModel(detail: turn)
        return JewelCaseShell(model: model, opened: pull > 0 && !turn.rear) {
            caseFront
        } rear: {
            if turn.rear { caseBack.transition(.identity) }
        } spine: {
            CaseEdgeStyle.side.jewelCaseShellTint(caseColor)
        }
        .frame(width: DS.sleeve, height: DS.sleeve, alignment: .topLeading)
        .scaleEffect(Self.caseAdjustment(closed: closedCaseAdjustment, pull: pull, flip: flip))
    }

    private var caseBack: some View {
        CaseRearPanel(width: JewelCase.detailCaseRect.width, style: backStyle,
                      turn: JewelCaseTurn(degrees: flip),
                      spinClock: spinClock, spin: spin,
                      lettering: discLettering) {
            if let trackInlay = trackInlay(onDisc: true) {
                trackInlay.equatable().transition(.identity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func trackInlay(onDisc: Bool) -> CaseBackTrackInlay? {
        guard let backTracks else { return nil }
        return CaseBackTrackInlay(tracks: backTracks, accent: backInlayAccent, seed: backInlaySeed,
                                  footer: backInlayFooter,
                                  cover: onDisc ? nil : SleeveCutout(coverName: coverName, artwork: artwork, official: official,
                                                      snapshot: snapshot, solid: true, square: true))
    }

    private var caseFront: some View {
        JewelCaseOpen(open: flip > 90 ? 0 : pull, pageWidth: pageWidth, flip: flip,
                      booklet: SleeveCutout(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot, solid: true, square: true,
                                           onCoverResolved: onCoverResolved).equatable(),
                      // 319: the CD as the site prints it (CaseCD), turned by its seed in the tray (discTurn)
                      disc: CaseCD(open: flip > 90 ? 0 : pull, turn: DiscographySeed.discTurn(official?.id ?? coverName),
                                   coverName: coverName, artwork: artwork, official: official, snapshot: snapshot,
                                   spinClock: spinClock, angle: spin, visible: flip <= 90, trayStyle: backStyle)
                          .id(official?.id ?? coverName),
                      trackInlay: trackInlay(onDisc: false))
    }
}

/// Follow playback within each side, keeping the album's original numbering.
struct CaseTrackPage: Equatable {
    struct Line: Identifiable, Equatable {
        let id: Int
        let rawTitle: String
        let artist: String
        /// Printed length in seconds (full recording, not a demo preview clip).
        var duration: TimeInterval? = nil

        // Only parse the printed text when the equatable insert renders. The queue,
        // version picker and lyric lookup still use the unmodified MusicKit title.
        private static let trailer = try! NSRegularExpression(pattern: #"""
            (?:\s+[-/]\s+|[–—|｜]\s*)? [（(\[【] [^（()）\[\]【】]+ [)）\]】] $
          | (?:\s+[-/]\s+|[–—|｜]) (?: (?!\s[-/]\s) [^（()）\[\]【】–—|｜] )+ $
          | \s+ (?: (?:feat(?:uring)?|ft)(?:\.\s*|\s+).+ | (?:\d{4}\s+)?remaster(?:ed)?(?:\s+\d{4})? ) $
          | (?:现场|現場|演唱会|演唱會|伴奏|混音|不插电|不插電|Live)版 $
        """#, options: [.caseInsensitive, .allowCommentsAndWhitespace])
        private static let annotation = try! NSRegularExpression(pattern: #"""
            ^(?:feat(?:uring)?|ft|with|prod|from)\b
          | \b(?:live|remix|mix|edit|version|acoustic|unplugged|instrumental|remaster(?:ed)?|
                 demo|karaoke|extended|deluxe|slowed|sped\s+up|single|ep|ost|explicit|clean)\b
          | (?:^|\d|\s)ver\.?$
          | 现场|現場|演唱会|演唱會|伴奏|混音|不插电|不插電|版(?:本)?$|^(?:合唱|演唱|原唱|翻唱|歌手)[:：]
          | :\s+
        """#, options: [.caseInsensitive, .allowCommentsAndWhitespace])
        private static let punctuation = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: "（()）[]【】–—|｜-/"))

        private func isCredit(_ label: String) -> Bool {
            if label.caseInsensitiveCompare(artist) == .orderedSame { return true }
            return artist.split(whereSeparator: { "&、,，/".contains($0) }).contains {
                $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(label) == .orderedSame
            }
        }

        var title: String {
            let space = CharacterSet.whitespacesAndNewlines
            var text = rawTitle.trimmingCharacters(in: space)
            if let dash = text.range(of: " - "),
               text[..<dash.lowerBound].caseInsensitiveCompare(artist) == .orderedSame {
                text = String(text[dash.upperBound...]).trimmingCharacters(in: space)
            }
            while let match = Self.trailer.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range, in: text), range.lowerBound != text.startIndex {
                let label = text[range].trimmingCharacters(in: Self.punctuation)
                guard Self.annotation.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil
                        || isCredit(label) else { break }
                text = text[..<range.lowerBound].trimmingCharacters(in: space)
            }
            return text.isEmpty ? rawTitle : text
        }

        private static let featurePattern = try! NSRegularExpression(
            pattern: #"[（(\[]\s*((?:feat(?:uring)?|ft)\.?\s+[^（()）\[\]]+?)\s*[)）\]]|(?:^|\s)((?:feat(?:uring)?|ft)\.\s+.+)$"#,
            options: [.caseInsensitive])

        /// "(feat. …)" credit printed small after the duration, as on a jewel-case back insert.
        var feature: String? {
            let text = rawTitle
            guard let m = Self.featurePattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            for g in 1...2 where m.range(at: g).location != NSNotFound {
                if let r = Range(m.range(at: g), in: text) {
                    var label = String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let re = try? NSRegularExpression(pattern: #"(?i)^(feat(?:uring)?|ft)\.?\s*"#) {
                        label = re.stringByReplacingMatches(in: label, range: NSRange(label.startIndex..., in: label), withTemplate: "")
                    }
                    return label.isEmpty ? nil : "(feat. \(label))"
                }
            }
            return nil
        }

        /// m:ss (h:mm:ss past an hour); nil when the length is unknown.
        var durationText: String? {
            guard let d = duration, d.isFinite, d > 0 else { return nil }
            let total = Int(d.rounded())
            let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
            return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
        }
    }

    static let capacity = 8
    let sideStart: Int
    let numberTemplate: String
    let lines: [Line]
    let playingIndex: Int?

    /// Reserve the small feat. column only when a printed line carries a credit.
    var hasFeature: Bool { lines.contains { $0.feature != nil } }

    static func sideBStart(count: Int) -> Int { (count + 1) / 2 }

    /// t1928u: every track of the album, for the clear-ring disc arcs (the inlay keeps its side paging).
    init?(allSongs songs: [Song]?) {
        guard let songs, !songs.isEmpty else { return nil }
        self.playingIndex = nil
        sideStart = 0
        numberTemplate = String(format: "%02d.", songs.count)
        lines = songs.indices.prefix(6).map {
            Line(id: $0, rawTitle: songs[$0].title, artist: songs[$0].artistName,
                 duration: DemoLibrary.lyricsDuration(for: songs[$0]) ?? songs[$0].duration)
        }
    }

    init?(_ songs: [Song]?, playingIndex: Int?) {
        guard let songs, !songs.isEmpty else { return nil }
        self.playingIndex = playingIndex.flatMap { songs.indices.contains($0) ? $0 : nil }
        let index = self.playingIndex ?? 0
        let split = Self.sideBStart(count: songs.count)
        let side = index < split ? 0..<split : split..<songs.count
        sideStart = side.lowerBound
        numberTemplate = String(format: "%02d.", songs.count)
        // Keep the first eight in place, then retire one line per new song.
        let first = max(side.lowerBound, index + 1 - Self.capacity)
        let end = min(first + Self.capacity, side.upperBound)
        lines = (first..<end).map {
            Line(id: $0, rawTitle: songs[$0].title, artist: songs[$0].artistName,
                 duration: DemoLibrary.lyricsDuration(for: songs[$0]) ?? songs[$0].duration)
        }
    }
}

/// One printed insert for the open lid and the reverse of the case in lyrics mode.
struct CaseBackTrackInlay: View, Equatable {
    let tracks: CaseTrackPage
    var accent: Color = .white
    var seed: String = ""
    var footer: [String] = []
    let cover: SleeveCutout?

    private struct TrackLines: View {
        let tracks: CaseTrackPage
        let accent: Color
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @ScaledMetric(relativeTo: .footnote) private var pitch: CGFloat = 16.5
        private let featureWidth: CGFloat = 34

        var body: some View {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(tracks.lines) { line in
                    let playing = tracks.playingIndex == line.id
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        // Reserve the same number column even across 99 → 100.
                        Text(verbatim: tracks.numberTemplate).hidden()
                            .overlay(alignment: .leading) {
                                Text(String(format: "%02d.", line.id + 1))
                                    .foregroundStyle(playing ? accent : Color.white.opacity(0.95))
                            }
                            .monospacedDigit()
                            .sideATextStyle(.footnote, weight: .semibold)
                            .fixedSize()
                        Text(line.title)
                            .sideATextStyle(.footnote, weight: playing ? .bold : .semibold)
                            .foregroundStyle(accent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 6)
                        // Duration column, right-aligned with monospaced digits; the feat. credit
                        // sits after it in small print, so the column stays aligned on every row.
                        Text(verbatim: "0:00").hidden()
                            .overlay(alignment: .trailing) {
                                Text(line.durationText ?? "")
                                    .foregroundStyle(accent)
                            }
                            .monospacedDigit()
                            .sideATextStyle(.footnote, weight: playing ? .bold : .semibold)
                            .fixedSize()
                        if tracks.hasFeature {
                            Text(line.feature ?? "")
                                .font(.system(size: 6.5, weight: .regular))
                                .foregroundStyle(accent.opacity(0.82))
                                .lineLimit(2)
                                .minimumScaleFactor(0.7)
                                .multilineTextAlignment(.leading)
                                .frame(width: featureWidth, alignment: .leading)
                        }
                    }
                    .frame(height: pitch)
                    .transition(.move(edge: line.id == tracks.lines.first?.id ? .top : .bottom))
                }
            }
            .clipped()
            .animation(reduceMotion ? nil : Motion.poolClose, value: tracks.lines.first?.id)
        }
    }

    var body: some View {
        GeometryReader { geo in
            let pad: CGFloat = max(7, geo.size.width * 0.04)
            let micro = max(2.6, min(3.3, geo.size.width * 0.017))
            let barH = max(13, geo.size.height * 0.088)
            let barW = min(geo.size.width * 0.36, 72)
            let bottomPad: CGFloat = max(3.5, geo.size.width * 0.018)
            ZStack(alignment: .topLeading) {
                if let cover {
                    // Printed booklet inside the open lid. The clear rear case
                    // only carries the lettering, above the moving silver disc.
                    JewelCase.trayColor
                    cover.equatable()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: 8)
                        .scaleEffect(1.06)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                    Color.black.opacity(0.55)
                }
                VStack(alignment: .leading, spacing: 0) {
                    // The insert has a fixed physical size. Leave the barcode and legal copy anchored below.
                    TrackLines(tracks: tracks, accent: accent)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .id(tracks.sideStart)
                    Spacer(minLength: 4)
                    // t1877u: long legal paragraph's last line shares the barcode bars' bottom edge (not the digits).
                    // t1881u: 01. numbers, barcode bars, and digits under the bars share one leading edge.
                    // Digits sit under the bars only; footer sits on a tight bottom margin in the inlay plane.
                    let digitSize = max(2.6, micro * 0.9)
                    let legal = footer.joined(separator: " ").trimmingCharacters(in: .whitespaces)
                    VStack(alignment: .leading, spacing: 1.2) {
                        HStack(alignment: .bottom, spacing: 6) {
                            CaseInlayBarcode(seed: seed.isEmpty ? "sidea" : seed)
                                .frame(width: barW, height: barH)
                            if !legal.isEmpty {
                                Text(legal)
                                    .font(.system(size: micro, weight: .regular))
                                    .foregroundStyle(Color.white.opacity(0.76))
                                    .lineSpacing(-0.6)
                                    .multilineTextAlignment(.leading)
                                    .lineLimit(10)
                                    .minimumScaleFactor(0.65)
                                    .frame(maxWidth: .infinity, alignment: .bottomLeading)
                            }
                        }
                        Text(CaseInlayBarcode.digits(from: seed.isEmpty ? "sidea" : seed))
                            .font(.system(size: digitSize, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .tracking(0.35)
                            .frame(width: barW, alignment: .leading)
                    }
                }
                .padding(EdgeInsets(top: pad, leading: pad * 0.55, bottom: bottomPad, trailing: pad * 0.55))
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .compositingGroup()
        }
        .frame(width: JewelCase.bookletSize * JewelCase.detailK,
               height: JewelCase.bookletSize * JewelCase.detailK)
        .allowsHitTesting(false)
    }

}

/// t1862u: printed-inlay barcode look, deterministic from the album id (not an official UPC).
struct CaseInlayBarcode: View {
    let seed: String
    var body: some View {
        Canvas { ctx, size in
            let widths = Self.pattern(from: seed)
            let total = widths.reduce(0, +)
            guard total > 0, size.width > 2, size.height > 1 else { return }
            // t1881u: no leading quiet — first bar starts at x = 0, flush with 01. and the digits below.
            // A slim trailing quiet keeps the last bar from flushing into the legal column.
            let trailingQuiet = max(0.6, size.width * 0.02)
            let unit = (size.width - trailingQuiet) / total
            var x: CGFloat = 0
            var ink = true
            for w in widths {
                let bw = max(0.35, w * unit)
                if ink {
                    let rect = CGRect(x: x, y: 0, width: bw, height: size.height)
                    ctx.fill(Path(rect), with: .color(Color.white.opacity(0.9)))
                }
                x += bw
                ink.toggle()
            }
        }
        .accessibilityHidden(true)
    }

    static func pattern(from seed: String) -> [CGFloat] {
        var state = fnv(seed)
        var widths: [CGFloat] = [2, 1, 2]
        for _ in 0..<32 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            widths.append(CGFloat((state >> 33) % 4) + 1)
        }
        widths += [2, 1, 2]
        return widths
    }

    static func digits(from seed: String) -> String {
        var state = fnv(seed + "-digits")
        var chars: [Character] = []
        for i in 0..<12 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            chars.append(Character(String((state >> 33) % 10)))
            if i == 3 || i == 7 { chars.append(" ") }
        }
        return String(chars)
    }

    private static func fnv(_ seed: String) -> UInt64 {
        var h: UInt64 = 14_695_981_039_346_656_037
        for b in seed.utf8 {
            h ^= UInt64(b)
            h = h &* 1_099_511_628_211
        }
        return h
    }
}

/// TEMP (332, user test 17:44) — sample back cover on the case's flipped side, all albums. Seen from the back the
/// booklet slot is mirrored (hinge on the right), so the image sits in the mirrored booklet rect over a clear case back.
struct TempBackCover: View {
    static let enabled = false  // t1874u: photo sample retired; flipped back shows the silver disc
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
            if let snapshot, snapshot.image != nil || !snapshot.remote {
                snapshot.content
                    .onChange(of: snapshot.image, initial: true) { _, image in onCoverResolved?(image) }
            } else if artwork != nil || official != nil {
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
    var lightOnly = false
    @StateObject private var motion = GyroTiltMotion()
    @State private var strength: Double = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var running: Bool { active && !reduceMotion && scenePhase == .active }

    func body(content: Content) -> some View {
        let t = motion.tilt, k = lightOnly ? 0 : strength
        let radians = strength * .pi / 180
        content
            .environment(\.caseLightTilt, CGSize(width: -t.width * radians, height: t.height * radians))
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

/// The case tilts and scales to fit as the lid swings to `lidOpenAngleNarrow`
/// (110°, a phone) while the body turns back by rise = (180° − 110°) / 2 · swing about the hinge and the hinge slides
/// to the middle — an open book, the booklet's back page in the lid, the disc in the tray.
/// The base walls are projected through the same camera as the tray and lid.
struct JewelCaseOpen<Booklet: View, Disc: View>: View {
    let open: CGFloat
    let pageWidth: CGFloat
    let flip: Double
    let booklet: Booklet
    let disc: Disc
    let trackInlay: CaseBackTrackInlay?
    @Environment(\.jewelCaseColor) private var caseColor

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
        return Fit(scale: s, dx: -(b.0 + b.1) / 2, dy: (ct + cb) / 2 - (b.2 + b.3) / 2,
                   size: CGSize(width: b.1 - b.0, height: b.3 - b.2))
    }

    var body: some View {
        let k = JewelCase.detailK                                         // 318: pt per mm (the whole case = the sleeve's width)
        let (face, swing) = JewelCase.openProgress(Double(open))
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
        let insideVisible = lidTheta > .pi / 2
        let bodyT = Self.transform(theta: rise, height: h, hingeX: hx, tilt: tilt, scale: scale, cx: cx, cy: cy)
        let lidT = Self.transform(theta: lidTheta, height: h, hingeX: hx, tilt: tilt, scale: scale, cx: cx, cy: cy)
        let discU = JewelCase.caseWidth / 2 + JewelCase.discOffsetX - JewelCase.hingeInset
        let discSide = JewelCase.discDiameter * k
        let bookletX = (JewelCase.bookletLeft - JewelCase.hingeInset) * k, bookletY = (JewelCase.caseHeight - JewelCase.bookletSize) / 2 * k
        // 319: softReflection for each half's actual pose (SheenBand), camera = this perspective (900 pt)
        let bodyRot = SheenBand.rotation([(CGFloat(-rise), 0, 1, 0), (CGFloat(tilt), 1, 0, 0)])
        let cam = Double(Self.camera)
        let bodyBand = SheenBand.strengths(rotation: bodyRot, camera: cam, halfHeight: Double(h * scale / 2))
        let discBand = SheenBand.strengths(rotation: bodyRot, camera: cam, halfHeight: Double(discSide * scale / 2))
        ZStack(alignment: .topLeading) {
            OpenCaseShell(transform: bodyT, tiltProgress: CGFloat(face), lid: false)
            // body: clear base, transparent tray with the raised ring round the well, ribbed hinge strip, clips, the disc
            ZStack(alignment: .topLeading) {
                // The carrier stays attached to the front of the clear base.
                Image(uiImage: JewelCaseArt.detailBody).resizable().interpolation(.high).jewelCaseShellTint(caseColor)
                    // 319: drawn with a transparent JewelCaseArt.detailPad border → the posed edges are filtered, not jagged
                    .frame(width: (JewelCase.caseWidth + 2 * JewelCaseArt.detailPad) * k, height: h + 2 * JewelCaseArt.detailPad * k)
                    .offset(x: -(JewelCase.hingeInset + JewelCaseArt.detailPad) * k, y: -JewelCaseArt.detailPad * k)
                // Once the tray opens the same hinge moves with the carrier.
                if open > 0 {
                    JewelCaseHinge(width: JewelCase.caseWidth * k)
                        .offset(x: -JewelCase.hingeInset * k)
                        .transition(.identity)
                }
                disc
                    .frame(width: DS.disc, height: DS.disc)
                    .scaleEffect(discSide / DS.disc)
                    .position(x: discU * k, y: h / 2)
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

            // The moving lid still has an edge when the cover is seen end-on.
            OpenCaseShell(transform: lidT, tiltProgress: CGFloat(face), lid: true)
            // lid: the booklet's cover outside; past 90° its back page — then the clear plate, sheen, tabs
            ZStack(alignment: .topLeading) {
                // 318: the lid's half-round tabs sit just behind the booklet (makeLidShellGeometry)
                Image(uiImage: JewelCaseArt.detailTabs).resizable().interpolation(.high).jewelCaseShellTint(caseColor)
                    // 319: drawn with a transparent JewelCaseArt.detailPad border → the posed edges are filtered, not jagged
                    .frame(width: (JewelCase.caseWidth + 2 * JewelCaseArt.detailPad) * k, height: h + 2 * JewelCaseArt.detailPad * k)
                    .offset(x: -(JewelCase.hingeInset + JewelCaseArt.detailPad) * k, y: -JewelCaseArt.detailPad * k)
                // Lay out both faces before the hinge crosses 90°. At that
                // frame only their visibility changes, even with a long tracklist.
                if open > 0, let trackInlay {
                    trackInlay.equatable()
                        .scaleEffect(x: -1, y: 1)
                        .offset(x: bookletX, y: bookletY)
                        .opacity(insideVisible ? 1 : 0)
                        .accessibilityHidden(!insideVisible)
                }
                if open < 1 {
                    booklet
                        .frame(width: DS.sleeve, height: DS.sleeve)
                        .scaleEffect(JewelCase.bookletSize * k / DS.sleeve, anchor: .topLeading)   // 318: booklet 120 of the 142 mm
                        .frame(width: JewelCase.bookletSize * k, height: JewelCase.bookletSize * k, alignment: .topLeading)
                        .overlay { MotionCoverOverlay() }
                        .compositingGroup()
                        .mask(FeatherMask.view)   // 334: filtered booklet edge under the tilt (same mask as the flight booklet)
                        .offset(x: bookletX, y: bookletY)
                        .opacity(insideVisible ? 0 : 1)
                        .accessibilityHidden(insideVisible)
                }
                // Clear lid, flanges and stop ribs.
                Image(uiImage: JewelCaseArt.detailLid).resizable().interpolation(.high).jewelCaseShellTint(caseColor)
                    // 319: drawn with a transparent JewelCaseArt.detailPad border → the posed edges are filtered, not jagged
                    .frame(width: (JewelCase.caseWidth + 2 * JewelCaseArt.detailPad) * k, height: h + 2 * JewelCaseArt.detailPad * k)
                    .offset(x: -(JewelCase.hingeInset + JewelCaseArt.detailPad) * k, y: -JewelCaseArt.detailPad * k)
                    .allowsHitTesting(false)
                AcrylicGlints(yaw: CGFloat(flip * .pi / 180 - lidTheta), pitch: CGFloat(tilt))
                    .offset(x: -JewelCase.hingeInset * k)
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .projectionEffect(ProjectionTransform(lidT))
        }
        .frame(width: DS.sleeve, height: DS.sleeve, alignment: .topLeading)
    }
}

/// The tray and lid share a hinge at z = 0. Their walls extend in
/// opposite directions, together accounting for the full case thickness.
private struct OpenCaseShell: View {
    let transform: CATransform3D
    let tiltProgress: CGFloat
    let lid: Bool
    @Environment(\.jewelCaseColor) private var caseColor

    var body: some View {
        let k = JewelCase.detailK
        let x = -JewelCase.hingeInset * k
        let w = JewelCase.caseWidth * k, h = JewelCase.caseHeight * k
        let lidDepth = JewelCase.dataDepth - JewelCase.discThickness
        let d = (lid ? lidDepth : JewelCase.caseDepth - lidDepth) * k * tiltProgress
        let angle: CGFloat = lid ? -.pi / 2 : .pi / 2
        let side = CATransform3DMakeRotation(angle, 0, 1, 0)
        let rail = CATransform3DMakeRotation(-angle, 1, 0, 0)
        ZStack(alignment: .topLeading) {
            if !lid {
                let back = CATransform3DMakeTranslation(x, 0, -d)
                Image(uiImage: JewelCaseArt.rearPlate).resizable()
                    .jewelCaseShellTint(caseColor)
                    .frame(width: w, height: h)
                    .projectionEffect(ProjectionTransform(CATransform3DConcat(back, transform)))
            }
            if tiltProgress > 0 {
                ForEach([false, true], id: \.self) { far in
                    let edgeX = CATransform3DMakeTranslation(far ? x + w : x, 0, 0)
                    let edgeY = CATransform3DMakeTranslation(x, far ? h : 0, 0)
                    if far || !lid {
                        CaseEdgeStyle.side
                            .jewelCaseShellTint(caseColor)
                            .frame(width: d, height: h)
                            .projectionEffect(ProjectionTransform(CATransform3DConcat(CATransform3DConcat(side, edgeX), transform)))
                            .opacity(tiltProgress)
                    }
                    CaseEdgeStyle.horizontal
                        .jewelCaseShellTint(caseColor)
                        .frame(width: w, height: d)
                        .projectionEffect(ProjectionTransform(CATransform3DConcat(CATransform3DConcat(rail, edgeY), transform)))
                        .opacity(tiltProgress)
                }
            }
        }
        .frame(width: 0, height: 0, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 319: Discography's soft reflection, CD face, per-album disc turn

/// scene.ts seedFrom: FNV-1a over the id's UTF-16 code units → 0…1 (each case's own wear / disc turn)
enum DiscographySeed {
    static func hash(_ text: String) -> UInt32 {
        var h: UInt32 = 2166136261
        for u in text.utf16 { h = (h ^ UInt32(u)) &* 16777619 }
        return h
    }
    static func from(_ text: String) -> Double { Double(hash(text)) / 4294967295 }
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

/// Both faces use the playback clock. The mirrored tray reverses the back's
/// coordinates, so compensate here to keep the same on-screen direction.
private struct CaseFaceRotation: ViewModifier {
    let clock: DiscSpinClock?
    let angle: Angle
    let open: CGFloat
    let turn: Double
    let visible: Bool
    var mirrored = false

    func body(content: Content) -> some View {
        if let clock {
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !visible || clock.paused)) { frame in
                // The lid travels independently. Scaling the accumulated angle by
                // its progress would spin the stopped disc backwards on close.
                content.rotationEffect(rotation(clock.angle(frame.date)))
            }
        } else {
            content.rotationEffect(rotation(VinylDiscView.shown(angle.degrees, pull: open)))
        }
    }

    private func rotation(_ phase: Double) -> Angle {
        .degrees((phase + turn) * (mirrored ? -1 : 1))
    }
}

/// The label rotates around a clear, unlined hub. The tray fingers stay
/// visible through it. Only the outer rim carries a specular highlight.
struct CaseCD: View {
    let open: CGFloat
    let turn: Double
    let coverName: String
    let artwork: Artwork?
    let official: OfficialCoverQuery?
    let snapshot: MiniArtworkSnapshot?
    let spinClock: DiscSpinClock?
    let angle: Angle
    var visible = true
    var trayStyle: DiscBackStyle? = nil
    /// Mini bar hides the print during a cover flight; the jewel-case tray leaves this on.
    var showsPrint: Bool = true
    var onResolved: ((MiniArtworkSnapshot) -> Void)? = nil
    // Both callers key the disc by artwork. A cache miss still mounts the loader.
    @State private var printResolved = false

    var body: some View {
        let swing = trayStyle == nil ? 1 : JewelCase.openProgress(Double(open)).1
        if trayStyle == .clearRing {
            // t1928u: the open tray shows the clear-ring disc itself, not the printed cover.
            ClearRingDisc(size: DS.disc, spinClock: spinClock, angle: angle)
                .colorMultiply(Color(white: JewelCase.discClosedShade + (1 - JewelCase.discClosedShade) * swing))
                .frame(width: DS.disc, height: DS.disc)
        } else {
        ZStack {
            // Keep the resolved artwork mounted through source/flight handoffs.
            print
                .modifier(CaseFaceRotation(clock: spinClock, angle: angle, open: open,
                                           turn: turn, visible: visible))
                .opacity(showsPrint ? 1 : 0)
                .animation(nil, value: showsPrint)
            if trayStyle != nil || !showsPrint || snapshot?.image != nil || printResolved {
                Image(uiImage: CaseCDArt.chrome).resizable().allowsHitTesting(false)
            }
        }
        .colorMultiply(Color(white: JewelCase.discClosedShade + (1 - JewelCase.discClosedShade) * swing))
        .background {
            // On a cold miss leave the unprinted foil in the tray. The lid's
            // closed shade belongs to the print, not this temporary disc.
            if let trayStyle, snapshot?.image == nil, !printResolved {
                Image(uiImage: trayStyle.image).resizable()
                    .clipShape(CDRing(inner: 0.31), style: FillStyle(eoFill: true))
            }
        }
        .frame(width: DS.disc, height: DS.disc)
        }
    }

    private var print: some View {
        CaseCDPrint(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot,
                    onResolved: onResolved, printResolved: $printResolved).equatable()
    }
}

struct CaseCDPrint: View, Equatable {
    var coverName: String
    var artwork: Artwork?
    var official: OfficialCoverQuery?
    var snapshot: MiniArtworkSnapshot?
    var onResolved: ((MiniArtworkSnapshot) -> Void)? = nil
    @Binding var printResolved: Bool
    @Environment(\.displayScale) private var displayScale
    static func == (a: Self, b: Self) -> Bool {
        a.coverName == b.coverName && a.artwork == b.artwork && a.official == b.official
            && a.snapshot?.cacheKey == b.snapshot?.cacheKey && a.snapshot?.image === b.snapshot?.image
    }
    var body: some View {
        Group {
                // 494: a snapshot without a bitmap must not hide ArtworkFill,
                // or the disc stays on the dark substrate and never reloads.
                if let snapshot, snapshot.image != nil { snapshot.content }
                else if artwork != nil || official != nil {
                    ArtworkFill(artwork: artwork, official: official, onResolved: { image in
                        // Keep the foil behind MusicKit's local ArtworkImage: it
                        // has no bitmap callback. The mini player owns its own foil.
                        let ready = image != nil || (onResolved != nil &&
                            artwork?.url(width: 1, height: 1)?.scheme?.lowercased() == "musickit")
                        if printResolved != ready { printResolved = ready }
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
        .clipShape(CDRing(inner: 0.31), style: FillStyle(eoFill: true))
    }

    private func reportAsset() {
        printResolved = UIImage(named: coverName) != nil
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

enum DiscBackStyle: String, CaseIterable, Identifiable {
    case silver, clearRing, prism, steel, pearl, bloom, lime
    static let key = "vinyl.discBackStyle"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .silver: return L("默认折光")
        case .clearRing: return L("四周透明")
        case .prism: return L("棱镜")
        case .steel: return L("钢刷")
        case .pearl: return L("珠光")
        case .bloom: return L("花影")
        case .lime: return L("青柠")
        }
    }

    // Only material changes need a new bitmap. The tray and its hub stay fixed
    // while this single layer rotates. Release optional finishes under pressure.
    @MainActor private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 10 * 1024 * 1024
        return cache
    }()

    @MainActor var image: UIImage {
        if self == .silver { return CaseCDArt.silver }
        if self == .clearRing {
            return ClearRingDisc.image(size: DS.disc, lettering: .init())
        }
        return rendered(side: DS.disc)
    }

    @MainActor private func rendered(side: CGFloat) -> UIImage {
        let key = "\(rawValue)-\(side)" as NSString
        if let hit = Self.images.object(forKey: key) { return hit }
        let format = UIGraphicsImageRendererFormat()
        format.preferredRange = .standard
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            CaseCDArt.drawDataSide(renderer.cgContext, in: CGRect(origin: .zero, size: size), style: self)
        }
        if let bitmap = image.cgImage {
            Self.images.setObject(image, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
        }
        return image
    }

    /// The light reflected by the foil as a function of angle. Matching the
    /// first and last colors keeps the rotating dial free of a radial seam.
    fileprivate var reflections: [(CGFloat, Int)]? {
        switch self {
        case .silver, .clearRing: return nil
        case .prism:
            return [
                (0, 0xa6a99e), (8, 0x888784), (17, 0x767789), (22, 0x634fcc),
                (26, 0x0184fc), (29, 0x1ddfdf), (32, 0x64ef89), (36, 0xffec45),
                (40, 0xff9331), (44, 0xf85c57), (48, 0xd6848b), (55, 0xb5b0aa),
                (65, 0xeae6d8), (69, 0xffffff), (72, 0xe7dbb8), (77, 0xdf937d),
                (80, 0xe989bc), (83, 0xb1b5e5), (86, 0x94c4d3), (97, 0x939192),
                (117, 0x686560), (128, 0x8e8882), (136, 0xb6b1a5), (141, 0x9fbbbf),
                (145, 0x1ac5c3), (149, 0x217ff0), (153, 0x8846ed), (157, 0xd657c2),
                (161, 0xfb756a), (166, 0xffb859), (170, 0xffeea0), (174, 0xfffdee),
                (183, 0xd4d0c5), (198, 0x817d72), (212, 0x928b82), (220, 0x9ca9a4),
                (224, 0x62bbba), (227, 0x5b7ce5), (230, 0x9f50cf), (233, 0xe075a2),
                (236, 0xe7a892), (242, 0xb6ab9b), (254, 0x706f69), (270, 0x8c9191),
                (279, 0x7b8899), (283, 0x4e75bb), (286, 0x36adcc), (291, 0x58e5a2),
                (295, 0xe0f25b), (301, 0xffcb46), (306, 0xff8b57), (312, 0xbb8272),
                (321, 0x979281), (331, 0xb3b1a5), (344, 0xf8f8ec), (347, 0xceeff1),
                (349, 0xa7c3ec), (351, 0xcdb0d4), (354, 0xe4c4ab), (360, 0xa6a99e)
            ]
        case .steel:
            return [
                (0, 0xb7bbc2), (24, 0x797f89), (51, 0xa6adb6), (73, 0xedf1f5),
                (88, 0xffffff), (101, 0xe2e5e9), (128, 0x888d95), (154, 0x646975),
                (184, 0xbec2c7), (208, 0xf9f8f6), (225, 0xf4f4f3), (253, 0xb8bcc1),
                (280, 0x838894), (301, 0xadb3bd), (332, 0xf6fbff), (360, 0xb7bbc2)
            ]
        case .pearl:
            return [
                (0, 0xf5bedb), (43, 0xffeadb), (82, 0xdac4f1), (129, 0x91c5f5),
                (174, 0xccedff), (218, 0xfffaf9), (255, 0xffb7d9), (293, 0xcdc7ff),
                (328, 0xabe5f9), (360, 0xf5bedb)
            ]
        case .bloom:
            return [(0, 0x136343), (70, 0x194b35), (125, 0x579461), (203, 0x85b971),
                    (240, 0xc4d28b), (289, 0x60a171), (325, 0x294d2c), (360, 0x136343)]
        case .lime:
            return [(0, 0xb9f604), (36, 0xebff43), (45, 0xf7ff94), (68, 0xdcff00),
                    (117, 0xa3e900), (161, 0xbbfc09), (199, 0xe8ff36), (235, 0xd6ff00),
                    (284, 0xa1e200), (310, 0x8cdb0c), (333, 0xcaff26), (360, 0xb9f604)]
        }
    }

    /// Coordinates here use the disc radius as one unit. Fine-grained finishes
    /// use a tiled texture or a single radial gradient, never a screen-sized pixel loop.
    fileprivate func drawTexture(_ c: CGContext, center: CGPoint, radius: CGFloat) {
        guard self != .silver else { return }
        c.saveGState()
        defer { c.restoreGState() }
        c.translateBy(x: center.x, y: center.y)
        c.scaleBy(x: radius, y: radius)
        let space = CGColorSpaceCreateDeviceRGB()
        switch self {
        case .silver, .clearRing: return
        case .steel, .prism:
            let strength: CGFloat = self == .steel ? 0.24 : 0.052
            // Keep brushed lines at least one pixel apart on the small swatches.
            let pixelRadius = hypot(c.ctm.a, c.ctm.b)
            let lines = min(210, max(2, Int(pixelRadius * 0.60)))
            let colors = (0...lines).map { i in
                let amount = CGFloat((i * 137 + i * i * 13) % 59) / 58
                return CGColor(gray: i.isMultiple(of: 2) ? 0 : 1, alpha: amount * strength)
            }
            if let grooves = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) {
                c.drawRadialGradient(grooves, startCenter: .zero, startRadius: 0.37,
                                     endCenter: .zero, endRadius: 0.986, options: [])
            }
        case .pearl, .bloom, .lime:
            if self == .bloom, let flower = Self.flower {
                c.interpolationQuality = .high
                c.draw(flower, in: CGRect(x: -1, y: -1, width: 2, height: 2))
            }
            if let speckle = Self.speckle {
                let grain: CGFloat = self == .pearl ? 0.30 : (self == .bloom ? 0.19 : 0.065)
                c.setAlpha(grain)
                c.interpolationQuality = .medium
                c.draw(speckle, in: CGRect(x: 0, y: 0, width: 0.285, height: 0.285), byTiling: true)
            }
        }
    }

    private static let speckle: CGImage? = {
        guard let tile = CGContext(data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                   space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var seed: UInt32 = 438
        func point() -> CGFloat {
            seed = seed &* 1664525 &+ 1013904223
            return CGFloat(seed >> 16) * 80 / 65536
        }
        for gray: CGFloat in [0.2, 1, 1] {
            tile.setFillColor(CGColor(gray: gray, alpha: 0.76))
            tile.fill((0..<900).map { _ in CGRect(x: point(), y: point(), width: 1, height: 1) })
        }
        return tile.makeImage()
    }()

    /// Paint at low resolution for the soft edges of a defocused flower print.
    private static let flower: CGImage? = {
        let space = CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: nil, width: 176, height: 176, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.translateBy(x: 88, y: 88)
        c.scaleBy(x: 88, y: 88)
        func spot(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                  _ rgb: Int, _ alpha: CGFloat, _ core: CGFloat) {
            func color(_ a: CGFloat) -> CGColor {
                CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                        blue: CGFloat(rgb & 255) / 255, alpha: a)
            }
            let colors = [color(alpha), color(alpha * 0.92), color(0)]
            guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, core, 1]) else { return }
            c.saveGState()
            c.translateBy(x: x, y: y)
            c.scaleBy(x: w, y: h)
            c.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                                 endCenter: .zero, endRadius: 1, options: [])
            c.restoreGState()
        }
        spot(-0.58, -0.44, 0.76, 0.52, 0xaad56d, 0.85, 0.15)
        spot(0.56, 0.84, 0.52, 0.67, 0xd9f592, 0.76, 0.15)
        spot(0.76, 0.27, 0.56, 0.25, 0x76bf68, 0.75, 0.22)
        spot(0.56, -0.67, 0.54, 0.47, 0x00382a, 0.88, 0.32)
        spot(0.94, -0.44, 0.23, 0.43, 0xb2dd57, 0.62, 0.21)
        spot(-0.14, 0.90, 0.25, 0.26, 0xfffee0, 0.44, 0.25)

        c.translateBy(x: -0.43, y: 0.11)
        spot(0, 0, 1.3, 1.2, 0xfffde6, 0.25, 0.36)
        let petals: [(CGFloat, CGFloat, CGFloat)] = [
            (0.32, 1.02, 0.30), (1.37, 0.81, 0.26), (2.49, 1.04, 0.36),
            (3.58, 0.95, 0.30), (4.61, 1.06, 0.35), (5.56, 0.92, 0.26)
        ]
        for (angle, length, width) in petals {
            c.saveGState()
            c.rotate(by: angle)
            c.scaleBy(x: length, y: width)
            spot(0.51, 0, 0.63, 1.30, 0xfff8d2, 0.43, 0.16)
            spot(0.53, 0, 0.535, 0.94, 0xfffcec, 0.98, 0.57)
            spot(0.59, 0.14, 0.42, 0.81, 0xfffffe, 0.89, 0.55)
            c.restoreGState()
        }
        spot(0, 0, 0.39, 0.42, 0xfffee7, 0.89, 0.36)
        spot(0, 0, 0.33, 0.27, 0xffd771, 0.61, 0.12)
        return c.makeImage()
    }()
}

/// the disc's static parts (they don't change as it turns), drawn once at DS.disc
enum CaseCDArt {
    /// Cache the foil independently so only the disc moves under the rear panel.
    static let silver: UIImage = {
        let rect = CGRect(x: 0, y: 0, width: DS.disc, height: DS.disc)
        return UIGraphicsImageRenderer(size: rect.size).image { renderer in
            drawDataSide(renderer.cgContext, in: rect)
        }
    }()

    static func drawDataSide(_ c: CGContext, in rect: CGRect, style: DiscBackStyle = .silver) {
        let radius = min(rect.width, rect.height) / 2
        guard radius > 0 else { return }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        func circle(_ fraction: CGFloat) -> CGRect {
            let r = radius * fraction
            return CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)
        }
        let space = CGColorSpaceCreateDeviceRGB()
        // Degrees clockwise from the right edge, with straight silver between
        // the narrow diffracted highlights on the two sides of the disc.
        // Warm silver base with needle-like white/gold radials and soft cyan/magenta fans.
        let fan: [(CGFloat, Int)] = style.reflections ?? [
            (0, 0xb8b3a8), (6, 0xd4c4b8), (12, 0xc9b8c8), (18, 0xa8c4d0),
            (24, 0x9eb8c4), (36, 0xb0b8b4), (52, 0xa8b0aa), (78, 0xb4c0c4),
            (110, 0xc8d4d8), (132, 0xd8e4ea), (148, 0xe8d0e0), (158, 0xc0e0ec),
            (168, 0xffd8c8), (174, 0xfff4d0), (180, 0xffffff), (186, 0xfff8e8),
            (192, 0xffffff), (198, 0xf0e8ff), (204, 0xd0e8f0), (214, 0xa8b4bc),
            (230, 0x9aa8a8), (248, 0xa0b0b4), (268, 0x98a8a4), (288, 0xa8b8c0),
            (302, 0xc8e8f0), (310, 0xffffff), (318, 0xfff6d8), (324, 0xe8f4ff),
            (330, 0xffffff), (338, 0xd8e8ec), (346, 0xe8f8f4), (354, 0xc4d4cc),
            (360, 0xb8b3a8)
        ]
        let colors = fan.map { _, rgb in
            CGColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        let hole: CGFloat = 0.127, mirror: CGFloat = 0.365
        c.saveGState()
        defer { c.restoreGState() }
        c.addEllipse(in: circle(1))
        c.addEllipse(in: circle(hole))
        c.clip(using: .evenOdd)
        c.saveGState()
        c.addEllipse(in: circle(1))
        c.addEllipse(in: circle(mirror))
        c.clip(using: .evenOdd)
        let light = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: fan.map { $0.0 / 360 })
        CGContextDrawConicGradient(c, light, center, 0)
        style.drawTexture(c, center: center, radius: radius)
        c.restoreGState()

        // A translucent hub exposes the rosette. Dark and bright returns on
        // either side of the mirror band and cut edge give the foil depth.
        let rings: [(CGFloat, CGFloat, CGFloat)] = [
            (hole, 0.14, 0.55), (0.132, 1, 0.79), (0.139, 0.94, 0.46),
            (0.29, 0.91, 0.63), (0.335, 0.98, 0.65), (0.347, 1, 0.86),
            (0.359, 0.26, 0.67), (mirror, 0.09, 0.71), (0.375, 0.30, 0.12),
            (0.39, 1, 0.12), (0.71, 1, 0), (0.966, 1, 0.10), (0.982, 0.22, 0.05),
            (0.988, 0.10, 0.56), (0.993, 1, 0.65), (1, 0.20, 0.52)
        ]
        let tones = rings.map { _, v, a in CGColor(red: v * 0.95, green: v * 0.97, blue: v, alpha: a) }
        if let relief = CGGradient(colorsSpace: space, colors: tones as CFArray, locations: rings.map(\.0)) {
            c.drawRadialGradient(relief, startCenter: center, startRadius: 0,
                                 endCenter: center, endRadius: radius, options: [])
        }
        for r: CGFloat in [0.283, 0.306, 0.324] {
            c.setLineWidth(radius * 0.0028)
            c.setStrokeColor(CGColor(gray: 0.32, alpha: 0.18))
            c.strokeEllipse(in: circle(r))
            c.setStrokeColor(CGColor(gray: 1, alpha: 0.55))
            c.strokeEllipse(in: circle(r + 0.003))
        }
    }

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
            // Keep the reflection on the outside cut only. A highlight
            // across the hub would draw stationary stripes over the teeth.
            let outer = R * 0.999, inner = R * 0.984
            c.saveGState()
            for r in [inner, outer] {
                c.addEllipse(in: CGRect(x: R - r, y: R - r, width: r * 2, height: r * 2))
            }
            c.clip(using: .evenOdd)
            c.setAlpha(0.58)
            let dx = outer * 0.6, dy = outer * 0.8
            JewelCaseArt.shade(c, [(0, 1, 0.88), (0.055, 1, 0.28), (0.21, 0, 0.30),
                                   (0.39, 1, 0.04), (0.45, 1, 0.63), (0.49, 1, 0.13),
                                   (0.64, 0, 0.38), (0.89, 1, 0.37), (1, 1, 0.07)],
                               from: CGPoint(x: R - dx, y: R - dy), to: CGPoint(x: R + dx, y: R + dy))
            c.restoreGState()
        }
    }()
}

struct JewelCaseFit {
    let scale: CGFloat
    let dx: CGFloat
    let dy: CGFloat
    let size: CGSize
}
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
    @Entry var closedCaseAdjustment = CGSize(width: 1, height: 1)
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
