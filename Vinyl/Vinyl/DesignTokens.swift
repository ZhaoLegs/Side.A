import SwiftUI
import UIKit

extension Color {
    init(hex: UInt, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// Light / dark dynamic sRGB color. Resolves from the current trait collection at render time.
    init(light: UInt, dark: UInt, alpha: Double = 1) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                           green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255,
                           alpha: alpha)
        })
    }
}

enum DS {
    // 颜色：浅色取自原片取样；暗色为同一暖灰纸家族的反相，跟随系统外观。
    static let inkUI      = UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 242 / 255, green: 240 / 255, blue: 237 / 255, alpha: 1) // #F2F0ED
        }
        return UIColor(red: 26 / 255, green: 26 / 255, blue: 28 / 255, alpha: 1) // #1A1A1C
    }
    static let ink        = Color(uiColor: inkUI)
    static let inkSoft    = Color(light: 0x2A2927, dark: 0xE4E2DF) // 暗色略低于 ink
    static let secondary  = Color(light: 0x8B8783, dark: 0xA8A49F)
    static let tertiary   = Color(light: 0xB6B1AC, dark: 0x7A7672)
    static let paper      = Color(light: 0xF4F1EE, dark: 0x1C1B1A)
    static let accent     = Color(light: 0x8FD694, dark: 0xA3E3A8)
    /// 唱片盘面；不跟随主题，始终近黑。
    static let vinyl      = Color(hex: 0x111113)

    // 尺寸：以 iPhone 393pt 宽为基准，与原片 480px 屏幕按 0.819 换算
    static let sleeve: CGFloat     = 306
    static let sleeveTop: CGFloat  = 126
    // 抽出后封套缩到 (1 - pullScale)=0.85 → 260.1pt；唱片直径 234（原 260 缩小 10%），
    // 圆心仍与封套同一条水平中线，上下各比缩放后的封套内缩 13pt。
    static let disc: CGFloat       = 234
    /// 唱片中心标签直径：原 80/260 的比例 → 72
    static let discLabel: CGFloat  = 72
    // 抽出位移不再是固定值：SleeveArtwork 按页面宽度计算，让封套左缘 = 21pt、唱片右缘 = 宽 - 21pt。
    static let pullScale: CGFloat  = 0.15
    static let planet: CGFloat     = 86
    static let corner: CGFloat     = 5
    /// 首页格子封面圆角：字面 6px，按屏幕密度换成 pt（pt = 6 / displayScale；@3x = 2pt，@2x = 3pt）
    static func gridCoverCorner(scale: CGFloat) -> CGFloat { 12 / max(scale, 1) }   // t559u: ×2 (was 6px)
    /// 311: the detail cover (sleeve) keeps the grid tile's corner (was square) → the zoom is rounded end to end
    static func detailCoverCorner(scale: CGFloat) -> CGFloat { gridCoverCorner(scale: scale) }
    /// t639u: home / 收藏 cover style (top-left button): rounded square ⇄ circle, persisted
    static let capsule: CGFloat    = 28

    /// 首页与详情页共用的左右内容边距（原片实测：网格 / 曲目表 / 发行卡左缘均为 21pt）。
    static let contentInset: CGFloat = 22   // t634u: 21 → 22, the side margin of every page

    /// 系统导航栏玻璃圆钮：在 iOS 27 模拟器里用原生 ToolbarItem 实测直径 136px@3x（≈45.3pt，含玻璃描边），
    /// .glass 样式会在 label 外再加一圈内边距，label 取 30pt 时渲染直径与原生一致。
    static let barButtonLabel: CGFloat = 30
    /// t552u: gap between grid covers (t554u: 12; was 16, then 8)
    static let coverGap: CGFloat = 18   // t737u: 16 → 20; 294: 20 → 18 (horizontal + vertical)
    /// t581u: albums per row on home / 收藏 / search (was 4)
    static let gridColumns = 3
    /// t276u: gap between paired glass circle buttons (system toolbar pair spacing)
    static let barButtonPairGap: CGFloat = 8
    /// t278u: rendered diameter of the system glass circle (measured 134px @3x on device)
    static let barButtonSize: CGFloat = 44
    /// 原生 toolbar 图标 = 17pt 字号 + .large imageScale（实测与原生 cube 字形同宽同高）。
    static let barButtonGlyph: CGFloat = 17

    /// 底部 mini player：与系统 Tab bar 玻璃胶囊左右对齐，且与其上缘可见间距 4pt。
    static let tabBarSideInset: CGFloat = 22   // t634u: 21 → 22 (= contentInset)
    static let miniPlayerGap: CGFloat = 4
    /// safeAreaBar 的底边比 Tab bar 玻璃胶囊的可见上缘低 5.33pt（iOS 27 模拟器 3x 截图实测，
    /// padding 每 +1pt 间距 +1pt），所以底部 padding = 间距 + 5.33（可见边缘对边缘）。
    /// t139u：临时隐藏底部 4 个 Tab（资料库 / 电台 / 我的 / 搜索）。改回 true 即恢复，其余代码不用动。
    static let showTabBar = false   // t490u: 首页 / 收藏 / 搜索 / 设置
    /// 有 tab bar：mini player 与 tab bar 间距；无 tab bar：贴 home indicator 上方 8pt
    static let miniPlayerBottomPadding: CGFloat = showTabBar ? miniPlayerGap + 5.33 : 8

    static func coverName(_ index: Int) -> String {
        String(format: "cover_%02d", index)
    }
}

enum SideATextStyle {
    case title3, headline, body, subheadline, footnote
}

private struct SideATextStyleModifier: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight

    init(_ style: SideATextStyle, weight: Font.Weight?) {
        switch style {
        case .title3:
            _size = ScaledMetric(wrappedValue: 22, relativeTo: .title3)
        case .headline:
            _size = ScaledMetric(wrappedValue: 16, relativeTo: .headline)
        case .body:
            _size = ScaledMetric(wrappedValue: 16, relativeTo: .body)
        case .subheadline:
            _size = ScaledMetric(wrappedValue: 14, relativeTo: .subheadline)
        case .footnote:
            _size = ScaledMetric(wrappedValue: 12, relativeTo: .footnote)
        }
        self.weight = weight ?? (style == .headline ? .semibold : .regular)
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight))
    }
}

extension View {
    func sideATextStyle(_ style: SideATextStyle, weight: Font.Weight? = nil) -> some View {
        modifier(SideATextStyleModifier(style, weight: weight))
    }
}

// MARK: - 原生动效（时长按原片校正，曲线仍需真机核对）
//
// 关键原则：一个阶段 = 一条主 spring 曲线，所有属性共享同一进度，
// 只按 delay 做错峰；绝不让 blur / zoom / opacity 各跑一条不同的曲线
// （那正是「动画节奏毫无曲线、看起来散架」的根源）。
//
// 二阶阻尼阶跃响应：x(t) = 1 - e^(-ζω₀t)·[cos(ωd t) + (ζω₀/ωd)·sin(ωd t)]
//   ω₀ = 2π / response，ωd = ω₀√(1-ζ²)
// 与 SwiftUI .spring(response:dampingFraction:) 物理模型一致。

enum Motion {
    struct Spring {
        let response: Double       // 秒
        let damping: Double        // dampingFraction，<1 有过冲
        let duration: Double       // 该阶段在 30fps 下的实际秒数
        var followsMeasuredPath: Bool = false
        var springy: Bool = false
    }

    /// Stage windows measured from the attached reference (30fps, frame 1 at t=0).
    /// Open is source frames 5→27, pull 41→55, retract 91→97, flip 114→125, close 165→185.
    /// These replace the earlier 8/30 and 10/30 guesses. Not a claim of pixel-perfect playback.
    /// 封面放大 / 缩回转场：弹簧，带轻微可见回弹（开与关同一组参数）。
    /// response 0.5s、dampingFraction 0.72 ≈ 过冲 ~6%，CoverFlight / ArtworkHandoff 把过冲映射成封面的轻微放大 / 缩小。
    static let zoomSpring: (response: Double, damping: Double) = (0.45, 0.76)   // t101u: iOS 式快起缓停，过冲 ≈ 2.6%（原 (0.55, 0.6) ≈ 9.5%）
    static let zoomDuration: Double = 0.5
    /// 飞行封面 → 详情封套的交接点（弹簧进度首次 ≥ 0.97；0.72 阻尼下回落不会再低于它）
    static let handoff: CGFloat = 0.97
    /// 唱片抽出的小弹簧落定
    static let pullSpring: (response: Double, damping: Double) = (0.36, 0.8)   // t119u：抽出 ≈ 0.4s
    static let open    = Spring(response: 0, damping: 0, duration: zoomDuration, followsMeasuredPath: true)
    static let pull    = Spring(response: pullSpring.response, damping: pullSpring.damping, duration: 0.4, springy: true)
    /// 294: symmetric with the pull-out — response 0.36 (≈0.4s, was 0.22 / 6/30s timing curve), damping 1.0 (no bounce)
    static let retract = Spring(response: pullSpring.response, damping: 1.0, duration: 0.4, springy: true)
    static let flip    = Spring(response: 0.10, damping: 0.92, duration: 11.0 / 30)
    static let close   = Spring(response: 0, damping: 0, duration: zoomDuration, followsMeasuredPath: true)

    /// 封面放大 / 缩回曲线（t108u）：长按首页左上角按钮循环切换，存 UserDefaults，便于真机对比。
    enum ZoomCurve: Int, CaseIterable {
        // t147u：默认 fluid（单一进度 + 无回弹弹簧，可打断、保速度）；原逐轴拟合留作调试项 Ref-fit
        case fluid, ref, snappy, smooth, spring
        var name: String {
            switch self {
            case .fluid: return "Fluid · 单进度 .spring(bounce 0)，时长按距离 0.34–0.42s + 8pt 弧线"
            case .ref: return "Ref-fit · 原片逐轴拟合（x / y / 尺寸各一条贝塞尔）0.32s"
            case .snappy: return "B · .snappy(duration: 0.4, extraBounce: 0)"
            case .smooth: return "A · .smooth(duration: 0.5)"
            case .spring: return "C · .spring(response: 0.45, damping: 0.76)"
            }
        }
        /// 关闭曲线：Ref 用原片关闭段拟合（0.256, 0.091, 0.141, 0.888, 0.425s），其余与打开相同
        var closeAnimation: Animation {   // Ref 关闭：同比缩短 0.425 → 0.31s
            // t128u：Ref 的进度是线性时间，x / y / 尺寸各自的缓动在 CoverFlight 里按原片逐轴拟合
            switch self {
            case .ref: return .linear(duration: 0.31)
            case .fluid: return zoomCloseEased   // 342 (user: 太直太愣): eased, same 0.31 s (spring 0.21 / 1.0 settling time)
            default: return animation
            }
        }
        var animation: Animation {
            switch self {
            case .fluid: return poolOpen    // t291 Pool: spring(0.30, 0.97)
            case .ref: return .linear(duration: refOpen)   // t128u 线性时间轴 + 逐轴曲线；t135u 0.40 → 0.32s
            case .snappy: return .snappy(duration: 0.4, extraBounce: 0)
            case .smooth: return .smooth(duration: 0.5)
            case .spring: return .spring(response: zoomSpring.response, dampingFraction: zoomSpring.damping)
            }
        }
    }
    /// Build 291 (Pool analysis): ONE progress on one spring drives scale, straight-line position and corner radius;
    /// open response 0.30 / damping 0.97 (no visible overshoot), close response 0.21 / damping 1.0
    static let poolOpen = Animation.spring(response: 0.30, dampingFraction: 0.97)
    static let poolClose = Animation.spring(response: 0.21, dampingFraction: 1.0)
    /// 342 (user t1205u #9: 点封面放大、收起加回曲线，不能太直太愣；时长和路线按现有): the cover zoom open / close on an
    /// ease curve — soft start, long deceleration. The springs above reached 10 % in 25 ms / 18 ms (an instant jump).
    /// Open keeps the driver's 0.38 s settle; close keeps the close spring's 0.31 s settling time. Path unchanged.
    static let zoomEase = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.32, y: 0), endControlPoint: UnitPoint(x: 0.1, y: 1))
    static let zoomOpenDuration: Double = 0.38
    /// 343: when the eased open reaches 85 % (the detail rows' reveal start) — solved on zoomEase itself
    static let zoomOpenRevealAt: Double = {
        var lo = 0.0, hi = 1.0
        for _ in 0..<40 { let m = (lo + hi) / 2; if zoomEase.value(at: m) < 0.85 { lo = m } else { hi = m } }
        return hi * zoomOpenDuration
    }()
    /// 343 (user t1210u: 点击缩小，回弹的时候和现有的放大 cd 动画直接衔接上): a home-row open launched by releasing a pressed
    /// case — same 0.38 s, same end (deceleration) and path; only the start tangent leaves rest with speed, so the
    /// rebound out of the press IS the zoom's first frames (zoomEase starts at zero speed = a visible stop after the press)
    static let zoomEaseFromPress = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.16, y: 0.12), endControlPoint: UnitPoint(x: 0.1, y: 1))
    static let zoomCloseDuration: Double = 0.31
    static let zoomCloseEased = Animation.timingCurve(0.32, 0, 0.1, 1, duration: zoomCloseDuration)
    /// Ref 模式下背景模糊 / 网格变暗仍用 t119u 的单条拟合曲线（封面改走逐轴曲线）
    static var zoomBackdrop: Animation {
        zoomCurve == .ref ? .timingCurve(0.389, 0.032, 0.701, 1.008, duration: refOpen) : zoomCurve.animation   // Fluid：同一条打开弹簧
    }
    /// t135u：Ref 打开时长 0.40 → 0.32s（逐轴曲线形状不变，只缩放时间）；关闭仍 0.31s
    static let refOpen: Double = 0.32
    /// t147u：Fluid 打开 / 关闭弹簧时长（bounce 0 = 临界阻尼，无过冲）
    /// t149u：按飞行距离动态设定（setFlight），默认值仅在首次测量前使用
    static var fluidOpen: Double = 0.42
    static var fluidClose: Double = 0.36
    /// t149u：时长随「位移 + 0.5·尺寸差」的平方根增长（感知等速）：
    /// open = clamp(0.195 + 0.0093·√c, 0.30, 0.42)，close = 0.85·open；c = hypot(dx, dy) + 0.5·|Δsize|（pt）
    static let farOpen: Double = 0.30
    static let legacyDurations = ProcessInfo.processInfo.arguments.contains("--zoom-legacy-durations")
    enum FlightLog { static let on = ProcessInfo.processInfo.arguments.contains("--log-flight") }
    static func flightDurations(start: CGRect, end: CGRect) -> (open: Double, close: Double) {
        let c = Double(hypot(start.midX - end.midX, start.midY - end.midY) + 0.5 * abs(end.width - start.width))
        // t177u：近处更快、远处不变：顶行 ≈ 0.27s（原 0.34），底行仍 ≈ 0.42s；区间 0.24–0.42s
        // t294u: far tiles ~29% shorter (bottom row 0.42 → 0.30s); near tiles unchanged (top row ≈ 0.27s, floor 0.24s):
        // same √c shape, slope 0.0178 → 0.00357, cap 0.42 → 0.30. `--zoom-legacy-durations` = the t177u curve.
        if legacyDurations {
            let o = min(0.42, max(0.24, 0.27 + 0.0178 * (c.squareRoot() - 15.6)))
            return (o, o * 0.85)
        }
        let o = min(farOpen, max(0.24, 0.27 + 0.00357 * (c.squareRoot() - 15.6)))
        if FlightLog.on { print("[t294u] flight c=\(Int(c))pt open \(String(format: "%.3f", o))s close \(String(format: "%.3f", o * 0.85))s") }
        return (o, o * 0.85)
    }
    static func setFlight(start: CGRect, end: CGRect) {
        let d = flightDurations(start: start, end: end)
        fluidOpen = d.open
        fluidClose = d.close
    }
    /// Fluid 轨迹弧度（二次贝塞尔控制点相对弦中点的法向偏移，pt；朝「先横后竖」一侧弯）
    static let fluidBow: CGFloat = 0   // t291: straight line (Pool), was an 8pt arc
    /// Fluid 尺寸相对位置的轻微滞后：fs = p − lag·p·(1−p)（单调：lag < 1）
    static let fluidSizeLag: CGFloat = 0   // t291: size and position on the same progress (Pool), was 0.12
    static var zoomFluid: Bool { zoomCurve == .fluid }
    /// 关闭时背景擦除：Fluid 跟封面同一条关闭弹簧；其它沿用 t121u 曲线
    static var closeBackdrop: Animation {
        zoomCurve == .fluid ? zoomCurve.closeAnimation : .timingCurve(0.256, 0.091, 0.141, 0.888, duration: 0.4)
    }
    /// 打开时长相对 t119u 基准 0.40s 的比例（唱片抽出延迟同比缩放）
    static var openScale: Double { zoomCurve == .ref ? refOpen / 0.40 : (zoomCurve == .fluid ? fluidOpen / 0.40 : 1) }
    static var zoomPerAxis: Bool { zoomCurve == .ref }
    /// 336 (user t1121u): 收藏 close — the bottom bar starts back this long after the close shrink starts (was: when the
    /// close spring is removed, ≈ 0.52 s). 336 = 0.22 s; 337 (user t1133u): 0.12 s.
    static let favBarReturnDelay: Double = 0.12
    /// 338 (user t1141u): mini-bar sheet close — the bar starts rising this long after the close starts (was: after the
    /// sheet's close spring was removed, ≈ 0.5 s), while the sheet slides down over it. Curve unchanged (poolOpen).
    static let sheetBarReturnDelay: Double = 0.05
    static var zoomCurve: ZoomCurve {
        // t291: always the Pool spring (an old long-press curve choice saved on the phone no longer overrides it)
        get { .fluid }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "vinyl.zoomCurve3") }
    }
    @discardableResult
    static func cycleZoomCurve() -> ZoomCurve {
        let all = ZoomCurve.allCases
        let next = all[(all.firstIndex(of: zoomCurve)! + 1) % all.count]
        zoomCurve = next
        return next
    }

    static func animation(_ s: Spring) -> Animation {
        // Open/close: a spring drives CoverFlight's progress along OPEN_PATH / CLOSE_PATH (overshoot = slight scale).
        if s.followsMeasuredPath {
            return zoomCurve.animation
        }
        if s.springy { return .spring(response: s.response, dampingFraction: s.damping) }
        return .timingCurve(0.42, 0.0, 0.2, 1.0, duration: s.duration)
    }

    struct SleeveKey {
        var frame: Double
        var x: Double
        var y: Double
        var size: Double
    }

    // preview/index.html OPEN_PATH / CLOSE_PATH, measured from the reference video.
    static let openPath: [SleeveKey] = [
        .init(frame: 5, x: 20.3, y: 391.3, size: 73.7),
        .init(frame: 6, x: 23.1, y: 388.3, size: 75.2),
        .init(frame: 7, x: 33, y: 376.6, size: 79.8),
        .init(frame: 8, x: 48.9, y: 354.5, size: 89.6),
        .init(frame: 9, x: 63.5, y: 326.9, size: 104.7),
        .init(frame: 10, x: 73.3, y: 299.1, size: 122.1),
        .init(frame: 11, x: 78.4, y: 273.5, size: 141),
        .init(frame: 12, x: 79.6, y: 249.6, size: 160.9),
        .init(frame: 13, x: 77.8, y: 228.3, size: 182),
        .init(frame: 14, x: 73.5, y: 208.9, size: 204.2),
        .init(frame: 15, x: 67.8, y: 191.2, size: 226.7),
        .init(frame: 16, x: 61.7, y: 175.5, size: 247.8),
        .init(frame: 17, x: 55.5, y: 161, size: 267.4),
        .init(frame: 18, x: 50.2, y: 148.4, size: 283.7),
        .init(frame: 19, x: 45.4, y: 138.1, size: 297.1),
        .init(frame: 20, x: 42.3, y: 130.9, size: 306.5),
        .init(frame: 21, x: 40.2, y: 126.4, size: 312.5),
        .init(frame: 22, x: 39.3, y: 124.6, size: 315.4),
        .init(frame: 23, x: 39.4, y: 124.7, size: 315.6),
        .init(frame: 24, x: 39.9, y: 125.6, size: 314.8),
        .init(frame: 25, x: 40.1, y: 126.1, size: 314.4),
        .init(frame: 27, x: 39.5, y: 126, size: 314)
    ]

    static let closePath: [SleeveKey] = [
        .init(frame: 165, x: 39.5, y: 126, size: 314),
        .init(frame: 166, x: 47, y: 135, size: 300),
        .init(frame: 167, x: 67, y: 155, size: 267),
        .init(frame: 168, x: 82, y: 191, size: 220),
        .init(frame: 169, x: 88, y: 232, size: 180),
        .init(frame: 170, x: 92, y: 270, size: 151),
        .init(frame: 171, x: 79, y: 296, size: 128),
        .init(frame: 172, x: 67.4, y: 317.3, size: 111),
        .init(frame: 173, x: 59.5, y: 334.2, size: 101),
        .init(frame: 175, x: 48.6, y: 354.9, size: 88.8),
        .init(frame: 179, x: 31.9, y: 378.2, size: 78.9),
        .init(frame: 185, x: 20.3, y: 391.3, size: 73.7)
    ]

    static let closeYaw: [(frame: Double, degrees: Double)] = [
        (165, 0), (166, -18), (167, -43), (168, -71), (169, -94),
        (170, -122), (171, -144), (172, -162), (173, -178), (178, -180), (185, -180)
    ]

    static func sample(_ keys: [SleeveKey], frame: Double) -> SleeveKey {
        if frame <= keys[0].frame { return keys[0] }
        if frame >= keys[keys.count - 1].frame { return keys[keys.count - 1] }
        var index = 0
        while index < keys.count - 1 && frame >= keys[index + 1].frame { index += 1 }
        let a = keys[index]
        let b = keys[index + 1]
        let t = (frame - a.frame) / (b.frame - a.frame)
        return SleeveKey(frame: frame,
                         x: a.x + (b.x - a.x) * t,
                         y: a.y + (b.y - a.y) * t,
                         size: a.size + (b.size - a.size) * t)
    }

    static func sampleYaw(frame: Double) -> Double {
        let keys = closeYaw
        if frame <= keys[0].frame { return keys[0].degrees }
        if frame >= keys[keys.count - 1].frame { return keys[keys.count - 1].degrees }
        var index = 0
        while index < keys.count - 1 && frame >= keys[index + 1].frame { index += 1 }
        let a = keys[index]
        let b = keys[index + 1]
        let t = (frame - a.frame) / (b.frame - a.frame)
        return a.degrees + (b.degrees - a.degrees) * t
    }

    /// Reference cell and settled sleeve, used only to recover the measured arc.
    static let referenceCell = CGPoint(x: 20.3, y: 391.3)
    static let referenceSleeve = CGPoint(x: 39.5, y: 126)
    static let referenceCellSize = 73.7
    static let referenceSleeveSize = 314.0

    /// 唱片角速度：起步缓入 → 45°/s 匀速 → 收尾缓出，累计角度 C¹ 连续。
    static let spinPeak = 45.0            // 度/秒
}

// MARK: - 底层中性纸色

struct AuroraBackground: View {
    var body: some View {
        LinearGradient(colors: [
                           Color(light: 0xFAF8F6, dark: 0x222120),
                           Color(light: 0xEDEAE7, dark: 0x181716),
                           Color(light: 0xF4F0EE, dark: 0x1C1B1A)
                       ],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
}

/// A true UIKit light material with its strength controlled by a layer mask.
/// This avoids tinting colourful artwork with an additional white rectangle.
struct LightGradientBlur: UIViewRepresentable {
    struct Stop: Equatable {
        let opacity: CGFloat
        let location: CGFloat
    }

    let stops: [Stop]

    func makeUIView(context: Context) -> GradientBlurView {
        let view = GradientBlurView()
        view.update(stops)
        return view
    }

    func updateUIView(_ view: GradientBlurView, context: Context) {
        view.update(stops)
    }

    final class GradientBlurView: UIVisualEffectView {
        private let gradient = CAGradientLayer()

        init() {
            super.init(effect: UIBlurEffect(style: .systemUltraThinMaterialLight))
            isUserInteractionEnabled = false
            gradient.startPoint = CGPoint(x: 0.5, y: 0)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
            layer.mask = gradient
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layoutSubviews() {
            super.layoutSubviews()
            gradient.frame = bounds
            gradient.contentsScale = window?.screen.scale ?? UIScreen.main.scale
        }

        func update(_ stops: [Stop]) {
            gradient.colors = stops.map { UIColor(white: 0, alpha: $0.opacity).cgColor }
            gradient.locations = stops.map { NSNumber(value: Double($0.location)) }
            setNeedsLayout()
        }
    }
}

// MARK: - 苹果系统控件库（iOS 26+ Liquid Glass / iOS 27 强制启用）
//
// 事实：UIKit / SwiftUI 是闭源专有框架，Apple 开源的只有 Swift 语言、Foundation、
// Darwin 内核、WebKit 等。但「用系统控件」不需要源码 —— Apple 提供了公开控件样式：
//
//   • 按钮  → Button + .buttonStyle(.glass)  = GlassButtonStyle（系统控件库）
//             形状、材质、按压高光、无障碍、Reduce Transparency 全部由系统渲染。
//             ⚠️ 不要自己用 Circle() + glassEffect() 拼一个圆 —— 那是自绘控件。
//   • 标签栏 → TabView / Tab（iOS 27 起 role: .prominent）
//   • 工具栏 → ToolbarItem + .buttonStyle(.glass)
//   • 非按钮的自定义容器 → .glassEffect(.regular, in: Capsule())（Apple 官方建议）
//
// iOS 27 + Xcode 27 起 Liquid Glass 强制生效（Info.plist 关闭开关失效），
// 且系统玻璃更锐利：更明确的边框、更亮的镜面高光、更暗的边缘描线。

/// 系统圆形玻璃图标按钮。由 GlassButtonStyle 提供一切视觉与交互，本工程零自绘。
struct SystemIconButton: View {
    let title: String
    let systemName: String
    var pointSize: CGFloat = 15
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            Button(title, systemImage: systemName, action: action)
                .labelStyle(.iconOnly)
                .font(.system(size: pointSize, weight: .semibold))
                .buttonStyle(.glass)                 // ← 苹果系统控件库
        } else {
            // iOS 17–25：系统 .bordered 样式 + 系统材质，仍是系统控件
            Button(title, systemImage: systemName, action: action)
                .labelStyle(.iconOnly)
                .font(.system(size: pointSize, weight: .semibold))
                .buttonStyle(.bordered)
                .tint(DS.ink)
        }
    }
}

/// 圆形玻璃按钮 —— 纯系统控件，零自绘：
/// `Button` + `.buttonStyle(.glass)` + `.buttonBorderShape(.circle)`。
/// 圆底和外圈高光全部由系统绘制；label 里只有一个 SF Symbol。
/// （iOS 17–25 回退到 `.ultraThinMaterial` + 描边，仅为外观降级，逻辑不变。）
struct GlassCircleButton: View {
    var systemImage: String? = nil
    var assetImage: String? = nil
    /// 资产图标的边长；默认与原生 toolbar 的 cube 字形同宽（≈21pt）。
    var iconSize: CGFloat = 21
    var accessibilityText: String = ""
    /// t320u: glyph colour (detail page passes its theme ink; home keeps DS.ink)
    var ink: Color = DS.ink
    /// t388u: native symbol replace transition when systemImage changes (play ⇄ pause)
    var replaceSymbol = false
    /// Optional caption drawn on the glass surface, icon on the left and text on the right,
    /// the pair centered on a same-height compact capsule (not stacked, not outside the button).
    var caption: String? = nil
    /// Detail cover opt-in: preserve ink and dim only glyph/title alpha while disabled.
    var dimsContentWithOpacity = false
    @Environment(\.isEnabled) private var enabled
    let action: () -> Void

    private var hasCaption: Bool { !(caption ?? "").isEmpty }

    @ViewBuilder
    private var glyph: some View {
        if let assetImage {
            Image(assetImage)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize, height: iconSize)
        } else if let systemImage {
            if replaceSymbol {
                Image(systemName: systemImage)
                    .font(.system(size: hasCaption ? 14 : DS.barButtonGlyph, weight: .medium))
                    .imageScale(hasCaption ? .medium : .large)
                    .contentTransition(.symbolEffect(.replace))
            } else {
                Image(systemName: systemImage)
                    .font(.system(size: hasCaption ? 14 : DS.barButtonGlyph, weight: .medium))
                    .imageScale(hasCaption ? .medium : .large)
            }
        }
    }

    @ViewBuilder
    private var label: some View {
        // 与原生导航栏圆钮同尺寸：字形 17pt + .large，label 固定 DS.barButtonLabel，
        // 其余内边距由系统 glass 样式提供（实测渲染直径与原生 ToolbarItem 相同）。
        // 357 (t60u): with a caption, icon left + text right, centered as a group on a
        // same-height (30 pt) compact capsule — do not stack or squeeze into the 30 pt circle.
        Group {
            if let caption, !caption.isEmpty {
                HStack(spacing: CaptionedGlassChrome.imagePadding) {
                    glyph
                    Text(caption)
                        .font(.system(size: CaptionedGlassChrome.titleSize, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.horizontal, CaptionedGlassChrome.fallbackHStackPadding)
                .frame(height: DS.barButtonLabel)
                .contentShape(Capsule())
            } else {
                glyph
                    .frame(width: DS.barButtonLabel, height: DS.barButtonLabel)
                    .contentShape(.circle)
            }
        }
        .opacity(dimsContentWithOpacity && !enabled ? CaptionedGlassChrome.disabledContentOpacity : 1)
    }

    @ViewBuilder
    private var fallbackChrome: some View {
        if hasCaption {
            label.foregroundStyle(ink)
                .padding(7)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.65), lineWidth: 0.8))
        } else {
            label.foregroundStyle(ink)
                .padding(7)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 0.8))
        }
    }

    @ViewBuilder
    var body: some View {
        let a11y = accessibilityText.isEmpty ? (assetImage ?? systemImage ?? "button") : accessibilityText
        if #available(iOS 26.0, *) {
            NativeGlassActionButton(systemImage: systemImage, assetImage: assetImage,
                                    iconSize: iconSize, caption: caption, ink: ink,
                                    accessibilityText: a11y, replaceSymbol: replaceSymbol,
                                    dimsContentWithOpacity: dimsContentWithOpacity,
                                    action: action)
        } else {
            Button(action: action, label: { fallbackChrome })
                .buttonStyle(.plain)
                .accessibilityLabel(a11y)
        }
    }
}

/// t238u：与 GlassCircleButton 完全同规格（同 label 尺寸 / 同 .glass + .circle），点击弹原生 Menu。
struct GlassCircleMenu<MenuContent: View>: View {
    let systemImage: String
    var accessibilityText: String = ""
    var ink: Color = DS.ink   // t320u
    @ViewBuilder let content: () -> MenuContent
    /// 326: glyph point size (the 更多 in the detail top bar is 2 pt smaller)
    var glyph: CGFloat = DS.barButtonGlyph

    private var label: some View {
        Image(systemName: systemImage)
            .font(.system(size: glyph, weight: .medium))
            .imageScale(.large)
            .frame(width: DS.barButtonLabel, height: DS.barButtonLabel)
            .contentShape(.circle)
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            // t272u: tint only the glyph; a .tint on the Menu itself leaks into the presented menu items
            Menu { content().menuItemDefaults() } label: { label.foregroundStyle(ink) }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel(accessibilityText)
        } else {
            Menu { content().menuItemDefaults() } label: {
                label.foregroundStyle(ink)
                    .padding(7)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityText)
        }
    }
}

/// 系统玻璃按钮，label 使用 Assets 里的自定义图（保留给需要位图 logo 的场景）。
struct SystemImageButton: View {
    let title: String
    let imageName: String
    var size: CGFloat = 36
    var iconSize: CGFloat = 18
    var opacity: Double = 0.85
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            Button(action: action) {
                label
            }
            .buttonStyle(.glass)                     // ← 苹果系统控件库
            .buttonBorderShape(.circle)
            .tint(DS.ink)
            .accessibilityLabel(title)
        } else {
            Button(action: action) {
                label
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.65), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
            .tint(DS.ink)
            .accessibilityLabel(title)
        }
    }

    private var label: some View {
        Image(imageName)
            .resizable()
            .scaledToFit()
            .frame(width: iconSize, height: iconSize)
            .opacity(opacity)
            .contentShape(.circle)
    }
}

/// 胶囊玻璃容器（mini player / 波形条）—— 不是按钮，按 Apple 官方分工用
/// glassEffect(in:) 而非 buttonStyle。iOS 17–25 回退到系统材质。
struct NativeGlassCapsule: ViewModifier {
    var height: CGFloat = 56
    var interactive = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .frame(height: height)
                .glassEffect(.regular.interactive(interactive), in: Capsule())
        } else {
            content
                .frame(height: height)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.72), lineWidth: 1))
                .shadow(color: .black.opacity(0.07), radius: 18, y: 4)
        }
    }
}

/// 同屏多个玻璃元素必须共享一个采样域，否则会出现 glass-on-glass 折射瑕疵。
struct NativeGlassContainer<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    init(spacing: CGFloat = 24, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    func nativeGlassCapsule(height: CGFloat = 56, interactive: Bool = false) -> some View {
        modifier(NativeGlassCapsule(height: height, interactive: interactive))
    }
    /// 保留旧调用点，统一走原生玻璃分支
    func glassCapsule(height: CGFloat = 56, interactive: Bool = false) -> some View {
        nativeGlassCapsule(height: height, interactive: interactive)
    }
}

/// Same `UIButton.Configuration.glass()` + `.capsule` chrome as `NativeGlassActionButton` / the detail 「播放」 button.
enum PlayButtonGlassChrome {
    @available(iOS 26.0, *)
    static func configuration() -> UIButton.Configuration {
        var configuration = UIButton.Configuration.glass()
        configuration.cornerStyle = .capsule
        return configuration
    }
}

/// Buttons report their existing press state without adding a touch recognizer.
struct GlassCapsulePressPreferenceKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct GlassCapsulePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .preference(key: GlassCapsulePressPreferenceKey.self, value: configuration.isPressed)
    }
}

/// Container chrome for the mini player and the detail waveform bar.
/// Same `UIButton.Configuration.glass()` + `.capsule` as the detail 「播放」 button.
/// The backdrop follows the real controls' highlight state; hits still pass through.
struct PlayButtonGlassCapsule: ViewModifier {
    var height: CGFloat
    var pressed = false
    @State private var buttonPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isPressed: Bool { pressed || buttonPressed }

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                content
                    .frame(height: height)
                    .background {
                        PlayButtonGlassCapsuleBackdrop(highlighted: isPressed)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .allowsHitTesting(false)
                    }
            } else {
                content
                    .frame(height: height)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(0.72), lineWidth: 1))
                    .shadow(color: .black.opacity(0.07), radius: 18, y: 4)
            }
        }
        // Scope this animation to the transform, keeping playback/artwork updates independent.
        .animation(reduceMotion ? nil : .spring(response: isPressed ? 0.20 : 0.30,
                                               dampingFraction: 0.80)) { capsule in
            capsule.scaleEffect(isPressed && !reduceMotion ? 1.02 : 1)
        }
        .onPreferenceChange(GlassCapsulePressPreferenceKey.self) { value in
            if buttonPressed != value { buttonPressed = value }
        }
    }
}

@available(iOS 26.0, *)
private struct PlayButtonGlassCapsuleBackdrop: UIViewRepresentable {
    var highlighted: Bool
    func makeUIView(context: Context) -> PlayButtonGlassCapsuleView { PlayButtonGlassCapsuleView() }
    func updateUIView(_ view: PlayButtonGlassCapsuleView, context: Context) {
        view.setHighlighted(highlighted)
    }
    // Without this, SwiftUI sizes an empty glass UIButton to its intrinsic pill
    // (or zero), so the play-button chrome never actually fills the 48 / 42pt bar.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlayButtonGlassCapsuleView, context: Context) -> CGSize? {
        let width = proposal.width
        let height = proposal.height
        return CGSize(
            width: (width.map { $0.isFinite } == true) ? width! : uiView.bounds.width,
            height: (height.map { $0.isFinite } == true) ? height! : uiView.bounds.height
        )
    }
}

@available(iOS 26.0, *)
private final class PlayButtonGlassCapsuleView: UIView {
    private let button = UIButton(type: .system)

    override init(frame: CGRect) {
        super.init(frame: frame)
        var configuration = PlayButtonGlassChrome.configuration()
        configuration.contentInsets = .zero
        button.configuration = configuration
        button.isUserInteractionEnabled = false
        button.isAccessibilityElement = false
        button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        button.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        button.setContentHuggingPriority(.fittingSizeLevel, for: .vertical)
        button.setContentCompressionResistancePriority(.fittingSizeLevel, for: .horizontal)
        button.setContentCompressionResistancePriority(.fittingSizeLevel, for: .vertical)
        button.frame = bounds
        addSubview(button)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        isOpaque = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = bounds
    }

    func setHighlighted(_ highlighted: Bool) {
        if button.isHighlighted != highlighted { button.isHighlighted = highlighted }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

extension View {
    func playButtonGlassCapsule(height: CGFloat, pressed: Bool = false) -> some View {
        modifier(PlayButtonGlassCapsule(height: height, pressed: pressed))
    }
}

/// Now-playing song · artist capsule above the detail waveform.
/// 403/404: same 24pt height and `BubbleGlass` as the scrub time bubble; width hugs the text.
/// Tap is the existing `onLabelTap` → `returnToPlaying()` path.
/// 405: 403 swapped the 401 UIButton control for a SwiftUI `onTapGesture`. The
/// capsule sits above the waveform, so bar gestures stole the tap and press
/// never ran. The capsule is a real control again (clear UIButton on the
/// hugged BubbleGlass), same path: touchUpInside → `action` → `returnToPlaying()`.
/// 406: invisible 8pt slop around the glass so the capsule is easier to hit.
/// Visual size, glass, and typography stay exactly as 405; press scale still
/// applies only to the 24pt capsule, not the enlarged hit box.
struct NowPlayingGlassLabel: View {
    let title: String
    var artist: String? = nil
    var isPlaying = false
    var ink: Color = DS.ink
    var maxWidth: CGFloat
    var action: (() -> Void)? = nil
    /// Invisible extra hit margin around the 24pt hugged glass.
    static let hitSlop: CGFloat = 8

    @State private var pressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var label: Text {
        let titleFont = Font.system(size: 12, weight: .medium, design: .monospaced)
        let artistFont = Font.system(size: 12, weight: .medium, design: .monospaced)
        if let artist, !artist.isEmpty {
            return Text(verbatim: title).font(titleFont)
                + Text(verbatim: " ").kerning(1).font(artistFont)
                + Text(verbatim: "·").font(artistFont)
                + Text(verbatim: " ").kerning(1).font(artistFont)
                + Text(verbatim: artist).font(artistFont)
        }
        return Text(verbatim: title).font(titleFont)
    }

    var body: some View {
        // Reserve a fixed slot for the bars so their motion never moves the title.
        HStack(spacing: 6) {
            EqualizerGlyph(playing: isPlaying && !reduceMotion, color: ink, height: 10)
                .frame(width: 10, height: 12)
                .accessibilityHidden(true)
            label
                .foregroundStyle(ink)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, maxWidth: max(0, maxWidth - 34), alignment: .center)
        }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .fixedSize(horizontal: true, vertical: false)
            .modifier(BubbleGlass())
            .contentShape(Capsule())
            .scaleEffect(pressed && action != nil && !reduceMotion ? 0.97 : 1)
            .animation(pressed ? .easeOut(duration: 0.09) : .spring(response: 0.30, dampingFraction: 0.65), value: pressed)
            // 8pt invisible slop on every side; does not grow the BubbleGlass.
            // Applied after scaleEffect so press shrinks only the visible capsule.
            .padding(Self.hitSlop)
            .overlay {
                NowPlayingLabelHitControl(enabled: action != nil, action: action) { pressed = $0 }
            }
    }
}

/// Invisible UIButton over the hugged BubbleGlass. Restores 401's control path
/// (`touchUpInside` → `onLabelTap`) without bringing back 400's empty 24pt
/// `UIButton.Configuration.glass()` backdrop.
private struct NowPlayingLabelHitControl: UIViewRepresentable {
    var enabled: Bool
    var action: (() -> Void)?
    var onPressed: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom)
        button.backgroundColor = .clear
        button.adjustsImageWhenHighlighted = false
        button.showsMenuAsPrimaryAction = false
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in
            coordinator?.action?()
        }, for: .touchUpInside)
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in
            coordinator?.press(true)
        }, for: .touchDown)
        for event: UIControl.Event in [.touchUpInside, .touchUpOutside, .touchCancel] {
            button.addAction(UIAction { [weak coordinator = context.coordinator] _ in
                coordinator?.press(false)
            }, for: event)
        }
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        context.coordinator.onPressed = onPressed
        button.isUserInteractionEnabled = enabled
        button.isAccessibilityElement = false
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let width = proposal.width
        let height = proposal.height
        return CGSize(
            width: (width.map { $0.isFinite } == true) ? width! : uiView.bounds.width,
            height: (height.map { $0.isFinite } == true) ? height! : 24
        )
    }

    final class Coordinator {
        var action: (() -> Void)?
        var onPressed: ((Bool) -> Void)?
        func press(_ down: Bool) {
            if down { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
            onPressed?(down)
        }
    }
}

// MARK: - 系统 Tab bar
//
// iOS 27 起系统 TabView 本身就是悬浮 Liquid Glass 胶囊，且 Xcode 27 编译后
// 强制启用（不再允许 Info.plist 关闭）。因此 iOS 26/27 分支绝不能设置
// UITabBarAppearance 的 backgroundEffect / backgroundColor —— 那会把系统折射
// 玻璃覆盖成一层平涂模糊，正是「玻璃质感不对」的根源。

enum TabBarAppearance {
    static func configure() {
        if #available(iOS 26.0, *) {
            // 只设选中色，其余（材质、折射、高光、内缩、安全区、无障碍）全部交给系统
            UITabBar.appearance().tintColor = DS.inkUI
        } else {
            // iOS 17–25：系统未提供 Liquid Glass，用公开外观 API 配置等效毛玻璃（跟随系统浅色 / 暗色材质）
            let appearance = UITabBarAppearance()
            appearance.configureWithTransparentBackground()
            appearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
            appearance.backgroundColor = .clear
            appearance.shadowColor = .clear

            // Icons only — hide any residual tab titles.
            let hiddenTitle: [NSAttributedString.Key: Any] = [
                .foregroundColor: UIColor.clear,
                .font: UIFont.systemFont(ofSize: 0.01)
            ]

            let normal = appearance.stackedLayoutAppearance.normal
            normal.iconColor = DS.inkUI.withAlphaComponent(0.72)
            normal.titleTextAttributes = hiddenTitle

            let selected = appearance.stackedLayoutAppearance.selected
            selected.iconColor = DS.inkUI
            selected.titleTextAttributes = hiddenTitle

            UITabBarItem.appearance().setTitleTextAttributes(hiddenTitle, for: .normal)
            UITabBarItem.appearance().setTitleTextAttributes(hiddenTitle, for: .selected)

            UITabBar.appearance().standardAppearance = appearance
            UITabBar.appearance().scrollEdgeAppearance = appearance
            UITabBar.appearance().tintColor = DS.inkUI
        }
    }
}

// MARK: - TabView 的系统最小化行为（按 SDK 分级）

struct NativeTabBehavior: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if HAS_IOS27_SDK
        if #available(iOS 27.0, *) {
            // iOS 27：统一的 toolbar 最小化 API，可精确指定作用到 tabBar
            content.toolbarMinimizationBehavior(.onScrollDown, for: .tabBar)
        } else if #available(iOS 26.0, *) {
            // iOS 26：专用于 tab bar 的旧 API
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
        #else
        // Xcode 26 SDK 没有 toolbarMinimizationBehavior；iOS 26 用 tabBarMinimizeBehavior。
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
        #endif
    }
}


/// t128u：封面飞行逐轴曲线 —— 从原片（vinyl-reference，30fps）逐帧模板匹配封面中心 x / y 与边长，
/// 每个分量各拟合一条 cubic-bezier（时间归一化）。x 与 y 的缓动不同 → 中心走弧线而不是直线；
/// 打开时位置先走、尺寸后长；关闭时尺寸先缩、位置后到。
enum FlightCurves {
    typealias B = (x1: Double, y1: Double, x2: Double, y2: Double)
    static let openX: B  = (0.246, 0.021, 0.105, 0.992)
    static let openY: B  = (0.227, -0.028, 0.214, 1.038)
    static let openS: B  = (0.245, -0.110, 0.649, 1.001)
    static let closeX: B = (0.211, -0.038, 0.229, 0.901)
    static let closeY: B = (0.245, -0.016, 0.158, 0.962)
    static let closeS: B = (0.390, 0.857, 0.000, 0.947)

    // t138u：首页网格整体联动（原片逐帧仿射拟合：所有格子同一缩放、同一锚点，无逐格错峰；单仿射残差 0.2–0.8px）
    /// 锚点（相对整屏）：x 46.5%、y 68%
    static let gridAnchor = CGPoint(x: 0.465, y: 0.68)
    static let gridMin: Double = 0.955
    /// 打开：u∈[0, 0.25] 缩到 0.955（原片 f5→f9）
    static let gridOpen: B = (0.556, -0.094, 0.592, 1.094)
    /// 关闭：u∈[0.40, 0.95] 从 0.955 回到 1（原片 f173→f184，关闭段 40%→95%）
    static let gridClose: B = (0.293, 0.305, 0.470, 0.829)
    static func gridScale(_ u: Double, closing: Bool) -> Double {
        // t182u：按参考视频实测，关闭时网格整体 0.955 → 1（列距 53.4 → 56px），逐格波浪另见 WaveRipple
        if closing {
            let t = (u - 0.40) / 0.55
            return gridMin + (1 - gridMin) * value(gridClose, t)
        }
        return 1 - (1 - gridMin) * value(gridOpen, u / 0.25)
    }

    // MARK: t171u 关闭落位：格子按距离放大后整体回落到 1
    /// 最近（落点）格子额外放大 swellPeak，全体再加 swellBase；距离衰减 e^(−d / swellFalloff)，d 以格距（90pt）计
    static let swellPeak = 0.05, swellBase = 0.02, swellFalloff = 1.2, tilePitch = 90.0
    /// 关闭进度 u（0 → 1）上的包络：0.45 → 0.70 放大到峰值，0.70 → 1 回落到 0（随关闭弹簧的尾段一起落定）
    static func swell(_ u: Double) -> Double {
        func ss(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        return ss(0.45, 0.70, u) * (1 - ss(0.70, 1.0, u))
    }
    static func tileSwell(_ u: Double, distance d: Double) -> Double {
        1 + swell(u) * (swellBase + swellPeak * exp(-d / (swellFalloff * tilePitch)))
    }

    /// CSS 同款 cubic-bezier：给定时间 u∈[0,1] 求输出
    static func value(_ b: B, _ u: Double) -> Double {
        let u = min(1, max(0, u))
        func bx(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * b.x1 + 3 * (1 - t) * t * t * b.x2 + t * t * t }
        func by(_ t: Double) -> Double { 3 * (1 - t) * (1 - t) * t * b.y1 + 3 * (1 - t) * t * t * b.y2 + t * t * t }
        var lo = 0.0, hi = 1.0, t = u
        for _ in 0..<24 {               // 二分（单调），足够精确且不会发散
            t = (lo + hi) / 2
            if bx(t) < u { lo = t } else { hi = t }
        }
        return by(t)
    }
}

extension View {
    /// t272u: menu / context-menu items use the system default label colour (black in light mode);
    /// clears any tint / foreground style inherited from the trigger or its ancestors.
    func menuItemDefaults() -> some View {
        self.tint(nil).foregroundStyle(.primary)
    }
}

/// t275u/t281u: sleep-timer indicator: a small moon while a timer is active.
struct SleepBadge: View {
    @EnvironmentObject private var sleep: SleepTimer
    let color: Color
    var size: CGFloat = 10.5

    var body: some View {
        // t281u: moon only, no countdown digits (and no per-second TimelineView)
        if sleep.isActive {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: size - 0.5, weight: .medium))
            .foregroundStyle(color)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(L("睡眠定时"))
            .transition(.opacity)
        }
    }
}


// MARK: - 295 in-app language

/// MusicKit's typed catalog requests default to the storefront language.
/// Keep explicit metadata requests aligned with the language selected in the app.
enum MusicCatalogLanguage {
    static func resolve(selection: String, preferredLanguages: [String]) -> String {
        let raw = (selection.isEmpty ? preferredLanguages.first ?? "en" : selection)
            .replacingOccurrences(of: "_", with: "-")
        if raw.hasPrefix("zh") {
            return raw.contains("Hant") || raw.hasSuffix("-TW") || raw.hasSuffix("-HK")
                || raw.hasSuffix("-MO") ? "zh-Hant" : "zh-Hans"
        }
        return raw
    }

    static func requestTag(preferred: String, supported: [String]) -> String {
        let canonical: String
        switch preferred {
        case "zh-Hans": canonical = "zh-Hans-CN"
        case "zh-Hant": canonical = "zh-Hant-TW"
        default: canonical = preferred
        }
        if supported.contains(canonical) { return canonical }
        if supported.contains(preferred) { return preferred }
        let family = preferred.hasPrefix("zh") ? preferred : String(preferred.split(separator: "-").first ?? "")
        return supported.first(where: { $0 == family || $0.hasPrefix(family + "-") }) ?? canonical
    }

    static func url(path: String, language: String) -> URL? {
        guard var components = URLComponents(string: path.hasPrefix("https://")
            ? path : "https://api.music.apple.com" + path),
              components.scheme == "https", components.host == "api.music.apple.com" else { return nil }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "l" }
        items.append(URLQueryItem(name: "l", value: language))
        components.queryItems = items
        return components.url
    }
}

/// Localized lookup that follows the in-app language choice (AppLanguage); falls back to the key (= 简体中文 source).
func L(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: key, table: nil) }

/// 295: manual language switch — "" = 跟随系统 (default), else one of 8 localizations. Persisted in UserDefaults;
/// Bundle.main is swapped (object_setClass) so every lookup — SwiftUI Text keys, L(), ImageRenderer share
/// cards — resolves from the chosen .lproj; the app root is re-identified on change (live switch).
enum AppLanguage {
    static let key = "vinyl.appLanguage"
    static let options: [(id: String, name: String)] = [
        ("", "跟随系统"), ("zh-Hans", "简体中文"), ("zh-Hant", "繁體中文"), ("en", "English"),
        ("ja", "日本語"), ("ko", "한국어"), ("es", "Español"), ("fr", "Français"), ("de", "Deutsch"),
    ]
    static var current: String { UserDefaults.standard.string(forKey: key) ?? "" }
    static var resolved: String { current.isEmpty ? (Bundle.main.preferredLocalizations.first ?? "en") : current }
    fileprivate static var bundle: Bundle?
    static var locale: Locale { current.isEmpty ? .autoupdatingCurrent : Locale(identifier: current) }
    static var catalogLanguage: String {
        MusicCatalogLanguage.resolve(selection: current, preferredLanguages: Locale.preferredLanguages)
    }

    static func install() {
        if object_getClass(Bundle.main) != LanguageOverrideBundle.self {
            object_setClass(Bundle.main, LanguageOverrideBundle.self)
        }
        load(current)
    }
    private static func load(_ id: String) {
        bundle = id.isEmpty ? nil : Bundle.main.path(forResource: id, ofType: "lproj").flatMap(Bundle.init(path:))
    }
    @MainActor static func set(_ id: String) {
        guard id != current else { return }
        if id.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else { UserDefaults.standard.set(id, forKey: key) }
        load(id)
        ArtistNames.overrides.removeAll()
        TrackPrefetch.shared.languageDidChange()
        AppLanguageStore.shared.id = id
    }
}

final class AppLanguageStore: ObservableObject {
    static let shared = AppLanguageStore()
    @Published var id: String = AppLanguage.current
    /// 298: the id the app root is built with. Changing language inside 设置 only re-renders the settings sheet
    /// (in place, sheet stays open); the rest of the app adopts it when the sheet closes (commit), so the root reload
    /// never dismisses the sheet.
    @Published var appliedID: String = AppLanguage.current
    func commit() { if appliedID != id { appliedID = id } }
}

private final class LanguageOverrideBundle: Bundle, @unchecked Sendable {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if let b = AppLanguage.bundle { return b.localizedString(forKey: key, value: value, table: tableName) }
        return super.localizedString(forKey: key, value: value, table: tableName)
    }
}


/// Persistent UIKit glass control: native highlight/press feedback owns its layer.
/// Frequent playback/model updates only replace the action closure, not an identical
/// button configuration during a press. No application scale or spring is applied.
/// Shared metrics for the captioned play/pause glass capsule.
/// `sizeThatFits` must stay in lockstep with these insets; a stale width
/// makes 「播放」 wrap vertically and clip inside the 44pt-tall capsule.
private enum CaptionedGlassChrome {
    // Same disabled-content convention as the existing playback/next controls.
    static let disabledContentOpacity = 0.35
    static let imagePadding: CGFloat = 7
    static let horizontalInset: CGFloat = 20
    static let fallbackHStackPadding: CGFloat = 13 // plus chrome padding 7 = 20
    static let titleSize: CGFloat = 14
    static let imagePointSize: CGFloat = 14
}

@available(iOS 26.0, *)
private struct NativeGlassActionButton: UIViewRepresentable {
    let systemImage: String?
    let assetImage: String?
    let iconSize: CGFloat
    let caption: String?
    let ink: Color
    let accessibilityText: String
    let replaceSymbol: Bool
    let dimsContentWithOpacity: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIButton {
        let button = OpacityStateGlassButton(type: .system)
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in coordinator?.action?() }, for: .touchUpInside)
        button.addAction(UIAction { [weak button] _ in
            ZoomLog.log("GLASS379 down native=UIButton highlighted=\(button?.isHighlighted ?? false)")
        }, for: .touchDown)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.action = action
        let color = UIColor(ink)
        if let opacityButton = button as? OpacityStateGlassButton {
            opacityButton.dimsContentWithOpacity = dimsContentWithOpacity
            opacityButton.contentInk = color
            opacityButton.setNeedsLayout()
        }
        if button.isEnabled != enabled { button.isEnabled = enabled }
        button.accessibilityLabel = accessibilityText
        let text = caption ?? ""
        let key = "\(systemImage ?? "")|\(assetImage ?? "")|\(iconSize)|\(text)|\(dimsContentWithOpacity)"
        guard context.coordinator.key != key || context.coordinator.color?.isEqual(color) != true else { return }
        let oldImage = context.coordinator.systemImage
        context.coordinator.key = key
        context.coordinator.color = color
        context.coordinator.systemImage = systemImage
        var configuration = PlayButtonGlassChrome.configuration()
        configuration.baseForegroundColor = color
        configuration.imagePadding = text.isEmpty ? 0 : CaptionedGlassChrome.imagePadding
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: text.isEmpty ? 7 : CaptionedGlassChrome.horizontalInset,
                                                              bottom: 7, trailing: text.isEmpty ? 7 : CaptionedGlassChrome.horizontalInset)
        if let assetImage, let image = UIImage(named: assetImage) {
            configuration.image = image.preparingThumbnail(of: CGSize(width: iconSize, height: iconSize))
        } else if let systemImage {
            let symbol = UIImage.SymbolConfiguration(pointSize: text.isEmpty ? DS.barButtonGlyph : 14,
                                                     weight: .medium, scale: text.isEmpty ? .large : .medium)
            let image = UIImage(systemName: systemImage, withConfiguration: symbol)
            // The captioned play/pause symbol must retain the same album ink
            // as its title, including UIKit's native symbol replacement.
            // Glass's automatic image tint can otherwise resolve to white.
            configuration.image = text.isEmpty ? image : image?.withTintColor(color, renderingMode: .alwaysOriginal)
            if !text.isEmpty {
                configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in color }
            }
        }
        if !text.isEmpty {
            configuration.attributedTitle = AttributedString(text, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: CaptionedGlassChrome.titleSize, weight: .semibold)]))
            configuration.titleLineBreakMode = .byClipping
        }
        if dimsContentWithOpacity {
            // Override UIKit's automatic disabled gray; the subclass applies alpha once.
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
                var attributes = incoming
                attributes.foregroundColor = color
                return attributes
            }
            configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in color }
        }
        button.configuration = configuration
        button.tintColor = color
        if !text.isEmpty { button.imageView?.tintColor = color }
        if replaceSymbol, oldImage != nil, oldImage != systemImage, let image = configuration.image {
            button.imageView?.setSymbolImage(image, contentTransition: .replace)
        }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let text = caption ?? ""
        if text.isEmpty { return CGSize(width: DS.barButtonSize, height: DS.barButtonSize) }
        let font = UIFont.systemFont(ofSize: CaptionedGlassChrome.titleSize, weight: .semibold)
        let textW = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let symbol = UIImage.SymbolConfiguration(pointSize: CaptionedGlassChrome.imagePointSize, weight: .medium, scale: .medium)
        let imageW: CGFloat
        if let assetImage, let image = UIImage(named: assetImage)?.preparingThumbnail(of: CGSize(width: iconSize, height: iconSize)) {
            imageW = image.size.width
        } else if let systemImage, let image = UIImage(systemName: systemImage, withConfiguration: symbol) {
            imageW = image.size.width
        } else {
            imageW = CaptionedGlassChrome.imagePointSize
        }
        let width = ceil(CaptionedGlassChrome.horizontalInset * 2 + imageW + CaptionedGlassChrome.imagePadding + textW)
        return CGSize(width: width, height: DS.barButtonSize)
    }
    final class Coordinator {
        var action: (() -> Void)?
        var key = ""
        var color: UIColor?
        var systemImage: String?
    }
}


/// UIKit resolves the disabled title colour itself. A permanently pre-tinted
/// (.alwaysOriginal) SF Symbol otherwise bypasses that same state treatment.
/// Only the detail play capsule opts in; preserve all other glass controls.
@available(iOS 26.0, *)
private final class OpacityStateGlassButton: UIButton {
    var dimsContentWithOpacity = false
    var contentInk: UIColor?
    private var sourceInk: UIColor?
    private var sourceImage: UIImage?
    private var glyph: UIImage?

    override func layoutSubviews() {
        super.layoutSubviews()
        guard dimsContentWithOpacity, let ink = contentInk else { return }
        let alpha: CGFloat = isEnabled ? 1 : CGFloat(CaptionedGlassChrome.disabledContentOpacity)
        if let titleLabel {
            // Keep the original theme ink even if UIKit resolved a disabled attributed title.
            if let text = titleLabel.attributedText, text.length > 0,
               (text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)?.isEqual(ink) != true {
                let originalInk = NSMutableAttributedString(attributedString: text)
                originalInk.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: text.length))
                titleLabel.attributedText = originalInk
            }
            titleLabel.textColor = ink
            titleLabel.alpha = alpha
        }
        if let imageView, let image = configuration?.image {
            if sourceInk?.isEqual(ink) != true || sourceImage !== image {
                sourceInk = ink
                sourceImage = image
                glyph = image.withTintColor(ink, renderingMode: .alwaysOriginal)
            }
            if imageView.image !== glyph { imageView.image = glyph }
            imageView.alpha = alpha
        }
    }
}
