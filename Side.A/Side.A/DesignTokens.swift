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
}

enum DS {
    // Side.A 的界面固定使用深色，专辑封面与背景保留各自的配色。
    static let inkUI      = UIColor(red: 242 / 255, green: 240 / 255, blue: 237 / 255, alpha: 1) // #F2F0ED
    static let ink        = Color(uiColor: inkUI)
    static let secondary  = Color(hex: 0xA8A49F)
    static let tertiary   = Color(hex: 0x7A7672)
    static let paper      = Color(hex: 0x1C1B1A)
    static let homeBackground = Color.black
    /// Matches LaunchScreen.storyboard during the handoff, including the expanded Duo.
    static func launchWordmarkWidth(in width: CGFloat) -> CGFloat {
        min(120.96, max(96.768, width * 0.2016))
    }
    static let accent     = Color(hex: 0xA3E3A8)
    /// 唱片盘面；不跟随主题，始终近黑。
    static let vinyl      = Color(hex: 0x111113)

    // 尺寸：以 iPhone 393pt 宽为基准，与原片 480px 屏幕按 0.819 换算
    static let sleeve: CGFloat     = 306
    // 抽出后封套缩到 (1 - pullScale)=0.85 → 260.1pt；唱片直径 234（原 260 缩小 10%），
    // 圆心仍与封套同一条水平中线，上下各比缩放后的封套内缩 13pt。
    static let disc: CGFloat       = 234
    /// 唱片中心标签直径：原 80/260 的比例 → 72
    static let discLabel: CGFloat  = 72
    // 抽出位移不再是固定值：SleeveArtwork 按页面宽度计算，让封套左缘 = 21pt、唱片右缘 = 宽 - 21pt。
    static let pullScale: CGFloat  = 0.15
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
    /// t278u: rendered diameter of the system glass circle (measured 134px @3x on device)
    static let barButtonSize: CGFloat = 44
    /// Match the width of the vertical status capsule without enlarging its symbols.
    static let sideToolSize: CGFloat = 54
    static let sideToolGap: CGFloat = 8
    static let albumHeadingGap: CGFloat = 4
    /// 单张封面滑至歌词时，原图达到详情页动态封面的高斯模糊半径。
    static let sleeveLyricsBlur: CGFloat = 36
    /// 网点间隙保留的原色比例。单张封面用低对比度，盒内印刷沿用原来的深色。
    static let sleeveGapBrightness = 0.90
    static let bookletGapBrightness = 0.84
    /// Duo 外屏和展开横屏的系统状态栏顶边。
    static let sideBarEdgeInset: CGFloat = 20
    /// Duo 展开竖屏时，右上角系统状态图标的顶边。
    static let innerStatusTopInset: CGFloat = 28
    /// Duo 竖屏内屏，系统气泡的中心高度及从屏幕边缘算起的占位。
    static let innerStatusCenterY: CGFloat = 48
    static let innerStatusWidth: CGFloat = 130
    static let innerSearchGap: CGFloat = 12
    static let homeTabTopInset: CGFloat = 6
    /// 展开内屏时，底部播控条和连接卡共用的可见宽度。
    static let innerPlayerWidth: CGFloat = 400
    /// Duo 详情页按可用空间缩放盒子，展开横屏可使用完整左半屏。
    static let duoLandscapeDetailCaseScale: CGFloat = 1.2
    static let duoLandscapeClosedCaseSize = CGSize(width: 281, height: 248)
    static let duoPortraitClosedCaseSize = JewelCase.detailCaseRect.size   // t1988u: same as the phone detail case, 260 × 229
    static let duoPortraitOpenCaseSize = CGSize(width: 440, height: 249)
    static let duoPortraitCaseTopGap: CGFloat = 56
    static let duoDetailCaseScale: CGFloat = 0.90
    static let duoOuterDetailCaseScale: CGFloat = duoDetailCaseScale * 0.90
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
    /// 单张封面墙的封套歌名：34pt（.largeTitle 动态缩放），苹果系统字体，半粗体 600。
    case sleeveTrack
    case sleeveDots
}

/// Animated labels need the resolved font for each word, including the truncation fallback.
struct SideATextFont: DynamicProperty {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight
    let dotMatrix: Bool

    init(_ style: SideATextStyle, weight: Font.Weight? = nil) {
        dotMatrix = style == .sleeveDots
        switch style {
        case .title3:
            _size = ScaledMetric(wrappedValue: 22, relativeTo: .title3)
        case .headline:
            _size = ScaledMetric(wrappedValue: 16, relativeTo: .headline)
        case .sleeveTrack:
            _size = ScaledMetric(wrappedValue: 34, relativeTo: .largeTitle)
        case .sleeveDots:
            _size = ScaledMetric(wrappedValue: 34, relativeTo: .largeTitle)   // t2002u: restored pre-clean size
        case .body:
            _size = ScaledMetric(wrappedValue: 16, relativeTo: .body)
        case .subheadline:
            _size = ScaledMetric(wrappedValue: 14, relativeTo: .subheadline)
        case .footnote:
            _size = ScaledMetric(wrappedValue: 12, relativeTo: .footnote)
        }
        self.weight = weight ?? (style == .headline ? .semibold : .regular)
    }

    // Resolve accented Latin and decomposed marks before the wider CJK fallbacks.
    // Check Kana before Songti so full- and half-width titles share the same dots.
    private static let dotDescriptor = UIFontDescriptor(name: "SideADotsLatin-Bold", size: 0)
        .addingAttributes([
            .cascadeList: [
                UIFontDescriptor(name: "SideADotsKana-Regular", size: 0),
                UIFontDescriptor(name: "SideADotsHangul-Regular", size: 0),
                UIFontDescriptor(name: "SideADotsHan-Regular", size: 0)
            ]
        ])

    static func dots(size: CGFloat) -> Font {
        Font(UIFont(descriptor: dotDescriptor, size: size))
    }

    var font: Font {
        if dotMatrix { return Self.dots(size: size) }
        return .system(size: size, weight: weight)
    }
}

private struct SideATextStyleModifier: ViewModifier {
    var typography: SideATextFont

    func body(content: Content) -> some View {
        content.font(typography.font)
    }
}

extension View {
    func sideATextStyle(_ style: SideATextStyle, weight: Font.Weight? = nil) -> some View {
        modifier(SideATextStyleModifier(typography: SideATextFont(style, weight: weight)))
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
    /// 封面墙入场。整面墙同时向外展开，单张封面按离中心的距离依次显现。
    static let wallSpread = Animation.timingCurve(0.24, 0.36, 0.20, 1, duration: 0.61)
    /// CD 架入场。选中的一张先弹出，两侧依次展开并轻轻回落。
    static let crateOpen = Spring(duration: 0.38, bounce: 0.39)
    static let pull = Animation.spring(response: 0.36, dampingFraction: 0.8)
    static let retract = Animation.spring(response: 0.36, dampingFraction: 1.0)
    static let flipDuration: TimeInterval = 11.0 / 30
    static let flip = Animation.timingCurve(0.42, 0.0, 0.2, 1.0, duration: flipDuration)
    /// 仅在背面印刷内容迟到时使用，盒子本身继续按原曲线翻转。
    static let inlayReveal = Animation.easeOut(duration: 0.18)
    // Covers use the transport controls' press timing with less travel on a large surface.
    static let albumTapScale: CGFloat = 0.96
    // Wall tiles, immersive pages and projected cases share a more visible press.
    static let albumPressScale: CGFloat = 0.92
    static let albumTapDown: TimeInterval = 0.07
    static let albumTapRelease = Spring(duration: 0.24, bounce: 0.18)
    static let backdropDelay: Double = 0.16
    static let poolOpen = Animation.spring(response: 0.30, dampingFraction: 0.97)
    static let poolClose = Animation.spring(response: 0.21, dampingFraction: 1.0)
    /// CD 架双指预览。收起后重置盒子，旋转松手后按原速衰减。
    static let freePlayCloseDuration: Double = 0.38
    static let freePlayReturn = Animation.timingCurve(0.32, 0, 0.1, 1, duration: freePlayCloseDuration)
    static let freePlayInertiaDecay: Double = 0.8
    /// 342 (user t1205u #9: 点封面放大、收起加回曲线，不能太直太愣；时长和路线按现有): the cover zoom open / close on an
    /// ease curve — soft start, long deceleration. The springs above reached 10 % in 25 ms / 18 ms (an instant jump).
    /// Open keeps the driver's 0.38 s settle; close keeps the close spring's 0.31 s settling time. Path unchanged.
    static let zoomEase = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.32, y: 0), endControlPoint: UnitPoint(x: 0.1, y: 1))
    static let zoomOpenDuration: Double = 0.38
    /// 封面墙三列与全屏之间接续双指缩放，触发后平滑减速到位。
    static let wallPageZoom = Animation.timingCurve(0.20, 0.10, 0.24, 1, duration: zoomOpenDuration)
    /// 单张封面停稳后，先留出辨认封面的时间，再交错淡入整行曲目。
    static let sleeveHold: Duration = .milliseconds(320)
    static func sleeveReveal(index: Int, count: Int) -> Animation {
        retract.delay(0.12 + Double(index) * min(0.045, 0.48 / Double(max(count - 1, 1))))
    }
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
    /// t149u：按飞行距离动态设定（setFlight），默认值仅在首次测量前使用
    static var fluidOpen: Double = 0.42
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
    }
    /// 打开时长相对 t119u 基准 0.40s 的比例（唱片抽出延迟同比缩放）
    static var openScale: Double { fluidOpen / 0.40 }
    /// 338 (user t1141u): mini-bar sheet close — the bar starts rising this long after the close starts (was: after the
    /// sheet's close spring was removed, ≈ 0.5 s), while the sheet slides down over it. Curve unchanged (poolOpen).
    static let sheetBarReturnDelay: Double = 0.05

    /// 仅用于详情页大 CD。起转时先慢转，再加速到每 6 秒一圈。
    static let spinSlow = 14.0     // 度/秒
    static let spinLeadIn = 1.1    // 秒
    static let spinPeak = 60.0     // 度/秒
    static let spinRamp = 1.4      // 秒
    static let spinCoast = 3.2     // 自然播完后惯性旋转的秒数，结束后再合盖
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

extension EnvironmentValues {
    @Entry var glassCircleSize: CGFloat = DS.barButtonSize
}

/// Anchor the bottom glass button at the same position on home and detail.
struct SideToolPlacement: ViewModifier {
    let edge: HorizontalEdge

    func body(content: Content) -> some View {
        content
            .environment(\.glassCircleSize, DS.sideToolSize)
            .padding(.bottom, DS.contentInset)
            .fixedSize(horizontal: false, vertical: true)
            .padding(edge == .trailing ? .trailing : .leading, DS.contentInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: edge == .trailing ? .bottomTrailing : .bottomLeading)
            .ignoresSafeArea(.container, edges: .horizontal)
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
    @Environment(\.glassCircleSize) private var circleSize
    let systemImage: String
    var accessibilityText: String = ""
    var ink: Color = DS.ink   // t320u
    @ViewBuilder let content: () -> MenuContent
    /// 326: glyph point size (the 更多 in the detail top bar is 2 pt smaller)
    var glyph: CGFloat = DS.barButtonGlyph

    private var label: some View {
        let side = DS.barButtonLabel + (circleSize - DS.barButtonSize)
        return Image(systemName: systemImage)
            .font(.system(size: glyph, weight: .medium))
            .imageScale(.large)
            .frame(width: side, height: side)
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

extension View {
    func nativeGlassCapsule(height: CGFloat = 56, interactive: Bool = false) -> some View {
        modifier(NativeGlassCapsule(height: height, interactive: interactive))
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

/// Use the existing touch handler so the animation adds no new gesture recognizers.
struct AlbumTapFeedback: ViewModifier {
    let trigger: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(1), trigger: trigger) { view, value in
            let scale = reduceMotion || trigger == nil ? 1 : value
            view.scaleEffect(scale)
        } keyframes: { _ in
            CubicKeyframe(Motion.albumTapScale, duration: Motion.albumTapDown, endVelocity: 0)
            SpringKeyframe(1, spring: Motion.albumTapRelease)
        }
    }
}

/// Keep the pressed surface down until release. A very short tap still finishes
/// the downstroke before its destination can cover the artwork.
@MainActor
final class AlbumPress<Key: Equatable>: ObservableObject {
    @Published private(set) var target: Key?
    private var shrinking = false
    private var pending: (() -> Void)?
    private var generation = 0

    /// For taps recognized on release, finish one visible downstroke before navigating.
    func tap(_ key: Key, reduceMotion: Bool, action: @escaping () -> Void = {}) {
        guard target == nil else { return }
        if !reduceMotion { begin(key) }
        release(action)
    }

    func begin(_ key: Key) {
        generation += 1
        let token = generation
        pending = nil
        shrinking = true
        withAnimation(.easeOut(duration: Motion.albumTapDown)) {
            target = key
        } completion: { [weak self] in
            guard let self, generation == token else { return }
            shrinking = false
            if let pending { release(pending) }
        }
    }

    func release(_ action: @escaping () -> Void) {
        if shrinking {
            pending = action
        } else {
            cancel()
            action()
        }
    }

    func cancel() {
        guard target != nil else { return }
        generation += 1
        pending = nil
        shrinking = false
        withAnimation(.spring(Motion.albumTapRelease)) { target = nil }
    }
}

/// Buttons report their existing press state without adding a touch recognizer.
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
            // iOS 17–25：系统未提供 Liquid Glass，用公开外观 API 配置等效毛玻璃。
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
    @Environment(\.glassCircleSize) private var circleSize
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
        if button.isEnabled != enabled { button.isEnabled = enabled }
        if button.accessibilityLabel != accessibilityText { button.accessibilityLabel = accessibilityText }
        let text = caption ?? ""
        let key = "\(systemImage ?? "")|\(assetImage ?? "")|\(iconSize)|\(text)|\(dimsContentWithOpacity)"
        let changed = context.coordinator.key != key || context.coordinator.color?.isEqual(color) != true
        if changed || dimsContentWithOpacity { button.setNeedsLayout() }
        guard changed else { return }
        if let opacityButton = button as? OpacityStateGlassButton {
            opacityButton.dimsContentWithOpacity = dimsContentWithOpacity
            opacityButton.contentInk = color
        }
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
            if !text.isEmpty && !dimsContentWithOpacity {
                configuration.imageColorTransformer = UIConfigurationColorTransformer { _ in color }
            }
        }
        if !text.isEmpty {
            var title = AttributedString(text)
            title.uiKit.font = UIFont.systemFont(ofSize: CaptionedGlassChrome.titleSize, weight: .semibold)
            configuration.attributedTitle = title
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
        if text.isEmpty { return CGSize(width: circleSize, height: circleSize) }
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

@inline(__always)
func withoutAnimation(_ body: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, body)
}

extension View {
    @inline(__always)
    func animationsDisabled() -> some View {
        transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }
}
