import SwiftUI
import simd
import Foundation
import MusicKit
import CoreImage
import LinkPresentation
import AVFoundation

/// 上报封套在 "library" 坐标空间中的位置，供 zoom 转场计算终点。
struct SleeveFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Global song-list frame. The detail album pager ignores drags that start here.
private enum TrackListSwipeFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Sample browsing and the first real connection have independent guide histories.
enum DetailHintHistory {
    enum Scope: String { case preview, connected }
    static let maxAttempts = 3

    static func scope(authorized: Bool, isDemo: Bool) -> Scope {
        authorized && !isDemo ? .connected : .preview
    }

    private static func countKey(_ scope: Scope) -> String { "detailHintOpens.\(scope.rawValue).v3" }
    private static func learnedKey(_ scope: Scope) -> String { "detailHintLearned.\(scope.rawValue).v3" }

    static func canBegin(_ scope: Scope, defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: learnedKey(scope))
            && defaults.integer(forKey: countKey(scope)) < maxAttempts
    }

    static func begin(_ scope: Scope, defaults: UserDefaults = .standard) -> Bool {
        guard canBegin(scope, defaults: defaults) else { return false }
        defaults.set(defaults.integer(forKey: countKey(scope)) + 1, forKey: countKey(scope))
        return true
    }

    static func finish(_ scope: Scope, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: learnedKey(scope))
    }

    static func reset(defaults: UserDefaults = .standard) {
        for scope in [Scope.preview, .connected] {
            defaults.removeObject(forKey: countKey(scope))
            defaults.removeObject(forKey: learnedKey(scope))
        }
    }
}

struct DetailHintReadiness: Equatable {
    var presented: Bool
    var landed: Bool
    var closing: Bool
    var tracksReady: Bool
    var controlsReady: Bool
    var canStart: Bool { presented && landed && !closing && tracksReady && controlsReady }
}

struct AlbumDetailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var sleep: SleepTimer
    @Environment(\.openURL) private var openURL
    /// t230u：唱片角度 = 已累计角度 + 本段播放以来的角度（暂停时定格，不回 0°）
    @State private var spinBase: Double = 0
    @State private var spinFrom: Date? = nil
    /// t236u：左上角关闭圆钮实测直径（首帧前用 44pt 兜底）
    var coverName: String = "sleeve_cutout"
    /// 真实 Apple Music 集合（nil = 内置演示专辑）
    var collection: MusicCollection? = nil
    /// 该集合的歌曲；nil = 仍在读取
    var songs: [Song]? = nil
    var title: String = AlbumData.title
    var artist: String = AlbumData.artist
    let pull: CGFloat
    /// 343 perf: when set, the sleeve / case and its button anchor read the live lid progress from here (only they
    /// re-render while the lid moves); `pull` is the fallback (profiling fixture)
    var lid: LidProgress? = nil
    let flip: Double
    @Environment(\.crateCase) private var crateCase   // 318: the detail sleeve is the jewel case
    let waveProgress: Double
    let contentAlpha: Double
    let zoom: CGFloat
    let isPresented: Bool
    var closing: Bool = false
    /// 321: a close was asked for and the lid is shutting first — only the chrome fades (the case stays)
    var closeIntent: Bool = false
    /// Close from lyrics: unpark + flip-back is running; shrink has not started yet
    var lyricsClosePending: Bool = false
    /// Parked in the top-right after the lyrics flip completes; not the same as lyricsMode (flip still runs at rest).
    /// Owned by LibraryZoomModel so the return sequence can wait for the unpark spring to finish before flipping.
    @Binding var lyricsParked: Bool
    /// True while a lyrics flip / unpark is running — cancels a pending corner-park.
    var flipBusy: Bool = false
    /// 324: jewel case — the disc spins only after the lid-open animation completed
    var lidOpenSettled: Bool = true
    /// 326: opened as a sheet from the mini bar (slides; no flight hand-off; pull-down drags the whole page)
    var sheet: Bool = false
    var landed: Bool = false
    var miniOwner: MiniArtworkOwner? = nil
    var miniArtwork: MiniArtworkSnapshot? = nil
    /// t160u：点封面翻面后 = 歌词模式（曲目表淡出、歌词淡入）
    var lyricsMode: Bool = false
    /// t356u: see SleeveArtwork.holdPulledScale
    var holdSleeveScale: Bool = false
    /// 关闭时背景擦除进度（0 → 1，自上而下变透明）
    var wipe: CGFloat = 0
    /// t1122u (337): the window's top safe-area inset, applied as a fixed padding (the host ignores the geometric one,
    /// which SwiftUI recomputed from the sheet's on-screen position — 0 below the Dynamic Island, 62 once landed)
    var topInset: CGFloat = 0
    /// 339 (t1143u): mini-bar sheet only — the window's bottom inset as a fixed padding (0 = respect the geometric one)
    var bottomInset: CGFloat = 0
    /// 正常使用时唱片抽出后一直转（正在播放）；录屏演示按原片在 3.067s 停转。
    var keepsSpinning: Bool = true
    let motionStart: Date
    let onClose: () -> Void
    /// The lyrics-side chevron closes the detail directly instead of first flipping the sleeve back to its front.
    var onLyricsClose: () -> Void = {}
    var onHideFromHome: (MusicCollection) -> Void = { _ in }
    @State private var hideCandidate: MusicCollection?
    /// Cover pull-down routes through the host's regular close path.
    var onGestureClose: () -> Void = {}
    /// All pages presented from the bottom use the same controlled pull-down close.
    var allowsSheetPullDismiss = false
    var onSpinAngle: (Double) -> Void = { _ in }
    let onToggleArtwork: () -> Void
    /// t131u：封面区横滑切专辑。dir = +1 下一张（左滑）/ −1 上一张（右滑）
    var canPage: (Int) -> Bool = { _ in false }
    /// t343u: the neighbouring album's cover (dir −1 / +1) for the pager peek; nil = no neighbour
    var neighbour: (Int) -> PagerPeek? = { _ in nil }
    var onSwipeBegan: () -> Void = {}
    var onPage: (Int) -> Void = { _ in }
    var onSwipeSettled: () -> Void = {}
    var pagingGeneration: Int = 0
    var swipePlaybackPending = false
    var onTrackRowsSettled: (String, Int) -> Void = { _, _ in }
    /// t291 (Pool): drag-down close — live distance / released without closing
    var onDismissDrag: (CGFloat) -> Void = { _ in }
    var onDismissCancel: (@escaping () -> Void) -> Void = { $0() }
    /// t214u：点「相似专辑」→ 走与横滑相同的换专辑流程（封套滑出 / 滑入、标题逐词浮起、自动播第一首）
    var onJump: (MusicCollection) -> Void = { _ in }
    /// 298: bumped by the host when auto-next moved playback into the next album → page to it with the swipe animation
    var autoFollowTick: Int = 0
    /// 298: the swipe-style page change wasn't possible (not in the pager) → host swaps in place instead
    var onAutoFollowFallback: () -> Void = {}
    /// t341u: the album that is playing and its page offset from the one on screen (nil offset = not in the pager)
    var playingPage: () -> (collection: MusicCollection, offset: Int?)? = { nil }
    /// t340u: the cover play button started this album (keeps the home's now-playing album in sync)
    var onPlayedAlbum: (MusicCollection) -> Void = { _ in }

    @State private var pageWidth: CGFloat = 402
    /// 封套跟手的横向位移（pt）
    @State private var swipeX: CGFloat = 0
    /// The newly selected sleeve grows from this subtle scale as it settles at centre.
    @State private var pagerArrivalScale: CGFloat = 1
    /// The adjacent pre-rendered sleeve uses its own scale while it crosses the pager.
    @State private var incomingPeekScale: CGFloat = 1
    @State private var incomingPeekDirection = 0
    static let pagerArrivalStartScale: CGFloat = 0.84
    static let pagerArrivalCurve = Animation.spring(duration: 0.224, bounce: 0.14)
    /// t154u：逐行出现的时间轴（秒，0 → Reveal.total 线性推进；每行 / 播放条按各自 delay 取 easeOut 进度）
    @State private var reveal: CGFloat = Reveal.total
    /// t157u：播放条入场进度（0 = 在屏幕外，1 = 落位）
    @State private var barIn: CGFloat = 0
    /// t219u：曲目表可视区底边 / 时间条顶边（同一坐标系实测），最后一行（或相似专辑）底 → 时间条顶 = 24pt
    @State private var listBottomY: CGFloat = 0
    /// t251u：封面放大真正落定（landed，来自打开弹簧的 completion）后才淡入：标题 → 曲目表（整块）
    @State private var titleIn: Double = 0
    /// t325u: top bar (关闭 / title / ☆⋯) appears only after the cover zoom has landed (0.2s easeOut)
    @State private var chromeIn: Double = 0
    /// 297: detail chrome (header, follow button) exists only while the page is presented and landed / closing
    private var chromeLive: Bool { isPresented && (landed || closing || sheet) }   // 338: the sheet carries it from frame 1
    /// 338 (user t1136u): mini-bar sheet — the whole page (header, title, case, buttons, list, bar, backdrop) is there,
    /// fully opaque, from the first frame and rides the sheet up / down; no post-landing reveal, no close fade
    private var sheetShow: Bool { sheet && isPresented }
    /// Sheet entries render their cover controls in the first frame; zoom entries wait for their chrome reveal.
    private var coverControlsReady: Bool { sheetShow || chromeIn > 0.5 }
    /// contentAlpha as the page's own content sees it (1 for the sheet; zoom entries unchanged)
    private var pageAlpha: Double { sheetShow ? 1 : contentAlpha }
    /// the page backdrop (album colours + material veil); in the page ZStack for zoom entries, behind the content column
    /// for the mini-bar sheet (339)
    @ViewBuilder private var backdropLayers: some View {
        ZStack {
            AlbumColorBackdrop(key: themeKey, collection: collection, coverName: coverName,
                               animate: landed && settled && !closing && !swipeBusy, seed: miniArtwork?.image,
                               // 301: motion artwork only after the cover has landed; paused on lyrics / swipe / close
                               videoActive: isPresented && landed && settled && !closing && !lyricsMode && !swipeBusy,
                               ignoreEdges: sheet ? [] : .all)   // 339 (t1143u): the sheet page already ignores every edge
                // t718u / t725u: open AND close — the backdrop's opacity IS the cover's zoom progress (same spring), so it
                // fades in from the first frame of the open and out continuously with the close (no white, no hold / cut)
                .opacity(sheetShow ? 1 : Double(reduceMotion ? 1 : zoom) * (closing || !landed ? 1 : contentAlpha) * dragFade)   // 338
                .mask(WipeMask(progress: wipe).ignoresSafeArea(.container, edges: sheet ? [] : .all))
            Rectangle()
                .fill(.ultraThinMaterial)
                .opacity(sheetShow ? 0.35 : 0.35 * Double(reduceMotion ? 1 : zoom) * (closing || !landed ? 1 : contentAlpha) * dragFade)   // 338
                .mask(WipeMask(progress: wipe).ignoresSafeArea(.container, edges: sheet ? [] : .all))
                .ignoresSafeArea(.container, edges: sheet ? [] : .all)   // 339 (t1143u)

        }
    }
    /// t645u: 关注 button's own close fade (0.15s easeOut at the very start of any close); reset at the next open
    @State private var followAlpha: Double = 1
    @State private var listIn: Double = 0
    /// t286u: rows rise + fade in one by one after the zoom lands (flipped once per open, no animation on reset)
    @State private var rowsShown = false
    /// Paging rows first commit their hidden pose, including tracks that arrive after the pager settles.
    @State private var rowsLive = false
    @State private var rowReleaseToken = 0
    @State private var rowReleasePending = false
    /// t328u: swiping to another album hides the rows at the page change and holds them until the swipe settles,
    /// then the same TrackRowRise entrance replays (no per-frame triggering)
    @State private var rowsHold = false
    /// Album switches keep the column header fixed, while incoming song rows retain their directional entrance.
    @State private var rowsSlide = false
    @State private var rowSlideDir: CGFloat = 1
    /// t247u：封套（封面）下缘 / 歌词区顶 —— 歌词滚动区与顶部渐变模糊向上延伸到封面下缘，不再在半路硬切
    @State private var sleeveBottomY: CGFloat = 0
    @State private var lyricsTopY: CGFloat = 0
    private var lyricsGap: CGFloat { sleeveBottomY > 0 && lyricsTopY > sleeveBottomY ? lyricsTopY - sleeveBottomY : 0 }
    @State private var barTopY: CGFloat = 0
    /// t219u：曲目表滚到底的接近程度 0…1（底部模糊在时间条上方的部分随之收拢，不挡最后一行）
    @State private var scrollEnd = DetailScrollEnd()
    /// t269u: user is scrolling lyrics by hand -> time bar slides out, lines sharpen
    @State private var lyricsManual = false
    @StateObject private var trackRows = TrackRows()
    /// Observe the live view's models and pager together, including cached-to-cached changes.
    private var trackRowsReady: Bool {
        isPresented && landed && !closing && !swipeBusy
            && songs != nil && !trackRows.rows.isEmpty
    }
    /// 滑入距离 = 播放条高 42 + 底部间距 10 + 底部安全区（整条完全在屏幕外起步）
    /// （不在 body 里读 UIWindow：那会让整个详情层不渲染；底部安全区由页面 GeometryReader 写入）
    @State private var bottomSafe: CGFloat = 34
    private var barTravel: CGFloat { 42 + 10 + bottomSafe }
    private var barEntranceOffset: CGFloat { sheet || closing ? 0 : (1 - barIn) * barTravel }
    private var lyricsHidesBar: Bool { lyricsManual && lyricsMode && !closing }
    private var waveformVerticalOffset: CGFloat {
        dismissBarOffset ?? (barEntranceOffset + (lyricsHidesBar ? barTravel : 0))
    }
    /// nil = 未判定；true = 横向主导（接管）；false = 纵向（交给列表滚动）
    @State private var swipeAxisH: Bool? = nil
    @State private var swipeBusy = false
    /// Jewel-case controls are offset below the case and do not affect the cover's layout height.
    /// Reserve the extra 24 pt here so they clear the fixed track-list header.
    private var trackTableTopInset: CGFloat { crateCase ? 64 : 40 }
    /// t291: drag-down close (cover area): page follows the finger 1:1 in y, scale 1 − dy/1300
    @State private var pullDownY: CGFloat = 0
    /// Keep the player's position within the page until dismissal or cancel settles.
    @State private var dismissBarOffset: CGFloat?
    @State private var pullingDown = false
    @State private var coverPullEligibility = DetailPullEligibility()
    @GestureState private var coverPullLive = false
    @State private var pullRejectLogged = false
    /// t291: the backdrop thins out as the page is dragged down (the grid comes back behind it)
    private var dragFade: Double { Double(1 - min(pullDownY / 400, 1) * 0.85) }
    /// t291: landing staged over a few frames (see onChange(of: landed))
    @State private var settled = false
    @State private var landToken = 0
    @State private var swipeBase: CGFloat = 0
    @State private var swipeSettle = 0
    /// t342u: far return to the playing album = quick cross-fade of the cover instead of paging through
    @State private var jumpFade: Double = 1
    @State private var returnTick = 0
    /// t347u: play button hidden while the cover merge + flip runs (0.1s out, 0.2s back in afterwards)
    @State private var playHiddenForFlip = false
    @State private var flipToken = 0
    /// The first connected-detail guide is not consumed while browsing bundled samples.
    @State private var hintToken = 0
    @State private var hintTask: Task<Void, Never>?
    @State private var hintRunning = false
    /// t354u: live mirror of landed && !closing && isPresented — the hint Task reads this @State instead of the
    /// `let` properties of the view copy it captured (those are frozen at capture time)
    @State private var hintStage = false
    @State private var hintLyricsUp = false
    @State private var hintFlipInFlight = false
    @State private var hintDiscOpen = false
    private var hintScope: DetailHintHistory.Scope {
        DetailHintHistory.scope(authorized: music.authorized,
                                isDemo: collection.map(DemoLibrary.isDemo) ?? true)
    }
    private var hintReadinessKey: String? {
        let readiness = DetailHintReadiness(
            presented: isPresented, landed: landed, closing: closing,
            tracksReady: songs?.contains { $0.playParameters != nil } == true,
            controlsReady: coverControlsReady)
        guard readiness.canStart else { return nil }
        return "\(hintScope.rawValue)|\(collection?.id ?? "preview")"
    }
    /// 325: true while the album-swipe drag is live; SwiftUI resets it on end AND on cancel (onEnded never runs for
    /// a cancelled drag — that left swipeX / dragPeek stuck: the case off-centre and the next album's case at the edge)
    @GestureState private var swipeLive = false
    /// Global frame of the bottom waveform capsule (seek + transport). Album swipe ignores drags that start inside it.
    @State private var waveformHitFrame: CGRect = .zero
    /// Song rows keep their own drag and tap handling; never begin album paging from this region.
    @State private var trackListHitFrame: CGRect = .zero
    /// t354u: neighbour covers render only while the nudge runs
    @State private var hintPeek = false
    /// t368u: neighbour pages rendered at ±page width while a drag / its settle runs (paging: the next cover tracks the finger)
    @State private var dragPeek = false
    /// t379u: invisible value whose spring completion releases the rows after a paging swap (see commitSwipe)
    @State private var rowGate: Double = 0
    /// Simulated CD presses use the same playback and lyrics actions as a real cover tap.
    @State private var lyricsPress = false
    @State private var coverPress = false
    @State private var coverPlayTick = 0   // 301
    @State private var coverPlaybackFeedback = PlaybackButtonFeedback()
    @State private var followTick = 0      // t598u: haptic trigger
    /// t660u: just followed from the cover button → keep it (checkmark) briefly, then fade it out
    private struct RowPlaybackRequest {
        let token = UUID()
        let tappedAt = ProcessInfo.processInfo.systemUptime
        let song: Song
        let songs: [Song]
        let collection: MusicCollection?
        let toggleCurrent: Bool
        let feedbackGeneration: Int
        let playbackRequest: Int
        var expandAfterAcceptance = false
    }
    @State private var pendingRowRequest: RowPlaybackRequest?
    @State private var rowWorkerRunning = false
    @State private var justFollowed = false
    @State private var followBusy = false
    @State private var edgeX: CGFloat = 0  // t599u: left-edge dismiss drag
    @State private var edgeAxis: Bool? = nil
    @State private var coverAxisV: Bool? = nil   // 334: the cover's own drag only handles the (sheet) pull-down now
    /// t354u: live mirror of the `lyricsMode` parameter for the same reason
    @State private var lyricsSideUp = false
    /// t355u: play button visibility for the settled album (not updated mid-swipe)
    @State private var playShown = false
    /// Apple palette first, then the displayed cover; neutral artwork stays white.
    @State private var theme = DetailTheme.onColor   // t640u
    @State private var resolvedThemeCover: (key: String, image: UIImage)?
    @Environment(\.colorScheme) private var colorScheme   // t467u
    private var themeKey: String { collection?.id ?? "demo:" + coverName }

    private struct ThemeRequestID: Equatable {
        let album: String
        let image: ObjectIdentifier?
        let scheme: ColorScheme
    }
    private var themeRequestID: ThemeRequestID {
        ThemeRequestID(album: themeKey, image: themeCoverImage.map(ObjectIdentifier.init), scheme: colorScheme)
    }
    private var themeCoverImage: UIImage? {
        if let resolvedThemeCover, resolvedThemeCover.key == themeKey { return resolvedThemeCover.image }
        if let image = miniArtwork?.image { return image }
        if let collection {
            return OfficialCoverStore.shared.cachedImage(for: collection.officialQuery.id)
                ?? ArtworkCache.shared.preview(for: collection.artwork)
        }
        return UIImage(named: coverName)
    }
    private var onThemeCoverResolved: (UIImage?) -> Void {
        let key = themeKey
        return { image in
            guard let image,
                  resolvedThemeCover?.key != key || resolvedThemeCover?.image !== image else { return }
            resolvedThemeCover = (key, image)
        }
    }

    /// t160u：歌词对象 = 本专辑里正在播放的那首，否则本专辑第一首
    /// t304u：本专辑没在播、但别处有歌在播 → 跟随正在播放的那首
    /// t319u: the lyrics belong to the album on screen. Its playing track (ApplicationMusicPlayer's current entry,
    /// matched by song / catalog ID) when this album is playing, otherwise its first playable track — never a
    /// track from another album (Build 181's t304 fallback to `music.currentSong` showed the old song here).
    private var lyricsSong: Song? {
        guard let songs, !songs.isEmpty else { return nil }
        return LyricsTarget.index(count: songs.count, isCurrent: { music.isCurrent(songs[$0]) },
                                  playable: { songs[$0].playParameters != nil }).map { songs[$0] }
    }

    /// 482: on the lyrics side the top chrome shows the current song + its artist,
    /// not the album title. Cover / tracklist still use the album name.
    private var headerTitle: String { lyricsMode ? (lyricsSong?.title ?? title) : title }
    private var headerArtist: String { lyricsMode ? (lyricsSong?.artistName ?? artist) : artist }
    private var headerTextKey: String {
        if lyricsMode, let song = lyricsSong { return themeKey + "|lyrics|\(song.id)" }
        return themeKey
    }
    var body: some View {
        let _ = TracklistProfile.count("AlbumDetailView.body")
        let _ = GridScrollProfile.recordUpdate("AlbumDetailView")
        ZStack(alignment: .top) {
            // t335u: colour = the home grid's covers (static snapshot, heavily blurred + white wash), not a drawn tint
            // t640u: the album's own colours, heavily blurred + darkened for white text (was the blurred home grid)
            if !sheet { backdropLayers }   // 339: the sheet draws them behind its content column instead (below)
            GeometryReader { geo in
                Color.clear
                    .onAppear { pageWidth = geo.size.width; bottomSafe = geo.safeAreaInsets.bottom > 0 ? geo.safeAreaInsets.bottom : 34 }
                    .onChange(of: geo.size.width) { _, w in pageWidth = w }
                    .onChange(of: geo.safeAreaInsets.bottom) { _, b in bottomSafe = b > 0 ? b : 34 }
            }
            VStack(spacing: 0) {
                // 297: structural — the chrome is only in the hierarchy while presented AND (landed or closing). Opacity
                // gating alone kept failing on device (glass buttons can outlive a parent opacity / a late chromeIn
                // animation); once the close completes (isPresented false) the header is removed outright.
                Group {
                    if chromeLive { header } else { Color.clear }
                }
                    .frame(height: 32)
                    .modifier(DetailPullGeometryProbe(label: "header"))
                    .padding(.top, 0)
                    // 325 (user 「cd 可以往上一点」): the case — and with it the button row and the song list — sits 24 pt
                    // higher; the header stays put and above it for touches (the flight lands on the measured frame)
                    .padding(.bottom, crateCase ? -JewelCase.detailLift : 0)
                    // t325u: open → hidden until landed, then 0.2s easeOut; close → the existing contentAlpha fade-out
                    // 294: only once landed (or while closing) — a reopen straight after a close coalesced isPresented
                    // false → true, so chromeIn kept its old 1 and the chevron showed over the home grid at zoom 0
                    .opacity(sheetShow ? 1 : isPresented ? (closing ? stage(0) : (landed ? chromeIn : 0)) : 0)   // 338 sheet; fade only once shrink starts (not during lid close)
                    .zIndex(3)

                // 唱片角速度：0 → smoothstep 缓入 → 45°/s 匀速 → smoothstep 缓出 → 0。
                // 累计角度由角速度解析积分得到，C¹ 连续，不再「突然开始 / 突然停住」。
                // t230u：只在真实播放器正在播放「这张专辑」时转（打开但没播 / 暂停 = 停在当前角度），恢复播放时从当前角度缓入继续
                // t397u: same clock / pause rule / angle hand-off as before, but the TimelineView now lives inside the disc
                // (around its rotating face only) instead of around the whole SleeveArtwork → per-frame work = one rotation
                sleeveView
                .scaleEffect(pagerArrivalScale)
                // t593u: gyro tilt on the settled artwork only (inside the hand-off; off during the open / close flight)
                .modifier(GyroTilt(active: isPresented && landed && settled && !closing && !lyricsMode))   // t291: starts ~0.3s after landing; off on the lyrics side so it doesn't fight the corner park
                .onAppear { TempBackCover.prewarm() }   // 333
                // 333: motion cover on the booklet — only while settled on the front side
                .environment(\.motionCover, collection.map { MotionCoverSpec(collection: $0,
                    active: isPresented && landed && settled && !closing && !closeIntent && !lyricsMode && !swipeBusy && flip < 1 && !reduceMotion
                        && !holdSleeveScale) })   // 350: off from the tap (retract start), not in the flip's first frame
                .frame(width: DS.sleeve, height: DS.sleeve)
                .modifier(ArtworkHandoff(progress: sheet ? 2 : (reduceMotion ? 1 : zoom), closing: closing && !sheet,   // 326
                                         landed: landed || reduceMotion, miniOwner: miniOwner))
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: SleeveFrameKey.self,
                                               value: geo.frame(in: .global))
                    }
                )
                // Flatten only the CD faces. A native Menu temporarily lifts its
                // anchor; including that anchor in this layer also lifts the cover.
                .compositingGroup()
                // t363u (reverses t355u): attached BEFORE the pager offset / jump fade → each album page carries its own
                // two buttons; they swipe out with the cover and the incoming album's buttons swipe in with its cover
                // t340u / t346u / t349u / t352u: native glass buttons at the sleeve/vinyl frame's bottom-left, side by side
                // (8pt): lyrics (left; same flip as a cover tap, filled glyph on the lyrics side; all albums) and play
                // (right; only for an album that isn't the one playing). Both fade in with the top bar after the cover
                // lands and hide during the flip (0.1s out / 0.2s back). The play slot keeps its width when hidden, so
                // the lyrics button never moves.
                // t360u / t361u: anchored to the sleeve's actual rect (bottom-left, 10pt inset), not the unscaled 306pt frame
                .overlay(alignment: .topLeading) {
                    // t361u: follows the sleeve's own pull (same animated value / transaction) → slides out and merges back with it
                    // t629u / t630u: only 关注歌手 on the cover, at the left (shuffle / repeat-one and play buttons removed;
                    // play / pause stays on the time bar below, shuffle in 更多)
                    // 324 (user 16:28): one fixed row — play (glass) at the left margin; 收藏 + 关注 as plain icons at the
                    // right margin (关注 outermost; when it is not offered 收藏 takes the outer slot, no gap)
                    HStack(spacing: 0) {
                        // 324: play / pause on the LEFT (glass button, unchanged style)
                        if chromeLive, collection != nil {
                            let thisPlaying = albumIsPlaying && music.isPlaying
                            let canPlay = songs?.contains { $0.playParameters != nil } == true
                            DetailPlaybackGlassButton(feedback: $coverPlaybackFeedback,
                                                      isPlaying: thisPlaying, ink: theme.ink,
                                                      rowRequestPending: pendingRowRequest != nil,
                                                      swipePlaybackPending: swipePlaybackPending) {
                                requestCoverPlayback()
                            }
                            .sensoryFeedback(.impact(weight: .light), trigger: coverPlayTick)
                            .opacity(lyricsMode || closing ? 0 : (sheetShow ? 1 : min(chromeIn, followAlpha)) * (canPlay || swipePlaybackPending ? 1 : 0.4))
                            .animation(.easeOut(duration: 0.15), value: closing)   // 321
                            .allowsHitTesting(canPlay && !closing && !swipeBusy && !lyricsMode && coverControlsReady)
                        }
                        Spacer(minLength: 0)
                        if chromeLive, let fc = followTarget {   // 297: removed with the rest of the chrome
                            let following = music.isFollowing(fc)
                            // t660u: only offered while not followed; after a follow tap it shows the checkmark briefly,
                            // then fades out. Unfollow lives in 更多 (取消关注) and fades the button back in.
                            let shown = !following || justFollowed
                            Button {
                                guard !following, !followBusy else { return }
                                followBusy = true
                                userInteracted()
                                followTick += 1
                                justFollowed = true
                                Task {
                                    await music.toggleFollow(fc)
                                    followBusy = false
                                    try? await Task.sleep(for: .seconds(0.9))
                                    withAnimation(.easeOut(duration: 0.25)) { justFollowed = false }
                                }
                            } label: {
                                Image(systemName: following ? "checkmark" : "plus")   // 327: plain plus (no person glyph)
                                    .font(.system(size: DS.barButtonGlyph - 2, weight: .medium))   // 326: 17 → 15 pt
                                    .imageScale(.large)
                                    .foregroundStyle(chromeIconInk)   // 328: 80% shared with collapse
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(width: DS.barButtonSize, height: DS.barButtonSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(format: following ? L("已关注 %@") : L("关注 %@"), fc.artist))
                            .accessibilityAddTraits(following ? .isSelected : [])
                            .sensoryFeedback(.impact(weight: .light), trigger: followTick)
                            .opacity(lyricsMode || !shown || closing ? 0 : (sheetShow ? 1 : min(chromeIn, followAlpha)))
                            // 341 (user): album switch (swipe / jump) — 关注 fades out as the switch commits and back in once
                            // it settles (the artist may change), instead of snapping; swipe curves untouched
                            .opacity(swipeBusy ? 0 : 1)
                            .animation(.easeOut(duration: swipeBusy ? 0.12 : 0.2), value: swipeBusy)
                            // 328: 关注 leftmost of 关注/收藏/更多; hidden (followed) → its slot collapses to 0, no gap
                            .frame(width: shown ? DS.barButtonSize : 0, alignment: .trailing)
                            .clipped()
                            .animation(.easeOut(duration: 0.15), value: closing)   // 321
                            .animation(.easeOut(duration: 0.25), value: shown)
                            .allowsHitTesting(shown && !closing && !swipeBusy && !lyricsMode && coverControlsReady)
                            .accessibilityHidden(!shown)
                        }
                        if chromeLive, let collection {
                            let liked = music.isLoved(collection)
                            Button { userInteracted(); Task { await music.toggleLove(collection) } } label: {
                                Image(systemName: liked ? "star.fill" : "star")
                                    .font(.system(size: DS.barButtonGlyph - 2, weight: .medium))   // 326: 17 → 15 pt
                                    .imageScale(.large)
                                    .foregroundStyle(chromeIconInk)   // 328: 80% shared with collapse
                                    .contentTransition(.symbolEffect(.replace))
                                    .frame(width: DS.barButtonSize, height: DS.barButtonSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(liked ? L("取消收藏") : L("收藏"))
                            .sensoryFeedback(.impact(weight: .light), trigger: liked)
                            .opacity(lyricsMode || closing ? 0 : (sheetShow ? 1 : min(chromeIn, followAlpha)))
                            .animation(.easeOut(duration: 0.15), value: closing)
                            .allowsHitTesting(!closing && !swipeBusy && !lyricsMode && coverControlsReady)
                        }
                        // 327 (user): 更多 moved from the top bar into this row, outermost — 328 order: 关注, 收藏, 更多
                        if chromeLive, let collection {
                            Menu { detailMenu(collection) } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: DS.barButtonGlyph - 2, weight: .medium))
                                    .imageScale(.large)
                                    .foregroundStyle(chromeIconInk)   // 328: 80% shared with collapse
                                    .frame(width: DS.barButtonSize, height: DS.barButtonSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            // 333 (user): the ellipsis' visible right edge sits DS.contentInset from the screen edge (as the
                            // play circle's left edge does on the left) — the 44 pt tap area extends outward past the margin
                            .padding(.trailing, -MoreGlyph.sideInset)
                            .accessibilityLabel(L("更多"))
                            .opacity(lyricsMode || closing ? 0 : (sheetShow ? 1 : min(chromeIn, followAlpha)))
                            .animation(.easeOut(duration: 0.15), value: closing)
                            .allowsHitTesting(!closing && !swipeBusy && !lyricsMode && coverControlsReady)
                        }
                    }
                    // 322: stay up through lid open / close taps (no fade, same views); hidden only on the lyrics side
                    .animation(.easeOut(duration: lyricsMode ? 0.15 : 0.2), value: lyricsMode)
                    // 320: fixed at the track list's top-left (just above its header), not on the case
                    .modifier(CaseOrSleeveAnchor(caseMode: crateCase, pageWidth: pageWidth > 0 ? pageWidth : 402,
                                                 lid: crateCase ? nil : lid, pull: pull, hold: holdSleeveScale))   // 343
                    // 324: 「横滑不要带新的关注和播放按钮」 — the overlay rides inside the pager's offset; cancel it so the one pair
                    // stays fixed at the left margin while cases swipe (case mode)
                    .offset(x: crateCase ? -swipeX : 0)
                }
                // t379u: the row-release gate needs one animated reader, else its spring completes at once
                .background { Color.clear.frame(width: 1, height: 1).opacity(rowGate).allowsHitTesting(false).accessibilityHidden(true) }
                // t354u: neighbour covers one page away, only while the onboarding nudge runs
                .background { hintPeeks }
                // t131u：只在封面区横滑翻专辑（位移在 SleeveFrameKey 测量之后，不影响转场终点）
                .offset(x: swipeX)
                .opacity(jumpFade)
                // After the lyrics flip finishes, the case tucks into the top-right (tilted, partly off-screen) and the
                // reserved slot shrinks so more lyrics show. Restored on flip-back; disabled instantly on close so the
                // close flight still starts from the measured rest sleeve (SleeveFrameKey is recorded before this).
                .modifier(LyricsCoverPark.Effect(active: lyricsParked, pageWidth: pageWidth > 0 ? pageWidth : 402))
                .simultaneousGesture(coverPull, including: allowsSheetPullDismiss && !closing ? .all : .none)
                .onChange(of: coverPullLive) { _, live in
                    guard !live else { return }
                    if pullingDown { pullingDown = false; cancelDismissDrag() }
                    coverPullEligibility.reset()
                    coverAxisV = nil
                    DetailPullDiagnostics.end()
                }
                .onChange(of: swipeLive) { _, live in
                    // 325: drag gone without onEnded (cancelled) → settle the pager back like an aborted swipe
                    // 334: only a drag that actually became a horizontal swipe (a vertical list scroll that the scroll
                    // view took over also ends here without onEnded — that must not run the settle)
                    guard !live, swipeAxisH != nil, !swipeBusy else { return }
                    guard swipeAxisH == true else { swipeAxisH = nil; return }
                    swipeAxisH = nil
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82), completionCriteria: .logicallyComplete) {
                        swipeX = 0
                    } completion: { dragPeek = false; onSwipeSettled() }
                }
                .sensoryFeedback(.impact(weight: .light), trigger: swipeSettle)
                .sensoryFeedback(.impact(weight: .light), trigger: returnTick)   // t341u
                .onAppear {
                    guard ProcessInfo.processInfo.arguments.contains("--demo-swipe") else { return }
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(3.2))
                        onSwipeBegan()
                        withAnimation(.linear(duration: 0.25)) { swipeX = -110 }
                        try? await Task.sleep(for: .seconds(0.3))
                        commitSwipe(dir: 1)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TrackInset.space)).maxY } action: { sleeveBottomY = $0 }
                // Breathing room under sleeve → track table (preview dtable gap ≈ 30pt).
                .padding(.top, 20)
                // The flattened CD and its controls keep their order above lyrics.
                .zIndex(lyricsMode || lyricsParked || lyricsClosePending ? 2 : 0)

                if collection != nil {
                    // t160u：曲目表 ⇄ 歌词，同一位置交叉淡变（只动 opacity）
                    ZStack(alignment: .top) {
                        realTrackTable
                            .opacity(lyricsMode ? 0 : 1)
                            .animation(.easeOut(duration: 0.2), value: lyricsMode)
                            .allowsHitTesting(!lyricsMode && !swipeBusy)
                        // 350 (user t1243u 播放中点 CD 合起后翻到背面的那一下丢了): the lyrics panel is built while the CD
                        // retracts (`holdSleeveScale` = mergeHold, set at the tap), hidden, so the flip's first frame only
                        // changes its opacity. Before, the whole panel (≈ 90 blurred / karaoke lines + its lyric lookup) was
                        // created in the SAME frame the flip started → a main-thread stall that ate the first part of the
                        // 0.5 s turn (simulator 60–80 ms routinely, 267 ms cold, skipping 80° → 171°). Same fade as before.
                        if lyricsMode || (holdSleeveScale && !closing) {
                            Group {
                                if let collection, let songs, let song = lyricsSong {
                                    // Freeze the outgoing panel, fade it out, then let the new song's independent panel appear.
                                    // This applies to manual next/previous and MusicKit's automatic track changes.
                                    ZStack(alignment: .top) {
                                        LyricsPanel(song: song, songs: songs, collection: collection, albumTitle: title,
                                                    fromCatalog: collection.isCatalog,
                                                    onPlayedAlbum: onPlayedAlbum,
                                                    topExtend: lyricsParked ? 0 : lyricsGap,
                                                    blankPullEnabled: isPresented && landed && lyricsMode && !closing
                                                        && !flipBusy && !lyricsClosePending,
                                                    onBlankPull: beginDismissDrag,
                                                    onBlankPullCancel: cancelDismissDrag,
                                                    onBlankPullClose: onGestureClose,
                                                    onManual: { v in
                                                        withAnimation(.spring(duration: Lyrics.barSlide, bounce: 0)) { lyricsManual = v }
                                                    })
                                            .id(song.id)
                                            .transition(.asymmetric(
                                                insertion: .opacity.animation(.easeIn(duration: Lyrics.songChangeFade).delay(Lyrics.songChangeFade)),
                                                removal: .opacity.animation(.easeOut(duration: Lyrics.songChangeFade))
                                            ))
                                    }
                                    // Lyrics continue behind the player and safe area; the page edge is
                                    // their only lower clipping boundary.
                                    .padding(.bottom, -barTravel)
                                } else if songs != nil {
                                    LyricsPanel.emptyText
                                }
                            }
                            // t247u：歌词区向上延伸到封面下缘（滚动区不再在封面下 60pt 处被截断）
                            // Parked: the case has left the centre, so do not extend / fade as if it still sat there.
                            .padding(.top, lyricsParked ? 0 : -lyricsGap)
                            // 507: removed the 503 top-of-lyrics material overlay
                            // (the dirty horizontal band under the header).
                            // Bottom fade, under-player blur, and track-list header stay.
                            .opacity(closing ? pageAlpha : 1)   // fade only once shrink starts (not during lid close / unpark)
                            // 350: pre-built (hidden) → the same 0.1 s delay + 0.25 s fade-in / 0.2 s fade-out as the
                            // insertion / removal transition below (which still applies when it is not pre-built)
                            .opacity(lyricsMode ? 1 : 0)
                            .animation(lyricsMode ? .easeOut(duration: Lyrics.fadeIn).delay(Lyrics.fadeInDelay)
                                                  : .easeOut(duration: Lyrics.fadeOut), value: lyricsMode)
                            .allowsHitTesting(lyricsMode)
                            .transition(.asymmetric(
                                insertion: .opacity.animation(.easeOut(duration: Lyrics.fadeIn).delay(Lyrics.fadeInDelay)),
                                removal: .opacity.animation(.easeOut(duration: Lyrics.fadeOut))))
                        }
                    }
                    .animation(.easeOut(duration: Lyrics.fadeOut), value: lyricsMode)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TrackInset.space)).minY } action: { lyricsTopY = $0 }
                    .padding(.top, trackTableTopInset)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TrackInset.space)).maxY } action: { listBottomY = $0 }
                    // t251u：整个曲目表 / 歌词容器一次性淡入（不逐行），落定后比标题晚 0.06s
                    // t286u: on open the rows stagger in themselves; the container only does the 0.15s close fade
                    .opacity(closing && !sheet ? listIn : 1)   // fade with shrink (setCopy/listIn 0.15s); not during lid close
                } else {
                    trackTable
                        .padding(.horizontal, DS.contentInset)
                        .padding(.top, trackTableTopInset)

                    releaseCard
                        .padding(.horizontal, DS.contentInset)
                        .padding(.top, 22)
                        .modifier(rowReveal(AlbumData.tracks.count + 1))

                    Spacer(minLength: 8)
                }

                waveform
                    // t219u：时间条顶边（布局位置；滑入动画的 offset 在后面，不影响这里测得的值）
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TrackInset.space)).minY } action: { barTopY = $0 }
                    // 与首页 mini player 同宽（与系统 Tab bar 胶囊对齐）
                    .padding(.horizontal, DS.tabBarSideInset)
                    .padding(.bottom, 10)
                    // 底部渐变高斯模糊：从播放条顶部往上 24pt 处的全透明，渐变到屏幕底边最强；
                    // 与首页 mini player 下的系统 scroll-edge 模糊效果对应。
                    // t166u：底部渐变高斯模糊改为独立的更高一层（见 bottomFade），只淡入淡出、不随播放条位移
                    .background(alignment: .bottom) {
                        bottomFade
                            .offset(y: -waveformVerticalOffset)
                    }
                    // t157u：封面放大结束（landed）后，播放条从屏幕底边外向上滑入 + 淡入（spring 0.4s，bounce 0）；
                    // 关闭时仍随 contentAlpha 一起 0.12s 快速淡出（不位移）
                    .opacity(sheetShow ? 1 : closing ? contentAlpha : (contentAlpha > 0.001 ? Double(barIn) : 0))
                    .allowsHitTesting(!swipeBusy)
                    // Entrance and lyric scrolling pause while the whole page follows a dismiss gesture.
                    .offset(y: waveformVerticalOffset)
            }
            .padding(.top, topInset)   // t1122u (337)
            .padding(.bottom, bottomInset)   // 339 (t1143u): sheet only (0 otherwise)
            // 339 (user t1143u): mini-bar sheet — the backdrop is the content column's own background, so backdrop and
            // content are one moving layer (inside the slide SwiftUI re-derives the column's top inset from the on-screen
            // position in the last 62pt, which moved the content but not a separate page-level backdrop → a time / position
            // offset between them). 12pt continuous top corners (t1144u) clip the two together. Other entries: unchanged.
            .background { if sheet { backdropLayers } }
            .clipShape(SheetTopClip(radius: sheet ? 12 : 0))
            // t1122u (337): inside the sheet offset SwiftUI still hands the column a partial geometric top inset while the
            // sheet's top is within the island band (0…62pt) → ignore it here too; the fixed topInset above is the inset
            .ignoresSafeArea(.container, edges: sheet ? [] : .top)   // 339: the sheet also ignores the bottom (fixed bottomInset)
            .onChange(of: lyricsMode, initial: true) { _, on in
                if !on { lyricsManual = false }
                lyricsSideUp = on   // t354u
                // Lyrics mode must not carry a leftover pager offset / neighbour peek.
                swipeAxisH = nil
                if swipeX != 0 || dragPeek {
                    var tr = Transaction(); tr.disablesAnimations = true
                    withTransaction(tr) {
                        swipeX = 0
                        dragPeek = false
                        pagerArrivalScale = 1
                        incomingPeekScale = 1
                        incomingPeekDirection = 0
                    }
                }
                // Park is started by LibraryView after the flip has been committed to a new
                // frame (388). A fixed Lyrics.flip delay here landed in the same update as the
                // flip's last write and could drop the park spring — the case snapped to the
                // corner with no upward move. Leaving lyrics still unparks only in LibraryView.
            }
            .coordinateSpace(.named(TrackInset.space))
            // t621u: the drag only slides the content column horizontally; the backdrop / material stay full-screen
            .offset(x: edgeX * 0.3)
            // t291: drag-down close
            // All dismiss motion belongs to the stable parent layer. In particular,
            // an overlay lyric pull must not need a sheet/layout switch to avoid a second offset.
            // 不再给整列加 contentAlpha：封套只受 ArtworkHandoff 控制（全显 / 全隐），
            // 不会出现半透明封套透出唱片的「鬼影」帧；其余内容各自按 stage() 淡入。
        }
        // 392: left-edge swipe to close is off; 收起 is the only close.
        // t621u: no scale on the whole page any more (it shrank the full-screen backdrop into a "thumbnail" with the home
        // grid showing at the top / sides before the close even started); only the content column slides (see above)
        // 338 (t1139u): the whole page ignores the geometric top inset (the column already pads by the fixed topInset).
        // Inside the sheet's offset SwiftUI recomputed a partial inset every frame while the sheet's top crossed the
        // island band (last 62pt) → a full page layout per frame right at the end of the slide.
        .ignoresSafeArea(.container, edges: sheet ? [] : .top)
        // Horizontal paging remains available around the detail page, while song rows reserve
        // their drag path for scrolling and reliable tap-to-play.
        .simultaneousGesture(albumSwipe, including: landed && !closing && !lyricsMode && !lyricsClosePending ? .all : .subviews)
        .onPreferenceChange(WaveformScrubFrameKey.self) { waveformHitFrame = $0 }
        .onPreferenceChange(TrackListSwipeFrameKey.self) { trackListHitFrame = $0 }
        .overlay {
            HideAlbumAlertScrim(active: hideCandidate != nil)
        }
        .alert(L("在首页隐藏此专辑？"),
               isPresented: Binding(get: { hideCandidate != nil },
                                    set: { if !$0 { hideCandidate = nil } }),
               presenting: hideCandidate) { candidate in
            Button(L("取消"), role: .cancel) { hideCandidate = nil }
            Button(L("隐藏"), role: .destructive) {
                hideCandidate = nil
                onHideFromHome(candidate)
            }
        } message: { _ in
            Text(L("隐藏后，此专辑将不再出现在首页。"))
        }
        .onChange(of: songs, initial: true) { _, tracks in
            trackRows.prepare(tracks ?? [], pageID: collection?.id ?? "none")
        }
        .onAppear {
            startReveal(delay: openRevealDelay)
            // 横滑换专辑时详情视图会重建（@State 归零），封面早已落定 → 时间条直接保持显示，不再消失
            if landed && !closing {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { barIn = 1 }
            }
        }
        .onChange(of: motionStart) { _, _ in startReveal(delay: openRevealDelay) }
        .onChange(of: motionStart) { _, _ in
            guard miniArtwork != nil else { return }
            spinBase = 0
            spinFrom = nil
            onSpinAngle(0)
        }
        .onAppear { if discSpinning { spinFrom = Date() } }
        .onChange(of: discSpinning) { _, on in
            if on { spinFrom = Date() }
            else { spinBase = spinAngle(at: Date()); spinFrom = nil }
        }
        .onChange(of: landed) { _, now in
            if !now { settled = false; landToken &+= 1 }
            if now && !closing { LandingProbe.landed() }
            guard now, !closing else {
                // 新一次打开开始（landed 复位）：瞬间归零，等这次放大落定再淡入
                if !now && !closing {
                    setCopy(sheet ? 1 : 0, animated: false)   // 338: the sheet's copy is there from frame 1
                    var ft = Transaction(); ft.disablesAnimations = true
                    withTransaction(ft) { followAlpha = 1 }   // t645u: chromeIn is 0 here, so nothing shows until landed
                    // t358u: a hint swing stopped mid-way (close / tap) must not carry its ±swing offset into this open
                    if !swipeBusy && swipeX != 0 {
                        hintLog("open: reset leftover swipeX \(swipeX)")
                        var t = Transaction(); t.disablesAnimations = true
                        withTransaction(t) { swipeX = 0 }
                    }
                }
                return
            }
            // t291: nothing heavy in the landing frame itself — the cover hand-off is the only change there. The bar /
            // copy fade-in start two frames later, hints after that, gyro (CoreMotion start) ~0.3s later.
            let token = landToken &+ 1
            landToken = token
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.034) {
                guard landToken == token, landed, !closing else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.4, bounce: 0)) { barIn = 1 }
                setCopy(1, animated: !reduceMotion)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                if landToken == token, landed, !closing { settled = true }
            }
        }
        // t251u：关闭 → 标题 / 曲目表 0.15s 快速淡出，封面飞回期间不可见
        // 303: album changed under a presented page (swipe / auto-next / next on the last track) — check the rows from the
        // live view itself (the jump's completion closures can outlive a rebuilt page) and re-arm the reveal if needed
        .onChange(of: isPresented && landed && !closing, initial: true) { _, active in
            hintStage = active
            if !active { cancelHints() }
        }
        .onChange(of: lyricsSideUp, initial: true) { _, value in hintLyricsUp = value }
        .onChange(of: flipBusy, initial: true) { _, value in hintFlipInFlight = value }
        .onChange(of: lidOpenSettled && (lid?.value ?? pull) > 0.99, initial: true) { _, value in
            hintDiscOpen = value
        }
        .onChange(of: hintReadinessKey, initial: true) { _, key in
            cancelHints()
            if key != nil {
                hintStage = true
                firstOpenHints()
            }
        }
        .onDisappear {
            pendingRowRequest = nil
            coverPlaybackFeedback = PlaybackButtonFeedback()
            invalidateRowRelease()
            hintStage = false
            cancelHints()
        }
        .onChange(of: collection?.id) { _, _ in
            trackRows.prepare(songs ?? [], pageID: collection?.id ?? "none")
            invalidateRowRelease()
            hideCandidate = nil
            // The checkmark confirms the previous album's follow action; the next album starts clean.
            justFollowed = false
            scrollEnd = DetailScrollEnd()
            pendingRowRequest = nil
            coverPlaybackFeedback = PlaybackButtonFeedback()
            ensureRowsVisible("album changed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { ensureRowsVisible("album changed +0.8s") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { ensureRowsVisible("album changed +1.8s") }
        }
        .onChange(of: autoFollowTick) { _, _ in
            let ok = returnToPlaying()
            ZoomLog.log("AUTONEXT detail page change: \(ok ? "swipe slide" : "fallback swap")")
            if !ok { onAutoFollowFallback() }
        }
        // 300: the 298 in-album track-change row slide is removed (user); only album changes slide (swipe)
        .onChange(of: closing) { _, now in
            if now { invalidateRowRelease() }
            ZoomLog.log("CHROME close \(now ? "start" : "end") presented=\(isPresented) landed=\(landed) closing=\(now) chromeIn=\(String(format: "%.2f", chromeIn)) titleIn=\(String(format: "%.2f", titleIn))")
            if now { if !sheet { setCopy(0, animated: true) }; hintStage = false; cancelHints() }   // t354u; 338
            if now && !sheet { withAnimation(.easeOut(duration: 0.15)) { followAlpha = 0 } }   // t645u; 338: the sheet keeps it
            if !now && (pullDownY != 0 || dismissBarOffset != nil) {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { pullDownY = 0; dismissBarOffset = nil }
            }
            else if chromeIn < 0.001 {   // t645u: close finished (page hidden) → ready for the next open, no animation
                var ft = Transaction(); ft.disablesAnimations = true
                withTransaction(ft) { followAlpha = 1 }
            }
        }
        // t286u: start the row stagger once the reveal is due AND the rows are in the hierarchy
        .onChange(of: rowsShown) { _, _ in goLiveIfReady() }
        .onChange(of: songs == nil) { _, _ in goLiveIfReady() }
        .onChange(of: trackRowsReady, initial: true) { _, ready in
            if ready { ensureRowsVisible("tracks mounted and pager settled") }
        }
        .onAppear {
            // 横滑换专辑 / 视图重建时封面早已落定：直接显示
            if landed && !closing { setCopy(1, animated: false) }
            // 341 (user): the mini-bar full-screen cover builds a fresh page already presented (no isPresented edge) →
            // everything in place before the first frame of the slide (title, buttons row, tabs, track list)
            if sheet && isPresented && !closing {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { barIn = 1; followAlpha = 1; reveal = Reveal.total }
                setCopy(1, animated: false)
            }
        }
        // t169u：详情页打开 / 横滑换专辑 → 预取本专辑歌词（正在播放 / 第一首优先，其余随后）
        .task(id: "\(isPresented)-" + (songs ?? []).map(\.id.rawValue).joined(separator: ",")) {
            guard isPresented, let songs, !songs.isEmpty else { return }
            // t287u: the lyrics song, then the tracks after it (next up first), then the ones before it
            let i = lyricsSong.flatMap { s in songs.firstIndex(where: { $0.id == s.id }) } ?? 0
            LyricsStore.shared.prefetch(Array(songs[i...]) + Array(songs[..<i]), reason: "album")
        }
        .environment(\.detailTheme, theme)
        // t640u: dark appearance inside the page (materials, glass, menus, system greys) → white text everywhere
        .environment(\.colorScheme, .dark)
        // t172u：换专辑时主题色 0.25s 交叉过渡
        .animation(.easeInOut(duration: 0.25), value: theme)
        .task(id: themeRequestID) { await loadTheme() }
        .onChange(of: landed) { old, now in
            // 294: a new open (landed true → false without isPresented changing) starts from hidden chrome too
            guard old && !now else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { titleIn = 0; chromeIn = 0; listIn = 0 }
        }
        .onChange(of: isPresented) { _, shown in
            // t156u：关闭完成后把逐行时间轴归零，下次打开从头错峰
            ZoomLog.log("CHROME presented=\(shown) landed=\(landed) closing=\(closing) chromeIn=\(String(format: "%.2f", chromeIn))")
            if shown && sheet {   // 338 (t1136u): mini-bar sheet → everything in place before the first frame of the slide
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { barIn = 1; followAlpha = 1; reveal = Reveal.total }
                setCopy(1, animated: false)
            }
            guard !shown else { return }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { reveal = 0; barIn = 0; titleIn = 0; chromeIn = 0; listIn = 0; rowsShown = false; rowsLive = false; rowsHold = false; rowsSlide = false; dismissBarOffset = nil }
        }
        .task {
            guard demoLevels == nil,
                  let url = Bundle.main.url(forResource: "demo-audio", withExtension: "m4a")
                    ?? Bundle.main.url(forResource: "demo-audio", withExtension: "wav") else { return }
            demoLevels = try? await WaveformAnalyzer.shared.levels(for: url)
        }
    }

    /// Playback / lyrics use the playhead's chosen artwork hue, normalized to
    /// one perceptual lightness across albums.
    private func loadTheme() async {
        Lyrics.dimOpacityLive = Lyrics.dimOpacity
        Lyrics.unsungOpacityLive = Lyrics.unsungOpacity
        Lyrics.manualOpacityLive = Lyrics.manualOpacity
        let next = await liftedCoverTheme()
        guard !Task.isCancelled else { return }
        if theme != next { theme = next }
    }

    /// Dark blurred cover after the existing veil is around this relative luminance.
    private static let coverTextPage: CGFloat = 0.18

    private func liftedCoverTheme() async -> DetailTheme {
        // A fixed RGB white mix leaves yellows much brighter than blues.
        // Normalize OKLCH lightness after selecting the playhead colour.
        // Keep the existing dim / mid / header opacity hierarchy.
        if let (playhead, src) = PlayheadColor.inkRGB(for: collection) {
            let ink = ThemeColor.uniformPlaybackInk(playhead)
            ZoomLog.log("THEME \(themeKey): playhead \(src) \(playhead.hex) → \(ink.hex), OKLCH L=\(ThemeColor.playbackTextLightness)")
            return DetailTheme.tinted(ThemeColor.color(ink))
        }
        guard let image = themeCoverImage?.cgImage else {
            // The actual cover's resolution callback restarts this task.
            ZoomLog.log("THEME \(themeKey): waiting for cover bitmap")
            return .onColor
        }
        let sampled = await Task.detached(priority: .utility) {
            ThemeColor.fromCoverPixels(image)
        }.value
        guard let sampled else {
            ZoomLog.log("THEME \(themeKey): neutral cover → white")
            return .onColor
        }
        let ink = ThemeColor.uniformPlaybackInk(sampled)
        ZoomLog.log("THEME \(themeKey): cover pixels \(sampled.hex) → \(ink.hex)")
        return DetailTheme.tinted(ThemeColor.color(ink))
    }

    // MARK: - t166u 底部渐变高斯模糊

    /// 播放条顶部往上 BottomFade.above 起：模糊 0 → 底边最强（单层 material + 平滑多段 alpha 渐变遮罩，无色带），
    /// 叠页面底色 0 → 0.85 渐变；位于曲目表 / 歌词之上、播放条之下，不接收触摸。
    /// 486: lyricsTopFade (the top ultraThinMaterial strip) was removed.
    /// The play-bar / under-lyrics bottom fade is unchanged.

    private var bottomFade: some View {
        DetailBottomFade(end: scrollEnd, lyricsMode: lyricsMode)
    }

    /// t219u：= 24 + (列表可视区底 − 时间条顶)；两者在 VStack 里相接时就是 24pt
    private var trackBottomInset: CGFloat {
        TrackInset.bottomPadding(listBottom: listBottomY, barTop: barTopY)
    }

    // MARK: - t154u 逐行出现

    /// 打开：在封面飞行进度 ≈ 85% 时开始。Fluid 是 bounce 0 的临界阻尼弹簧
    /// x(t) = 1 − (1 + ωt)e^(−ωt)，ω = 2π / d；x = 0.85 ⇔ ωt ≈ 3.37 ⇔ t ≈ 0.536·d。
    /// 343: the Fluid open is the eased frame-driven flight (Motion.zoomEase over zoomOpenDuration, 342) — 85 % is reached
    /// at Motion.zoomOpenRevealAt (≈ 0.196 s; the old spring formula gave 0.225 s)
    private var openRevealDelay: Double {
        switch Motion.zoomCurve {
        case .fluid: return Motion.zoomOpenRevealAt
        case .ref: return 0.85 * Motion.refOpen
        default: return 0.85 * 0.4
        }
    }

    private func startReveal(delay: Double) {
        var t = Transaction(); t.disablesAnimations = true
        if reduceMotion { withTransaction(t) { reveal = Reveal.total }; return }
        withTransaction(t) { reveal = 0 }
        if !landed && !sheet { withTransaction(t) { barIn = 0 } }   // 338: sheet bar stays in
        withAnimation(.linear(duration: Double(Reveal.total)).delay(delay)) { reveal = Reveal.total }
    }

    /// t251u：标题 / 曲目表的显隐。淡入：标题 0.28s easeOut，曲目表晚 0.06s；淡出：两者 0.15s。
    /// 每次都以目标值收尾（不依赖上一次动画是否跑完），快速开关也不会停在半透明。
    private func goLiveIfReady() {
        guard rowsShown, !rowsLive, !rowsHold, songs != nil else { return }
        guard !rowReleasePending else { return }
        rowReleasePending = true
        let token = rowReleaseToken
        let releaseRows = {
            guard rowReleaseToken == token else { return }
            rowReleasePending = false
            guard isPresented, landed, !closing, rowsShown, !rowsHold, songs != nil else { return }
            rowsLive = true
        }
        if rowsSlide {
            // Late tracks must commit their hidden starting pose before the paging slide is released.
            DispatchQueue.main.asyncAfter(deadline: .now() + TrackRowRise.releaseDelay, execute: releaseRows)
        } else {
            DispatchQueue.main.async(execute: releaseRows)
        }
    }

    private func invalidateRowRelease() {
        rowReleaseToken &+= 1
        rowReleasePending = false
    }

    private func setCopy(_ v: Double, animated: Bool) {
        if DetailReveal.log { print("[t251u] setCopy \(v) animated=\(animated) t=\(Date().timeIntervalSince1970)") }
        if !animated {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { titleIn = v; chromeIn = v; listIn = v; if v > 0 { rowsShown = true; if songs != nil && !rowsHold && !rowsSlide { rowsLive = true } } }
        } else if v > 0 {
            rowsShown = true   // each row animates itself (TrackRowRise)
            withAnimation(.easeOut(duration: DetailReveal.fadeIn)) { titleIn = v }
            withAnimation(.easeOut(duration: 0.2)) { chromeIn = v }   // t325u
            withAnimation(.easeOut(duration: DetailReveal.fadeIn).delay(DetailReveal.listDelay)) { listIn = v }
        } else {
            withAnimation(.easeOut(duration: DetailReveal.fadeOut)) { titleIn = v; chromeIn = v; listIn = v }
        }
    }

    /// 第 i 行（0 = 表头）：delay = i × 0.035s（上限 0.35s）；首屏之外的行（i > 10）不参与错峰，直接显示
    /// t251u：真实专辑 / 歌单（collection != nil）不再逐行错峰 —— 整个容器由 listIn 统一淡入
    private func rowReveal(_ i: Int) -> StaggerReveal {
        if collection != nil {
            return StaggerReveal(reveal: Reveal.total, delay: 0, duration: 0.001, rise: 0, closing: false, closeAlpha: 1)
        }
        let d: CGFloat = i > Reveal.visibleRows ? 0 : min(Reveal.maxStagger, CGFloat(i) * Reveal.stagger)
        return StaggerReveal(reveal: i > Reveal.visibleRows ? Reveal.total : reveal, delay: d,
                             duration: Reveal.rowDuration, rise: Reveal.rowRise,
                             closing: closing, closeAlpha: pageAlpha)
    }

    /// 详情内容分层淡入：标题 → 曲目 → 发行信息 → 波形条，比整体淡入更接近系统转场
    private func stage(_ delay: Double) -> Double {
        max(0, min(1, (pageAlpha - delay) / (1 - delay)))   // 338: 1 for the sheet
    }

    /// 角速度积分（度）。smoothstep(u)=3u²-2u³，其积分 S(u)=u³-0.5u⁴，S(1)=0.5。
    /// 缓入段 ∫peak·smoothstep = peak·ramp·S(u)；匀速段 peak·Δt；
    /// 缓出段 ∫peak·(1-smoothstep) = peak·ramp·(u - S(u))。
    private func spinDegrees(_ t: TimeInterval) -> Double {
        let start = 1.2, ramp = 0.17, peak = Motion.spinPeak
        let end = keepsSpinning ? Double.infinity : 3.067
        guard t > start else { return 0 }
        let S = { (u: Double) -> Double in u * u * u - 0.5 * u * u * u * u }

        var acc = 0.0
        let a = min(max(t - start, 0), ramp)
        acc += peak * ramp * S(a / ramp)                       // 缓入

        if t > start + ramp {
            let b = min(t, end - ramp) - (start + ramp)
            if b > 0 { acc += peak * b }                       // 匀速
        }
        if t > end - ramp {
            let u = min(max(t - (end - ramp), 0), ramp) / ramp
            acc += peak * ramp * (u - S(u))                    // 缓出
        }
        return acc                                             // 到 end 后停在最终角度
    }

    // MARK: - t599u 左缘滑动收起

    static let edgeZone: CGFloat = 28
    /// only starts within edgeZone of the left screen edge and horizontally dominant (else lyrics / tracklist scroll)
    private var edgeDismiss: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { v in
                guard landed, !closing, !swipeBusy else { return }
                if edgeAxis == nil {
                    edgeAxis = v.startLocation.x <= Self.edgeZone && v.translation.width > abs(v.translation.height) * 1.2
                }
                guard edgeAxis == true else { return }
                edgeX = max(0, v.translation.width)
            }
            .onEnded { v in
                defer { edgeAxis = nil }
                guard edgeAxis == true else { return }
                let w = pageWidth > 0 ? pageWidth : 402
                if !closing && (v.translation.width > w * 0.35 || v.predictedEndTranslation.width > w * 0.8) {
                    onClose()   // the existing close (curves unchanged)
                }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { edgeX = 0 }
            }
    }
    /// t598u: album whose artist the follow button toggles (albums only, authorised)
    private var followTarget: MusicCollection? {
        guard music.authorized, let c = collection, case .album = c else { return nil }
        return c
    }

    // MARK: - 封面横滑切专辑（t131u）

    /// 判定阈值：最小 10pt 才开始识别；|dx| > 1.4·|dy| 才算横向主导（否则交给列表纵向滚动）；
    /// 松手位移 > 70pt 或预测位移 > 160pt 即翻页；首尾专辑橡皮筋阻尼。
    private func beginDismissDrag(_ dy: CGFloat) {
        let offset = waveformVerticalOffset
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if dismissBarOffset == nil { dismissBarOffset = offset }
            pullDownY = max(0, dy)
            onDismissDrag(pullDownY)
        }
    }

    private func cancelDismissDrag() {
        withAnimation(Motion.poolOpen) { pullDownY = 0 }
        onDismissCancel {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { self.dismissBarOffset = nil }
        }
    }

    /// Vertical drag on a bottom-up detail follows its controlled close path.
    private var coverPull: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($coverPullLive) { _, live, _ in live = true }
            .onChanged { v in
                let allowed = !lyricsMode && !lyricsClosePending && !swipeBusy && swipeAxisH != true
                    && v.startLocation.x > Self.edgeZone && allowsSheetPullDismiss
                    && landed && !closing && !lyricsSideUp
                #if DEBUG
                let first = coverPullEligibility.accepted == nil
                if first { DetailPullDiagnostics.begin("cover") }
                DetailPullDiagnostics.event(dx: v.translation.width, dy: v.translation.height,
                    allowed: allowed, accepted: coverPullEligibility.accepted,
                    busy: swipeBusy, landed: landed, lyrics: lyricsMode || lyricsSideUp,
                    pending: lyricsClosePending, closing: closing,
                    edge: v.startLocation.x <= Self.edgeZone, sheetAllowed: allowsSheetPullDismiss)
                #endif
                // Decide ownership at touch-down, even before landing. A refused touch
                // never joins later with an accumulated translation; a fresh touch is required.
                guard coverPullEligibility.accepts(allowed) else {
                    if pullingDown { pullingDown = false; cancelDismissDrag() }
                    return
                }
                let dy = v.translation.height
                // A zero-distance recognizer first reports the touch itself. Do not lock
                // direction or start dismissal until there is real movement.
                guard v.translation != .zero || pullingDown else { return }
                if coverAxisV == nil {
                    let dx = abs(v.translation.width)
                    if dy > 0 && dy >= dx {
                        coverAxisV = true
                    } else if dy < 0 || dx >= 10 {
                        coverAxisV = false
                    }
                    // Tiny sideways jitter stays undecided until direction is clear.
                }
                if coverAxisV == true {
                    if !pullingDown { pullingDown = true; userInteracted(dragging: true); ZoomLog.log("PULLDOWN begin") }
                    beginDismissDrag(dy)
                    return
                }

            }
            .onEnded { v in
                defer { coverAxisV = nil; pullRejectLogged = false; coverPullEligibility.reset(); DetailPullDiagnostics.end() }
                if pullingDown {
                    pullingDown = false
                    let dismiss = !closing && (pullDownY > 100 || v.predictedEndTranslation.height > 250)
                    ZoomLog.log("PULLDOWN end dy=\(Int(pullDownY)) predicted=\(Int(v.predictedEndTranslation.height)) → \(dismiss ? "dismiss" : "cancel")")
                    if dismiss {
                        onGestureClose()
                    } else {
                        cancelDismissDrag()
                    }
                }
            }
    }

    /// 334 (user): horizontal album swipe for the whole page — horizontal when |dx| > |dy| once the drag passes 10 pt
    /// (was |dx| > 1.4·|dy| on the cover only). Pager, thresholds and animations unchanged.
    private var albumSwipe: some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .global)
            .updating($swipeLive) { _, live, _ in live = true }   // 325: lets a cancelled drag be noticed
            .onChanged { v in
                guard !swipeBusy, !pullingDown else { return }
                guard v.startLocation.x > Self.edgeZone else { return }   // t599u: left edge = dismiss
                // The page-wide album swipe is simultaneous (.all), so it would otherwise run next to
                // WaveformBar's scrub / playhead-handle drags and treat a seek as a pager swipe.
                // Only the capsule is excluded; cover and the rest of the page still page albums.
                // A slightly expanded frame covers the capsule's 1.035 scale while scrubbing.
                if waveformHitFrame.insetBy(dx: -8, dy: -8).contains(v.startLocation) { return }
                // Song rows must keep horizontal motion for their own scroll/tap arbitration.
                // This prevents a slight sideways finger move from turning a row play into album paging.
                if trackListHitFrame.insetBy(dx: -8, dy: -8).contains(v.startLocation) { return }
                let dx = v.translation.width, dy = v.translation.height
                if swipeAxisH == nil {
                    swipeAxisH = abs(dx) > abs(dy)
                    // t185u：以识别那一刻的位移为零点，封套 + 唱片从 0 开始跟手，不会跳 10pt
                    if swipeAxisH == true { swipeBase = dx; onSwipeBegan(); userInteracted(dragging: true); dragPeek = true }   // t343u / t350u / t368u
                }
                guard swipeAxisH == true else { return }
                let x = dx - swipeBase
                let dir = x < 0 ? 1 : -1
                swipeX = canPage(dir) ? x : rubberBand(x)
            }
            .onEnded { v in
                defer { swipeAxisH = nil }
                guard !lyricsMode, !lyricsClosePending else { return }
                guard swipeAxisH == true, !swipeBusy else { return }
                let dx = v.translation.width - swipeBase
                let dir = dx < 0 ? 1 : -1
                let flick = abs(v.predictedEndTranslation.width) > 160
                if canPage(dir) && (abs(dx) > 70 || flick) {
                    commitSwipe(dir: dir)
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.82), completionCriteria: .logicallyComplete) {
                        swipeX = 0
                    } completion: { dragPeek = false; onSwipeSettled() }   // t368u: neighbour slid back out
                }
            }
    }

    /// 首尾：位移按 x·0.55 / (1 + |x|/220) 衰减，最多拉出约 120pt
    private func rubberBand(_ x: CGFloat) -> CGFloat {
        x * 0.55 / (1 + abs(x) / 220)
    }

    /// 旧封套顺手势方向滑出 → 换专辑 → 新封套从另一侧滑入落定 → 轻触觉 → 0.15s 后唱片抽出
    private func commitSwipe(dir: Int) {
        swipeBusy = true
        guard neighbour(dir) != nil else { legacyCommitSwipe(dir: dir); return }
        // t368u: paging — the pager (current + neighbour at ±w) springs on until the neighbour sits exactly at centre,
        // then the page swaps with swipeX = 0 in one no-animation transaction (the neighbour already rendered the reset
        // state the new page starts in → no pop, never two covers on one spot). Spring = the old in-slide's 0.38 / 0.86.
        dragPeek = true
        var enter = Transaction(); enter.disablesAnimations = true
        withTransaction(enter) {
            incomingPeekDirection = dir
            incomingPeekScale = Self.pagerArrivalStartScale
        }
        let w = pageWidth > 0 ? pageWidth : UIScreen.main.bounds.width
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86), completionCriteria: .logicallyComplete) {
            swipeX = -CGFloat(dir) * w
        } completion: {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                invalidateRowRelease()
                rowsHold = true; rowsSlide = true; rowsLive = false; rowSlideDir = 1
                onPage(dir)
                swipeX = 0
                dragPeek = false
                incomingPeekScale = 1
                incomingPeekDirection = 0
                pagerArrivalScale = Self.pagerArrivalStartScale
            }
            startReveal(delay: 0.08)   // t154u
            // t374u: hold the new album's rows hidden for a fixed beat before releasing them. One runloop hop (205/206)
            // let the release land on the same frames as the row insertion, the theme crossfade (.animation(value:
            // theme) at the root) and the settle work → rows sometimes appeared already shown / faded instead of
            // sliding. The old two-step commit had ~0.38s here; 0.12s keeps the swap snappy and the slide intact.
            // The page has stopped at centre. Only now does its CD grow into
            // its resting size; the curve is intentionally independent of
            // the horizontal swipe spring.
            withAnimation(Self.pagerArrivalCurve, completionCriteria: .logicallyComplete) {
                pagerArrivalScale = 1
                rowGate = rowGate == 0 ? 1 : 0
            } completion: {
                swipeBusy = false
                swipeSettle += 1
                rowsHold = false; goLiveIfReady()
                onSwipeSettled()
            }
        }
    }

    /// pre-t368u commit (out → swap → in); used only when no neighbour is rendered
    private func legacyCommitSwipe(dir: Int) {
        let out = -CGFloat(dir) * (pageWidth + 40)
        withAnimation(.easeIn(duration: 0.16), completionCriteria: .logicallyComplete) {
            swipeX = out
        } completion: {
            do { var h = Transaction(); h.disablesAnimations = true; withTransaction(h) {
                invalidateRowRelease()
                rowsHold = true; rowsSlide = true; rowsLive = false; rowSlideDir = 1
            } }
            onPage(dir)
            startReveal(delay: 0.08)
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                swipeX = -out
                pagerArrivalScale = Self.pagerArrivalStartScale
            }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86), completionCriteria: .logicallyComplete) {
                swipeX = 0
            } completion: {
                withAnimation(Self.pagerArrivalCurve, completionCriteria: .logicallyComplete) {
                    pagerArrivalScale = 1
                } completion: {
                    swipeBusy = false
                    swipeSettle += 1
                    rowsHold = false; goLiveIfReady()
                    onSwipeSettled()
                }
            }
        }
    }

    /// t347u: cover tap → hide the play button at once, run the existing toggle, bring it back after merge + flip
    private func coverTapped(user: Bool) {
        if user { userInteracted() }
        // 325: never open / flip a case that is parked off-centre (any leftover pager offset glides back first)
        if !swipeBusy && swipeX != 0 {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { swipeX = 0 }
            dragPeek = false
        }
        // 322: the cover buttons no longer hide during the tap (lyricsMode alone hides them)
        flipToken += 1
        let token = flipToken
        onToggleArtwork()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(reduceMotion ? 0 : Lyrics.retractToLyrics + 0.05 + Lyrics.flip))   // 294
            guard token == flipToken else { return }
            playHiddenForFlip = false
        }
    }

    /// A real gesture owns the page immediately; an unfinished guide can retry on a later open.
    private func userInteracted(dragging: Bool = false) {
        hintLog("cancelled by user interaction (\(hintScope.rawValue))")
        cancelHints()
        // t358u: a tap (lyrics / play / cover) during the swing → glide back to centre; a drag owns swipeX itself
        if !dragging { recentreAfterHint("user interaction") }
    }

    private func cancelHints() {
        hintToken &+= 1
        hintTask?.cancel()
        hintTask = nil
        hintRunning = false
        hintPeek = false
        if lyricsPress || coverPress {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                lyricsPress = false
                coverPress = false
            }
        }
    }

    @ViewBuilder private var hintPeeks: some View {
        let w = pageWidth > 0 ? pageWidth : UIScreen.main.bounds.width
        if hintPeek || dragPeek {
            ZStack {
                ForEach([-1, 1], id: \.self) { dir in
                    if let n = neighbour(dir) {
                        // Teaching and manual paging share the current jewel-case CD renderer and disc state.
                        SleeveArtwork(coverName: n.coverName, artwork: n.artwork, official: n.official,
                                      pull: n.discPulled ? 1 : 0, flip: 0,
                                      spin: .degrees(spinAngle(at: Date())), pageWidth: pageWidth)
                        .frame(width: DS.sleeve, height: DS.sleeve)
                        .scaleEffect(dir == incomingPeekDirection ? incomingPeekScale : 1)
                        // 324: no per-page button copies (the one fixed pair stays on the left)
                        .offset(x: CGFloat(dir) * w)
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    /// t358u: the hint swing leaves swipeX at ±swing when it is stopped between steps; bring the pager back to 0
    /// with the hint's own centre spring (no-op if a real swipe is running or the pager is already centred).
    private func recentreAfterHint(_ why: String) {
        guard !swipeBusy, swipeX != 0, abs(swipeX) <= (pageWidth > 0 ? pageWidth : 402) * SwipeHint.swing + 1 else { return }
        hintLog("recentre from swipeX \(swipeX) (\(why))")
        withAnimation(.spring(response: SwipeHint.spring, dampingFraction: 0.9)) { swipeX = 0 }
    }


    /// t369u: native-like press: spring 0.3 / 0.6 down, held `down` s, same spring back, then `gap` s.
    /// false = interrupted (the press is undone; the caller stops as before).
    private func simulatedPress(_ set: (Bool) -> Void, down: Double, gap: Double, live: () -> Bool) async -> Bool {
        guard live(), !Task.isCancelled else { return false }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { set(true) }
        do { try await Task.sleep(for: .seconds(down)) }
        catch { set(false); return false }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) { set(false) }
        guard live() else { return false }
        do { try await Task.sleep(for: .seconds(gap)) }
        catch { return false }
        return live() && !Task.isCancelled
    }

    private func waitForHintState(_ step: String, live: () -> Bool, ready: () -> Bool) async -> Bool {
        for _ in 0..<80 {
            guard live(), !Task.isCancelled else { return false }
            if ready() { return true }
            do { try await Task.sleep(for: .seconds(0.05)) }
            catch { return false }
        }
        hintLog("timed out waiting for \(step)")
        return false
    }

    private func hintLog(_ s: @autoclosure () -> String) { if SwipeHint.log { print("[t354u] hints: \(s())") } }

    /// After the page and tracks are ready: left/right nudge, CD playback, lyrics, then return to the cover.
    private func firstOpenHints() {
        let scope = hintScope
        guard !reduceMotion, !hintRunning, hintReadinessKey != nil,
              DetailHintHistory.canBegin(scope) else { hintLog("skip (\(scope.rawValue))"); return }
        let next = neighbour(1) != nil, prev = neighbour(-1) != nil
        hintToken += 1
        let token = hintToken
        func live(_ step: String) -> Bool {
            let ok = !Task.isCancelled && token == hintToken && hintStage && !swipeBusy
            if !ok { hintLog("stop before \(step): token \(token == hintToken) stage \(hintStage) swipeBusy \(swipeBusy)") }
            return ok
        }
        hintRunning = true
        hintTask = Task { @MainActor in
            defer {
                if token == hintToken { hintRunning = false; hintTask = nil }
            }
            do { try await Task.sleep(for: .seconds(SwipeHint.delay)) }
            catch { return }
            guard live("start"), !hintLyricsUp, DetailHintHistory.begin(scope) else { return }
            hintLog("run (\(scope.rawValue))")
            let w = pageWidth > 0 ? pageWidth : UIScreen.main.bounds.width
            let swing = w * SwipeHint.swing
            if next || prev {
                guard live("nudge") else { return }
                withAnimation(.easeOut(duration: 0.15)) { hintPeek = true }
                // t372u: left → centre → pause 0.5s → right (if a previous album) → centre → pause 2s → lyrics press
                if next {
                    withAnimation(.spring(response: SwipeHint.spring, dampingFraction: 0.86)) { swipeX = -swing }
                    try? await Task.sleep(for: .seconds(SwipeHint.spring + SwipeHint.hold))
                    guard live("centre after left") else { hintPeek = false; recentreAfterHint("stopped"); return }
                    withAnimation(.spring(response: SwipeHint.spring, dampingFraction: 0.9)) { swipeX = 0 }
                    try? await Task.sleep(for: .seconds(SwipeHint.spring))
                    if prev {
                        try? await Task.sleep(for: .seconds(SwipeHint.midPause))
                        guard live("swing right") else { hintPeek = false; recentreAfterHint("stopped"); return }
                    }
                }
                if prev {
                    withAnimation(.spring(response: SwipeHint.spring, dampingFraction: 0.86)) { swipeX = swing }
                    try? await Task.sleep(for: .seconds(SwipeHint.spring + SwipeHint.hold))
                    guard live("centre after right") else { hintPeek = false; recentreAfterHint("stopped"); return }
                    withAnimation(.spring(response: SwipeHint.spring, dampingFraction: 0.9)) { swipeX = 0 }
                    try? await Task.sleep(for: .seconds(SwipeHint.spring))
                }
                withAnimation(.easeOut(duration: 0.15)) { hintPeek = false }
                try? await Task.sleep(for: .seconds(SwipeHint.gap))
            }
            guard live("playback"), !hintLyricsUp else { return }
            if crateCase, !hintDiscOpen {
                guard await simulatedPress({ coverPress = $0 }, down: SwipeHint.coverPressDown,
                                           gap: SwipeHint.coverPressGap, live: { live("playback (press)") }) else { return }
                hintLog("demo playback")
                coverTapped(user: false)
                guard await waitForHintState("CD open", live: { live("playback (opening)") },
                                             ready: { hintDiscOpen && !hintFlipInFlight }) else { return }
            }
            do { try await Task.sleep(for: .seconds(SwipeHint.playbackHold)) }
            catch { return }
            guard live("lyrics"), !hintLyricsUp else { return }
            guard await simulatedPress({ coverPress = $0 }, down: SwipeHint.coverPressDown, gap: SwipeHint.coverPressGap,
                                       live: { live("lyrics (press)") }) else { return }
            hintLog("demo lyrics")
            coverTapped(user: false)
            guard await waitForHintState("lyrics", live: { live("lyrics (flipping)") },
                                         ready: { hintLyricsUp && !hintFlipInFlight }) else { return }
            do { try await Task.sleep(for: .seconds(SwipeHint.lyricsHold)) }
            catch { return }
            guard live("return"), hintLyricsUp else { return }
            guard await simulatedPress({ coverPress = $0 }, down: SwipeHint.coverPressDown, gap: SwipeHint.coverPressGap,
                                       live: { live("return (press)") }) else { return }
            coverTapped(user: false)
            guard await waitForHintState("cover", live: { live("return (flipping)") },
                                         ready: { !hintLyricsUp && !hintFlipInFlight }) else { return }
            DetailHintHistory.finish(scope)
            hintLog("done")
        }
    }

    /// t341u/t342u: now-playing bubble tap → back to the playing album. Any target with a known home-page position uses
    /// the normal directional swipe directly; only an album outside the pager uses the fade fallback.
    /// Never page through the albums in between. Already on the playing album: nothing.
    /// 410 (t1468u): direction follows the signed home-order offset, not the swipe heading.
    /// Swiped left (later pages, offset < 0) → playing album enters from the left, moving right (dir -1).
    /// Swiped right (earlier pages, offset > 0) → enters from the right, moving left (dir 1).
    /// 298: pull-down-to-dismiss off
    static let pullDownDismissEnabled = false
    @discardableResult
    private func returnToPlaying() -> Bool {
        guard landed, !closing, !swipeBusy, !albumIsPlaying, let target = playingPage(),
              target.collection.id != collection?.id else { return false }
        returnTick += 1   // t354u: programmatic page change — not a learned swipe
        if let off = target.offset, off != 0 {
            commitJump(to: target.collection, dir: off > 0 ? 1 : -1)
            return true
        }
        swipeBusy = true
        withAnimation(.easeOut(duration: 0.12), completionCriteria: .logicallyComplete) { jumpFade = 0 } completion: {
            do { var h = Transaction(); h.disablesAnimations = true; withTransaction(h) {
                invalidateRowRelease()
                rowsHold = true; rowsSlide = true; rowsLive = false; rowSlideDir = 1
            } }
            onJump(target.collection)
            startReveal(delay: 0.08)
            withAnimation(.easeOut(duration: 0.18), completionCriteria: .logicallyComplete) { jumpFade = 1 } completion: {
                swipeBusy = false
                swipeSettle += 1
                rowsHold = false; goLiveIfReady()
                onSwipeSettled()
            }
        }
        return true
    }
    private var onReturnToPlaying: () -> Void { { _ = returnToPlaying() } }

    /// t214u：与 commitSwipe 同一套动画，只是目标专辑由外部给定
    private func commitJump(to c: MusicCollection, dir: Int = 1) {
        swipeBusy = true
        let out = -CGFloat(dir) * (pageWidth + 40)
        withAnimation(.easeIn(duration: 0.16), completionCriteria: .logicallyComplete) {
            swipeX = out
        } completion: {
            // t328u: new album's rows start hidden; they rise once the swipe settles
            do { var h = Transaction(); h.disablesAnimations = true; withTransaction(h) {
                invalidateRowRelease()
                rowsHold = true; rowsSlide = true; rowsLive = false; rowSlideDir = 1
            } }
            onJump(c)
            startReveal(delay: 0.08)
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                swipeX = -out
                pagerArrivalScale = Self.pagerArrivalStartScale
            }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.86), completionCriteria: .logicallyComplete) {
                swipeX = 0
            } completion: {
                withAnimation(Self.pagerArrivalCurve, completionCriteria: .logicallyComplete) {
                    pagerArrivalScale = 1
                } completion: {
                    swipeBusy = false
                    swipeSettle += 1
                    rowsHold = false; goLiveIfReady()   // t328u: replay TrackRowRise on the settled album
                    onSwipeSettled()
                    // 300: programmatic page change (auto-next / skip into the next album) — make sure the new album's rows
                    // come in even if its tracks arrive late or a reveal flag was left off
                    ensureRowsVisible("jump settle")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { ensureRowsVisible("jump +0.6s") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ensureRowsVisible("jump +1.5s") }
                }
            }
        }
    }

    /// 300: after a programmatic album change the new tracklist sometimes never appeared (rows / list left hidden).
    /// Re-arms the reveal: list + title faded in, rows released with the swipe's normal TrackRowRise slide.
    private func ensureRowsVisible(_ why: String) {
        ZoomLog.log("ROWS \(why) album=\(collection?.title ?? "nil") [\(collection?.id ?? "-")] songs=\(songs?.count ?? -1) shown=\(rowsShown) live=\(rowsLive) hold=\(rowsHold) slide=\(rowsSlide) listIn=\(String(format: "%.2f", listIn)) titleIn=\(String(format: "%.2f", titleIn)) reveal=\(reveal) lyricsMode=\(lyricsMode) swipeX=\(Int(swipeX)) jumpFade=\(String(format: "%.2f", jumpFade)) landed=\(landed) busy=\(swipeBusy)")
        guard isPresented, landed, !closing, !swipeBusy else { return }
        if listIn < 0.99 || titleIn < 0.99 {
            withAnimation(.easeOut(duration: DetailReveal.fadeIn)) { titleIn = 1; listIn = 1 }
        }
        if !rowsShown { rowsShown = true }
        if rowsHold { rowsHold = false }
        goLiveIfReady()
    }

    /// One ink for the plain 关注 / 收藏 / 更多 icons and the background-free collapse chevron.
    /// Matches the existing 328 80% theme ink; do not give the chevron a separate opacity.
    private var chromeIconInk: Color { theme.ink.opacity(0.8) }

    // MARK: - 顶部栏

    private var header: some View {
        HStack(spacing: 0) {
            // 379: only this collapse control is deliberately background-free.
            // Preserve its original 44 pt layout and hit region.
            Button {
                if lyricsMode || flip >= 90 { onLyricsClose() } else { onClose() }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: DS.barButtonGlyph, weight: .medium))
                    .imageScale(.large)
                    .foregroundStyle(chromeIconInk) // was full theme.ink; same 80% as 关注/收藏/更多
                    .frame(width: DS.barButtonSize, height: DS.barButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("关闭"))
            // t276u: invisible twin of the 喜欢 button so the title stays centred between two equal sides
            // t278u: keeps the title centred against the wider capsule on the right (one extra 44pt half)
            // 324: no invisible twin — the right side is one 44pt button again (收藏 left the top bar)

            // t129u：标题 / 艺人各限一行，超长在右侧以 … 截断；占满两按钮之间（两侧各留 10pt），绝不压到按钮
            VStack(spacing: 2) {
                // t188u：横滑换专辑时，标题 / 艺人与迷你播放条同款逐词上飘（FloatingText，同一组参数）；
                // 放不下时整行上飘 + 单行 … 截断；颜色跟随主题色
                FloatingText(key: headerTextKey,
                             tokens: FloatingText.words(headerTitle, font: .system(size: 16, weight: .semibold)),   // t202u：14 → 16pt
                             color: theme.ink, alignment: .center, animateOnAppear: false)
                FloatingText(key: headerTextKey,
                             tokens: FloatingText.words(headerArtist, font: .system(size: 12)),
                             color: theme.dim, startDelay: 0.08, alignment: .center, animateOnAppear: false)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            // t251u：标题 / 艺人在放大落定后淡入 + 上浮 8 → 0（只做视觉位移，不影响布局测量）
            // t286u: title is static on open (no fade / rise); only the 0.15s close fade-out remains
            .opacity(closing && !sheet ? titleIn : 1)   // 338

            // t238u：右上角只留「更多」——与左侧关闭钮同规格的系统玻璃圆钮（同 label / 同 glass 样式 → 同直径、同图标、同中线），
            // 点击弹原生 Menu；「喜欢」已并入菜单顶栏（MenuTopBar）
            // t276u: 喜欢 + 更多 = paired native Liquid Glass circle buttons (same component / size as 关闭)
            // 327: top bar = close chevron + title only (更多 moved into the button row); an empty 44 pt slot keeps
            // the title centred
            Color.clear.frame(width: DS.barButtonSize, height: 1).accessibilityHidden(true)
        }
        .padding(.horizontal, DS.contentInset)
    }

    // t750u: 喜欢 + 更多 back in ONE native Liquid Glass capsule (the 290 / t278u look; t683u's two circles reverted).
    // The page has no navigation bar, so the system grouping is the same glassEffect(.capsule) a ToolbarItemGroup gets.
    // MARK: - 曲目表

    // MARK: - 波形条（真实播放进度）

    /// Apple Music 正在播放属于本集合的歌时：进度 = playbackTime / duration，
    /// 高度 = 以歌曲 ID 为种子的伪波形（DRM 拿不到采样）。否则保持演示波形。
    /// t230u：唱片是否该转（以播放器 playbackStatus 为准；演示模式看演示播放状态）
    private var discSpinning: Bool {
        guard isPresented, !closing else { return false }
        if crateCase && !lidOpenSettled { return false }   // 324
        if miniArtwork != nil, !landed { return false }
        if collection != nil { return albumIsPlaying && music.isPlaying }
        return music.demoPlaying
    }
    /// 缓入 0.3s（smoothstep 角速度积分，C¹ 连续）后匀速 Motion.spinPeak °/s
    /// t397u: split out of body (type-checker budget); identical modifiers to the former TimelineView content
    private var sleeveView: some View {
        // 346 (user t1221u / t1222u: 点 CD 合起后翻到背面的那一下丢了): the live-lid sleeve is a value view (flip, hold,
        // page width are its own fields). 343's LidRead took a closure that captured them; SwiftUI can't compare
        // closures, so the wrapper was often treated as unchanged and its body (the SleeveArtwork with the new `flip`)
        // was not re-run — the animated flip to the lyrics side never reached the case; only lid writes re-rendered it.
        Group {
            if let lid {
                LiveSleeve(lid: lid, coverName: coverName, artwork: collection?.artwork, official: collection?.officialQuery,
                           snapshot: miniArtwork, flip: flip, spinClock: discClock, pageWidth: pageWidth, hold: holdSleeveScale,
                           onCoverResolved: onThemeCoverResolved)
            } else {
                SleeveArtwork(coverName: coverName, artwork: collection?.artwork, official: collection?.officialQuery,
                              snapshot: miniArtwork,
                              pull: pull, flip: flip, spin: .zero, spinClock: discClock, pageWidth: pageWidth,
                              holdPulledScale: holdSleeveScale, onCoverResolved: onThemeCoverResolved)
            }
        }
            .frame(width: DS.sleeve, height: DS.sleeve)
            // Parked: hit only the visible jewel-case silhouette (rotation / offset applied outside), not the 306 pt slot.
            .contentShape(lyricsParked ? AnyShape(JewelCaseHitShape()) : AnyShape(Rectangle()))
            // t597u: tapping the cover (or the disc) flips the sleeve to the lyrics side and back — the existing
            // merge + 3D flip (toggleArtwork). The album swipe is a DragGesture (≥ 10pt) and never fires on a tap.
            .scaleEffect(coverPress ? SwipeHint.coverPressScale : 1)   // t371u: onboarding's simulated press
            .onTapGesture {
                guard landed, !closing, !swipeBusy, !playHiddenForFlip, !lyricsClosePending, chromeIn > 0.5 else { return }
                coverTapped(user: true)
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(lyricsMode ? L("返回封面") : L("歌词"))
    }


    /// t397u: the disc's own spin clock (same pause rule and angle as the former page-level TimelineView)
    private var discClock: DiscSpinClock {
        let reduce = reduceMotion
        let clock: (Date) -> Double = { date in reduce ? 0 : spinAngle(at: date) }
        return DiscSpinClock(paused: !isPresented || reduce || spinFrom == nil, angle: clock, onAngle: onSpinAngle)
    }

    private func spinAngle(at date: Date) -> Double {
        guard let from = spinFrom else { return spinBase }
        let x = max(0, date.timeIntervalSince(from)), r = 0.3, peak = Motion.spinPeak
        let ramped: Double
        if x < r { let u = x / r; ramped = peak * r * (u * u * u - 0.5 * u * u * u * u) }
        else { ramped = peak * (r * 0.5 + (x - r)) }
        return spinBase + ramped
    }

    /// t340u: cover play button — an album with playable tracks that is not the current one
    private var coverPlayVisible: Bool {
        guard collection != nil, !closing, let songs, songs.contains(where: { $0.playParameters != nil }) else { return false }
        return !albumIsPlaying
    }

    /// t223u：正在播放的是不是这张专辑（只看本专辑曲目里有没有当前曲目）
    private var albumIsPlaying: Bool {
        guard collection != nil, music.hasCurrentTrack, let songs else { return false }
        return songs.contains { music.isCurrent($0) }
    }

    private var waveform: some View {
        let _ = TracklistProfile.count("DetailWaveform.builder")
        return DetailWaveform(collection: collection, songs: songs,
                              albumIsPlaying: albumIsPlaying, demoLevels: demoLevels,
                              swipePlaybackPending: swipePlaybackPending,
                              // 296: the now-playing bubble is up from the start of the open, so it rides up with the bar
                              // into the detail page (and back down on close) instead of fading in after landing
                              landed: landed || (isPresented && !closing),
                              onReturnToPlaying: onReturnToPlaying, onPlayedAlbum: onPlayedAlbum)
            .environment(\.playheadTint, PlayheadColor.tint(for: collection))   // 304
    }

    /// 内置演示没有音频文件；若包内放入 demo-audio.m4a/.wav，则用 AVAssetReader 实测 RMS。
    @State private var demoLevels: [Double]? = nil

    // MARK: - 真实曲目表（Apple Music）

    private var realTrackTable: some View {
        let _ = TracklistProfile.count("TrackTable.builder")
        return VStack(alignment: .leading, spacing: 0) {
            // 326 (user): the 盘面 / 时长 / 曲目 header is ONE stable view above every state (loading / empty / rows) —
            // it was rebuilt in each branch, so paging albums (songs nil → loaded) swapped it out and it flickered
            trackTableHeader
            if let songs {
                if songs.isEmpty {
                    // t181u：空 / 失败提示在空列表区域（封套底 → 时间条顶）上下、屏幕左右居中
                    Text(L("暂无可播放的歌曲"))
                        .font(.system(size: 14))   // 310: all empty states 14pt regular
                        .foregroundStyle(theme.dim)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, TL.headerGap + TL.header)   // 抵消表头高度 → 相对整块空区域居中
                } else {
                    // t261u: header pinned outside the scroll view (326: above the branches); rows dissolve at its bottom edge
                    ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            // 行身份 = 歌曲 ID（稳定），切歌时只有两行的颜色 / 图标变化，列表本身不重建
                            ForEach(trackRows.rows, id: \.id) { row in
                                realRow(row, in: songs)
                                    .modifier(TrackRowRise(
                                        index: row.index + 1,
                                        shown: (rowsLive || (sheetShow && !rowsSlide && songs != nil)) && !rowsHold,
                                        instant: sheet, slide: rowsSlide, dir: rowSlideDir,
                                        singleTrack: songs.count == 1,
                                        motion: trackRows.motion, pageID: collection?.id ?? "none",
                                        motionGeneration: trackRows.motion.generation,
                                        onSettled: { [pageID = collection?.id ?? "none", generation = pagingGeneration] in
                                            onTrackRowsSettled(pageID, generation)
                                        }))
                            }
                        }
                        .padding(.horizontal, DS.contentInset)
                        // t261u: header gap lives inside the scroll view so rows fade out at the header's bottom edge
                        .padding(.top, TL.headerGap)
                        // t219u：滚到底时最后一行底边距时间条顶 24pt，由实测的列表底 / 时间条顶算出
                        .padding(.bottom, trackBottomInset)
                    }
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(key: TrackListSwipeFrameKey.self,
                                                   value: geo.frame(in: .global))
                        }
                    }
                    // t264u: shared top fade (ai/tracklist-top-blur) applied over the header gap only; single container mask, no per-row effect
                    .id("track-list:\(collection?.id ?? "none")")
                    .modifier(TopProgressiveBlurMask(height: TL.headerGap))
                    .padding(.top, -TL.headerGap)
                    .onAppear {
                        guard ProcessInfo.processInfo.arguments.contains("--debug-scroll-end"),
                              let last = trackRows.rows.last?.id else { return }
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(3))
                            withAnimation(.easeInOut(duration: 0.6)) { proxy.scrollTo(last, anchor: .bottom) }
                        }
                    }
                    }
                    .modifier(ScrollEndProximity(range: TrackInset.fadeRange) { scrollEnd.update($0) })
                }
            } else {
                // t181u：读取中的 loading 在空列表区域上下、屏幕左右居中（不再贴在表头下面）
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, TL.headerGap + TL.header)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var trackTableHeader: some View {
        HStack(spacing: 0) {
            Text(L("Side"))
                .font(.system(size: TL.header, weight: .regular))
                .foregroundStyle(theme.ink)
                .frame(width: TL.sideW, alignment: .leading)
            Text(L("Time"))
                .font(.system(size: TL.header, weight: .regular))
                .foregroundStyle(theme.header)
                .frame(width: TL.bpmW, alignment: .leading)
            Color.clear.frame(width: TL.glyphW, height: 1)
            Text(L("Tracklist"))
                .font(.system(size: TL.header, weight: .regular))
                .foregroundStyle(theme.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, DS.contentInset)
        .padding(.bottom, TL.headerGap)
        .id("detail-track-header")
    }

    /// 歌曲菜单：喜欢 / 共享 → 前往专辑 / 艺人。
    @ViewBuilder
    private func songMenu(_ song: Song) -> some View {
        let catalog = collection?.isCatalog ?? false
        // t283: per-song 喜欢 removed (收藏 = starred albums); share only
        if let url = song.url {
            Button { ShareSheet.present(url) } label: { Label(L("分享"), systemImage: "square.and.arrow.up") }
        }
        Section {
            // 当前页就是这张专辑 → 省略「前往专辑」；歌单里的歌 → 解析它的专辑后用相似专辑同一条换专辑路径打开
            if let album = song.albumTitle, !album.isEmpty, !(collection.map { if case .album = $0 { return true }; return false } ?? false) {
                Button {
                    Task {
                        if let a = try? await song.with([.albums]).albums?.first {
                            await MainActor.run { if !swipeBusy { commitJump(to: .album(a, catalog: catalog)) } }
                        }
                    }
                } label: {
                    Label { Text(L("前往专辑")); Text(album) } icon: { Image(systemName: "square.stack") }
                }
            }
            if let url = song.artistURL {
                Button { openURL(url) } label: {
                    Label { Text(L("前往艺人")); Text(ArtistNames.display(id: song.id.rawValue, raw: song.artistName)) } icon: { Image(systemName: "music.microphone") }
                }
            }
        }
    }

    /// t233u / t616u: 「更多」菜单 = the shared AlbumMenuContent (identical to the home long-press menu)
    private func detailMenu(_ c: MusicCollection) -> some View {
        AlbumMenuContent(c: c, isPlayingAlbum: albumIsPlaying,
                         loadedTrackCount: songs?.count,
                         showHide: !music.hiddenHome.contains(c.id),
                         hideTitle: L("在首页隐藏"), showPlay: false, showPin: false,
                         forceHomeRefreshOnUnfollow: true,
                         favoriteTitle: L("收藏"), unfavoriteTitle: L("取消收藏"),
                         play: {
                             onPlayedAlbum(c)
                             Task { await music.playCollection(c, shuffle: false) }
                         },
                         hide: { userInteracted(); hideCandidate = c })
    }


    private func realRow(_ row: TrackRowModel, in songs: [Song]) -> some View {
        TracklistProfile.count("TrackRow.builder")
        let song = row.song
        // MusicKit keeps reporting the outgoing queue entry while it prepares the next one.
        // The pending tap owns the row state during that interval, so two rows never look active.
        let pendingID = pendingRowRequest?.song.id
        let pending = pendingID == song.id
        let current = music.isCurrent(song) && (pendingID == nil || pending)
        let displayActive = current || pending
        return Button {
            // Synchronous local feedback precedes Task creation and every await.
            // Never optimistically change the store's actual playback state.
            guard !pending else { return }
            requestRowPlayback(song, in: songs, current: current)
        } label: {
            TrackRowLabel(side: row.side, time: row.time, title: row.title,
                          current: current, playing: current && music.isPlaying, pending: pending,
                          ink: theme.ink, mid: theme.mid)
                .equatable()
        }
        .buttonStyle(.plain)
        // 不再随 isPreparing 整表禁用（plain 按钮禁用会整体变淡 = 切歌时「闪一下」）；
        // 点击由本页请求队列串行处理，播放器准备上一张专辑时也不会丢失新选择。
        .disabled(!row.playable)
        .opacity(row.playable ? 1 : 0.45)
        // Song rows support tap-to-play and scrolling only; no long-press context/share menu.
        .accessibilityLabel("\(displayActive && (music.isPlaying || pending) ? L("暂停") : L("播放")) \(song.title)，\(song.artistName)")
    }

    private func requestCoverPlayback() {
        guard let songs else { return }
        let current = albumIsPlaying
        let target = current ? songs.first(where: { music.isCurrent($0) })
                             : songs.first(where: { $0.playParameters != nil })
        guard let target else { return }
        userInteracted()
        coverPlayTick += 1
        requestRowPlayback(target, in: songs, current: current, expandAfterAcceptance: true)
    }

    private func requestRowPlayback(_ song: Song, in songs: [Song], current: Bool,
                                    expandAfterAcceptance: Bool = false) {
        let toggleCurrent = current && !music.isPreparing && pendingRowRequest == nil
        // Selecting another song always requests playback; only the current playing row requests pause.
        coverPlaybackFeedback.begin(isPlaying: toggleCurrent && music.isPlaying)
        pendingRowRequest = RowPlaybackRequest(song: song, songs: songs, collection: collection,
            toggleCurrent: toggleCurrent, feedbackGeneration: coverPlaybackFeedback.generation,
            playbackRequest: music.reservePlaybackRequest(),
            expandAfterAcceptance: expandAfterAcceptance && !(toggleCurrent && music.isPlaying))
        startRowPlaybackWorker()
    }

    /// One worker serializes cover and row taps around the store's existing isPreparing guard.
    /// A new tap replaces the queued selection immediately; an older completion never
    /// clears its pending indicator or launches a stale queued selection.
    private func startRowPlaybackWorker() {
        guard !rowWorkerRunning else { return }
        rowWorkerRunning = true
        Task { @MainActor in
            defer { rowWorkerRunning = false }
            while let request = pendingRowRequest {
                defer { music.releasePlaybackRequest(request.playbackRequest) }
                while music.isPreparing {
                    try? await Task.sleep(for: .milliseconds(50))
                    if pendingRowRequest?.token != request.token { break }
                }
                guard pendingRowRequest?.token == request.token else { continue }
                guard music.isCurrentPlaybackRequest(request.playbackRequest) else {
                    pendingRowRequest = nil
                    coverPlaybackFeedback.finish(accepted: false)
                    continue
                }
                let accepted: Bool
                if request.toggleCurrent && music.isCurrent(request.song) {
                    await music.togglePlayback(request: request.playbackRequest)
                    accepted = music.playbackRequestAccepted
                } else {
                    if !request.expandAfterAcceptance, let c = request.collection { onPlayedAlbum(c) }
                    accepted = await music.play(request.song, in: request.songs,
                                               fromCatalog: request.collection?.isCatalog ?? false,
                                               collection: request.collection, tappedAt: request.tappedAt,
                                               request: request.playbackRequest)
                }
                // play returns on both success and error; a newer click remains queued.
                if pendingRowRequest?.token == request.token {
                    // Cover play must not spend the lid's wall-clock ramp inside shared-player
                    // queue submission. Reuse the existing expansion only after API acceptance;
                    // this is not an audio-start claim. Failed/obsolete requests never open a page.
                    if request.expandAfterAcceptance, accepted, let c = request.collection {
                        onPlayedAlbum(c)
                    }
                    if coverPlaybackFeedback.generation == request.feedbackGeneration {
                        coverPlaybackFeedback.finish(accepted: accepted)
                    }
                    pendingRowRequest = nil
                }
            }
        }
    }

    private struct TrackRowLabel: View, Equatable {
        let side: String
        let time: String
        let title: String
        let current: Bool
        let playing: Bool
        let pending: Bool
        let ink: Color
        let mid: Color
        /// One source for the playing/pending title, time and equalizer, including alpha.
        private var playbackInk: Color { current || pending ? mid.opacity(0.65) : ink }

        var body: some View {
            let _ = TracklistProfile.count("TrackRowLabel.body")
            HStack(spacing: 0) {
                (side.isEmpty ? Text(verbatim: "") : Text(String(format: L("Side %@"), side)))   // t695u: zh 「A 面」, en 「A」
                    .font(.system(size: TL.row, weight: .medium))
                    .foregroundStyle(ink)
                    .frame(width: TL.sideW, alignment: .leading)
                    .modifier(CancelRowSlide())
                Text(time)
                    .font(.system(size: TL.row, weight: .regular, design: .monospaced))
                    .foregroundStyle(playbackInk)
                    .animation(.easeInOut(duration: 0.15), value: current)
                    .frame(width: TL.bpmW, alignment: .leading)
                    .lineLimit(1)
                Group {
                    if current || pending {
                        // The same three bars animate for pending, without claiming playback.
                        EqualizerGlyph(playing: pending || playing, color: playbackInk, height: TL.glyph * 0.85)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: TL.glyph, weight: .regular))
                            .foregroundStyle(ink)
                    }
                }
                // Playback feedback stays inside the glyph; the fixed Side column must
                // inherit the pager's timing for both its slide and its compensation.
                .animation(.easeInOut(duration: 0.15), value: current)
                .animation(.easeInOut(duration: 0.15), value: current && playing)
                .frame(width: TL.glyphW - TL.glyphTrail, alignment: .center)
                .padding(.trailing, TL.glyphTrail)
                .offset(x: -TL.iconShift)
                Text(title)
                    .font(.system(size: TL.row, weight: .regular))
                    .foregroundStyle(playbackInk)   // t263u: playing title = same grey as its time
                    .animation(.easeInOut(duration: 0.15), value: current)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: TL.pitch)
            .contentShape(Rectangle())
        }
    }

    // 原片实测（960×720 视频，屏宽 289px ↔ 393pt）：列起点相对内容左缘
    // Side 0 / BPM 39.5 / 图标 89.5（原片 81.5，按要求右移 8pt 贴近曲名）/ 曲名 104.5pt；行距 38pt；表头 12pt，曲名 14pt，播放图标 13pt。
    private enum TL {
        static let sideW: CGFloat  = 39.5
        // 50 pt left only ~3.6 pt after "20:33" (SF Mono 15) and the play glyph overflows ~2 pt left — almost overlapping.
        // 60 pt keeps a clear gap for mm:ss and still fits a 6-character time such as "120:00"; title still truncates.
        static let bpmW: CGFloat   = 60
        static let glyphW: CGFloat = 15
        static let iconShift: CGFloat = 2.0 / 3   // 整列图标左移，play 墨迹右缘 → 歌名 = 8.0pt
        static let glyphTrail: CGFloat = 7.5   // 图标列居中；实测 play.fill 墨迹右缘 → 歌名首字 = 8.0pt
        static let pauseNudge: CGFloat = 2.0 / 3         // 居中后 pause 墨迹中心比 play 偏左 0.67pt，右移使两者墨迹中心重合
        static let header: CGFloat = 12
        static let row: CGFloat    = 14
        static let glyph: CGFloat  = 13
        static let pitch: CGFloat  = 38
        static let headerGap: CGFloat = 16.5
        static let bpmHeader = Color(light: 0x8F8D8E, dark: 0xA8A49F)
        static let bpm       = Color(light: 0x7A787B, dark: 0xB0ACA8)
        static let idle      = DS.secondary          // 非当前曲目：灰（0x8B8783），当前曲目：DS.ink 黑
    }

    private var trackTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text(L("Side"))
                    .font(.system(size: TL.header, weight: .regular))
                    .foregroundStyle(theme.ink)
                    .frame(width: TL.sideW, alignment: .leading)
                Text("BPM")
                    .font(.system(size: TL.header, weight: .regular))
                    .foregroundStyle(theme.header)
                    .frame(width: TL.bpmW, alignment: .leading)
                Color.clear.frame(width: TL.glyphW, height: 1)
                Text(L("Tracklist"))
                    .font(.system(size: TL.header, weight: .regular))
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 0)
            }
            .padding(.bottom, TL.headerGap)
            .modifier(rowReveal(0))

            ForEach(AlbumData.tracks) { track in
                let index = AlbumData.tracks.firstIndex { $0.id == track.id } ?? 0
                // t131u：灰色「正在播放」行只出现在真正在播放的那张专辑里
                let current = music.demoTrack == index && music.demoCoverName == coverName
                Button { music.selectDemo(index, cover: coverName) } label: {
                    HStack(spacing: 0) {
                        Text(track.side)
                            .font(.system(size: TL.row, weight: .medium))   // Side 字母 A/B：500 (medium)
                            .foregroundStyle(theme.ink)
                            .frame(width: TL.sideW, alignment: .leading)
                        Text("\(track.bpm)")
                            .font(.system(size: TL.row, weight: .regular, design: .monospaced))   // t115u：数字列用 SF Mono
                            .foregroundStyle(current ? theme.mid : theme.ink)   // t104u：播放中灰、其余黑
                            .frame(width: TL.bpmW, alignment: .leading)
                        // SF Symbols：当前曲目播放中 = pause.fill，其余 / 暂停 = play.fill
                        Image(systemName: current && music.demoPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: TL.glyph, weight: .regular))
                            .foregroundStyle(current ? theme.dim : theme.ink)
                            // 图标在列内右对齐：图标右缘 → 歌名首字母（含 D 的 ~1.5pt 字形边距）= 8pt，play / pause 一致
                    .frame(width: TL.glyphW - TL.glyphTrail, alignment: .center)
                    .padding(.trailing, TL.glyphTrail)
                            .offset(x: (current && music.demoPlaying ? TL.pauseNudge : 0) - TL.iconShift)
                        Text(track.title)
                            .font(.system(size: TL.row, weight: .regular))
                            .foregroundStyle(current ? theme.dim : theme.ink)   // t104u：播放中灰、其余黑
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .frame(height: TL.pitch)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .animation(.easeInOut(duration: 0.15), value: current)
                .animation(.easeInOut(duration: 0.15), value: current && music.demoPlaying)
                .accessibilityLabel("\(current && music.demoPlaying ? L("暂停") : L("播放")) \(track.title)")
                .modifier(rowReveal(index + 1))
            }
        }
    }

    // MARK: - 发行信息卡片

    private var releaseCard: some View {
        HStack(spacing: 12) {
            // 原来是从参考视频里截的 58pt 低清占位图 small_art（黑底白色符号），不是封面；
            // 改为该专辑自己的封面资源（与网格 / 封套同一张图）。
            Image(coverName == "sleeve_cutout" ? DS.coverName(AlbumData.featuredIndex) : coverName)
                .resizable()
                .aspectRatio(1, contentMode: .fill)
                .frame(width: 58, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 2))
                // t137u：这张 58pt 缩略图与飞行封面是同一张图 —— 飞行期间（打开未落定 / 关闭中）完全隐藏，
                // 保证转场的每一帧屏幕上只有一个封面实例；落定后才淡入。
                .opacity(landed && !closing ? 1 : 0)
                .animation(landed && !closing ? .easeOut(duration: 0.2) : nil, value: landed && !closing)

            VStack(alignment: .leading, spacing: 2) {
                Text(AlbumData.artist)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(theme.ink)
                Text(AlbumData.release)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.dim)
                Text(AlbumData.catalog)
                    .font(.system(size: 10))
                    .foregroundStyle(DS.tertiary)
            }
            Spacer(minLength: 0)
        }
    }
}


/// 自上而下的擦除遮罩：progress 0 = 全不透明；随 progress 增大，35% 屏高的羽化带从顶边向下扫过，
/// 上方先变透明，progress 1 时整屏透明。
struct WipeMask: View {
    var progress: CGFloat
    private let feather: CGFloat = 0.35
    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            VStack(spacing: 0) {
                Color.clear.frame(height: h)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: h * feather)
                Color.black.frame(height: h * 2)
            }
            .frame(width: geo.size.width, height: h * (3 + feather), alignment: .top)
            // 羽化带顶边位置 = (progress·(1+feather) − feather)·h
            .offset(y: (progress * (1 + feather) - feather) * h - h)
        }
    }
}


// MARK: - t154u 逐行出现参数 + 修饰器（只改 opacity / offset，不触发布局）

/// t251u：详情标题 / 曲目表在封面放大落定后的淡入淡出
enum DetailReveal {
    static let fadeIn: Double = 0.28
    static let listDelay: Double = 0.06
    static let fadeOut: Double = 0.15
    static let rise: CGFloat = 8
    static let log = ProcessInfo.processInfo.arguments.contains("--log-reveal")
}

enum Reveal {
    static let stagger: CGFloat = 0.035
    static let maxStagger: CGFloat = 0.35
    static let visibleRows = 10
    static let rowDuration: CGFloat = 0.28
    static let rowRise: CGFloat = 8
    static let barDuration: CGFloat = 0.25
    static let barRise: CGFloat = 6
    static let total: CGFloat = maxStagger + rowDuration
}

/// t286u: one tracklist row: rise 12pt + fade in,
/// easeOut 0.3s, delay = min(i, 8) × 0.035s (last on-screen row starts at ≤ 0.28s). Rows past the first
/// screen (i > 12) appear without animation. The column header is an independent, fixed page layer.
/// 339 (t1144u): the mini-bar sheet's top corners (continuous); radius 0 = no clipping at all (other entries)
struct SheetTopClip: Shape {
    var radius: CGFloat
    func path(in rect: CGRect) -> Path {
        guard radius > 0 else { return Path(rect.insetBy(dx: -4000, dy: -4000)) }
        return UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous).path(in: rect)
    }
}

/// A newly mounted paging row commits its starting pose before becoming visible.
/// Once committed, scrolling it out and back must not replay the entrance.
private struct TrackRowEntrance {
    private(set) var ready = false
    private var generation = 0

    mutating func reset() {
        generation &+= 1
        ready = false
    }

    mutating func begin() -> Int? {
        guard !ready else { return nil }
        generation &+= 1
        return generation
    }

    mutating func commit(_ token: Int) {
        guard token == generation else { return }
        ready = true
    }

    mutating func cancel() { generation &+= 1 }
}

struct TrackRowRise: ViewModifier {
    let index: Int
    let shown: Bool
    /// 339 (user): mini-bar sheet rows are simply there (no rise / fade / stagger); album paging keeps its slide.
    var instant: Bool = false
    /// Album paging brings song rows in from the side while the column header stays fixed.
    var slide: Bool = false
    var dir: CGFloat = 1
    /// One track uses the same paging direction, with a non-bouncing arrival curve.
    var singleTrack: Bool = false
    /// The page owns entered slots so playback updates and catalog aliases cannot replay a row.
    let motion: TrackRowMotionHistory
    let pageID: String
    let motionGeneration: Int
    var onSettled: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entrance = TrackRowEntrance()
    @State private var ownsEntranceClaim = false
    @State private var slideProgress: CGFloat = 0
    @State private var slideStarted = false
    static let slideX: CGFloat = 22
    // Stop at the resting position without a subpixel rebound in the row text.
    static let slideSpring = Animation.spring(response: 0.45, dampingFraction: 1)
    static let slideStagger: Double = 0.030
    static let rise: CGFloat = 12
    static let duration: Double = 0.3
    static let stagger: Double = 0.035
    static let maxSteps = 8
    static let visibleRows = 12
    /// t374u: s between the paging swap (new rows hidden) and their release
    static let releaseDelay: Double = 0.12

    private var slidesHorizontally: Bool {
        slide
    }

    private var hasEntered: Bool {
        motion.hasEntered(index: index, pageID: pageID, generation: motionGeneration)
    }

    private var hasEntranceClaim: Bool {
        motion.hasClaim(index: index, pageID: pageID, generation: motionGeneration)
    }

    private var entranceEpoch: String {
        "\(pageID)|\(motionGeneration)"
    }

    private var rowShown: Bool {
        shown && (hasEntered || (hasEntranceClaim && !ownsEntranceClaim)
                  || !slidesHorizontally || index > Self.visibleRows || reduceMotion || entrance.ready)
    }

    private var entranceRequestID: Bool {
        slidesHorizontally && index <= Self.visibleRows && !reduceMotion
    }

    private func prepareEntrance() {
        guard !hasEntered, slidesHorizontally, index <= Self.visibleRows, !reduceMotion,
              motion.claim(index: index, pageID: pageID, generation: motionGeneration),
              let token = entrance.begin() else { return }
        ownsEntranceClaim = true
        FrameRamp.nextFrame {
            FrameRamp.nextFrame {
                guard self.motion.isCurrent(pageID: self.pageID, generation: self.motionGeneration) else { return }
                self.entrance.commit(token)
            }
        }
    }

    private func recordEntrance(_ visible: Bool) {
        guard visible else { return }
        motion.record(index: index, pageID: pageID, generation: motionGeneration)
    }

    private var rowOffsetX: CGFloat {
        hasEntered || (hasEntranceClaim && !ownsEntranceClaim) || rowShown || !slidesHorizontally ? 0 : Self.slideX * dir
    }

    private var entranceAnimation: Animation? {
        guard index <= Self.visibleRows, !reduceMotion, !(instant && !slide) else { return nil }
        if singleTrack || (slide && index == 1) { return .easeOut(duration: Self.duration) }
        let step = max(0, index - 1)   // header (0) and first row (1) start together
        return slide
            ? Self.slideSpring.delay(Double(min(step, Self.maxSteps)) * Self.slideStagger)
            : .easeOut(duration: Self.duration).delay(Double(min(step, Self.maxSteps)) * Self.stagger)
    }

    private func settleEntrance() {
        guard motion.isCurrent(pageID: pageID, generation: motionGeneration) else { return }
        motion.settle(index: index, pageID: pageID, generation: motionGeneration)
        if motion.allClaimedSettled(pageID: pageID, generation: motionGeneration) { onSettled() }
    }

    private func startSlideEntrance(_ visible: Bool) {
        guard visible, slidesHorizontally, !slideStarted else { return }
        slideStarted = true
        // A reconstructed slot has already claimed its arrival. Settle it in place.
        guard ownsEntranceClaim, !hasEntered, let animation = entranceAnimation else {
            var quiet = Transaction(); quiet.disablesAnimations = true
            withTransaction(quiet) { slideProgress = 1 }
            motion.record(index: index, pageID: pageID, generation: motionGeneration)
            settleEntrance()
            return
        }
        motion.record(index: index, pageID: pageID, generation: motionGeneration)
        withAnimation(animation, completionCriteria: .removed) {
            slideProgress = 1
        } completion: {
            settleEntrance()
        }
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        let visible = rowShown
        Group {
            if slidesHorizontally {
                content
                    .modifier(TrackRowSlideFrame(progress: slideProgress, direction: dir))
                    .opacity(shown ? 1 : 0)
            } else {
                content
                    .opacity(visible ? 1 : 0)
                    .offset(y: visible ? 0 : Self.rise)
                    .animation(entranceAnimation, value: visible)
            }
        }
            .onChange(of: entranceEpoch, initial: true) { _, _ in
                entrance.reset()
                ownsEntranceClaim = false
                slideStarted = false
                var quiet = Transaction(); quiet.disablesAnimations = true
                withTransaction(quiet) { slideProgress = hasEntered ? 1 : 0 }
                if entranceRequestID { prepareEntrance() }
            }
            .onChange(of: entranceRequestID, initial: true) { _, active in
                if active { prepareEntrance() }
                else { entrance.cancel() }
            }
            .onChange(of: visible, initial: true) { _, visible in
                if slidesHorizontally { startSlideEntrance(visible) }
                else if visible { recordEntrance(visible); settleEntrance() }
            }
            .onDisappear {
                entrance.cancel()
                if ownsEntranceClaim { settleEntrance() }
                ownsEntranceClaim = false
            }
    }
}

/// The Side column cancels this exact per-frame value, rather than a separate target animation.
struct TrackRowSlideFrame: AnimatableModifier {
    var progress: CGFloat
    let direction: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    func body(content: Content) -> some View {
        let x = TrackRowRise.slideX * direction * (1 - progress)
        content
            .environment(\.rowSlideX, x)
            .offset(x: x)
            .opacity(Double(min(1, max(0, progress))))
    }
}

struct StaggerReveal: AnimatableModifier {
    var reveal: CGFloat
    var delay: CGFloat
    var duration: CGFloat
    var rise: CGFloat
    var closing: Bool
    var closeAlpha: Double
    var animatableData: CGFloat {
        get { reveal }
        set { reveal = newValue }
    }
    func body(content: Content) -> some View {
        let t = min(1, max(0, (reveal - delay) / duration))
        let e = 1 - pow(1 - t, 3)   // easeOut
        content
            // t156u：详情未打开（contentAlpha = 0：首次启动 / 关闭完成后）时整块隐藏，不透到首页
            .opacity(closing ? closeAlpha : (closeAlpha > 0.001 ? Double(e) : 0))
            .offset(y: closing ? 0 : rise * (1 - e))
    }
}

// MARK: - 菜单顶栏（收藏 / 共享）

/// 保持固定两个普通 Button，避免可选 ShareLink 影响原生横排菜单的桥接。
struct MenuTopBar: View {
    let liked: Bool
    /// t644u: the album being shared → a generated square share image (+ its Apple Music link when it has one)
    let collection: MusicCollection
    let like: () -> Void
    var body: some View {
        ControlGroup {
            Button(action: like) { Label(liked ? L("取消收藏") : L("收藏"), systemImage: liked ? "star.fill" : "star") }
            Button { AlbumShareCard.share(collection) } label: { Label(L("分享"), systemImage: "square.and.arrow.up") }
        }
    }
}

/// 系统分享面板（UIActivityViewController），从最上层 VC 弹出；菜单收起后再弹，避免与菜单动画冲突
enum ShareSheet {
    @MainActor static func present(_ url: URL) { present(items: [url]) }

    /// t644u: any activity items (share image + optional link)
    @MainActor static func present(items: [Any], delay: Double = 0.35) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
                  var top = scene.keyWindow?.rootViewController else { return }
            while let p = top.presentedViewController { top = p }
            let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
            vc.popoverPresentationController?.sourceView = top.view
            top.present(vc, animated: true)
        }
    }
}

// MARK: - t291 landing frame probe (`--log-landing`, simulator / debug runs only; inert otherwise)

@MainActor final class LandingProbe: NSObject {
    static let on = ProcessInfo.processInfo.arguments.contains("--log-landing")
    static let shared = LandingProbe()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var tap: CFTimeInterval = 0
    private var land: CFTimeInterval?
    private var frames: [(t: CFTimeInterval, dt: CFTimeInterval)] = []
    static func tapped() { guard on else { return }; shared.begin() }
    static func landed() { guard on else { return }; shared.land = CACurrentMediaTime() }
    private func begin() {
        link?.invalidate()
        frames = []; land = nil; tap = CACurrentMediaTime(); last = 0
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }
    @objc private func tick(_ l: CADisplayLink) {
        let now = l.timestamp
        if last > 0 { frames.append((now, now - last)) }
        last = now
        if now - tap > 1.4 { finish() }
    }
    private func finish() {
        link?.invalidate(); link = nil
        let landAt = land ?? tap
        func ms(_ x: CFTimeInterval) -> String { String(format: "%.1f", x * 1000) }
        let around = frames.filter { $0.t > landAt - 0.3 && $0.t < landAt + 0.6 }
        let worst = around.max { $0.dt < $1.dt }
        let flight = frames.filter { $0.t <= landAt }
        let flightWorst = flight.max { $0.dt < $1.dt }
        print("[t291 landing] landed at +\(ms(landAt - tap))ms after tap; frames=\(frames.count)")
        if let w = worst { print("[t291 landing] worst frame around landing: \(ms(w.dt))ms at \(ms(w.t - landAt))ms rel. landing") }
        if let w = flightWorst { print("[t291 landing] worst frame in flight: \(ms(w.dt))ms at \(ms(w.t - landAt))ms rel. landing") }
        for f in around where f.dt > 0.0125 { print("[t291 landing]   long frame \(ms(f.dt))ms at \(ms(f.t - landAt))ms") }
    }
}

// MARK: - t644u share image

/// t670u: share-sheet item for the generated image; its link metadata makes the sheet header show the picture
final class ShareImageItem: NSObject, UIActivityItemSource {
    let image: UIImage
    let title: String
    init(image: UIImage, title: String) { self.image = image; self.title = title }
    func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { image }
    func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? { image }
    func activityViewControllerLinkMetadata(_ c: UIActivityViewController) -> LPLinkMetadata? {
        let m = LPLinkMetadata()
        m.title = title
        m.imageProvider = NSItemProvider(object: image)
        m.iconProvider = NSItemProvider(object: image)
        return m
    }
}

/// t644u: 1080×1080 share image: solid background in the cover's dominant colour, the sleeve with the vinyl pulled
/// out (the detail page's own SleeveArtwork at pull = 1), album + artist below, a small Side.A mark at the bottom.
/// Text is white or near-black depending on the background brightness. Rendered with ImageRenderer.
enum AlbumShareCard {
    static let side: CGFloat = 540          // points; rendered at scale 2 → 1080 px
    static let stageWidth: CGFloat = 470    // SleeveArtwork pageWidth: pulled sleeve + disc span stageWidth − 2·contentInset

    @MainActor static func share(_ c: MusicCollection) {
        let url = c.shareURL
        Task { @MainActor in
            let started = Date()
            let image = await render(c)
            var items: [Any] = []
            // t670u: the image goes first, wrapped so the share sheet's header previews the image itself (with a bare
            // URL item next to it the header used to show the link instead); the Apple Music link rides along
            if let image { items.append(ShareImageItem(image: image, title: c.title)) }
            if let url { items.append(url) }
            guard !items.isEmpty else { return }
            // the sheet waits for the menu to finish closing (0.35 s total, counting the render time)
            ShareSheet.present(items: items, delay: max(0, 0.35 - Date().timeIntervalSince(started)))
        }
    }

    /// the cover bitmap: official cover first (same as the grid), then the Apple Music artwork (remote or cached preview)
    /// t670u: the cover bitmap, loaded before rendering. Official cover → web artwork → the same album in the catalog
    /// (library albums only have musicKit:// artwork, which can't be loaded as an image) → cached preview.
    static func coverImage(_ c: MusicCollection) async -> UIImage? {
        if let img = OfficialCoverStore.shared.cachedImage(for: c.officialQuery.id) { return img }
        if let img = await OfficialCoverStore.shared.image(for: c.officialQuery, pixelSize: 640) { return img }
        if let art = c.artwork, let url = art.url(width: 640, height: 640), url.scheme?.hasPrefix("http") == true,
           let img = await ArtworkCache.shared.image(for: url, pixelSize: 640) { return img }
        if let url = await catalogArtworkURL(c), let img = await ArtworkCache.shared.image(for: url, pixelSize: 640) { return img }
        return c.artwork.flatMap { ArtworkCache.shared.preview(for: $0) }
    }

    /// catalog search by title + artist → the matching album's https artwork URL
    static func catalogArtworkURL(_ c: MusicCollection) async -> URL? {
        guard case .album = c else { return nil }
        var req = MusicCatalogSearchRequest(term: "\(c.title) \(c.artist)", types: [Album.self])
        req.limit = 5
        guard let albums = try? await req.response().albums else { return nil }
        let hit = albums.first { $0.title == c.title } ?? albums.first
        return hit?.artwork?.url(width: 640, height: 640)
    }

    @MainActor static func render(_ c: MusicCollection) async -> UIImage? {
        guard let cover = await coverImage(c) else { return nil }
        return render(cover: cover, title: c.title, artist: c.artist)
    }

    @MainActor static func render(cover: UIImage, title: String, artist: String) -> UIImage? {
        let bg = dominant(cover) ?? ThemeColor.RGB(r: 0.15, g: 0.15, b: 0.16)
        let renderer = ImageRenderer(content: Card(cover: cover, title: title, artist: artist, bg: bg))
        renderer.scale = 1080 / side
        renderer.isOpaque = true
        return renderer.uiImage
    }

    /// dominant colour: the cover shrunk to 24 px, pixels bucketed by hue/brightness; the most populated bucket wins
    /// (weighted towards saturated colours so a large neutral border doesn't always win), then averaged.
    static func dominant(_ image: UIImage) -> ThemeColor.RGB? {
        guard let cg = image.cgImage else { return nil }
        let n = 24
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var buckets: [Int: (w: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)] = [:]
        for i in 0..<(n * n) {
            let r = CGFloat(px[i * 4]) / 255, g = CGFloat(px[i * 4 + 1]) / 255, b = CGFloat(px[i * 4 + 2]) / 255
            let col = UIColor(red: r, green: g, blue: b, alpha: 1)
            var h: CGFloat = 0, sat: CGFloat = 0, v: CGFloat = 0
            col.getHue(&h, saturation: &sat, brightness: &v, alpha: nil)
            let key = sat < 0.18 ? 100 + Int(v * 4) : Int(h * 12) * 4 + Int(min(0.999, v) * 4)
            let w = 1 + sat * 2
            let e = buckets[key] ?? (0, 0, 0, 0)
            buckets[key] = (e.w + w, e.r + r * w, e.g + g * w, e.b + b * w)
        }
        guard let best = buckets.values.max(by: { $0.w < $1.w }) else { return nil }
        return ThemeColor.RGB(r: best.r / best.w, g: best.g / best.w, b: best.b / best.w)
    }

    struct Card: View {
        let cover: UIImage
        let title: String
        let artist: String
        let bg: ThemeColor.RGB
        /// dark text from relative luminance 0.3 up (white text would drop under ~3:1 contrast there)
        private var light: Bool { bg.luminance > 0.3 }
        private var snap: MiniArtworkSnapshot {
            var s = MiniArtworkSnapshot(coverName: "", artwork: nil, official: nil, scale: 2)
            s.image = cover
            return s
        }
        private var ink: Color { light ? Color(white: 0.08) : .white }
        var body: some View {
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                SleeveArtwork(snapshot: snap, pull: 1, flip: 0, spin: .zero, pageWidth: AlbumShareCard.stageWidth)
                    .frame(width: AlbumShareCard.stageWidth, height: DS.sleeve)
                VStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(ink)
                    Text(artist)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(ink.opacity(0.7))
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 44)
                .padding(.top, 8)
                Spacer(minLength: 0)
                Text(verbatim: "Side.A")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ink.opacity(0.5))
                    .padding(.bottom, 26)
            }
            .frame(width: AlbumShareCard.side, height: AlbumShareCard.side)
            .background(Color(red: bg.r, green: bg.g, blue: bg.b))
            .environment(\.colorScheme, light ? .light : .dark)
        }
    }
}

/// A page's row slots enter once, even when MusicKit replaces a library ID with a catalog ID.
/// The epoch also rejects callbacks from an earlier visit to the same collection.
@MainActor
final class TrackRowMotionHistory {
    private var pageID: String?
    private(set) var generation = 0
    private var claimed: Set<Int> = []
    private var entered: Set<Int> = []
    private var settled: Set<Int> = []

    @discardableResult
    func begin(pageID: String) -> Bool {
        guard self.pageID != pageID else { return false }
        self.pageID = pageID
        generation &+= 1
        claimed.removeAll()
        entered.removeAll()
        settled.removeAll()
        return true
    }

    func isCurrent(pageID: String, generation: Int) -> Bool {
        self.pageID == pageID && self.generation == generation
    }

    func hasEntered(index: Int, pageID: String, generation: Int) -> Bool {
        isCurrent(pageID: pageID, generation: generation) && entered.contains(index)
    }

    func claim(index: Int, pageID: String, generation: Int) -> Bool {
        guard isCurrent(pageID: pageID, generation: generation) else { return false }
        return claimed.insert(index).inserted
    }

    func hasClaim(index: Int, pageID: String, generation: Int) -> Bool {
        isCurrent(pageID: pageID, generation: generation) && claimed.contains(index)
    }

    func record(index: Int, pageID: String, generation: Int) {
        guard isCurrent(pageID: pageID, generation: generation) else { return }
        claimed.insert(index)
        entered.insert(index)
    }

    func settle(index: Int, pageID: String, generation: Int) {
        guard isCurrent(pageID: pageID, generation: generation) else { return }
        claimed.insert(index)
        entered.insert(index)
        settled.insert(index)
    }

    func allClaimedSettled(pageID: String, generation: Int) -> Bool {
        isCurrent(pageID: pageID, generation: generation)
            && settled.contains(1) && claimed.isSubset(of: settled)
    }
}

/// Row display strings are prepared only when the queue data changes.
struct TrackRowModel: Identifiable {
    let song: Song
    let index: Int
    let side: String
    let time: String
    let title: String
    let playable: Bool
    var id: MusicItemID { song.id }
}

@MainActor
final class TrackRows: ObservableObject {
    @Published private(set) var rows: [TrackRowModel] = []
    let motion = TrackRowMotionHistory()
    private var source: [Song] = []
    func prepare(_ songs: [Song], pageID: String) {
        let pageChanged = motion.begin(pageID: pageID)
        guard pageChanged || source != songs else { return }
        source = songs
        TracklistProfile.count("TrackRows.prepare")
        let half = (songs.count + 1) / 2
        var indices: [MusicItemID: Int] = [:]
        rows = songs.enumerated().map { offset, song in
            let index = indices[song.id] ?? offset
            indices[song.id] = index
            return TrackRowModel(song: song, index: index,
                                 side: index == 0 ? "A" : (index == half && songs.count > 1 ? "B" : ""),
                                 time: musicTime(song.duration ?? 0),
                                 title: "\(ArtistNames.display(id: song.id.rawValue, raw: song.artistName)) - \(song.title)",
                                 playable: song.playParameters != nil)
        }
    }
}

@MainActor
final class DetailScrollEnd: ObservableObject {
    @Published private(set) var proximity: CGFloat = 0
    func update(_ value: CGFloat) {
        guard proximity != value else { return }
        proximity = value
    }
}

private struct HideAlbumAlertScrim: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.black.opacity(active ? 0.12 : 0)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: active)
    }
}

private struct DetailBottomFade: View {
    @ObservedObject var end: DetailScrollEnd
    let lyricsMode: Bool
    var body: some View {
        let _ = TracklistProfile.count("DetailBottomFade.body")
        // 498: reuse the Favorites under-bar gaussian blur (BottomGradientBlur),
        // not a paper-tinted / forced-light milky color fade. Lyrics bottom
        // fade remains; only the implementation matches 收藏.
        BottomGradientBlur()
            .opacity(lyricsMode ? 0.5 : 1)
            .animation(.easeOut(duration: 0.25), value: lyricsMode)
            .frame(maxWidth: .infinity)
            .frame(height: BottomFade.height - (BottomFade.above - TrackInset.gap) * (lyricsMode ? 0 : end.proximity))
            .ignoresSafeArea(.container, edges: .bottom)
            .allowsHitTesting(false)
    }
}

private struct DetailWaveform: View {
    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var timeline: PlaybackTimeline
    let collection: MusicCollection?
    let songs: [Song]?
    let albumIsPlaying: Bool
    let demoLevels: [Double]?
    var swipePlaybackPending = false
    /// t306u: shown (in the scrub-bubble style) when the cover has landed and on a tap of the bar
    let landed: Bool
    /// t341u: now-playing bubble tap → back to the playing album
    var onReturnToPlaying: (() -> Void)? = nil
    var onPlayedAlbum: (MusicCollection) -> Void = { _ in }
    @Environment(\.scenePhase) private var scenePhase
    // Keep observing the isolated 4 Hz sample, but never render a stale pre-background
    // position while waiting for the foreground polling task to start.
    private var displayPosition: TimeInterval {
        let sampled = timeline.position
        guard music.hasCurrentTrack else { return sampled }
        let live = music.livePlaybackTime
        return live.isFinite ? max(0, live) : sampled
    }
    var body: some View { bar }
    @ViewBuilder private var bar: some View {
        let _ = scenePhase // redraw at activation even if the cached sample has not changed
        let _ = TracklistProfile.count("DetailWaveform.body")
        // t304u: browsing another album while something plays → the bar keeps showing the playing track
        // (progress, play/pause, waveform). Pause pauses it; play resumes it only if it is from this album,
        // otherwise play starts this album. With nothing loaded at all, the idle bar starts this album.
        // t385u: one WaveformBar for all album states (stable view identity) so a track change morphs the bars
        // instead of replacing the view; the per-state behaviour below is unchanged
        if collection != nil {
            let first = songs?.first { $0.playParameters != nil }
            let loaded = music.hasCurrentTrack ? music.currentSongID : nil
            let browsing = !albumIsPlaying && loaded != nil       // another album is loaded in the player
            // A playback preference is not evidence that the browsed album owns the player.
            // Keep the real playing song visible until playback actually changes to this album.
            let showsNowPlayingLabel = browsing
            let idle = !albumIsPlaying && loaded == nil           // nothing loaded → the bar starts this album
            WaveformBar(progress: idle ? 0 : (music.duration > 0 ? displayPosition / music.duration : 0),
                        levels: idle ? Waveform.seeded(first?.id.rawValue ?? collection?.id ?? "idle")
                                     : Waveform.seeded(loaded?.rawValue ?? collection?.id ?? "idle"),
                        isPlaying: idle ? false : music.isPlaying,
                        toggle: {
                            if idle {
                                guard let collection else { return }
                                onPlayedAlbum(collection)
                                Task {
                                    if let first, let songs {
                                        await music.play(first, in: songs, fromCatalog: collection.isCatalog, collection: collection)
                                    } else {
                                        await music.playCollection(collection, shuffle: false)
                                    }
                                }
                            } else {
                                // t383u: the bar shows the player's own track → play / pause always acts on the
                                // player's queue (resume the original song); starting this album needs its play
                                // button / cover tap
                                Task { await music.togglePlayback() }
                            }
                        },
                        playbackDisabled: swipePlaybackPending,
                        // t633u: next track (right of play) — only for the album that is playing
                        next: { if albumIsPlaying { Task { await music.skip(next: true) } } },
                        nextEnabled: albumIsPlaying && music.hasNextTrack,   // t704u
                        // t744u: one playback-mode button (repeat → repeat one → shuffle), persisted, applies to the player
                        // 304: a single-track album keeps the button live — tap = 单曲循环 (tap again = back to 列表循环)
                        // and the song starts / keeps playing; multi-track albums cycle as before
                        playModeCycle: {
                            guard let songs, songs.count == 1 else { music.cyclePlayMode(); return }
                            let target = music.playMode == 1 ? 0 : 1
                            music.setPlayMode(target)
                            ZoomLog.log("PLAYMODE single-track album → \(target == 1 ? "repeat one" : "repeat all") playing=\(albumIsPlaying && music.isPlaying)")
                            guard target == 1 else { return }
                            if albumIsPlaying {
                                if !music.isPlaying { Task { await music.togglePlayback() } }
                            } else if let first = songs.first(where: { $0.playParameters != nil }) {
                                if let collection { onPlayedAlbum(collection) }
                                Task { await music.play(first, in: songs, fromCatalog: collection?.isCatalog ?? false, collection: collection) }
                            }
                        },
                        playMode: music.playMode,
                        playModeEnabled: (songs?.count ?? 0) >= 1,
                        seek: { f in if !idle { music.seek(to: f * music.duration) } },
                        duration: idle ? (first?.duration ?? 0) : music.duration,
                        nowPlayingLabel: showsNowPlayingLabel ? music.currentTitle : nil,
                        labelPulse: showsNowPlayingLabel && landed && songs != nil ? 1 : 0,
                        nowPlayingArtist: showsNowPlayingLabel && !music.currentArtistDisplay.isEmpty ? music.currentArtistDisplay : nil,
                        onLabelTap: showsNowPlayingLabel ? onReturnToPlaying : nil)
        } else {
            WaveformBar(progress: timeline.demoElapsed / AppleMusicStore.demoDuration,
                        levels: demoLevels, isPlaying: music.demoPlaying,
                        toggle: { music.selectDemo(music.demoTrack) },
                        next: { music.nextDemo() },
                        seek: { music.seekDemo($0) }, duration: AppleMusicStore.demoDuration)
        }
    }
}

// MARK: - t225u 正在播放：3 柱均衡器

struct EqualizerGlyph: View {
    let playing: Bool
    let color: Color
    var height: CGFloat = 11
    /// 398: home title only — slightly enlarge the leftmost bar. Default 1 keeps the detail row unchanged.
    var leftBarScale: CGFloat = 1
    private static let rest: [CGFloat] = [0.35, 0.55, 0.30]
    // t364u: constants hoisted out of the 30 fps TimelineView closure (were 2 array literals per bar per frame)
    private static let speeds: [Double] = [5.1, 6.7, 4.3]
    private static let phases: [Double] = [0.0, 1.7, 3.1]
    @Environment(\.detailLive) private var live   // 343 perf

    var body: some View {
        let _ = TracklistProfile.count("EqualizerGlyph.body")
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !playing || !live)) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            let left = max(1, leftBarScale)
            HStack(alignment: .bottom, spacing: height * 0.16) {
                ForEach(0..<3, id: \.self) { i in
                    let speed = Self.speeds[i], phase = Self.phases[i]
                    let live = 0.25 + 0.75 * (0.5 + 0.5 * sin(t * speed + phase))
                    let s: CGFloat = i == 0 ? left : 1
                    Rectangle()
                        .fill(color)
                        .frame(width: height * 0.2 * s, height: height * (playing ? CGFloat(live) : Self.rest[i]) * s)
                }
            }
            .frame(height: height * left, alignment: .bottom)
        }
        .accessibilityLabel(playing ? L("正在播放") : L("已暂停"))
    }
}

// MARK: - t219u 曲目表底部间距

enum TrackInset {
    static let space = "detailColumn"
    static let gap: CGFloat = 24            // 最后一行 / 相似专辑底 → 时间条顶（与歌词同一规则）
    static let fadeRange: CGFloat = 140     // 距底部 140pt 内模糊逐步收拢
    static func bottomPadding(listBottom: CGFloat, barTop: CGFloat) -> CGFloat {
        guard barTop > 0, listBottom > 0 else { return gap }
        return max(0, gap + listBottom - barTop)
    }
}

/// 滚动视图距离内容底部的接近程度（iOS 18 onScrollGeometryChange；iOS 17 恒为 0）
struct ScrollEndProximity: ViewModifier {
    let range: CGFloat
    let action: (CGFloat) -> Void
    static func proximity(distance: CGFloat, range: CGFloat) -> CGFloat {
        min(1, max(0, 1 - distance / range))
    }
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { g in
                let d = g.contentSize.height + g.contentInsets.bottom - g.visibleRect.maxY
                return Self.proximity(distance: d, range: range)
            } action: { _, proximity in
                action(proximity)
            }
        } else {
            content
        }
    }
}

// MARK: - t160u 歌词（LRCLIB）

/// 歌词与曲目表共用的视口透明度遮罩；只作用于滚动容器，不给歌曲行添加模糊。
struct TopProgressiveBlurMask: ViewModifier {
    let height: CGFloat

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(stops: LyricsTopFade.spanAlphaStops, startPoint: .bottom, endPoint: .top)
                    .frame(height: height)
                Color.black
            }
        }
    }
}

/// The lyrics viewport ends before the title/header region. Applying the mask
/// to the panel also clips translated lyric rows that would otherwise render
/// above the panel's top edge while following or manually scrolling.
struct LyricsViewportMask: ViewModifier {
    let height: CGFloat

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                LinearGradient(stops: [
                    .init(color: Color.clear, location: 0),
                    .init(color: Color.black.opacity(0.12), location: 0.20),
                    .init(color: Color.black.opacity(0.62), location: 0.66),
                    .init(color: Color.black, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                Color.black
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Native light material for a lyrics-edge blur. Its mask controls strength
/// without adding a second white colour layer over the artwork.
struct TopProgressiveBlurMaterial: View {
    let height: CGFloat

    var body: some View {
        LightGradientBlur(stops: LyricsTopFade.lightMaterialStops)
            .opacity(LyricsTopFade.materialOpacity)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .allowsHitTesting(false)
    }
}

/// t166u：底部渐变模糊（不含安全区的可见高度；加上 34pt 安全区 ≈ 196pt）
/// t231u：歌词顶部渐变模糊（封面下缘 → 歌词溶开；与 BottomFade 同手法，方向相反）
enum LyricsTopFade {
    static let height: CGFloat = 38   // t243u：72 → 38pt，强度减半（见 materialOpacity / alphaFloor）
    static let materialOpacity: Double = 0.3   // 0.6 → 0.3
    /// 内容 alpha 渐变：顶边最低 0.35（原 0 → 完全溶掉），保证首行清楚
    static let alphaFloor: Double = 0.35
    static let alphaStops: [Gradient.Stop] = (0...10).map { i in
        let x = Double(i) / 10; let u = min(1, (1 - x) / 0.7); let y = u * u * (3 - 2 * u)
        return .init(color: .black.opacity(1 - (1 - alphaFloor) * (1 - y)), location: x)
    }
    /// t247u：延伸到封面下缘的内容 alpha：封面下缘 0 → 带底 1（smoothstep，startPoint .bottom）——完全溶开，没有可见边
    static let spanAlphaStops: [Gradient.Stop] = (0...12).map { i in
        let x = Double(i) / 12; let u = 1 - x; let y = u * u * (3 - 2 * u)
        return .init(color: .black.opacity(y), location: x)
    }
    /// t247u：模糊层遮罩（startPoint .top）：上缘 0 → 25% 处最强 → 底 0，上下都不出现 material 硬边
    static let materialStops: [Gradient.Stop] = (0...12).map { i in
        let x = Double(i) / 12
        let up = min(1, x / 0.25), down = min(1, (1 - x) / 0.75)
        let y = (up * up * (3 - 2 * up)) * (down * down * (3 - 2 * down))
        return .init(color: .black.opacity(y), location: x)
    }
    static let lightMaterialStops: [LightGradientBlur.Stop] = (0...12).map { i in
        let x = CGFloat(i) / 12
        let up = min(1, x / 0.25), down = min(1, (1 - x) / 0.75)
        let opacity = (up * up * (3 - 2 * up)) * (down * down * (3 - 2 * down))
        return .init(opacity: opacity, location: x)
    }
    /// 顶部满模糊 → 底部 0（smoothstep）
    static let blurStops: [Gradient.Stop] = (0...10).map { i in
        let x = Double(i) / 10; let u = min(1, (1 - x) / 0.7); let y = u * u * (3 - 2 * u)
        return .init(color: .black.opacity(y), location: x)
    }
    /// 页面底色：顶部 ≈0.75 → 底部 0
    static let tintStops: [Gradient.Stop] = (0...10).map { i in
        let x = Double(i) / 10; let u = 1 - x; let y = 0.75 * u * u * (3 - 2 * u)
        return .init(color: DS.paper.opacity(y), location: x)
    }
}

enum BottomFade {
    static let above: CGFloat = 110                     // 播放条顶部往上延伸
    static let height: CGFloat = 42 + 10 + above        // 162 + 安全区
    static let contentInset: CGFloat = above + 16       // 列表 / 歌词底部留白
    // 平滑 ease-in 曲线的多段 stop（smoothstep 采样），避免两段线性拐点处的色带
    /// 模糊遮罩：顶部 0 → 60% 处满强度（smoothstep），之后保持最强
    static let blurStops: [Gradient.Stop] = (0...10).map { i in
        let x = Double(i) / 10; let u = min(1, x / 0.6); let y = u * u * (3 - 2 * u)
        return .init(color: .black.opacity(y), location: x)
    }
    /// 页面底色：0 → 0.85（smoothstep，覆盖整段高度）
    static let tintStops: [Gradient.Stop] = (0...10).map { i in
        let x = Double(i) / 10; let y = 0.85 * x * x * (3 - 2 * x)
        return .init(color: DS.paper.opacity(y), location: x)
    }
}

// MARK: - t172u 专辑主题色

/// 详情页文字配色：ink = 主文字；dim = 次级（非当前行 / 未唱歌词）；mid = 当前行时间；header = 表头 Time 列
struct DetailTheme: Equatable {
    var ink: Color, dim: Color, mid: Color, header: Color
    /// t180u：时间条未播放竖条
    var track: Color
    static let standard = DetailTheme(ink: DS.ink, dim: DS.secondary, mid: Color(light: 0x7A787B, dark: 0xB0ACA8),
                                      header: Color(light: 0x8F8D8E, dark: 0xA8A49F),
                                      track: Color(light: 0xB9B5B1, dark: 0x5C5854))
    /// t640u: white text on the blurred album colours
    static let onColor = DetailTheme(ink: .white, dim: .white.opacity(0.6), mid: .white.opacity(0.75),
                                     header: .white.opacity(0.6), track: .white.opacity(0.3))
    static func tinted(_ c: Color) -> DetailTheme {
        DetailTheme(ink: c, dim: c.opacity(0.45), mid: c.opacity(0.62), header: c.opacity(0.55), track: c.opacity(0.3))
    }
    /// t467u: same 45 / 62 / 55 % mixes as `tinted`, but flattened to solid colours over the page and then
    /// deepened (darker on light, lighter on dark) only until each reaches 4.5:1. Track bar stays 30 %.
    static func tinted(_ c: ThemeColor.RGB, page: CGFloat) -> DetailTheme {
        let g = ThemeColor.gray(luminance: page)
        func sec(_ a: CGFloat) -> Color {
            ThemeColor.color(ThemeColor.deepen(ThemeColor.blend(c, a, over: g), page: page, target: ThemeColor.minContrast))
        }
        let ink = ThemeColor.color(c)
        return DetailTheme(ink: ink, dim: sec(0.45), mid: sec(0.62), header: sec(0.55), track: ink.opacity(0.3))
    }
    /// t467u: default palette with the greys deepened until ≥ 4.5:1 on the actual page.
    static func standardReadable(page: CGFloat, dark: Bool) -> DetailTheme {
        func fix(_ v: Int) -> Color {
            let c = ThemeColor.RGB(r: CGFloat((v >> 16) & 0xFF) / 255, g: CGFloat((v >> 8) & 0xFF) / 255, b: CGFloat(v & 0xFF) / 255)
            return ThemeColor.color(ThemeColor.deepen(c, page: page, target: ThemeColor.minContrast))
        }
        return DetailTheme(ink: DS.ink, dim: fix(dark ? 0xA8A49F : 0x8B8783), mid: fix(dark ? 0xB0ACA8 : 0x7A787B),
                           header: fix(dark ? 0xA8A49F : 0x8F8D8E), track: standard.track)
    }
}

private struct DetailThemeKey: EnvironmentKey { static let defaultValue = DetailTheme.standard }
extension EnvironmentValues {
    var detailTheme: DetailTheme {
        get { self[DetailThemeKey.self] }
        set { self[DetailThemeKey.self] = newValue }
    }
}

/// 主题色选取：优先 MusicKit Artwork 自带的颜色（background / primary / secondary / tertiary / quaternaryTextColor），
/// 取其中「最饱和、非近白」的一个，压暗到与浅色页面背景对比度 ≥ 4.5:1；都偏灰 / 近白 → nil（默认黑）。
/// 没有 Artwork 颜色（演示 / 本地封面）时才从位图取色（40×40 降采样，后台线程）。
/// 304: album-coloured playhead — the most saturated of the album's MusicKit artwork colours (background / primary /
/// secondary / tertiary / quaternary text), lightened (hue kept) until it reads ≥ 3:1 on the dark glass bar.
/// Neutral / missing artwork colours → nil (playhead stays the theme ink). Cached per album.
@MainActor enum PlayheadColor {
    private static var cache: [String: Color?] = [:]
    static let barLuminance: CGFloat = 0.06   // the glass bar over the darkened blurred cover
    static func tint(for c: MusicCollection?) -> Color? {
        guard let c, let art = c.artwork else { return nil }
        if let hit = cache[c.id] { return hit }
        let fields: [(String, CGColor?)] = [("backgroundColor", art.backgroundColor), ("primaryTextColor", art.primaryTextColor),
                                            ("secondaryTextColor", art.secondaryTextColor), ("tertiaryTextColor", art.tertiaryTextColor),
                                            ("quaternaryTextColor", art.quaternaryTextColor)]
        let cands = fields.compactMap { f -> (String, ThemeColor.RGB)? in ThemeColor.RGB(f.1).map { (f.0, $0) } }
        let best = cands.filter { $0.1.chroma >= ThemeColor.minChroma }.max { $0.1.chroma < $1.1.chroma }
        var out: Color? = nil
        if let best {
            let rgb = ThemeColor.deepen(best.1, page: barLuminance, target: 3.0)
            out = ThemeColor.color(rgb)
            ZoomLog.log("PLAYHEAD \(c.title): \(best.0) \(best.1.hex) → \(rgb.hex)")
        } else {
            ZoomLog.log("PLAYHEAD \(c.title): no saturated artwork colour → ink")
        }
        cache[c.id] = out
        return out
    }

    /// The same RGB the timeline playhead uses (before wrapping in Color).
    static func inkRGB(for c: MusicCollection?) -> (ThemeColor.RGB, String)? {
        guard let c, let art = c.artwork else { return nil }
        let fields: [(String, CGColor?)] = [("backgroundColor", art.backgroundColor), ("primaryTextColor", art.primaryTextColor),
                                            ("secondaryTextColor", art.secondaryTextColor), ("tertiaryTextColor", art.tertiaryTextColor),
                                            ("quaternaryTextColor", art.quaternaryTextColor)]
        let cands = fields.compactMap { f -> (String, ThemeColor.RGB)? in ThemeColor.RGB(f.1).map { (f.0, $0) } }
        guard let best = cands.filter({ $0.1.chroma >= ThemeColor.minChroma }).max(by: { $0.1.chroma < $1.1.chroma }) else { return nil }
        return (ThemeColor.deepen(best.1, page: barLuminance, target: 3.0), best.0)
    }
}

enum ThemeColor {
    static let minChroma: CGFloat = 0.18      // max(r,g,b) − min(r,g,b)，低于此视为无彩色
    /// Fallback page luminance when no backdrop snapshot exists: current paper token.
    static var pageLuminance: CGFloat { paperLuminance() }
    static let minContrast: CGFloat = 4.5

    static func paperLuminance(style: UIUserInterfaceStyle = UITraitCollection.current.userInterfaceStyle) -> CGFloat {
        let paper = style == .dark
            ? RGB(r: 28.0 / 255, g: 27.0 / 255, b: 26.0 / 255)   // #1C1B1A
            : RGB(r: 244.0 / 255, g: 241.0 / 255, b: 238.0 / 255) // #F4F1EE
        return paper.luminance
    }

    struct RGB: Sendable { var r, g, b: CGFloat
        var chroma: CGFloat { max(r, g, b) - min(r, g, b) }
        var luminance: CGFloat {
            func l(_ c: CGFloat) -> CGFloat { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * l(r) + 0.7152 * l(g) + 0.0722 * l(b)
        }
        init(r: CGFloat, g: CGFloat, b: CGFloat) { self.r = r; self.g = g; self.b = b }
        init?(_ cg: CGColor?) {
            guard let cg, let c = cg.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil),
                  let p = c.components, p.count >= 3 else { return nil }
            r = p[0]; g = p[1]; b = p[2]
        }
        var hex: String { String(format: "#%02X%02X%02X", Int(r * 255), Int(g * 255), Int(b * 255)) }
    }

    static func contrast(_ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let hi = max(a, b), lo = min(a, b)
        return (hi + 0.05) / (lo + 0.05)
    }

    /// Darken on light grounds, lighten on dark, until contrast vs the actual page is ≥ 4.5:1.
    static func readable(_ c: RGB, page: CGFloat? = nil) -> RGB {
        let page = page ?? pageLuminance
        var x = c
        let lighten = page < 0.5
        for _ in 0..<40 where contrast(page, x.luminance) < minContrast {
            if lighten {
                x = RGB(r: 1 - (1 - x.r) * 0.92, g: 1 - (1 - x.g) * 0.92, b: 1 - (1 - x.b) * 0.92)
            } else {
                x = RGB(r: x.r * 0.92, g: x.g * 0.92, b: x.b * 0.92)
            }
        }
        return x
    }

    @MainActor static var cache: [String: (RGB?, String)] = [:]

    /// t467u: neutral grey with relative luminance y (stand-in for the washed backdrop)
    static func gray(luminance y: CGFloat) -> RGB {
        let v: CGFloat = y <= 0.0031308 ? y * 12.92 : 1.055 * pow(y, 1 / 2.4) - 0.055
        let c = min(max(v, 0), 1)
        return RGB(r: c, g: c, b: c)
    }
    static func blend(_ c: RGB, _ a: CGFloat, over p: RGB) -> RGB {
        RGB(r: c.r * a + p.r * (1 - a), g: c.g * a + p.g * (1 - a), b: c.b * a + p.b * (1 - a))
    }
    /// t467u: keep the hue; darken on light pages / lighten on dark ones in 5 % steps until ≥ target.
    static func deepen(_ c: RGB, page: CGFloat, target: CGFloat) -> RGB {
        var x = c
        let lighten = page < 0.5
        for _ in 0..<80 where contrast(page, x.luminance) < target {
            x = lighten ? RGB(r: 1 - (1 - x.r) * 0.95, g: 1 - (1 - x.g) * 0.95, b: 1 - (1 - x.b) * 0.95)
                        : RGB(r: x.r * 0.95, g: x.g * 0.95, b: x.b * 0.95)
        }
        return x
    }
    static func color(_ x: RGB) -> Color { Color(red: x.r, green: x.g, blue: x.b) }

    /// One perceptual lightness for coloured playback text. White uses onColor.
    static let playbackTextLightness: Double = 0.92

    static func uniformPlaybackInk(_ c: RGB) -> RGB {
        guard c.chroma > 0.0001 else { return c }
        func linear(_ v: CGFloat) -> Double {
            let x = Double(v)
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }
        let r = linear(c.r), g = linear(c.g), b = linear(c.b)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let labA = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let labB = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s

        // Scale a/b together to reduce chroma without rotating the hue.
        // Lightness remains fixed even when a vivid colour exceeds sRGB.
        func candidate(_ chromaScale: Double) -> SIMD3<Double> {
            let a = labA * chromaScale, b = labB * chromaScale
            let l = playbackTextLightness + 0.3963377774 * a + 0.2158037573 * b
            let m = playbackTextLightness - 0.1055613458 * a - 0.0638541728 * b
            let s = playbackTextLightness - 0.0894841775 * a - 1.2914855480 * b
            let l3 = l * l * l, m3 = m * m * m, s3 = s * s * s
            return SIMD3(4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
                         -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
                         -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3)
        }
        func inGamut(_ rgb: SIMD3<Double>) -> Bool {
            rgb.min() >= 0 && rgb.max() <= 1
        }
        var result = candidate(1)
        if !inGamut(result) {
            var low = 0.0, high = 1.0
            for _ in 0..<20 {
                let mid = (low + high) / 2
                if inGamut(candidate(mid)) { low = mid } else { high = mid }
            }
            result = candidate(low)
        }
        func encoded(_ v: Double) -> CGFloat {
            let x = min(max(v, 0), 1)
            return CGFloat(x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055)
        }
        return RGB(r: encoded(result.x), g: encoded(result.y), b: encoded(result.z))
    }

    /// 489: lift toward white (hue kept), cap chroma so it stays soft on the
    /// gaussian blur, then lighten only until contrast vs the dark page is ≥ 4.5:1.
    static func liftForBlurredBackdrop(_ c: RGB, page: CGFloat) -> RGB {
        let lifted = RGB(r: c.r + (1 - c.r) * 0.45,
                         g: c.g + (1 - c.g) * 0.45,
                         b: c.b + (1 - c.b) * 0.45)
        return readable(capChroma(lifted, max: 0.55), page: page)
    }

    static func capChroma(_ c: RGB, max: CGFloat) -> RGB {
        let ch = c.chroma
        guard ch > max, ch > 0 else { return c }
        let k = max / ch
        let m = (c.r + c.g + c.b) / 3
        return RGB(r: m + (c.r - m) * k, g: m + (c.g - m) * k, b: m + (c.b - m) * k)
    }
    /// t467u: smallest opacity ≥ base at which `ink` over the page reaches `target`
    static func minOpacity(_ ink: RGB, base: Double, page: CGFloat, target: CGFloat) -> Double {
        let g = gray(luminance: page)
        var a = base
        while a < 1, contrast(page, blend(ink, CGFloat(a), over: g).luminance) < target { a += 0.01 }
        return min(a, 1)
    }

    static func fromArtwork(_ a: Artwork) -> (RGB?, String) {
        let fields: [(String, CGColor?)] = [("backgroundColor", a.backgroundColor), ("primaryTextColor", a.primaryTextColor),
                                            ("secondaryTextColor", a.secondaryTextColor), ("tertiaryTextColor", a.tertiaryTextColor),
                                            ("quaternaryTextColor", a.quaternaryTextColor)]
        let cands = fields.compactMap { f -> (String, RGB)? in RGB(f.1).map { (f.0, $0) } }
        guard !cands.isEmpty else { return (nil, "no-artwork-colors") }
        let ok = cands.filter { $0.1.chroma >= minChroma && $0.1.luminance < 0.85 }
        guard let best = ok.max(by: { $0.1.chroma < $1.1.chroma }) else { return (nil, "neutral→black") }
        return (readable(best.1), best.0)
    }

    /// The actual square cover, sampled off the main thread. Hue buckets keep
    /// a coloured accent from losing to a large white border or a soft gradient.
    /// A small neutral tolerance rejects JPEG noise, not muted/pastel artwork.
    static func fromCoverPixels(_ image: CGImage) -> RGB? {
        let n = 48
        let side = min(image.width, image.height)
        let crop = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2,
                          width: side, height: side)
        let cover = image.cropping(to: crop) ?? image
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        guard let context = CGContext(data: &pixels, width: n, height: n, bitsPerComponent: 8,
                                      bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cover, in: CGRect(x: 0, y: 0, width: n, height: n))
        var bins = [Int: (count: Int, weight: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)]()
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = CGFloat(pixels[i + 3]) / 255
            guard alpha >= 0.5 else { continue }
            let c = RGB(r: CGFloat(pixels[i]) / (255 * alpha),
                        g: CGFloat(pixels[i + 1]) / (255 * alpha),
                        b: CGFloat(pixels[i + 2]) / (255 * alpha))
            let high = max(c.r, c.g, c.b), chroma = c.chroma
            guard chroma >= 0.025 else { continue }
            let sector: CGFloat
            if high == c.r { sector = (c.g - c.b) / chroma }
            else if high == c.g { sector = 2 + (c.b - c.r) / chroma }
            else { sector = 4 + (c.r - c.g) / chroma }
            let hue = (sector + 6).truncatingRemainder(dividingBy: 6)
            let key = min(11, Int(hue * 2))
            let weight = chroma * chroma
            var bin = bins[key] ?? (0, 0, 0, 0, 0)
            bin.count += 1
            bin.weight += weight
            bin.r += c.r * weight; bin.g += c.g * weight; bin.b += c.b * weight
            bins[key] = bin
        }
        // At least 0.5% of the cover; isolated compression specks are not a palette.
        guard let best = bins.values.filter({ $0.count >= max(2, n * n / 200) })
            .max(by: { $0.weight < $1.weight }) else { return nil }
        return RGB(r: best.r / best.weight, g: best.g / best.weight, b: best.b / best.weight)
    }

    /// 位图兜底：40×40，量化到 4bit/通道，按「出现次数 × 色度²」取最佳色块的平均色
    static func fromImage(_ img: UIImage?) -> (RGB?, String) {
        guard let cg = img?.cgImage else { return (nil, "no-image") }
        let n = 40
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return (nil, "ctx") }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var buckets: [Int: (count: Int, r: CGFloat, g: CGFloat, b: CGFloat)] = [:]
        for i in stride(from: 0, to: px.count, by: 4) {
            let c = RGB(r: CGFloat(px[i]) / 255, g: CGFloat(px[i + 1]) / 255, b: CGFloat(px[i + 2]) / 255)
            guard c.chroma >= minChroma, c.luminance < 0.85, c.luminance > 0.01 else { continue }
            let k = (Int(px[i]) >> 4) << 8 | (Int(px[i + 1]) >> 4) << 4 | (Int(px[i + 2]) >> 4)
            var e = buckets[k] ?? (0, 0, 0, 0); e.count += 1; e.r += c.r; e.g += c.g; e.b += c.b; buckets[k] = e
        }
        let minCount = n * n / 50   // 至少占 2%
        let best = buckets.values.filter { $0.count >= minCount }.max { a, b in
            let ca = RGB(r: a.r / CGFloat(a.count), g: a.g / CGFloat(a.count), b: a.b / CGFloat(a.count))
            let cb = RGB(r: b.r / CGFloat(b.count), g: b.g / CGFloat(b.count), b: b.b / CGFloat(b.count))
            return CGFloat(a.count) * ca.chroma * ca.chroma < CGFloat(b.count) * cb.chroma * cb.chroma
        }
        guard let best else { return (nil, "pixels-neutral→black") }
        let c = RGB(r: best.r / CGFloat(best.count), g: best.g / CGFloat(best.count), b: best.b / CGFloat(best.count))
        return (readable(c), "pixels")
    }
}

/// After the lyrics flip finishes: tuck the case into the top-right corner (tilted, partly off-screen) and shrink
/// the VStack slot so the lyrics panel gains height. Applied only once the flip has settled; flipped back / close
/// restore the rest layout. Values are visual (not user-measured): ~40% of the case stays on-screen.
/// dy −84 / slot 80 (was −64 / 100): the parked case sits a bit higher and the lyrics start 20 pt sooner, without
/// changing the 22° tilt or the 40% on-screen crop. Close first animates back to rest + flips to the front.
enum LyricsCoverPark {
    static let turn: Double = 22
    static let visibleRatio: CGFloat = 0.40
    static let dy: CGFloat = -90
    static let slotHeight: CGFloat = 80
    static let moveDuration: Double = 0.55
    static let move = Animation.spring(duration: moveDuration, bounce: 0.06)
    static func dx(_ pageWidth: CGFloat) -> CGFloat {
        let restLeft = (pageWidth - DS.sleeve) / 2
        let onScreen = DS.sleeve * visibleRatio
        return (pageWidth - onScreen) - restLeft
    }
    struct Effect: ViewModifier {
        let active: Bool
        let pageWidth: CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        func body(content: Content) -> some View {
            content
                .rotationEffect(.degrees(active ? turn : 0))
                .offset(x: active ? dx(pageWidth) : 0, y: active ? dy : 0)
                .frame(height: active ? slotHeight : DS.sleeve, alignment: .top)
                // 397: keep the park spring attached to the effect so a later layout
                // pass cannot drop a one-shot withAnimation. dy / move curve unchanged.
                .animation(reduceMotion ? nil : LyricsCoverPark.move, value: active)
        }
    }
}

/// Hit region for the parked (and only the parked) detail case: the jewel-case rounded rect inside the 306 pt slot,
/// not the slot itself. Park rotation / offset are applied outside, so this shape stays aligned with what's visible.
struct JewelCaseHitShape: Shape {
    func path(in _: CGRect) -> Path {
        let r = JewelCase.detailCaseRect.insetBy(dx: -4, dy: -4)
        return Path(roundedRect: r, cornerRadius: JewelCase.detailCaseCorner)
    }
}

enum Lyrics {
    /// 294: CD back into the sleeve before the flip to lyrics = the pull-out timing (spring 0.36, damping 1.0, ≈0.4s)
    static let retractToLyrics: Double = 0.40
    static let merge: Double = 0.45        // t245u：0.3 → 0.45（×1.5）；t162u：封套与唱片向中间合拢：spring 0.3s，bounce 0
    static let flip: Double = 0.5          // 封套 Y 轴翻转：spring 0.5s，bounce 0
    static let fadeOut: Double = 0.2       // 曲目表淡出
    static let fadeIn: Double = 0.25       // 歌词淡入
    /// Every song replacement on the lyrics side uses the same outgoing/incoming opacity crossfade.
    static let songChangeFade: Double = 0.20
    static let fadeInDelay: Double = 0.1   // t287u：0.45 → 0.1（歌词不再等合拢结束才淡入；淡入 0.25s 不变）。原：merge // t245u：随合拢时长 0.3 → 0.45；t162u：歌词在翻转阶段（合拢 0.3s 之后）淡入
    static let anchor = UnitPoint(x: 0.5, y: 0.20)   // 当前行贴近标题下方的连续渐隐带
    static let lineGap: CGFloat = 28      // t289u：24 → 28pt；t248u：16 → 24pt
    // t240u：Apple Music 风格
    /// 歌词字号（标准 22 / 大 26pt）。
    static var fontSize: CGFloat { LyricsFontSize.current.points }
    static let activeScale: CGFloat = 1.12
    static let dimOpacity: Double = 0.42     // 非当前行（t243u：0.35 → 0.42，6–8 行可读）
    static let unsungOpacity: Double = 0.5   // 当前行未唱部分
    static let scroll = Animation.spring(duration: 0.45, bounce: 0)   // 阻尼 ease-out
    /// t269u: manual lyrics scrolling
    static let barSlide: Double = 0.35        // time bar out / back spring
    static let fling: Double = 0.6            // finger-up deceleration spring
    static let barDirThreshold: CGFloat = 8   // t280u: finger travel before the bar hides / shows
    static let manualOpacity: Double = 0.75   // non-current lines while scrolling by hand
    /// t467u: per-theme values (≥ the bases above), raised just enough for 3:1 on the current page
    static var dimOpacityLive: Double = dimOpacity
    static var unsungOpacityLive: Double = unsungOpacity
    static var manualOpacityLive: Double = manualOpacity
    static let idleReturn: Double = 5         // t302u/t303u: the one knob — no touch for this long after the finger lifts → auto-follow resumes
    /// t252u：换行上滚时，离当前行越远的行越晚起步（每步 28ms，最多 100ms）——瀑布式延迟，不是整块硬滚
    static let staggerStep: Double = 0.028
    static let staggerMax: Double = 0.100
    static func staggerDelay(_ distance: Int) -> Double {
        min(staggerMax, Double(max(0, distance)) * staggerStep)
    }
    /// 未量到高度时，按当前字号估算行高。
    static var estimatedLineH: CGFloat { (32 * fontSize / 22).rounded() }   // t289u：22pt 粗体单行 ≈ 30
    /// 两侧平分放大余量：当前行居中放大后仍不出界，且换行位置与非当前行一致（不重排）
    static let scaleRoom: CGFloat = 44    // t248u：40 → 44。与字号无关：行宽 w = 内容宽 − 44，1.12w ≤ 内容宽 需 44 ≥ 0.107 × 内容宽（≈362pt → 39pt），22pt 仍不裁切
    /// t243u：非当前行模糊 1.5 / 2 / 2.5pt（最多 2.5）
    /// t247u：再降 → 0.6 / 0.9 / 1.2pt（最多 1.2）
    static func blur(distance d: Int) -> CGFloat { d <= 0 ? 0 : min(1.2, 0.6 + CGFloat(d - 1) * 0.3) }
    /// t244u：当前行 1.0 → 1.12 弹性放大（上一行同一弹簧缩回），明显可见的小回弹
    static let scaleSpring = Animation.spring(duration: 0.55, bounce: 0.3)
    /// t244u / t253u：已唱字上浮；带轻微过冲曲线（bounce≈0.2），不要阴影（阴影会让浮动和字形对不齐）
    static let lift: CGFloat = 2.5
    /// 上浮进度曲线：easeOut + 轻微过冲，再落回 1（灵动，不橡皮筋）
    static func liftProgress(_ k: Double) -> CGFloat {
        let t = max(0, min(1, k))
        let e = 1 - pow(1 - t, 3)                    // easeOut
        let bounce = 0.20
        let over = e + bounce * sin(.pi * e) * (1 - e) // 中后段略过冲再回落
        return CGFloat(over)
    }
    static var font: Font { .system(size: fontSize, weight: .bold) }
    static let topInset: CGFloat = LyricsTopFade.height * 0.55   // t231u：首行落在顶部模糊带之下，可读；上方溶开
    static let topViewportFade: CGFloat = 72
    static let bottomGap: CGFloat = 24     // t175u：最后一行底 → 时间条顶 = 24pt
}

/// t292u: lyrics font size setting (UserDefaults "lyricsFontSize")
enum LyricsFontSize: Int, CaseIterable, Identifiable {
    case standard = 1, large = 2
    static let key = "lyricsFontSize"
    var id: Int { rawValue }
    var points: CGFloat { self == .large ? 26 : 22 }
    var title: String { self == .large ? L("大") : L("标准") }
    static var current: LyricsFontSize {
        // A previous small preset (0) now uses the standard size.
        (UserDefaults.standard.object(forKey: key) as? Int).flatMap(LyricsFontSize.init(rawValue:)) ?? .standard
    }
}

/// 同步提供首帧缓存；后台数据仓库负责合并请求、磁盘缓存与失败重试。
@MainActor
final class LyricsStore {
    static let shared = LyricsStore()
    static let maxConcurrent = 3
    private var memory: [String: LyricsCacheEntry] = [:]
    private var memoryGeneration: UInt64 = 0
    private var upgradeObserver: NSObjectProtocol?
    func clearMemory() { memoryGeneration &+= 1; memory = [:] }
    /// t309u: a NetEase YRC answer that arrived after line-level lyrics replaces the in-memory entry
    private init() {
        upgradeObserver = NotificationCenter.default.addObserver(forName: LyricsRepository.upgraded, object: nil,
                                                                 queue: .main) { note in
            guard let info = note.userInfo, let title = info["title"] as? String, let artist = info["artist"] as? String,
                  let data = info["entry"] as? Data,
                  let entry = try? JSONDecoder().decode(LyricsCacheEntry.self, from: data) else { return }
            let d = info["duration"] as? Double
            let album = info["album"] as? String
            MainActor.assumeIsolated {
                LyricsStore.shared.memory[LyricsStore.shared.keys(title, artist, album: album,
                                                                    duration: d.flatMap { $0 > 0 ? $0 : nil })[0]] = entry
            }
        }
    }
    /// 统计（用于日志）
    private(set) var stats = (requested: 0, cached: 0, fetched: 0, found: 0, notFound: 0, failed: 0)

    /// t287u: whole seconds, plus ±1s neighbours on lookup (library vs catalog copies differ by fractions of a second)
    private func keys(_ title: String, _ artist: String, album: String?, duration: Double?) -> [String] {
        // 首帧同步读取只做轻量字符串处理；搜索用的简繁转换交给后台仓库。
        let albumKey = LyricsQuery.albumIdentity(album)
        let head = title.lowercased() + "\u{1F}" + artist.lowercased() + "\u{1F}"
            + (albumKey.isEmpty ? "album:unknown" : "album:" + albumKey) + "\u{1F}"
        return LyricsQuery.durationBuckets(duration).map { head + $0 }
    }

    /// 同步查内存（歌词面板第一帧直接用，命中就不出现 loading）
    func peek(_ title: String, _ artist: String, album: String?, duration: Double?) -> LyricsResult? {
        peekFetch(title, artist, album: album, duration: duration)?.result
    }

    /// Keeps lyric provenance available to line-tap diagnostics without delaying the first rendered frame.
    func peekFetch(_ title: String, _ artist: String, album: String?, duration: Double?) -> LyricsFetch? {
        for key in keys(title, artist, album: album, duration: duration) {
            if let entry = memory[key] {
                if entry.valid(at: Date()) { return entry.value }
                memory[key] = nil
            }
        }
        return nil
    }

    /// foreground = the lyrics panel is waiting on it (never queues behind prefetch)
    func lyrics(title: String, artist: String, album: String?, duration: Double?,
                foreground: Bool = true) async throws -> LyricsResult {
        (try await lyricsFetch(title: title, artist: artist, album: album, duration: duration,
                               foreground: foreground)).result
    }

    /// Foreground lookup that preserves the selected source and record ID for playback diagnostics.
    func lyricsFetch(title: String, artist: String, album: String?, duration: Double?,
                     foreground: Bool = true) async throws -> LyricsFetch {
        let query = LyricsQuery(title: title, artist: artist, album: album, duration: duration)
        stats.requested += 1
        if let hit = peekFetch(title, artist, album: album, duration: duration) { stats.cached += 1; return hit }
        let generation = memoryGeneration
        do {
            let entry = try await LyricsRepository.shared.loadEntry(query, foreground: foreground)
            guard generation == memoryGeneration else { throw CancellationError() }
            memory[keys(title, artist, album: album, duration: duration)[0]] = entry
            stats.fetched += 1
            if entry.value.isFound { stats.found += 1 } else { stats.notFound += 1 }
            return entry.value
        } catch {
            stats.failed += 1
            throw error
        }
    }

    /// t169u：后台预取（已缓存的跳过，最多 3 个并发）；列表顺序 = 优先级
    func prefetch(_ songs: [Song], reason: String) {
        let todo = songs.filter { peek($0.title, $0.artistName, album: $0.albumTitle, duration: $0.duration) == nil }
        guard !todo.isEmpty else { return }
        let skipped = songs.count - todo.count
        Task(priority: .utility) { @MainActor in
            var next = 0
            await withTaskGroup(of: Void.self) { group in
                func add() {
                    guard next < todo.count else { return }
                    let s = todo[next]; next += 1
                    group.addTask { @MainActor in
                        _ = try? await LyricsStore.shared.lyrics(title: s.title, artist: s.artistName,
                                                                album: s.albumTitle, duration: s.duration,
                                                                foreground: false)
                    }
                }
                for _ in 0..<Self.maxConcurrent { add() }
                while await group.next() != nil { add() }
            }
            let st = stats
            print("[t169u] prefetch \(reason): \(todo.count) queued, \(skipped) already cached | total requested \(st.requested), memory hits \(st.cached), loaded \(st.fetched) (found \(st.found), none \(st.notFound)), failed \(st.failed)")
        }
    }

}

/// A blank touch owns dismissal for its entire lifetime; a lyric touch never joins it.
/// Opt-in, bounded geometry evidence only. Absent from Release; no media or song metadata.
@MainActor
enum DetailPullDiagnostics {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("--detail-pull-diagnostics")
    private static var active = false
    private static var events = 0
    private static var writes = 0
    private static var probes = 0
    private static var baseline: [String: String] = [:]
    static func begin(_ source: String) {
        guard enabled else { return }
        active = true; events = 0; writes = 0; probes = 0
        print("[DetailPull] begin \(source) baseline=\(baseline)")
    }
    static func event(dx: CGFloat, dy: CGFloat, allowed: Bool, accepted: Bool?,
                      busy: Bool = false, landed: Bool = true, lyrics: Bool = false,
                      pending: Bool = false, closing: Bool = false,
                      edge: Bool = false, sheetAllowed: Bool = true) {
        guard enabled, active, events < 10 else { return }
        events += 1
        print("[DetailPull] event \(events) dx=\(dx) dy=\(dy) allowed=\(allowed) prior=\(String(describing: accepted)) busy=\(busy) landed=\(landed) lyrics=\(lyrics) pending=\(pending) closing=\(closing) edge=\(edge) sheetAllowed=\(sheetAllowed)")
    }
    static func write(dy: CGFloat, sheet: Bool, chrome: Bool) {
        guard enabled, active, writes < 10 else { return }
        writes += 1
        print("[DetailPull] write \(writes) y=\(dy) sheet=\(sheet) chrome=\(chrome)")
    }
    static func geometry(_ label: String, frame: CGRect, top: CGFloat, bottom: CGFloat) {
        guard enabled else { return }
        let value = "frame=\(frame) safeTop=\(top) safeBottom=\(bottom)"
        baseline[label] = value
        guard active, probes < 24 else { return }
        probes += 1
        print("[DetailPull] geometry \(label) \(value)")
    }
    static func end() {
        guard enabled else { return }
        if active { print("[DetailPull] end") }
        active = false
    }
    #else
    @inline(__always) static func write(dy: CGFloat, sheet: Bool, chrome: Bool) {}
    @inline(__always) static func end() {}
    #endif
}

struct DetailPullGeometryProbe: ViewModifier {
    let label: String
    #if DEBUG
    private struct Sample: Equatable { var frame: CGRect; var top: CGFloat; var bottom: CGFloat }
    #endif
    @ViewBuilder func body(content: Content) -> some View {
        #if DEBUG
        if DetailPullDiagnostics.enabled {
            content.onGeometryChange(for: Sample.self) { g in
                Sample(frame: g.frame(in: .global), top: g.safeAreaInsets.top, bottom: g.safeAreaInsets.bottom)
            } action: { sample in
                DetailPullDiagnostics.geometry(label, frame: sample.frame, top: sample.top, bottom: sample.bottom)
            }
        } else { content }
        #else
        content
        #endif
    }
}

/// A touch rejected at its start (or invalidated midway) cannot be accepted later.
struct DetailPullEligibility {
    private(set) var accepted: Bool?
    mutating func accepts(_ allowed: Bool) -> Bool {
        if accepted == nil || !allowed { accepted = allowed }
        return accepted == true
    }
    mutating func reset() { accepted = nil }
}

struct LyricsBlankPullState {
    private var eligibility = DetailPullEligibility()
    private enum Axis { case undecided, rejected, downward }
    private var axis = Axis.undecided
    private var height: CGFloat = 0
    var isDragging: Bool { axis == .downward }
    var hasTouch: Bool { eligibility.accepted != nil }

    mutating func update(translation: CGSize, enabled: Bool) -> CGFloat? {
        // Touch-down is not a direction; otherwise a zero-distance recognizer
        // permanently rejects the pull before its first nonzero sample.
        guard eligibility.accepts(enabled) else { axis = .rejected; return nil }
        if translation == .zero {
            guard isDragging else { return nil }
            height = 0
            return 0
        }
        if axis == .undecided {
            if translation.height > 0 && translation.height > abs(translation.width) * 1.15 {
                axis = .downward
            } else if translation.height < 0 || abs(translation.width) >= 10 {
                axis = .rejected
            }
        }
        guard isDragging else { return nil }
        height = max(0, translation.height)
        return height
    }

    mutating func finish(predictedHeight: CGFloat) -> Bool? {
        defer { axis = .undecided; height = 0; eligibility.reset() }
        guard isDragging else { return nil }
        return height > 100 || predictedHeight > 250
    }

    mutating func invalidate() -> Bool {
        let wasDragging = isDragging
        _ = eligibility.accepts(false)
        axis = .rejected
        height = 0
        return wasDragging
    }

    mutating func cancel() -> Bool {
        let wasDragging = isDragging
        axis = .undecided
        height = 0
        eligibility.reset()
        return wasDragging
    }
}

private struct LyricTouchBoundsKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

private struct LyricsBlankHitShape: Shape {
    let textFrames: [CGRect]
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        for frame in textFrames {
            let protected = frame.insetBy(dx: -6, dy: -4).intersection(rect)
            if !protected.isNull { path = path.subtracting(Path(protected)) }
        }
        return path
    }
    static func isBlank(_ point: CGPoint, bounds: CGRect, textFrames: [CGRect]) -> Bool {
        bounds.contains(point) && !textFrames.contains {
            $0.insetBy(dx: -6, dy: -4).contains(point)
        }
    }
}

private struct LyricsBlankPullArea: View {
    let textFrames: [CGRect]
    let enabled: Bool
    var onPull: (CGFloat) -> Void
    var onCancel: () -> Void
    var onClose: () -> Void
    @State private var pull = LyricsBlankPullState()
    @GestureState private var live = false

    var body: some View {
        Color.clear
            .contentShape(LyricsBlankHitShape(textFrames: textFrames), eoFill: true)
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .global)
                    .updating($live) { _, live, _ in live = true }
                    .onChanged { value in
                        #if DEBUG
                        if !pull.hasTouch { DetailPullDiagnostics.begin("lyricsBlank") }
                        DetailPullDiagnostics.event(dx: value.translation.width, dy: value.translation.height,
                            allowed: enabled, accepted: nil)
                        #endif
                        let wasDragging = pull.isDragging
                        if let dy = pull.update(translation: value.translation, enabled: enabled) {
                            onPull(dy)
                        } else if wasDragging && !pull.isDragging {
                            onCancel()
                        }
                    }
                    .onEnded { value in
                        defer { DetailPullDiagnostics.end() }
                        guard let dismiss = pull.finish(predictedHeight: value.predictedEndTranslation.height) else { return }
                        if enabled && dismiss { onClose() } else { onCancel() }
                    },
                including: .all
            )
            .onChange(of: live) { _, live in
                if !live {
                    if pull.cancel() { onCancel() }
                    DetailPullDiagnostics.end()
                }
            }
            .onChange(of: enabled) { _, enabled in
                if !enabled && pull.invalidate() { onCancel() }
            }
            .onDisappear { if pull.cancel() { onCancel() } }
            .allowsHitTesting(enabled)
            .accessibilityHidden(true)
    }
}

/// 歌词面板：统一 16pt；普通行和逐字填色使用相同字体与居中排版。
struct LyricsPanel: View {
    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var timeline: PlaybackTimeline
    @Environment(\.detailTheme) private var theme
    let song: Song
    let songs: [Song]
    let collection: MusicCollection
    let albumTitle: String
    let fromCatalog: Bool
    var onPlayedAlbum: (MusicCollection) -> Void = { _ in }
    /// t247u：歌词区向上延伸到封面下缘的高度（内容顶部留白 + alpha 渐变带同步加高）
    var topExtend: CGFloat = 0
    var blankPullEnabled = false
    var onBlankPull: (CGFloat) -> Void = { _ in }
    var onBlankPullCancel: () -> Void = {}
    var onBlankPullClose: () -> Void = {}
    var onManual: (Bool) -> Void = { _ in }
    // t269u: manual scroll state (offset added on top of the cascading followY)
    @State private var manualY: CGFloat = 0
    @State private var manual = false
    @State private var dragging = false
    @State private var dragBase: CGFloat = 0
    /// 342: true while the manual drag is live; resets by itself when the system CANCELS the drag (no onEnded then)
    @GestureState private var dragLive = false
    /// t280u: bar visibility follows finger direction (up = hide, down = show), 8pt hysteresis
    @State private var barHidden = false
    @State private var dirRef: CGFloat = 0
    @State private var loadedFetch: LyricsFetch?
    @State private var loadedID: MusicItemID?
    @State private var loadFailed = false
    @State private var retryID = UUID()
    @State private var seekGeneration = 0
    @State private var tappedLine: TappedLine?
    /// 播放时钟 0.25s 一跳：记下最近一次的位置与时刻，帧间按真实时间外推
    @State private var anchorPos: Double = 0
    @State private var anchorDate = Date()
    /// t297u: bumped by a timer at the next line boundary (between the 4 Hz clock samples)
    @State private var boundaryTick = 0
    @State private var lineHold = LineHold()
    /// t302u: bumped by every touch-down / lift; an idle return only fires if it is unchanged Lyrics.idleReturn after the lift
    @State private var idleToken = 0
    /// t252u：自绘跟随偏移（替代 ScrollViewReader.scrollTo 的整块硬滚）；各行用不同 delay 追同一目标 → 瀑布延迟
    @State private var followY: CGFloat = 0
    @State private var lineHeights: [Int: CGFloat] = [:]
    @State private var viewportH: CGFloat = 0
    @State private var followRecovery = LyricsFollowRecovery()
    /// A replacement group remains hidden until its own current-line layout is committed.
    @State private var contentReadiness = LyricsContentReadiness()
    /// The outgoing song owns this immutable view snapshot until its opacity transition has completed.
    @State private var exitState = LyricsExitState()
    @State private var lastVisibleFocus = 0
    @Environment(\.scenePhase) private var scenePhase
    private var canAnimateFollow: Bool {
        scenePhase == .active && followRecovery.allowsAnimation
    }

    private func lineEnd(_ lines: [LyricLine], _ i: Int) -> Double {
        let start = lines[i].time
        let next = i + 1 < lines.count ? lines[i + 1].time : start + Karaoke.maxLine
        return start + max(0.3, min(Karaoke.maxLine, next - start))
    }

    static var emptyText: some View { EmptyLyrics() }
    struct EmptyLyrics: View {
        @Environment(\.detailTheme) private var theme
        var body: some View {
        Text(L("暂无歌词"))
            .font(.system(size: 14))   // 310: 17 → 14pt, same as every empty state; t249u：空状态固定 regular（不跟歌词字号）
            .foregroundStyle(theme.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 80)
        }
    }

    /// 342: an instrumental placeholder cached before 342 ("纯音乐，请欣赏" as a synced line) shows the no-lyrics state
    private static func display(_ r: LyricsResult?) -> LyricsResult? {
        switch r {
        case .synced(let lines)? where InstrumentalLyrics.isPlaceholder(lines.map(\.text)): return LyricsResult.none
        case .plain(let text)? where InstrumentalLyrics.isPlaceholder(text.components(separatedBy: .newlines)): return LyricsResult.none
        default: return r
        }
    }

    private var lyricFetch: LyricsFetch? {
        if loadedID == song.id { return loadedFetch }
        return LyricsStore.shared.peekFetch(song.title, song.artistName, album: song.albumTitle ?? albumTitle,
                                            duration: song.duration)
    }

    var body: some View {
        Group {
            switch Self.display(lyricFetch?.result) {
            case .synced(let lines)?:
                synced(lines)
                    .opacity(contentReadiness.isVisible ? 1 : 0)
            case .plain(let text)?:
                ScrollView(showsIndicators: false) {
                    Text(text)
                        .font(Lyrics.font)
                        .foregroundStyle(theme.ink.opacity(0.85))
                        .lineSpacing(Lyrics.lineGap)
                        .multilineTextAlignment(.center)
                        .anchorPreference(key: LyricTouchBoundsKey.self, value: .bounds) { [$0] }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, DS.contentInset)
                        .padding(.top, Lyrics.topInset + topExtend)
                        .padding(.bottom, Lyrics.bottomGap)
                }
                .opacity(contentReadiness.isVisible ? 1 : 0)
            case .none?:
                Self.emptyText
                    .opacity(contentReadiness.isVisible ? 1 : 0)
            case nil:
                if loadedID == song.id && loadFailed {
                    Button {
                        _ = contentReadiness.begin()
                        loadFailed = false
                        loadedFetch = nil
                        retryID = UUID()
                    } label: {
                        Text(L("歌词加载失败\n点击重试。"))
                            .font(.system(size: 14))   // 310: match the 14pt empty state
                            .foregroundStyle(theme.dim)
                            .anchorPreference(key: LyricTouchBoundsKey.self, value: .bounds) { [$0] }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 80)
                    .opacity(contentReadiness.isVisible ? 1 : 0)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, 80)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlayPreferenceValue(LyricTouchBoundsKey.self) { anchors in
            GeometryReader { geometry in
                LyricsBlankPullArea(textFrames: anchors.map { geometry[$0] },
                                    enabled: blankPullEnabled && exitState.snapshot == nil,
                                    onPull: onBlankPull, onCancel: onBlankPullCancel,
                                    onClose: onBlankPullClose)
            }
        }
        .modifier(LyricsViewportMask(height: Lyrics.topViewportFade))
        // t401u: anchor at the sample's read time (was Date() at delivery / appearance → up to one 250ms sample late,
        // then a forward correction at the next sample)
        .onChange(of: timeline.position) { _, p in
            guard exitState.snapshot == nil else { return }
            // A queued pre-resume sample must not overwrite the fresh player read.
            guard timeline.sampledAt >= anchorDate else { return }
            anchorPos = p
            anchorDate = timeline.sampledAt
            if let tappedLine, p >= tappedLine.end { self.tappedLine = nil }
        }
        .onAppear { readPlaybackAnchor() }
        .onDisappear { suspendFollow() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { beginFollowRecovery() }
            else { suspendFollow() }
        }
        // t401u: play / pause re-anchors on a fresh player read. While paused the sample doesn't change, so on resume the
        // old anchorDate made the extrapolation jump straight to the 0.5s cap until the next sample (lyrics +0.5s early).
        .onChange(of: music.isPlaying) { _, _ in
            guard exitState.snapshot == nil else { return }
            readPlaybackAnchor()
        }
        // t319u: new track → old lyrics cleared at once, clock re-anchored; the .task below restarts (old one cancelled)
        .onChange(of: song.id) { _, _ in
            loadedFetch = nil; loadedID = nil; loadFailed = false
            lineHeights = [:]
            _ = contentReadiness.begin()
            beginFollowRecovery()
        }
        .task(id: "\(song.id.rawValue):\(retryID)") {
            let requestID = song.id
            loadFailed = false
            LyricsTrace.log("panel task \(song.title)")
            if FlipProbe.fakeLyrics {   // 350: simulator probe — a long synced lyric (demo tracks have none)
                loadedFetch = LyricsFetch(
                    result: .synced((0..<90).map { LyricLine(id: $0, time: Double($0) * 2.5, text: "第\($0)行 测试歌词 这是一行比较长的歌词用来测量") }),
                    source: "debug", recordID: nil, matchedDuration: song.duration
                )
                loadedID = requestID; return
            }
            if let hit = LyricsStore.shared.peekFetch(song.title, song.artistName, album: song.albumTitle ?? albumTitle,
                                                       duration: song.duration) {
                LyricsTrace.log("panel peek HIT \(song.title) → \(LyricsTrace.kind(hit.result))")
                present(fetch: hit, for: requestID)
                return
            }
            do {
                let fetch = try await LyricsStore.shared.lyricsFetch(title: song.title, artist: song.artistName,
                                                                      album: song.albumTitle ?? albumTitle,
                                                                      duration: song.duration)
                guard !Task.isCancelled else { return }
                LyricsTrace.log("panel result \(song.title) → \(LyricsTrace.kind(fetch.result)) source=\(fetch.source) recordID=\(fetch.recordID ?? "nil")")
                present(fetch: fetch, for: requestID)
            } catch {
                guard !Task.isCancelled else { return }
                LyricsTrace.log("panel FAILED \(song.title): \(error.localizedDescription)")
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    loadedFetch = nil
                    loadedID = requestID
                    loadFailed = true
                }
                revealStaticContent()
            }
        }
    }

    private func present(fetch: LyricsFetch, for requestID: MusicItemID) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            loadedFetch = fetch
            loadedID = requestID
        }
        if case .synced = Self.display(fetch.result) { return }
        revealStaticContent()
    }

    private func revealStaticContent() {
        let contentGeneration = contentReadiness.generation
        Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                FrameRamp.nextFrame { continuation.resume() }
            }
            guard !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                _ = contentReadiness.reveal(contentGeneration)
            }
        }
    }

    /// t297u: the line switch uses the extrapolated clock (not the raw 4 Hz sample) + `switchLead`;
    /// `boundaryTick` re-renders exactly at the next line's boundary between samples.
    private func currentIndex(_ lines: [LyricLine]) -> Int {
        guard music.isCurrent(song) else { return -1 }
        _ = boundaryTick
        let base = LyricsTiming.legacy ? timeline.position
            : LyricsTiming.playbackTime(anchorPos: anchorPos, anchorDate: anchorDate, at: Date(), playing: music.isPlaying)
        let t = base + LyricsTiming.switchLead
        guard let first = lines.first, t >= first.time else { return -1 }
        var lo = 0, hi = lines.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if lines[mid].time <= t { lo = mid } else { hi = mid - 1 } }
        if let tappedLine, base < tappedLine.end { return tappedLine.id }
        return lineHold.monotonic(lo, time: t, song: song.id.rawValue)
    }

    private func focusIndex(_ lines: [LyricLine]) -> Int {
        let current = currentIndex(lines)
        return current < 0 && music.isCurrent(song) && !lines.isEmpty ? 0 : current
    }

    private func synced(_ lines: [LyricLine]) -> some View {
        let liveCurrent = currentIndex(lines)
        // t400u: before the first line starts (intro) the playing song had current = -1 → followY 0 (lines stacked from the
        // top inset), no scale, no blur; at the first timestamp everything switched at once and the lyrics jumped down.
        // `focus` pre-lays the intro exactly like "line 0 current, nothing sung yet": line 0 already at the 1/3 anchor,
        // enlarged (KaraokeLine at n = 0 → all glyphs at the unsung 0.5), the rest dimmed + blurred by distance.
        // When line 0's time arrives only the wipe starts. Timing (`current`) is unchanged.
        let liveFocus = liveCurrent < 0 && music.isCurrent(song) && !lines.isEmpty ? 0 : liveCurrent
        // The player is shared, but an exiting group must not adopt the next song's timeline or scroll position.
        let frozen = exitState.snapshot ?? (!music.isCurrent(song)
            ? LyricsExitState.Snapshot(focus: lastVisibleFocus, followY: followY)
            : nil)
        let current = frozen?.focus ?? liveCurrent
        let focus = frozen?.focus ?? liveFocus
        // During recovery every row shares its final displacement immediately. No per-row delayed animation
        // can replay the missed lines, even before onChange has reconciled followY.
        let renderedFollowY = frozen?.followY ?? (canAnimateFollow ? followY : followOffset(focus, lines: lines))
        return GeometryReader { geo in
            ZStack(alignment: .top) {
                VStack(alignment: .center, spacing: Lyrics.lineGap) {
                    ForEach(lines) { line in
                        let isCurrent = line.id == focus
                        let d = focus < 0 ? 0 : abs(line.id - focus)
                        Group {
                            if isCurrent {
                                KaraokeLine(line: line, end: lineEnd(lines, line.id),
                                            anchorPos: anchorPos, anchorDate: anchorDate,
                                            playing: frozen == nil && music.isPlaying && scenePhase == .active)
                                    .transition(.identity)
                            } else {
                                Text(line.text)
                                    .font(Lyrics.font)
                                    .foregroundStyle(theme.ink)
                                    .transition(.identity)
                            }
                        }
                        .lineSpacing(Lyrics.lineGap)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Lyrics.scaleRoom / 2)
                        .anchorPreference(key: LyricTouchBoundsKey.self, value: .bounds) { [$0] }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .background {
                            GeometryReader { g in
                                Color.clear.preference(key: LyricHeightKey.self,
                                                       value: [line.id: g.size.height])
                            }
                        }
                        // The hit region belongs to the text before its transforms. A shape outside the offsets
                        // stays at the layout position and can send a visible line's tap to an earlier lyric.
                        .contentShape(Rectangle())
                        .onTapGesture { seek(to: line, in: lines) }
                        .scaleEffect(isCurrent ? Lyrics.activeScale : 1, anchor: .center)
                        .animation(frozen == nil && canAnimateFollow ? Lyrics.scaleSpring : nil, value: isCurrent)
                        .opacity(isCurrent ? 1 : (manual ? Lyrics.manualOpacityLive : (focus < 0 ? Lyrics.unsungOpacityLive : Lyrics.dimOpacityLive)))
                        .blur(radius: manual ? 0 : Lyrics.blur(distance: d))
                        // t252u：同一 followY，离当前行越远 delay 越大 → 上滚时逐行迟一点跟上
                        .offset(y: renderedFollowY)
                        .animation(frozen == nil && canAnimateFollow ? Lyrics.scroll.delay(Lyrics.staggerDelay(d)) : nil, value: renderedFollowY)
                        .offset(y: manualY)
                    }
                }
                .padding(.horizontal, DS.contentInset)
                .padding(.top, Lyrics.topInset + topExtend)
                .padding(.bottom, Lyrics.bottomGap)
                .animation(frozen == nil && canAnimateFollow ? Lyrics.scroll : nil, value: focus)
                .frame(maxWidth: .infinity, alignment: .top)
                // Rebuild only the lyric rows to discard animations frozen mid-flight by scene suspension.
                .id(followRecovery.generation)
                .transaction { transaction in
                    if frozen != nil || !canAnimateFollow {
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
            .simultaneousGesture(manualDrag(lines))
            .allowsHitTesting(frozen == nil)
            .onDisappear { if barHidden { barHidden = false; onManual(false) } }
            // 342 (lyrics sometimes stop following): a drag the system cancels (another gesture — album swipe, edge
            // close — takes over, an alert, the app going inactive) never calls onEnded → `dragging` stayed true and the
            // idle return was never scheduled → the panel stayed in manual mode (no follow, no blur) until a track change
            .onChange(of: dragLive) { _, live in
                guard !live, dragging else { return }
                dragging = false
                idleToken &+= 1
                let token = idleToken
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(Lyrics.idleReturn))
                    guard token == idleToken, !dragging, canAnimateFollow else { return }
                    resumeFollow()
                }
            }
            .onAppear {
                lastVisibleFocus = focus
                LyricsTrace.log("synced view on screen (\(lines.count) lines)")
            }
            .onChange(of: music.currentSongID) { _, _ in
                guard !music.isCurrent(song) else { return }
                exitState.freeze(focus: lastVisibleFocus, followY: followY)
            }
            .task(id: "\(anchorDate.timeIntervalSince1970)-\(current)") {
                // t297u: wake exactly when the extrapolated clock crosses the next line's start
                guard frozen == nil, scenePhase == .active, !LyricsTiming.legacy, music.isPlaying,
                      music.isCurrent(song), current + 1 < lines.count else { return }
                let now = LyricsTiming.playbackTime(anchorPos: anchorPos, anchorDate: anchorDate, at: Date(), playing: true)
                let wait = lines[current + 1].time - (now + LyricsTiming.switchLead)
                guard wait > 0, wait < LyricsTiming.maxExtrapolate else { return }
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                boundaryTick &+= 1
            }
            .onChange(of: current) { _, i in
                guard frozen == nil else { return }
                lastVisibleFocus = i
                // t297u measurement (--log-lyrics): when the switch fires vs the line's timestamp, on the live player clock
                guard LyricsTrace.on, i >= 0, i < lines.count, music.isCurrent(song) else { return }
                let live = music.livePlaybackTime
                LyricsTrace.log(String(format: "switch line %d at live %.3f, line time %.3f → fired %+.0fms vs timestamp (switch lead %.2fs%@)",
                                       i, live, lines[i].time, (live - lines[i].time) * 1000, LyricsTiming.switchLead,
                                       LyricsTiming.legacy ? ", LEGACY" : ""))
            }
            .task(id: song.id) {
                // t289u diagnostic (--log-lyrics): is the panel song recognised as the playing one, and what drives the wipe
                guard LyricsTrace.on else { return }
                while !Task.isCancelled {
                    let c = currentIndex(lines)
                    LyricsTrace.log("karaoke song=\(song.title)[\(song.id.rawValue)] isCurrent=\(music.isCurrent(song)) playing=\(music.isPlaying) pos=\(String(format: "%.2f", timeline.position)) line=\(c) manual=\(manual) marks=\(c >= 0 ? (lines[c].marks?.count ?? 0) : -1) nowID=\(music.currentSongID?.rawValue ?? "nil") nowCat=\(music.currentSongCatalogID?.rawValue ?? "nil")")
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .task {
                // diagnostic: --debug-lyrics-drag simulates a manual fling 7s after lyrics appear
                guard ProcessInfo.processInfo.arguments.contains("--debug-lyrics-drag") else { return }
                try? await Task.sleep(for: .seconds(7))
                withAnimation(.easeOut(duration: 0.25)) { manual = true }
                barHidden = true; onManual(true)
                withAnimation(.spring(duration: Lyrics.fling, bounce: 0)) { manualY = clampManual(-240, lines: lines) }
                dragBase = manualY
            }
            .onAppear {
                viewportH = geo.size.height
                beginFollowRecovery()
            }
            .task(id: "\(song.id.rawValue):\(followRecovery.generation)") {
                guard scenePhase == .active, followRecovery.isAligning else { return }
                let generation = followRecovery.generation
                let contentGeneration = contentReadiness.generation
                // Commit the live clock, row replacement and measured layout before enabling the cascade.
                // A callback from an earlier scene/track is cancelled or rejected by its generation.
                for _ in 0..<2 {
                    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        FrameRamp.nextFrame { continuation.resume() }
                    }
                    guard !Task.isCancelled, scenePhase == .active,
                          generation == followRecovery.generation else { return }
                }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    snapFollow(focusIndex(lines), lines: lines, animated: false)
                    _ = followRecovery.finish(generation)
                    _ = contentReadiness.reveal(contentGeneration)
                }
            }
            .onChange(of: geo.size.height) { _, h in
                guard frozen == nil else { return }
                viewportH = h
                snapFollow(focusIndex(lines), lines: lines, animated: false)
            }
            .onPreferenceChange(LyricHeightKey.self) {
                guard frozen == nil else { return }
                lineHeights.merge($0) { _, n in n }
                snapFollow(focusIndex(lines), lines: lines, animated: false)
            }
            .onChange(of: focus) { _, _ in
                guard frozen == nil else { return }
                let i = focusIndex(lines)
                // t269u: while scrolling by hand keep the view still (manualY absorbs the follow change)
                if manual {
                    let before = followY
                    snapFollow(i, lines: lines, animated: false)
                    var t = Transaction(); t.disablesAnimations = true
                    withTransaction(t) { manualY += before - followY }
                    dragBase += before - followY
                } else {
                    snapFollow(i, lines: lines, animated: i >= 0 && canAnimateFollow)
                }
            }
        }
    }

    private func readPlaybackAnchor() {
        guard exitState.snapshot == nil else { return }
        let live = music.livePlaybackTime
        if music.isCurrent(song), live.isFinite {
            anchorPos = max(0, live)
            anchorDate = Date()
        } else {
            anchorPos = timeline.position
            anchorDate = timeline.sampledAt
        }
    }

    private func suspendFollow() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            followRecovery.suspend()
            idleToken &+= 1
            seekGeneration &+= 1
            dragging = false
        }
    }

    private func beginFollowRecovery() {
        guard exitState.snapshot == nil else { return }
        guard scenePhase == .active else { suspendFollow(); return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            music.refreshPlaybackState()
            followRecovery.begin()
            idleToken &+= 1
            seekGeneration &+= 1
            tappedLine = nil
            lineHold.reset()
            dragging = false
            manualY = 0; dragBase = 0; manual = false
            if barHidden { barHidden = false; onManual(false) }
            readPlaybackAnchor()
            if case .synced(let lines)? = lyricFetch?.result {
                snapFollow(focusIndex(lines), lines: lines, animated: false)
            }
            boundaryTick &+= 1
        }
    }

    /// t269u/t280u/t302u: finger drag scrolls lyrics freely; Lyrics.idleReturn (5s) after the last lift with no new touch, auto-follow resumes.
    /// Bar: finger moving up (content forward) slides it out, finger moving down brings it back (8pt hysteresis).
    /// Auto-follow resumes after the idle return, a track change, or reopening the lyrics.
    private func manualDrag(_ lines: [LyricLine]) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($dragLive) { _, live, _ in live = true }
            .onChanged { v in
                let ty = v.translation.height
                if !dragging {
                    dragging = true
                    idleToken &+= 1          // t302u: a new touch restarts the idle timer
                    dragBase = manualY
                    dirRef = ty
                    if !manual { withAnimation(.easeOut(duration: 0.25)) { manual = true } }
                }
                if barHidden {
                    dirRef = min(dirRef, ty)
                    if ty - dirRef > Lyrics.barDirThreshold { barHidden = false; onManual(false); dirRef = ty }
                } else {
                    dirRef = max(dirRef, ty)
                    if ty - dirRef < -Lyrics.barDirThreshold { barHidden = true; onManual(true); dirRef = ty }
                }
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { manualY = clampManual(dragBase + ty, lines: lines) }
            }
            .onEnded { v in
                dragging = false
                let target = clampManual(dragBase + v.predictedEndTranslation.height, lines: lines)
                withAnimation(.spring(duration: Lyrics.fling, bounce: 0)) { manualY = target }
                dragBase = target
                // t302u/t303u: Lyrics.idleReturn (5s) without a touch after the lift (the 0.6s fling has long settled) → scroll back to the
                // current line (Lyrics.scroll 0.45s) and bring the time bar back (parent's 0.35s spring) together
                idleToken &+= 1
                let token = idleToken
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(max(Lyrics.idleReturn, Lyrics.fling)))
                    guard token == idleToken, !dragging, canAnimateFollow else { return }
                    resumeFollow()
                }
            }
    }

    /// t280u: back to auto-follow (current line), lines blur again, bar shown.
    private func resumeFollow() {
        guard exitState.snapshot == nil, scenePhase == .active, followRecovery.allowsAnimation else { return }
        guard manual || barHidden || manualY != 0 else { return }
        withAnimation(Lyrics.scroll) { manualY = 0; manual = false }
        dragBase = 0
        if barHidden { barHidden = false; onManual(false) }
    }

    private struct TappedLine {
        let id: Int
        let end: Double
    }

    private func seek(to line: LyricLine, in lines: [LyricLine]) {
        guard line.time.isFinite else { return }
        let target = LyricsTiming.audibleTime(for: line.time, duration: song.duration)
        let tappedLine = TappedLine(id: line.id, end: LyricsTiming.audibleTime(for: lineEnd(lines, line.id), duration: song.duration))
        let fetch = lyricFetch
        let source = fetch?.source ?? "unknown"
        let recordID = fetch?.recordID ?? "nil"
        LyricsTrace.log(String(format: "tap seek line=%d lineTime=%.3f offset=%+.3f target=%.3f source=%@ recordID=%@",
                               line.id, line.time, LyricsTiming.userOffset, target, source, recordID))
        if music.isCurrent(song) {
            requestSeek(to: target, tappedLine: tappedLine, line: line, source: source, recordID: recordID)
            return
        }

        seekGeneration &+= 1
        let generation = seekGeneration
        let request = music.reservePlaybackRequest()
        Task { @MainActor in
            onPlayedAlbum(collection)
            let accepted = await music.play(song, in: songs, fromCatalog: fromCatalog, collection: collection, request: request)
            guard accepted, music.isCurrentPlaybackRequest(request),
                  generation == seekGeneration, music.isCurrent(song) else { return }
            requestSeek(to: target, tappedLine: tappedLine, line: line, source: source, recordID: recordID)
        }
    }

    private func requestSeek(to target: Double, tappedLine: TappedLine, line: LyricLine,
                             source: String, recordID: String) {
        seekGeneration &+= 1
        let generation = seekGeneration
        self.tappedLine = nil
        lineHold.reset()
        Task { @MainActor in
            let actual = await music.seekAndConfirm(to: target)
            guard generation == seekGeneration, music.isCurrent(song) else { return }
            guard let actual else {
                self.tappedLine = nil
                LyricsTrace.log(String(format: "tap seek timeout line=%d lineTime=%.3f offset=%+.3f target=%.3f playerActual=%.3f source=%@ recordID=%@",
                                       line.id, line.time, LyricsTiming.userOffset, target, music.livePlaybackTime, source, recordID))
                return
            }
            LyricsTrace.log(String(format: "tap seek confirmed line=%d lineTime=%.3f offset=%+.3f target=%.3f playerActual=%.3f source=%@ recordID=%@",
                                   line.id, line.time, LyricsTiming.userOffset, target, actual, source, recordID))
            applyConfirmedSeek(to: actual, tappedLine: tappedLine)
        }
    }

    private func applyConfirmedSeek(to actual: Double, tappedLine: TappedLine) {
        lineHold.reset()
        self.tappedLine = tappedLine
        anchorPos = actual
        anchorDate = Date()
        boundaryTick &+= 1
        resumeFollow()
    }

    private func clampManual(_ y: CGFloat, lines: [LyricLine]) -> CGFloat {
        let contentH = lines.reduce(CGFloat(0)) { $0 + (lineHeights[$1.id] ?? Lyrics.estimatedLineH) }
            + Lyrics.lineGap * CGFloat(max(0, lines.count - 1))
        let top = viewportH / 3                       // first line can come down to 1/3 of the viewport
        let bottom = -(contentH - viewportH / 3)      // last line can go up to 1/3 of the viewport
        let total = min(top, max(bottom, followY + y))
        return total - followY
    }

    private func followOffset(_ current: Int, lines: [LyricLine]) -> CGFloat {
        guard lines.indices.contains(current), viewportH > 0 else { return 0 }
        var y = Lyrics.topInset + topExtend
        for i in 0..<current {
            y += (lineHeights[i] ?? Lyrics.estimatedLineH) + Lyrics.lineGap
        }
        y += (lineHeights[current] ?? Lyrics.estimatedLineH) / 2
        return viewportH * Lyrics.anchor.y - y
    }

    /// 把当前行中心放到统一的歌词焦点位置。
    /// animated=true：裸改 followY，让各行自己的 `.animation(scroll.delay(stagger))` 接力追（外层 withAnimation 会吞掉 delay）。
    /// animated=false：瞬间到位（首帧 / 改尺寸 / 量到高度）。
    private func snapFollow(_ current: Int, lines: [LyricLine], animated: Bool) {
        let target = followOffset(current, lines: lines)
        if abs(target - followY) < 0.5 { return }
        if animated {
            followY = target
        } else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { followY = target }
        }
    }

}

/// Keeps an outgoing lyrics group at its final visual state while a new song receives a fresh panel.
struct LyricsExitState {
    struct Snapshot: Equatable {
        let focus: Int
        let followY: CGFloat
    }

    private(set) var snapshot: Snapshot?

    mutating func freeze(focus: Int, followY: CGFloat) {
        guard snapshot == nil else { return }
        snapshot = Snapshot(focus: max(0, focus), followY: followY)
    }
}

/// Makes an incoming lyrics group visible only after the latest layout pass completes.
struct LyricsContentReadiness {
    private(set) var generation = 0
    private(set) var isVisible = false

    @discardableResult
    mutating func begin() -> Int {
        generation &+= 1
        isVisible = false
        return generation
    }

    @discardableResult
    mutating func reveal(_ token: Int) -> Bool {
        guard token == generation else { return false }
        isVisible = true
        return true
    }
}

/// Only the most recent foreground/track layout may re-enable lyric animations.
struct LyricsFollowRecovery {
    private enum Phase { case suspended, aligning, following }
    private var phase = Phase.aligning
    private(set) var generation = 0
    var allowsAnimation: Bool { phase == .following }
    var isAligning: Bool { phase == .aligning }

    mutating func suspend() {
        generation &+= 1
        phase = .suspended
    }

    @discardableResult
    mutating func begin() -> Int {
        generation &+= 1
        phase = .aligning
        return generation
    }

    @discardableResult
    mutating func finish(_ token: Int) -> Bool {
        guard token == generation, phase == .aligning else { return false }
        phase = .following
        return true
    }
}

/// t252u：各行实测高度（多行折行后）
private struct LyricHeightKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) { value.merge(nextValue()) { _, n in n } }
}

// MARK: - t165u 逐字变黑（卡拉 OK）

enum Karaoke {
    static let maxLine: Double = 8          // 没有下一行 / 间隔过长时，一行最多填 8s
}

/// t297u: every lyric-timing knob and the time source in one place.
/// Time source: the 4 Hz `PlaybackTimeline.position` sample (ApplicationMusicPlayer.playbackTime) extrapolated with
/// wall-clock time since the sample (rate 1, capped at `maxExtrapolate`, 0 while paused). Callers add `lead`
/// (wipe) or `lead + lineLead` (line switch: highlight / scale / follow scroll).
enum LyricsTiming {
    /// global lead: lyrics run this far ahead of the reported playback time
    static var lead: Double = {
        if let a = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--lyrics-lead=") }),
           let v = Double(a.dropFirst("--lyrics-lead=".count)) { return v }
        return 0.20
    }()
    /// extra lead for the line switch so the scale spring (0.55s) / follow scroll (0.45s) *land* on the timestamp
    /// instead of starting at it (both reach ~90% after ≈ 0.6 × duration)
    static var lineLead: Double = 0.15
    static let maxExtrapolate: Double = 0.5
    /// `--lyrics-timing-legacy`: Build 180 behaviour (line switch on the raw 4 Hz sample + 0.15s, wipe with no lead)
    static let legacy = ProcessInfo.processInfo.arguments.contains("--lyrics-timing-legacy")

    static func playbackTime(anchorPos: Double, anchorDate: Date, at date: Date, playing: Bool) -> Double {
        guard playing else { return anchorPos }
        return anchorPos + min(maxExtrapolate, max(0, date.timeIntervalSince(anchorDate)))
    }
    /// t309u: user offset (更多 › 歌词 › 歌词偏移), ±1000ms in 50ms steps, UserDefaults; + = lyrics earlier
    static let offsetKey = "lyricsOffsetMs"
    static let offsetRange = -1000...1000, offsetStep = 50
    static func clampOffset(_ ms: Int) -> Int {
        min(offsetRange.upperBound, max(offsetRange.lowerBound, Int((Double(ms) / Double(offsetStep)).rounded()) * offsetStep))
    }
    static var userOffset: Double { Double(clampOffset(UserDefaults.standard.integer(forKey: offsetKey))) / 1000 }
    static func offsetLabel(_ ms: Int) -> String {
        ms == 0 ? "0 ms" : String(format: ms > 0 ? L("提前 %lld ms") : L("延后 %lld ms"), Int64(abs(ms)))
    }

    static var wipeLead: Double { legacy ? 0 : lead + userOffset }
    static var switchLead: Double { legacy ? 0.15 : lead + lineLead + userOffset }
    static func audibleTime(for lineTime: Double, duration: Double?) -> Double {
        min(max(0, lineTime - userOffset), duration ?? .greatestFiniteMagnitude)
    }
}

/// t309u: global lyrics offset control. Self-contained (own @AppStorage) so it can move into the Settings sheet as is.
struct LyricsOffsetMenu: View {
    @AppStorage(LyricsTiming.offsetKey) private var ms = 0
    var body: some View {
        Menu {
            Section(LyricsTiming.offsetLabel(ms)) {
                Button(String(format: L("提前 %lld ms"), Int64(LyricsTiming.offsetStep)), systemImage: "plus") { ms = LyricsTiming.clampOffset(ms + LyricsTiming.offsetStep) }
                    .disabled(ms >= LyricsTiming.offsetRange.upperBound)
                    .menuActionDismissBehavior(.disabled)
                Button(String(format: L("延后 %lld ms"), Int64(LyricsTiming.offsetStep)), systemImage: "minus") { ms = LyricsTiming.clampOffset(ms - LyricsTiming.offsetStep) }
                    .disabled(ms <= LyricsTiming.offsetRange.lowerBound)
                    .menuActionDismissBehavior(.disabled)
            }
            Section {
                Button(L("恢复为 0"), systemImage: "arrow.counterclockwise") { ms = 0 }.disabled(ms == 0)
            }
        } label: {
            Label { Text(L("歌词偏移")); Text(LyricsTiming.offsetLabel(ms)) } icon: { Image(systemName: "timer") }
        }
    }
}

/// 当前行：灰字底 + 逐字黑色。用同一段 Text 拼接（同字重 600），换行 / 居中与普通行完全一致，
/// 多行时自然一行一行填；边界那个字按小数进度在灰 → 黑之间插值，过渡顺滑。
struct KaraokeLine: View {
    @Environment(\.detailTheme) private var theme
    let line: LyricLine
    let end: Double
    let anchorPos: Double
    let anchorDate: Date
    let playing: Bool

    private var chars: [Character] { Array(line.text) }
    /// t268u: the 4 Hz player clock re-anchors the extrapolated time; when the real clock lands slightly
    /// behind the extrapolation, n stepped backwards, so lifted/brightened glyphs dropped and re-rose
    /// (jitter at the wipe edge). Small backward steps are held; a real seek (> 1 char back) still applies.
    @State private var clock = KaraokeClock()
    @Environment(\.detailLive) private var live   // 343 perf

    /// 有效字：CJK / 字母 / 数字记 1，空格与标点记 0
    private static func weight(_ c: Character) -> Double {
        c.isLetter || c.isNumber ? 1 : 0
    }

    /// 已唱字数（含小数）
    private func filled(at t: Double) -> Double {
        let cs = chars
        if let marks = line.marks, !marks.isEmpty {
            // 词级时间戳：在相邻两个标记之间按字线性插值
            let pts = [LyricLine.Mark(char: 0, time: line.time)] + marks + [LyricLine.Mark(char: cs.count, time: end)]
            for k in 0..<(pts.count - 1) where t < pts[k + 1].time {
                let a = pts[k], b = pts[k + 1]
                let f = b.time > a.time ? max(0, (t - a.time) / (b.time - a.time)) : 1
                return Double(a.char) + f * Double(b.char - a.char)
            }
            return Double(cs.count)
        }
        let total = cs.reduce(0) { $0 + Self.weight($1) }
        guard total > 0 else { return Double(cs.count) }
        var target = max(0, min(1, (t - line.time) / max(0.01, end - line.time))) * total
        for (i, c) in cs.enumerated() {
            let w = Self.weight(c)
            if w == 0 { continue }
            if target < w { return Double(i) + target / w }
            target -= w
        }
        return Double(cs.count)
    }

    /// t240u：已唱 → 1.0，未唱 → 0.5；边界是约 2.5 个字宽的柔和渐变带，随进度由左到右线性推进（无回弹）。
    /// 逐字着色（而非整块蒙版），多行折行时也是一行一行擦亮。
    static let softWidth: Double = 2.5

    var body: some View {
        // 343 perf: 60 Hz cap (the wipe band moves a few px per frame; 120 Hz doubled the work while lyrics play)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !playing || !live)) { tl in
            let t = LyricsTiming.playbackTime(anchorPos: anchorPos, anchorDate: anchorDate, at: tl.date, playing: playing)
            let n = clock.monotonic(filled(at: t + LyricsTiming.wipeLead), line: line.id)
            if #available(iOS 18.0, *) {
                // t244u：TextRenderer 逐字绘制 —— 擦亮 0.5 → 1.0、已唱字上浮 2pt、正在唱的字柔光（只这一行逐帧）
                Text(verbatim: line.text)
                    .font(Lyrics.font)
                    .foregroundStyle(theme.ink)
                    .textRenderer(KaraokeRenderer(n: n, count: chars.count, soft: Self.softWidth, glow: theme.ink))
            } else {
                legacy(n)
            }
        }
    }

    private func legacy(_ n: Double) -> Text {
        do {
            let cs = chars
            let w = Self.softWidth
            // [0, lit) 全亮；[lit, dim) 渐变带；[dim, end) 未唱
            let lit = max(0, min(cs.count, Int(floor(n - w))))
            let dimStart = max(lit, min(cs.count, Int(ceil(n))))
            let hi = theme.ink, lo = theme.ink.opacity(Lyrics.unsungOpacityLive)
            var text = Text(verbatim: String(cs[0..<lit])).foregroundColor(hi)
            for i in lit..<dimStart {
                let u = max(0, min(1, (n - Double(i)) / w))
                let k = u * u * (3 - 2 * u)
                let o = Lyrics.unsungOpacityLive + (1 - Lyrics.unsungOpacityLive) * k
                text = Text("\(text)\(Text(verbatim: String(cs[i])).foregroundColor(theme.ink.opacity(o)))")
            }
            if dimStart < cs.count {
                text = Text("\(text)\(Text(verbatim: String(cs[dimStart...])).foregroundColor(lo))")
            }
            return text.font(Lyrics.font)
        }
    }
}

/// t297u: a fresh 4 Hz sample can land slightly behind the extrapolated clock; don't step back a line for that
/// (< 0.3s back). Real seeks (further back) and track changes still apply.
final class LineHold {
    private var last = -1, lastTime = 0.0, song = ""
    func monotonic(_ i: Int, time t: Double, song id: String) -> Int {
        if id != song { song = id; last = i; lastTime = t; return i }
        if i < last && lastTime - t < 0.3 { return last }
        last = i; lastTime = t
        return i
    }

    func reset() {
        last = -1
        lastTime = 0
        song = ""
    }
}

final class KaraokeClock {
    private var last: Double = -1
    private var lineID: Int = -1
    func monotonic(_ n: Double, line: Int) -> Double {
        if line != lineID { lineID = line; last = n; return n }
        if n < last && last - n < 1 { return last }
        last = n
        return n
    }
}

/// t244u：逐字（glyph）绘制。字序按 glyph 顺序映射到字符进度（CJK 一字一 glyph；拉丁连字时按比例近似）。
@available(iOS 18.0, *)
struct KaraokeRenderer: TextRenderer {
    var n: Double
    var count: Int
    var soft: Double
    var glow: Color   // t253u：保留参数；浮动不再用阴影发光

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        _ = glow
        let slices = layout.flatMap { $0 }.flatMap { $0 }
        let scale = Double(max(1, count)) / Double(max(1, slices.count))
        for (g, slice) in slices.enumerated() {
            let i = Double(g) * scale
            let u = max(0, min(1, (n - i) / soft))
            let k = u * u * (3 - 2 * u)
            var c = ctx
            // t253u：上浮用曲线进度；不做 shadow（避免字形视觉中心与浮动错位）
            let rise = Lyrics.liftProgress(k)
            c.opacity = Lyrics.unsungOpacityLive + (1 - Lyrics.unsungOpacityLive) * k
            c.translateBy(x: 0, y: -Lyrics.lift * rise)
            c.draw(slice)
        }
    }
}

extension Color {
    /// 线性 RGB 插值（用于边界字的灰 → 黑过渡）
    static func mix(_ a: Color, _ b: Color, _ t: Double) -> Color {
        let ua = UIColor(a), ub = UIColor(b)
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        ua.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        ub.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let k = CGFloat(max(0, min(1, t)))
        return Color(red: r1 + (r2 - r1) * k, green: g1 + (g2 - g1) * k, blue: b1 + (b2 - b1) * k,
                     opacity: a1 + (a2 - a1) * k)
    }
}


/// t343u: pager peek + one-time swipe hint values
struct PagerPeek {
    let coverName: String
    let artwork: Artwork?
    let official: OfficialCoverQuery?
    var hasCollection = false   // t363u: has a play button slot
    var discPulled = false
}
enum SwipeHint {
    static let swing: CGFloat = 0.22   // t373u: 22% of the page width (~88pt) each way (was 0.15; t357u 0.4 → 0.15)
    static let hold: Double = 0.15     // t357u: s held at each side (was 0.25)
    static let spring: Double = 0.45   // t357u: swing spring response (was 0.55 left / 0.7 right / 0.55 centre)
    static let log = ProcessInfo.processInfo.arguments.contains("--log-hints")
        || ProcessInfo.processInfo.arguments.contains("--log-prefetch")
    static let opens = DetailHintHistory.maxAttempts
    static let nudge: CGFloat = 30     // pt the pager shifts left once
    static let delay: Double = 0.6     // s after the cover lands
    static let gap: Double = 2         // t372u: s between the last return to centre and the lyrics press (was 0.5)
    static let midPause: Double = 0.5  // t372u: s at centre between the left and the right swing
    static let lyricsHold: Double = 1  // s the demo stays on the lyrics side
    static let playbackHold: Double = 1
    static let pressScale: CGFloat = 0.85   // t369u: simulated lyrics-button press
    static let pressBrighten: Double = 0.08
    static let pressDown: Double = 0.15     // s held down
    static let pressGap: Double = 0.1       // s after release before the flip
    static let coverPressScale: CGFloat = 0.97   // t371u: simulated cover press (visual only)
    static let coverPressDown: Double = 0.12
    static let coverPressGap: Double = 0.25
    @MainActor static var resetRequested = ProcessInfo.processInfo.arguments.contains("--reset-swipe-hint")
}

/// t352u: cover button row (bottom-left of the sleeve/vinyl frame)
enum CoverButtons {
    static let spacing: CGFloat = 8
    static let inset: CGFloat = 32
}

private struct RowSlideXKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    var rowSlideX: CGFloat {
        get { self[RowSlideXKey.self] }
        set { self[RowSlideXKey.self] = newValue }
    }
}

private struct CancelRowSlide: ViewModifier {
    @Environment(\.rowSlideX) private var rowSlideX
    func body(content: Content) -> some View {
        content.offset(x: -rowSlideX).transaction { $0.animation = nil }
    }
}

/// t640u: Apple Music Now Playing–style backdrop: the album cover shrunk to 48px, Gaussian-blurred and saturated
/// once on a background queue (cached per album), shown stretched full screen under a black veil that gets
/// darker for light covers so white text stays readable. Cross-fades when the album changes.
struct AlbumColorBackdrop: View {
    let key: String
    let collection: MusicCollection?
    let coverName: String
    /// t652u: only cross-fade once the page has landed (album swipe); during the open / close flight a new album's
    /// backdrop is swapped in without animation (the whole layer is fading in with contentAlpha anyway)
    var animate: Bool = false
    /// t662u: the bitmap already on screen in the mini player / flight (library artwork has no http URL)
    var seed: UIImage? = nil
    var videoActive: Bool = false
    /// 339 (t1143u): [] for the mini-bar sheet (its page ignores every edge → the backdrop is a plain child that moves
    /// with the content in the same frame); .all elsewhere (unchanged)
    var ignoreEdges: Edge.Set = .all
    /// 491: crate preview only. Lighter black veil and a less-dark grey
    /// fallback, applied at display time so the shared render cache (and
    /// the playback-page / old-home backdrops) stay unchanged.
    var crateWash: Bool = false
    @State private var image: UIImage?
    @State private var imageKey = ""
    @State private var veil: Double = 0.35
    /// t677u: a backdrop that finished during the open flight waits here and cross-fades in after landing
    @State private var pending: (UIImage, Double, String)?
    /// 326: Apple Music-style backdrop — the cover's dominant colours as slowly drifting soft blobs
    @State private var palette: [SIMD3<Double>] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotionEnv
    @MainActor static var palettes: [String: [SIMD3<Double>]] = [:]
    @MainActor private static var cache: [String: (UIImage, Double)] = [:]
    @MainActor private static var inflight: [String: Task<(UIImage, Double)?, Never>] = [:]
    /// t677u: CPU renderer — a 48px image needs no GPU, and the open flight must not share the GPU with Core Image
    private static let context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])

    var body: some View {
        // t651u: the fill image lives in an overlay of a flexible Color, so its aspect-fill size never feeds layout
        // (as a ZStack child it proposed its own width and widened the detail page past the screen)
        fallback
            .overlay {
                if palette.count >= 2 {
                    // 326: drifting colour blobs (static during the open / close flight, paused for Reduce Motion)
                    ColorBlobBackdrop(colors: palette, paused: !animate || reduceMotionEnv)
                        .id(imageKey)
                        .transition(.opacity)
                } else if let image {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .scaleEffect(1.15)
                        .id(imageKey)
                        .transition(.opacity)
                }
            }
            .overlay { MotionArtworkLayer(collection: collection, active: videoActive) }   // 301
            .overlay { Color.black.opacity(image == nil ? emptyVeil : displayVeil) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .ignoresSafeArea(.container, edges: ignoreEdges)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: key) { await load() }
        .onChange(of: animate) { _, now in
            guard now, let p = pending else { return }
            pending = nil
            if p.2 == key { apply((p.0, p.1), key: p.2, animated: true) }
        }
    }

    private var fallback: Color {
        if let bg = collection?.artwork?.backgroundColor { return Color(cgColor: bg) }
        return Color(white: crateWash ? 0.22 : 0.16)
    }

    /// Playback page keeps the cached veil; crate wash only lightens the
    /// on-screen overlay so scrolling still holds one colour, then fades once.
    private var displayVeil: Double { crateWash ? min(veil * 0.55, 0.28) : veil }
    private var emptyVeil: Double { crateWash ? 0.18 : 0.45 }

    private func load() async {
        let k = key
        if let hit = Self.cache[k] { apply(hit, key: k, animated: animate && image != nil && imageKey != k); return }
        // a different album without a backdrop yet: drop the previous album's colours (no animation mid-flight)
        if image != nil, imageKey != k {
            if animate { withAnimation(.easeInOut(duration: 0.25)) { image = nil } } else { image = nil }
        }
        guard let result = await Self.compute(key: k, collection: collection, coverName: coverName, seed: seed),
              !Task.isCancelled else { return }
        // t677u: never cross-fade the full-screen layer mid-flight — park a REPLACEMENT until the page has landed.
        // t700u: but with nothing shown yet (first open, e.g. from the mini player) put the colours in right away —
        // a 48px bitmap swap is free, and parking it left the page on the fallback / see-through until landing
        if animate { apply(result, key: k, animated: true) }
        else if image == nil || imageKey == k { apply(result, key: k, animated: false) }
        else { pending = (result.0, result.1, k) }
    }

    /// t652u: start the backdrop at tap time (open from a tile / the mini player) so it is cached before the page shows
    /// 342: the backdrop for this album is ready (the mini-bar open waits for it, bounded, with the track list)
    @MainActor static func isReady(_ c: MusicCollection) -> Bool { cache[c.id] != nil }
    @MainActor static func isPending(_ c: MusicCollection) -> Bool { inflight[c.id] != nil }
    @MainActor static func prefetch(_ c: MusicCollection, seed: UIImage? = nil) {
        guard cache[c.id] == nil, inflight[c.id] == nil else { return }
        Task { _ = await compute(key: c.id, collection: c, coverName: "", seed: seed) }
    }

    /// cover bitmap (official cover → http artwork → cached preview → on-screen seed → demo asset), then the
    /// 48px blur on a background thread; shared per album so the prefetch and the page never render twice
    @MainActor static func compute(key k: String, collection: MusicCollection?, coverName: String,
                                   seed: UIImage?) async -> (UIImage, Double)? {
        if let hit = cache[k] { return hit }
        if let t = inflight[k] { return await t.value }
        let t = Task<(UIImage, Double)?, Never> { @MainActor in
            var source: UIImage?
            if let c = collection {
                source = OfficialCoverStore.shared.cachedImage(for: c.officialQuery.id)
                if source == nil, let art = c.artwork, let url = art.url(width: 160, height: 160) {
                    source = ArtworkCache.shared.preview(for: art)
                    if source == nil, url.scheme?.hasPrefix("http") == true {
                        source = await ArtworkCache.shared.image(for: url, pixelSize: 160)
                    }
                }
                if source == nil { source = seed }
                if source == nil { source = await OfficialCoverStore.shared.image(for: c.officialQuery, pixelSize: 160) }
            } else {
                source = seed ?? UIImage(named: coverName)
            }
            guard let cg = source?.cgImage else { return nil }
            let pal = await Task.detached(priority: .utility) { ColorBlobBackdrop.dominantColors(cg) }.value   // 326
            palettes[k] = pal
            return await Task.detached(priority: .utility) { Self.render(cg) }.value
        }
        inflight[k] = t
        let r = await t.value
        inflight[k] = nil
        if let r { cache[k] = r }
        return r
    }

    private func apply(_ r: (UIImage, Double), key k: String, animated: Bool) {
        let pal = Self.palettes[k] ?? []
        let set = { image = r.0; imageKey = k; veil = max(0.3, r.1); palette = pal }
        if animated { withAnimation(.easeInOut(duration: 0.35), set) }
        else { var t = Transaction(); t.disablesAnimations = true; withTransaction(t, set) }
    }

    /// blurred, saturated 48px image + the veil opacity for its mean luminance
    nonisolated private static func render(_ cg: CGImage) -> (UIImage, Double)? {
        var img = CIImage(cgImage: cg)
        let s = 48 / max(1, max(img.extent.width, img.extent.height))
        img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        let ext = img.extent.integral
        let blurred = img.clampedToExtent()
            .applyingGaussianBlur(sigma: 6)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
            .cropped(to: ext)
        guard let out = context.createCGImage(blurred, from: ext) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        let avg = blurred.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: ext)])
        context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let lum = ThemeColor.RGB(r: CGFloat(px[0]) / 255, g: CGFloat(px[1]) / 255, b: CGFloat(px[2]) / 255).luminance
        // ~0.3 on mid / dark covers, up to 0.62 on near-white ones
        let veil = min(0.62, 0.28 + max(0, Double(lum) - 0.25) * 0.55)
        return (UIImage(cgImage: out), veil)
    }
}

// MARK: - 301: Apple Music motion artwork behind the detail page

/// Resolves an album's editorial motion artwork (HLS) via the catalog album endpoint with `extend=editorialVideo`.
/// Library albums go through the library → catalog relationship first. Results (including "none") cached per album.
@MainActor enum MotionArtwork {
    /// 333: every variant the album has (key → HLS url); [] = none / failed
    private static var cache: [String: [String: URL]] = [:]
    private static var inflight: [String: Task<[String: URL], Never>] = [:]
    static var loggedKeys = false

    /// 301: the page background — tall cut first
    static func url(for c: MusicCollection) async -> URL? {
        let v = await variants(for: c)
        return ["motionDetailTall", "motionTallVideo3x4", "motionDetailSquare", "motionSquareVideo1x1"].lazy.compactMap { v[$0] }.first
    }
    /// 333: the 1:1 booklet — square cuts only (a tall one would be cropped)
    static func squareURL(for c: MusicCollection) async -> URL? {
        if let f = FlipProbe.fakeMotion { return f }   // 350: simulator probe
        let v = await variants(for: c)
        return ["motionDetailSquare", "motionSquareVideo1x1"].lazy.compactMap { v[$0] }.first
    }

    static func variants(for c: MusicCollection) async -> [String: URL] {
        guard case .album(let album, let catalog) = c else { return [:] }
        let k = c.id
        if let hit = cache[k] { return hit }
        if let t = inflight[k] { return await t.value }
        let t = Task<[String: URL], Never> { @MainActor in
            var catalogID: String? = catalog ? album.id.rawValue : nil
            if catalogID == nil,
               let rel = URL(string: "https://api.music.apple.com/v1/me/library/albums/\(album.id.rawValue)/catalog"),
               let r = try? await MusicDataRequest(urlRequest: URLRequest(url: rel)).response(),
               let obj = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any],
               let data = obj["data"] as? [[String: Any]], let id = data.first?["id"] as? String {
                catalogID = id
            }
            // 335: the library → catalog relationship returned nothing for 11 of 13 library albums on device. Fall back to a
            // catalog search by title + artist (exact title match after normalising, artist must match too).
            if catalogID == nil { catalogID = await catalogMatch(album) }
            guard let catalogID else { MotionLog.write("\(album.title): no catalog id (relationship + search)"); return [:] }
            let sf = (try? await MusicDataRequest.currentCountryCode) ?? "us"
            guard let u = URL(string: "https://api.music.apple.com/v1/catalog/\(sf)/albums/\(catalogID)?extend=editorialVideo"),
                  let r = try? await MusicDataRequest(urlRequest: URLRequest(url: u)).response(),
                  let obj = try? JSONSerialization.jsonObject(with: r.data) as? [String: Any],
                  let data = obj["data"] as? [[String: Any]],
                  let attrs = data.first?["attributes"] as? [String: Any] else {
                MotionLog.write("\(album.title): catalog request failed"); return [:]
            }
            guard let ev = attrs["editorialVideo"] as? [String: Any] else {
                MotionLog.write("\(album.title): no editorialVideo (HTTP \(r.urlResponse.statusCode), sf=\(sf), id=\(catalogID))"); return [:]
            }
            // 333: the real key names as the API returns them (logged once) — nothing is assumed beyond `{ video: url }`
            if !loggedKeys { loggedKeys = true; MotionLog.write("editorialVideo keys seen: \(ev.keys.sorted())") }
            var out: [String: URL] = [:]
            for (key, val) in ev {
                if let v = val as? [String: Any], let s = v["video"] as? String, let url = URL(string: s) { out[key] = url }
            }
            MotionLog.write("\(album.title): \(out.keys.sorted())")
            return out
        }
        inflight[k] = t
        let r = await t.value
        inflight[k] = nil
        cache[k] = r
        return r
    }

    /// 335: library album → catalog album by search (title + artist). nil when nothing matches exactly.
    static func catalogMatch(_ album: Album) async -> String? {
        func norm(_ t: String) -> String {
            var x = t.lowercased()
            for suffix in [" - single", " - ep", " (deluxe)", " (deluxe edition)"] where x.hasSuffix(suffix) { x.removeLast(suffix.count) }
            return x.filter { !$0.isWhitespace && !$0.isPunctuation }
        }
        var req = MusicCatalogSearchRequest(term: "\(album.title) \(album.artistName)", types: [Album.self])
        req.limit = 10
        guard let res = try? await req.response() else { MotionLog.write("\(album.title): catalog search failed"); return nil }
        let t = norm(album.title), a = norm(album.artistName)
        let hit = res.albums.first { norm($0.title) == t && (norm($0.artistName) == a || norm($0.artistName).contains(a) || a.contains(norm($0.artistName))) }
        MotionLog.write("\(album.title): catalog search → \(hit.map { "\($0.id.rawValue) 「\($0.title)」" } ?? "no exact match in \(res.albums.count)")")
        return hit?.id.rawValue
    }

}

/// muted, looping AVPlayerLayer; `active` false → paused and the item released
struct MotionArtworkVideo: UIViewRepresentable {
    let url: URL
    let active: Bool
    var onReady: () -> Void

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var url: URL?
        var readyObs: NSKeyValueObservation?
    }

    func makeUIView(context: Context) -> PlayerView {
        let v = PlayerView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        v.playerLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ v: PlayerView, context: Context) {
        if active {
            if v.url != url || v.player == nil {
                teardown(v)
                let item = AVPlayerItem(url: url)
                item.preferredPeakBitRate = 2_500_000   // it is blurred anyway
                let p = AVQueuePlayer()
                p.isMuted = true
                p.preventsDisplaySleepDuringVideoPlayback = false
                p.allowsExternalPlayback = false
                p.automaticallyWaitsToMinimizeStalling = true
                v.looper = AVPlayerLooper(player: p, templateItem: item)
                v.player = p
                v.url = url
                v.playerLayer.player = p
                let ready = onReady
                v.readyObs = v.playerLayer.observe(\.isReadyForDisplay, options: [.new]) { layer, _ in
                    guard layer.isReadyForDisplay else { return }
                    DispatchQueue.main.async { ZoomLog.log("VIDEO ready \(url.lastPathComponent)"); ready() }
                }
                ZoomLog.log("VIDEO start \(url.lastPathComponent)")
            }
            if v.player?.timeControlStatus != .playing { v.player?.play() }
        } else if let p = v.player, p.timeControlStatus != .paused {
            ZoomLog.log("VIDEO pause")
            p.pause()   // released when the layer leaves the hierarchy (dismantleUIView)
        }
    }

    static func dismantleUIView(_ v: PlayerView, coordinator: ()) {
        v.readyObs = nil
        v.player?.pause()
        v.looper?.disableLooping()
        v.playerLayer.player = nil
        v.player = nil; v.looper = nil; v.url = nil
    }

    private func teardown(_ v: PlayerView) {
        v.readyObs = nil
        v.player?.pause()
        v.looper?.disableLooping()
        v.player?.removeAllItems()
        v.playerLayer.player = nil
        v.player = nil; v.looper = nil; v.url = nil
    }
}

/// the motion-artwork layer of AlbumColorBackdrop: same 48px-style heavy blur + saturation, under the same veil;
/// fades in once the first frame is up, only while `active` (landed, not closing, not on lyrics, app active)
struct MotionArtworkLayer: View {
    let collection: MusicCollection?
    let active: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var url: URL?
    @State private var urlKey = ""
    @State private var shown = false

    var body: some View {
        let on = active && scenePhase == .active
        ZStack {
            if let url, urlKey == collection?.id, on || shown {
                MotionArtworkVideo(url: url, active: on) {
                    withAnimation(.easeInOut(duration: 0.6)) { shown = true }
                }
                .scaleEffect(1.15)
                .blur(radius: 36, opaque: true)
                .saturation(1.6)
                .opacity(shown ? 1 : 0)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: "\(collection?.id ?? "-")|\(active)") {
            guard active, let c = collection else { return }
            if urlKey != c.id {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { shown = false; url = nil; urlKey = c.id }
            }
            let u = await MotionArtwork.url(for: c)
            guard !Task.isCancelled, collection?.id == c.id else { return }
            url = u
        }
        .onChange(of: on) { _, now in
            if !now { withAnimation(.easeOut(duration: 0.25)) { shown = false } }
        }
        .onChange(of: collection?.id) { _, _ in
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { shown = false }
        }
    }
}


/// the cover buttons' placement — 320: with the jewel case, a static spot at the track list's top-left: the content
/// inset on the left, 12 pt under the case's lowest point closed or open (JewelCaseOpen.lowestY), above the list;
/// otherwise the old sleeve's bottom-left
private struct CaseOrSleeveAnchor: ViewModifier {
    let caseMode: Bool
    let pageWidth: CGFloat
    /// 343 perf: the sleeve rect follows the live lid progress (observed here only); nil → `pull`
    let lid: LidProgress?
    let pull: CGFloat
    let hold: Bool
    func body(content: Content) -> some View {
        if caseMode {
            caseBody(content)
        } else if let lid {
            content.modifier(LiveSleeveAnchor(lid: lid, pageWidth: pageWidth, hold: hold))   // 346: value fields, no closure
        } else {
            sleeveBody(content, SleeveArtwork.sleeveRect(pageWidth: pageWidth, pull: pull, hold: hold))
        }
    }
    private func caseBody(_ content: Content) -> some View {
        content
            .frame(width: max(1, pageWidth - 2 * DS.contentInset), alignment: .leading)
            .offset(x: DS.contentInset - (pageWidth - DS.sleeve) / 2,
                    y: JewelCaseOpen<EmptyView, EmptyView>.lowestY(pageWidth: pageWidth) + 32)
    }
    private func sleeveBody(_ content: Content, _ sleeve: CGRect) -> some View {
        content
            .padding(CoverButtons.inset)
            .frame(width: sleeve.width, height: sleeve.height, alignment: .bottomLeading)
            .offset(x: sleeve.minX, y: sleeve.minY)
    }
}


/// 346: the detail sleeve / case driven by the live lid progress — only this view observes `lid`; every other input
/// is a plain field, so a change of `flip` (lyrics flip) or `hold` re-runs it like any value view
struct LiveSleeve: View {
    @ObservedObject var lid: LidProgress
    let coverName: String
    let artwork: Artwork?
    let official: OfficialCoverQuery?
    let snapshot: MiniArtworkSnapshot?
    let flip: Double
    let spinClock: DiscSpinClock
    let pageWidth: CGFloat
    let hold: Bool
    var onCoverResolved: ((UIImage?) -> Void)? = nil
    var body: some View {
        SleeveArtwork(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot,
                      pull: lid.value, flip: flip, spin: .zero, spinClock: spinClock, pageWidth: pageWidth,
                      holdPulledScale: hold, onCoverResolved: onCoverResolved)
    }
}

/// 346: the cover buttons' sleeve anchor following the live lid (replaces the 343 LidRead closure)
private struct LiveSleeveAnchor: ViewModifier {
    @ObservedObject var lid: LidProgress
    let pageWidth: CGFloat
    let hold: Bool
    func body(content: Content) -> some View {
        let sleeve = SleeveArtwork.sleeveRect(pageWidth: pageWidth, pull: lid.value, hold: hold)
        return content
            .padding(CoverButtons.inset)
            .frame(width: sleeve.width, height: sleeve.height, alignment: .bottomLeading)
            .offset(x: sleeve.minX, y: sleeve.minY)
    }
}

// MARK: - 326: Apple Music-style colour backdrop

/// Converts wall-clock time into a phase that remains continuous through pauses.
private struct BackdropTimelinePhase {
    private var offset: TimeInterval = 0
    private var frozenTime: TimeInterval?

    mutating func setPaused(_ paused: Bool, at timestamp: TimeInterval) {
        if paused {
            guard frozenTime == nil else { return }
            frozenTime = timestamp - offset
        } else {
            guard let frozenTime else { return }
            offset = timestamp - frozenTime
            self.frozenTime = nil
        }
    }

    func time(at timestamp: TimeInterval) -> TimeInterval {
        frozenTime ?? timestamp - offset
    }
}

/// 3–5 dominant colours of the cover as large soft radial blobs on the darkest of them, drifting slowly (Lissajous
/// paths, 20–40 s periods). One Canvas, 30 fps TimelineView, no blur filter (the gradients are soft already) — a few
/// gradient fills per frame. Paused (static frame) during the zoom flight / close and for Reduce Motion.
struct ColorBlobBackdrop: View {
    let colors: [SIMD3<Double>]
    let paused: Bool
    /// Home passes an interpolated base; other pages keep the darkest-colour rule.
    var baseColor: SIMD3<Double>? = nil
    private static let t0 = Date()
    @State private var phase = BackdropTimelinePhase()
    @Environment(\.scenePhase) private var scenePhase
    private var isPaused: Bool { paused || scenePhase != .active }

    var body: some View {
        // 343 perf: 20 fps (was 30) — 20–40 s Lissajous drift moves < 2 pt per frame; full-screen Canvas while the
        // detail page sits open playing
        Group {
            if isPaused {
                surface(at: phase.time(at: Date().timeIntervalSince(Self.t0)))
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { tl in
                    surface(at: phase.time(at: tl.date.timeIntervalSince(Self.t0)))
                }
            }
        }
        .onAppear {
            phase.setPaused(isPaused, at: Date().timeIntervalSince(Self.t0))
        }
        .onChange(of: isPaused) { _, value in
            phase.setPaused(value, at: Date().timeIntervalSince(Self.t0))
        }
    }

    private func surface(at t: TimeInterval) -> some View {
        Canvas(opaque: true, rendersAsynchronously: true) { ctx, size in
                let base = baseColor ?? colors.min { lum($0) < lum($1) } ?? SIMD3(0.1, 0.1, 0.1)
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(color(base * 0.7)))
                let R = max(size.width, size.height)
                for (i, c) in colors.enumerated() {
                    let fi = Double(i)
                    let px = 0.5 + 0.38 * sin(t * (0.16 + 0.03 * fi) + fi * 1.9)
                    let py = 0.45 + 0.36 * cos(t * (0.12 + 0.025 * fi) + fi * 2.7)
                    let center = CGPoint(x: px * size.width, y: py * size.height)
                    let r = R * (0.55 + 0.12 * sin(t * 0.09 + fi))
                    let g = Gradient(stops: [.init(color: color(c).opacity(0.9), location: 0),
                                             .init(color: color(c).opacity(0.45), location: 0.45),
                                             .init(color: color(c).opacity(0), location: 1)])
                    ctx.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: 2 * r, height: 2 * r)),
                             with: .radialGradient(g, center: center, startRadius: 0, endRadius: r))
                }
        }
    }

    private func lum(_ c: SIMD3<Double>) -> Double { 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z }
    private func color(_ c: SIMD3<Double>) -> Color { Color(.sRGB, red: c.x, green: c.y, blue: c.z) }

    /// 16×16 sample, 4×4×4 colour bins, the most populated distinct bins (3–5), a little more saturated
    nonisolated static func dominantColors(_ cg: CGImage) -> [SIMD3<Double>] {
        let n = 16
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var sum = [SIMD3<Double>](repeating: .zero, count: 64), cnt = [Int](repeating: 0, count: 64)
        for i in 0..<(n * n) {
            let c = SIMD3(Double(px[i * 4]), Double(px[i * 4 + 1]), Double(px[i * 4 + 2])) / 255
            let b = Int(min(3, c.x * 4)) * 16 + Int(min(3, c.y * 4)) * 4 + Int(min(3, c.z * 4))
            sum[b] += c; cnt[b] += 1
        }
        var picked: [SIMD3<Double>] = []
        for b in (0..<64).sorted(by: { cnt[$0] > cnt[$1] }) where cnt[b] > 0 {
            let c = sum[b] / Double(cnt[b])
            if picked.allSatisfy({ simd_length($0 - c) > 0.18 }) { picked.append(c) }
            if picked.count == 5 { break }
        }
        if picked.count == 1 { picked.append(picked[0] * 0.6) }   // a one-colour cover: a darker shade for depth
        return picked.map { c in   // +25 % saturation
            let m = (c.x + c.y + c.z) / 3
            return simd_clamp(SIMD3(repeating: m) + (c - SIMD3(repeating: m)) * 1.25, SIMD3(repeating: 0), SIMD3(repeating: 1))
        }
    }
}

/// 333: the horizontal inset of the 更多 ellipsis glyph inside its 44 pt tap frame (measured from the SF Symbol at the
/// row's 15 pt / medium / large configuration)
enum MoreGlyph {
    static let sideInset: CGFloat = {
        let cfg = UIImage.SymbolConfiguration(pointSize: DS.barButtonGlyph - 2, weight: .medium, scale: .large)
        let w = UIImage(systemName: "ellipsis", withConfiguration: cfg)?.size.width ?? 20
        return max(0, (DS.barButtonSize - w) / 2)
    }()
}

/// The cover play control acknowledges intent locally before MusicKit prepares its queue.
/// Actual playback, audio readiness and routing remain owned by AppleMusicStore.
private struct DetailPlaybackGlassButton: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Binding var feedback: PlaybackButtonFeedback
    let isPlaying: Bool
    let ink: Color
    var rowRequestPending = false
    var swipePlaybackPending = false
    let action: () -> Void
    private struct Observation: Equatable {
        let generation: Int
        let target: Bool?
        let actual: Bool
        let accepted: Bool
        let preparing: Bool
    }
    var body: some View {
        let displayed = feedback.displayed(actual: isPlaying)
        let observation = Observation(generation: feedback.generation, target: feedback.target,
                                      actual: isPlaying, accepted: feedback.accepted,
                                      preparing: music.isPreparing)
        GlassCircleButton(systemImage: displayed ? "pause.fill" : "play.fill",
                          accessibilityText: displayed ? L("暂停") : L("播放"),
                          ink: ink, replaceSymbol: true,
                          caption: displayed ? L("暂停") : L("播放"),
                          dimsContentWithOpacity: true) {
            // The page captures this intent and updates feedback synchronously before starting its worker.
            action()
        }
        .disabled(swipePlaybackPending || feedback.target != nil)
        .accessibilityLabel(displayed ? L("暂停") : L("播放"))
        .onChange(of: music.playbackRequestRevision) { _, _ in
            guard !rowRequestPending else { return }
            feedback.finish(accepted: music.playbackRequestAccepted)
        }
        .onChange(of: music.demoUnavailable) { _, unavailable in
            if unavailable { feedback.finish(accepted: false) }
        }
        .task(id: observation) {
            guard observation.target == observation.actual, observation.accepted,
                  !observation.preparing else { return }
            do { try await Task.sleep(for: .milliseconds(650)) }
            catch { return }
            guard !Task.isCancelled else { return }
            feedback.confirm(actual: observation.actual, generation: observation.generation)
        }
        .task(id: feedback.generation) {
            guard feedback.target != nil else { return }
            let generation = feedback.generation
            do { try await Task.sleep(for: .seconds(12)) }
            catch { return }
            guard !Task.isCancelled else { return }
            feedback.expire(generation: generation)
        }
    }
}
