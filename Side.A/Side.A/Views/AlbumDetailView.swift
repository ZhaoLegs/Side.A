import SwiftUI
import Combine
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

struct AlbumDetailView: View {
    /// Reuse the shared song buffer on redraw. A metadata refresh with the
    /// same ordered song IDs must not cancel an in-flight lyrics request.
    private struct LyricsPrefetchID: Equatable {
        let presented: Bool
        let songs: [Song]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.presented == rhs.presented && (lhs.songs == rhs.songs ||
                lhs.songs.elementsEqual(rhs.songs) { $0.id == $1.id })
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var sleep: SleepTimer
    @State private var discSpin = DetailDiscSpin()
    /// t236u：左上角关闭圆钮实测直径（首帧前用 44pt 兜底）
    var coverName: String = "sleeve_cutout"
    /// 真实 Apple Music 集合（nil = 内置演示专辑）
    var collection: MusicCollection? = nil
    /// 该集合的歌曲；nil = 仍在读取
    var songs: [Song]? = nil
    /// A merged home CD owns one queue, while each recording keeps its source release.
    var singleVersionAlbums: [MusicItemID: MusicCollection] = [:]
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
    /// jewel case lid-open settled (hints / chrome); disc spin is no longer gated on this (t1867u)
    var lidOpenSettled: Bool = true
    /// 326: opened as a sheet from the mini bar (slides; no flight hand-off; pull-down drags the whole page)
    var sheet: Bool = false
    var locatePlayingTrack = false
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
    var sheetViewport: DetailSheetViewport? = nil
    var openingViewport: DetailSheetViewport? = nil
    var bars = PlayerBarPlacement()
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.homeToolsEdge) private var toolsEdge
    private var sheetSides: EdgeInsets {
        guard let sheetViewport else { return EdgeInsets() }
        let rtl = layoutDirection == .rightToLeft
        return EdgeInsets(top: 0, leading: rtl ? sheetViewport.rightInset : sheetViewport.leftInset,
                          bottom: 0, trailing: rtl ? sheetViewport.leftInset : sheetViewport.rightInset)
    }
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
    let onToggleArtwork: () -> Void
    /// t131u：封面区横滑切专辑。dir = +1 下一张（左滑）/ −1 上一张（右滑）
    var canPage: (Int) -> Bool = { _ in false }
    /// t343u: the neighbouring album's cover (dir −1 / +1) for the pager peek; nil = no neighbour
    var neighbour: (Int) -> PagerPeek? = { _ in nil }
    var onSwipeBegan: () -> Void = {}
    var onPage: (Int) -> Void = { _ in }
    var onSwipeSettled: () -> Void = {}
    var pagingGeneration: Int = 0
    var autoplayPending = false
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

    @State private var measuredPageWidth: CGFloat?
    /// The opener captures the stationary window before the first animated frame.
    /// Use the same usable width as the padded GeometryReader until it reports.
    private var pageWidth: CGFloat {
        if let measuredPageWidth { return measuredPageWidth }
        guard let viewport = openingViewport else { return 402 }
        return max(1, viewport.size.width - viewport.leftInset - viewport.rightInset
                   - bars.insets.leading - bars.insets.trailing)
    }
    // The rail can outlive a rotation by one update. Use the stationary window
    // as well as the player placement, and keep narrow split windows stacked.
    private var splitDetail: Bool {
        guard let size = openingViewport?.size, size.width > size.height else { return false }
        return bars.width != nil && bars.sideTools && pageWidth >= 2 * DS.sleeve
    }
    private var coverColumnWidth: CGFloat {
        guard splitDetail, let viewport = openingViewport else { return pageWidth }
        return viewport.size.width / 2
    }
    private var panelLayout: AnyLayout {
        splitDetail ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
    }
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
    /// Keep a single, opaque artwork surface behind either orientation. The
    /// window crops the surplus at the right/bottom, so the top still follows
    /// a pull-down precisely. Never feed the larger size into the content.
    private var innerBackdropSide: CGFloat? {
        guard sheet, bars.width != nil, let size = openingViewport?.size else { return nil }
        return max(size.width, size.height)
    }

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
    // Lay out the largest lyrics viewport once. At rest its fade starts at the
    // bottom of the sleeve. The track table stays in its original slot throughout.
    private var lyricsExpansion: CGFloat { splitDetail ? 0 : DS.sleeve - LyricsCoverPark.slotHeight }
    private var lyricsRestOffset: CGFloat {
        lyricsParked || splitDetail ? 0 : lyricsExpansion - trackTableTopInset
    }
    @State private var barTopY: CGFloat = 0
    /// t219u：曲目表滚到底的接近程度 0…1（底部模糊在时间条上方的部分随之收拢，不挡最后一行）
    @State private var scrollEnd = DetailScrollEnd()
    /// t269u: user is scrolling lyrics by hand -> time bar slides out, lines sharpen
    @State private var lyricsManual = false
    @StateObject private var trackRows = TrackRows()
    @State private var locatedPlayingTrack = false
    @State private var loadingTracksPage: String?
    /// Observe the live view's models and pager together, including cached-to-cached changes.
    private var trackRowsReady: Bool {
        isPresented && landed && !closing && !swipeBusy
            && songs != nil && !trackRows.rows.isEmpty
    }
    /// 滑入距离 = 播放条高 42 + 底部间距 10 + 底部安全区（整条完全在屏幕外起步）
    /// （不在 body 里读 UIWindow：那会让整个详情层不渲染；底部安全区由页面 GeometryReader 写入）
    @State private var bottomSafe: CGFloat = 34
    private var barPadding: CGFloat { bars.usesDisplayBottom ? bars.bottom : 10 }
    private var barTravel: CGFloat { 42 + barPadding + (bars.usesDisplayBottom ? 0 : bottomSafe) }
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
    private var trackTableTopInset: CGFloat {
        if splitDetail { return DS.contentInset }
        // t2024u/t2026u: Duo outer screen fell into the fixed 64 pt branch. Screenshots (phone 15:11 vs outer 14:51,
        // both with the play row visible): play-row bottom → 盘面 top = phone 28.3 pt, outer 50.0 pt.
        // The phone formula keeps at least 64 pt. On the outer screen the smaller case lifts the play row,
        // so the list moves up by the measured 21.7 pt difference instead (64 − 21.7).
        if duoOuterDetail { return 42.3 }
        guard crateCase, bars.width != nil else { return crateCase ? 64 : 40 }
        let buttonBottom = caseControlsY + DS.barButtonSize
        return max(64, ceil(buttonBottom + 24 - DS.sleeve))
    }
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
    @State private var hintSession = DetailHintSession()
    private var hintScope: DetailHintHistory.Scope? {
        guard isPresented, landed, !closing, let collection else { return nil }
        return DetailHintHistory.scope(authorized: music.authorized, isDemo: DemoLibrary.isDemo(collection))
    }
    private var currentHint: AlbumHint? {
        guard hintSession.scope != nil, !closeIntent, !lyricsClosePending, hideCandidate == nil else { return nil }
        if swipeBusy, hintSession.swipeOrigin != nil { return .swipe }
        guard !swipeBusy, !flipBusy, coverControlsReady, chromeIn > 0.5 else { return nil }
        if lyricsMode {
            guard lyricsParked else { return nil }
        } else if !trackRowsReady || rowsHold || !rowsShown { return nil }
        let closed = crateCase && (lid?.value ?? pull) < 0.01
        let step = hintSession.next(lyrics: lyricsMode, closed: closed, canPage: canPage(1) || canPage(-1))
        // Paging is available throughout lid movement. Only a tap to see
        // lyrics needs to wait for an opening case to settle.
        if step == .lyrics && crateCase && !lidOpenSettled { return nil }
        return step
    }
    /// 325: true while the album-swipe drag is live; SwiftUI resets it on end AND on cancel (onEnded never runs for
    /// a cancelled drag — that left swipeX / dragPeek stuck: the case off-centre and the next album's case at the edge)
    @GestureState private var swipeLive = false
    /// Global frame of the bottom waveform capsule (seek + transport). Album swipe ignores drags that start inside it.
    @State private var waveformHitFrame: CGRect = .zero
    /// Song rows keep their own drag and tap handling; never begin album paging from this region.
    @State private var trackListHitFrame: CGRect = .zero
    /// t368u: neighbour pages rendered at ±page width while a drag / its settle runs (paging: the next cover tracks the finger)
    @State private var dragPeek = false
    /// t379u: invisible value whose spring completion releases the rows after a paging swap (see commitSwipe)
    @State private var rowGate: Double = 0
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
    @State private var acceptedRow: (song: Song, request: Int)?
    @State private var rowWorkerRunning = false
    @State private var justFollowed = false
    @State private var followBusy = false
    @State private var coverAxisV: Bool? = nil   // 334: the cover's own drag only handles the (sheet) pull-down now
    /// t354u: live mirror of the `lyricsMode` parameter for the same reason
    @State private var lyricsSideUp = false
    /// Apple palette first, then the displayed cover; neutral artwork stays white.
    @State private var theme = DetailTheme.onColor   // t640u
    @State private var sleeveTap: UUID?
    @State private var resolvedThemeCover: (key: String, image: UIImage)?
    private var themeKey: String { collection?.id ?? "demo:" + coverName }
    /// t1861u: accent for the opened-case left inlay (album tint, else detail theme ink).
    private var backInlayAccent: Color { PlayheadColor.tint(for: collection) ?? theme.ink }
    private var backTracks: CaseTrackPage? {
        // Real collections can share the fallback cover name with the demo.
        // Resolve the track against this album on every queue or catalog update.
        let version = currentVersionID
        let playing = collection == nil && music.demoCoverName == coverName
            ? music.demoTrack : songs?.firstIndex(where: { song in version.map { $0 == song.id } ?? music.isCurrent(song) })
        return CaseTrackPage(songs, playingIndex: playing)
    }
    /// t1862u: barcode seed — album/collection id (stable), else the cover name.
    private var backInlaySeed: String { collection?.id ?? coverName }
    /// Fine-print footer: long jewel-case legal block from real copyright or title / artist / year.
    private var backInlayFooter: [String] { [Self.inlayLegalCopy(collection: collection, title: title, artist: artist)] }

    private var discLetteringForPicker: DiscLettering {
        var year = ""
        if case .album(let album, _)? = collection, let date = album.releaseDate {
            year = String(Calendar.current.component(.year, from: date))
        } else if let date = collection?.releaseDate {
            year = String(Calendar.current.component(.year, from: date))
        }
        return DiscLettering(title: title, artist: artist, year: year, tracks: CaseTrackPage(allSongs: songs) ?? backTracks)
    }
    /// Shared with the home-crate closed back (t1870u); keep the opened left face wording identical.
    static func inlayLegalCopy(collection: MusicCollection?, title: String, artist: String) -> String {
        var name = title
        var who = artist
        var year: Int? = nil
        var copy: String? = nil
        if case .album(let album, _)? = collection {
            name = album.title
            who = album.artistName
            if let date = album.releaseDate {
                year = Calendar.current.component(.year, from: date)
            }
            if let raw = album.copyright?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                copy = raw
            }
        } else if let date = collection?.releaseDate {
            year = Calendar.current.component(.year, from: date)
        }
        let reserved = "All rights reserved. Unauthorized reproduction, copying, hiring, lending, public performance and broadcast of this recording are prohibited. The copyright in this sound recording and in all artwork and liner notes is reserved."
        if let copy {
            var lead = copy
            if !lead.hasSuffix(".") { lead += "." }
            if lead.range(of: "All rights reserved", options: .caseInsensitive) == nil {
                return lead + " " + reserved
            }
            if lead.range(of: "Unauthorized", options: .caseInsensitive) == nil {
                return lead + " Unauthorized reproduction, hiring, lending, public performance, and broadcast prohibited."
            }
            return lead
        }
        var head = "This album"
        if !name.isEmpty { head += " “\(name)”" }
        if !who.isEmpty { head += " by \(who)" }
        if let year {
            head += " ℗ & © \(year)."
        } else {
            head += "."
        }
        return head + " " + reserved
    }

    private struct ThemeRequestID: Equatable {
        let album: String
        let image: ObjectIdentifier?
    }
    private var themeRequestID: ThemeRequestID {
        ThemeRequestID(album: themeKey, image: themeCoverImage.map(ObjectIdentifier.init))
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

    /// Several remixes can share the exact MusicKit title and artist. Prefer the
    /// player identifiers before using the normal library/catalog name fallback.
    private var currentVersionID: MusicItemID? {
        guard !singleVersionAlbums.isEmpty, music.hasCurrentTrack else { return nil }
        if let id = music.currentSongID, singleVersionAlbums[id] != nil { return id }
        if let id = music.currentCatalogID, singleVersionAlbums[id] != nil { return id }
        if let id = music.currentSongCatalogID, singleVersionAlbums[id] != nil { return id }
        return songs?.first(where: { music.isCurrent($0) })?.id
    }

    private var actionCollection: MusicCollection? {
        guard !singleVersionAlbums.isEmpty, let id = pendingTrackID ?? currentVersionID else { return collection }
        return singleVersionAlbums[id] ?? collection
    }

    /// t319u: the lyrics belong to the album on screen. Its playing track (ApplicationMusicPlayer's current entry,
    /// matched by song / catalog ID) when this album is playing, otherwise its first playable track — never a
    /// track from another album (Build 181's t304 fallback to `music.currentSong` showed the old song here).
    private var lyricsSong: Song? {
        guard let songs, !songs.isEmpty else { return nil }
        if let id = currentVersionID, let version = songs.first(where: { $0.id == id }) { return version }
        return LyricsTarget.index(count: songs.count, isCurrent: { music.isCurrent(songs[$0]) },
                                  playable: { songs[$0].playParameters != nil }).map { songs[$0] }
    }

    private var headerOpacity: Double {
        sheetShow ? 1 : isPresented ? (closing ? stage(0) : (landed ? chromeIn : 0)) : 0
    }

    @ViewBuilder private var albumPage: some View {
        let _ = TracklistProfile.count("AlbumDetailView.body")
        let _ = GridScrollProfile.recordUpdate("AlbumDetailView")
        // Anchor the upright case to the visible title instead of the larger system inset.
        let columnTop = bars.portraitTools && crateCase ? bars.tabTop : (bars.sideTools ? max(topInset, bars.tabTop) : topInset)
        let alignHeader = bars.portraitTools || (bars.width != nil && bars.sideTools)
        ZStack(alignment: .top) {
            // t335u: colour = the home grid's covers (static snapshot, heavily blurred + white wash), not a drawn tint
            // t640u: the album's own colours, heavily blurred + darkened for white text (was the blurred home grid)
            if !sheet { backdropLayers }   // 339: the sheet draws them behind its content column instead (below)
            GeometryReader { geo in
                Color.clear
                    .onChange(of: geo.size.width, initial: true) { _, w in
                        if w > 0 { measuredPageWidth = w }
                    }
                    .onChange(of: geo.safeAreaInsets.bottom, initial: true) { _, b in bottomSafe = b > 0 ? b : 34 }
            }
            .padding(bars.insets)
            .padding(sheetSides)
            VStack(spacing: 0) {
                // 297: structural — the chrome is only in the hierarchy while presented AND (landed or closing). Opacity
                // gating alone kept failing on device (glass buttons can outlive a parent opacity / a late chromeIn
                // animation); once the close completes (isPresented false) the header is removed outright.
                Group {
                    if chromeLive { header } else { Color.clear }
                }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: bars.width == nil ? 32 : nil)
                    .frame(minHeight: bars.width == nil ? nil : DS.barButtonSize)
                    .modifier(DetailPullGeometryProbe(label: "header"))
                    .offset(y: alignHeader ? bars.tabTop - columnTop : 0)
                    .padding(.bottom, crateCase && !splitDetail && !bars.portraitTools ? -JewelCase.detailLift : 0)
                    // t325u: open → hidden until landed, then 0.2s easeOut; close → the existing contentAlpha fade-out
                    // 294: only once landed (or while closing) — a reopen straight after a close coalesced isPresented
                    // false → true, so chromeIn kept its old 1 and the chevron showed over the home grid at zoom 0
                    .opacity(headerOpacity)   // 338 sheet; fade only once shrink starts (not during lid close)
                    .zIndex(3)

                panelLayout {
                    AnyView(sleeveView
                    .scaleEffect(pagerArrivalScale)
                    // t593u: gyro tilt on the settled artwork only (inside the hand-off; off during the open / close flight)
                    .modifier(GyroTilt(active: isPresented && landed && settled && !closing, lightOnly: lyricsMode))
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
                        // Measure the closed landing once, independent of the lid animation.
                        .scaleEffect(closedCaseAdjustment)
                    )
                    // Flatten only the CD faces. A native Menu temporarily lifts its
                    // anchor; including that anchor in this layer also lifts the cover.
                    .compositingGroup()
                    // Include the measured landing frame in the scale, leaving controls at full size.
                    .scaleEffect(caseRenderScale)
                    .overlay(alignment: .topLeading) {
                        if !splitDetail {
                            albumActions
                                .modifier(CaseOrSleeveAnchor(caseMode: crateCase, pageWidth: coverColumnWidth, caseControlsY: caseControlsY,
                                                             lid: crateCase ? nil : lid, pull: pull, hold: holdSleeveScale))
                                .transaction(value: coverColumnWidth) { $0.animation = nil }
                                // Cancel the pager offset so the controls stay put while cases swipe.
                                .offset(x: crateCase ? -swipeX : 0)
                        }
                    }
                    // t379u: the row-release gate needs one animated reader, else its spring completes at once
                    .background { Color.clear.frame(width: 1, height: 1).opacity(rowGate).allowsHitTesting(false).accessibilityHidden(true) }
                    .background { pagerPeeks }
                    .environment(\.closedCaseAdjustment, closedCaseAdjustment)
                    // t131u：只在封面区横滑翻专辑（位移在 SleeveFrameKey 测量之后，不影响转场终点）
                    .offset(x: swipeX)
                    .opacity(jumpFade)
                    // Move only the case, keeping the measured rest frame and the track table stationary.
                    // In two columns the lyrics already have the full height. Leave the
                    // turned case in its own column instead of covering the lyrics.
                    .modifier(LyricsCoverPark.Effect(active: lyricsParked && !splitDetail, pageWidth: coverColumnWidth,
                                                             mirrorLeft: duoOuterDetail))   // t2036u: Duo outer parks top-left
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
                    .modifier(DetailArtworkColumn(width: splitDetail ? coverColumnWidth : nil, topInset: artworkTopInset))
                    // The flattened CD and its controls keep their order above lyrics.
                    .zIndex(lyricsMode || lyricsParked || lyricsClosePending ? 2 : 0)

                )   // t1964u: type-erased to keep the detail layout type shallow
                AnyView(ZStack {
                    if collection != nil {
                        // t160u：曲目表 ⇄ 歌词，同一位置交叉淡变（只动 opacity）
                        ZStack(alignment: .top) {
                            realTrackTable
                                .transformEnvironment(\.detailLive) { if lyricsMode && lyricsParked { $0 = false } }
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
                                            LyricsPanel(song: song, songs: songs, collection: collection,
                                                        albumTitle: singleVersionAlbums[song.id]?.title ?? title,
                                                        fromCatalog: collection.isCatalog,
                                                        onPlayedAlbum: onPlayedAlbum,
                                                        restOffset: lyricsRestOffset,
                                                        restInset: lyricsParked || splitDetail ? 0 : trackTableTopInset,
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
                                            .offset(y: -lyricsRestOffset / 2)
                                    }
                                }
                                .padding(.top, -lyricsExpansion)
                                .offset(y: lyricsRestOffset)
                                .animation(reduceMotion ? nil : (lyricsParked ? LyricsCoverPark.park : LyricsCoverPark.unpark),
                                           value: lyricsParked)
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
                        .padding(.top, trackTableTopInset)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TrackInset.space)).maxY } action: { listBottomY = $0 }
                        // t251u：整个曲目表 / 歌词容器一次性淡入（不逐行），落定后比标题晚 0.06s
                        // t286u: on open the rows stagger in themselves; the container only does the 0.15s close fade
                        .opacity(closing && !sheet ? listIn : 1)   // fade with shrink (setCopy/listIn 0.15s); not during lid close
                    } else {
                        VStack(spacing: 0) {
                            trackTable
                                .padding(.horizontal, DS.contentInset)
                                .padding(.top, trackTableTopInset)

                            releaseCard
                                .padding(.horizontal, DS.contentInset)
                                .padding(.top, 22)
                                .modifier(rowReveal(AlbumData.tracks.count + 1))

                            Spacer(minLength: 8)
                        }
                    }
                })   // t1964u: end erased track/lyrics block
                }

                // Reclaim the inset mirrored for the centered player. The track
                // column still begins at the window midpoint.
                .padding(.leading, splitDetail ? pageWidth / 2 - coverColumnWidth : 0)

                AnyView(waveform
                    // t219u：时间条顶边（布局位置；滑入动画的 offset 在后面，不影响这里测得的值）
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TrackInset.space)).minY } action: { barTopY = $0 }
                    // 与首页 mini player 同宽（与系统 Tab bar 胶囊对齐）
                    .padding(.horizontal, DS.tabBarSideInset)
                    .frame(maxWidth: bars.width)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, barPadding)
                    // 底部渐变高斯模糊：从播放条顶部往上 24pt 处的全透明，渐变到屏幕底边最强；
                    // 与首页 mini player 下的系统 scroll-edge 模糊效果对应。
                    // t166u：底部渐变高斯模糊改为独立的更高一层（见 bottomFade），只淡入淡出、不随播放条位移
                    .background(alignment: .bottom) {
                        bottomFade
                            // Sheets have explicit side insets. Zoom entries also have a system safe area.
                            .padding(.leading, -sheetSides.leading - bars.insets.leading)
                            .padding(.trailing, -sheetSides.trailing - bars.insets.trailing)
                            .ignoresSafeArea(.container, edges: .horizontal)
                            .offset(y: -waveformVerticalOffset)
                    }
                    // t157u：封面放大结束（landed）后，播放条从屏幕底边外向上滑入 + 淡入（spring 0.4s，bounce 0）；
                    // 关闭时仍随 contentAlpha 一起 0.12s 快速淡出（不位移）
                    .opacity(sheetShow ? 1 : closing ? contentAlpha : (contentAlpha > 0.001 ? Double(barIn) : 0))
                    .allowsHitTesting(!swipeBusy)
                    // Entrance and lyric scrolling pause while the whole page follows a dismiss gesture.
                    .offset(y: waveformVerticalOffset)
                )   // t1964u: type-erased to keep the detail layout type shallow
            }
            .padding(.top, columnTop)
            .padding(.bottom, bars.usesDisplayBottom ? 0 : bottomInset)
            .padding(bars.insets)
            .padding(sheetSides)   // Keep controls inside the system rail, the backdrop edge-to-edge.
            // 339 (user t1143u): mini-bar sheet — the backdrop is the content column's own background, so backdrop and
            // content are one moving layer (inside the slide SwiftUI re-derives the column's top inset from the on-screen
            // position in the last 62pt, which moved the content but not a separate page-level backdrop → a time / position
            // offset between them). 12pt continuous top corners (t1144u) clip the two together. Other entries: unchanged.
            .background(alignment: .topLeading) {
                if sheet {
                    backdropLayers
                        .frame(width: innerBackdropSide, height: innerBackdropSide)
                        .allowsHitTesting(false)
                }
            }
            // Clipping the inner backdrop to the old window exposes the home
            // covers at both corners and across the rotating edge.
            .clipShape(SheetTopClip(radius: sheet && innerBackdropSide == nil ? 12 : 0))
            // Zoom entries still respect the side safe area. The rail lives
            // outside the content clip, but moves with the same dismiss gesture.
            .overlay {
                if (splitDetail || duoOuterDetail) && chromeLive {
                    sideCollapseButton
                        .opacity(headerOpacity)
                        .ignoresSafeArea(.container, edges: .horizontal)
                    // t2034u: the bottom side rail belongs to the split (inner) layout only; on the Duo outer
                    // screen the actions stay in the row under the case, so don't repeat 收藏 / 更多 at the bottom.
                    if splitDetail, collection != nil {
                        albumActions
                            .modifier(SideToolPlacement(edge: .trailing))
                            .opacity(jumpFade)
                    }
                }
            }
            // Switching columns also moves the actions between two hosts.
            // Do not dissolve the old controls over the new ones during rotation.
            .transaction(value: splitDetail) { transaction in
                guard bars.width != nil else { return }
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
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
        .ignoresSafeArea(.container, edges: bars.usesDisplayBottom && !sheet ? .bottom : [])
    }

    private var interactivePage: some View {
        albumPage
        // Horizontal paging remains available around the detail page, while song rows reserve
        // their drag path for scrolling and reliable tap-to-play.
        .simultaneousGesture(albumSwipe, including: landed && !closing && !lyricsMode && !lyricsClosePending ? .all : .subviews)
        .onPreferenceChange(WaveformScrubFrameKey.self) { waveformHitFrame = $0 }
        .onPreferenceChange(TrackListSwipeFrameKey.self) { trackListHitFrame = $0 }
        .overlay {
            AlbumGestureHint(step: currentHint, scope: hintScope, parkedLeft: duoOuterDetail)
                .collectionFeedback(music.actionFeedback, visible: isPresented && !closing)
        }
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
            trackRows.prepare(tracks ?? [], pageID: collection?.id ?? "none", versionTitle: versionTitle)
        }
        .onAppear {
            startReveal(delay: openRevealDelay)
            // 横滑换专辑时详情视图会重建（@State 归零），封面早已落定 → 时间条直接保持显示，不再消失
            if landed && !closing {
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { barIn = 1 }
            }
        }
        .onChange(of: motionStart) { _, _ in
            startReveal(delay: openRevealDelay)
            guard miniArtwork != nil else { return }
            discSpin = DetailDiscSpin()
            discSpin.setPlaying(discSpinning, naturalEnd: false, at: Date())
        }
        .onChange(of: discSpinning, initial: true) { _, playing in
            let naturalEnd = music.playbackEndedNaturally && !music.isPlaying && !closing && isPresented && !reduceMotion
            discSpin.setPlaying(playing, naturalEnd: naturalEnd, at: Date())
        }
        .task(id: discSpin.coastEnd) {
            guard let end = discSpin.coastEnd else { return }
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
            catch { return }
            discSpin.finishCoast(at: end)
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
                    // An interrupted drag must not offset the next album.
                    if !swipeBusy && swipeX != 0 {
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
                // Avoid starting CoreMotion and video decoders during the lid
                // ramp. The playback clock and controls remain independent.
                guard landToken == token, landed, !closing else { return }
                if lid != nil, FrameRamp.join(.lid, target: 1, { _ in
                    FrameRamp.nextFrame {
                        if landToken == token, landed, !closing { settled = true }
                    }
                }) { return }
                settled = true
            }
        }
    }

    var body: some View {
        interactivePage
        .onChange(of: hintScope, initial: true) { _, scope in
            hintSession = DetailHintSession(scope: scope)
        }
        .onChange(of: swipeBusy) { _, busy in
            if !busy, hintScope != nil { hintSession.settled(on: collection?.id) }
        }
        .onChange(of: lidOpenSettled) { _, opened in
            if opened, hintScope != nil { hintSession.arrived(.openCase, album: collection?.id) }
        }
        .onChange(of: !flipBusy && !lyricsClosePending && !closeIntent && lyricsMode == lyricsParked) { _, settled in
            if settled, hintScope != nil {
                hintSession.arrived(lyricsMode ? .lyrics : .tracks, album: collection?.id)
            }
        }
        .onDisappear {
            if let pendingRowRequest { music.cancelPlaybackWait(for: pendingRowRequest.playbackRequest) }
            pendingRowRequest = nil
            acceptedRow = nil
            coverPlaybackFeedback = PlaybackButtonFeedback()
            invalidateRowRelease()
        }
        .onChange(of: collection?.id) { _, _ in
            trackRows.prepare(songs ?? [], pageID: collection?.id ?? "none", versionTitle: versionTitle)
            invalidateRowRelease()
            hideCandidate = nil
            // The checkmark confirms the previous album's follow action; the next album starts clean.
            justFollowed = false
            scrollEnd = DetailScrollEnd()
            if let pendingRowRequest { music.cancelPlaybackWait(for: pendingRowRequest.playbackRequest) }
            pendingRowRequest = nil
            acceptedRow = nil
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
            if now && !sheet { setCopy(0, animated: true) }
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
        .task(id: LyricsPrefetchID(presented: isPresented, songs: songs ?? [])) {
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
        let next = await DetailTheme.playback(for: collection, image: themeCoverImage?.cgImage, themeKey: themeKey)
        guard !Task.isCancelled else { return }
        if theme != next { theme = next }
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

    /// Start the track rows when the cover reaches 85% of its opening path.
    private var openRevealDelay: Double { Motion.zoomOpenRevealAt }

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

    // MARK: - t599u 左缘滑动收起

    static let edgeZone: CGFloat = 28
    /// t598u: album whose artist the follow button toggles (albums only, authorised)
    private var followTarget: MusicCollection? {
        guard music.authorized, let c = actionCollection, case .album = c else { return nil }
        return c
    }

    // MARK: - 封面横滑切专辑（t131u）

    /// 判定阈值：最小 10pt 才开始识别；|dx| > 1.4·|dy| 才算横向主导（否则交给列表纵向滚动）；
    /// 松手位移 > 70pt 或预测位移 > 160pt 即翻页；首尾专辑橡皮筋阻尼。
    private func beginDismissDrag(_ dy: CGFloat) {
        let offset = waveformVerticalOffset
        withoutAnimation {
            if dismissBarOffset == nil { dismissBarOffset = offset }
            pullDownY = max(0, dy)
            onDismissDrag(pullDownY)
        }
    }

    private func cancelDismissDrag() {
        withAnimation(Motion.poolOpen) { pullDownY = 0 }
        onDismissCancel {
            withoutAnimation { self.dismissBarOffset = nil }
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
                    if !pullingDown { pullingDown = true; ZoomLog.log("PULLDOWN begin") }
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
                // WaveformBar's scrub gesture and treat a seek as a pager swipe.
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
                    if swipeAxisH == true { swipeBase = dx; onSwipeBegan(); dragPeek = true }   // t343u / t350u / t368u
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
                    hintSession.swipeOrigin = collection?.id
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
        guard neighbour(dir) != nil else { slideAlbum(dir: dir); return }
        // t368u: paging — the pager (current + neighbour at ±w) springs on until the neighbour sits exactly at centre,
        // then the page swaps with swipeX = 0 in one no-animation transaction (the neighbour already rendered the reset
        // state the new page starts in → no pop, never two covers on one spot). Spring = the old in-slide's 0.38 / 0.86.
        dragPeek = true
        var enter = Transaction(); enter.disablesAnimations = true
        withTransaction(enter) {
            incomingPeekDirection = dir
            incomingPeekScale = Self.pagerArrivalStartScale
        }
        let w = coverColumnWidth > 0 ? coverColumnWidth : UIScreen.main.bounds.width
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

    /// Use the same out/swap/in animation when no neighbour is mounted or the target is explicit.
    private func slideAlbum(dir: Int, target: MusicCollection? = nil) {
        let out = -CGFloat(dir) * (coverColumnWidth + 40)
        withAnimation(.easeIn(duration: 0.16), completionCriteria: .logicallyComplete) {
            swipeX = out
        } completion: {
            // t328u: new album's rows start hidden; they rise once the swipe settles
            do { var h = Transaction(); h.disablesAnimations = true; withTransaction(h) {
                invalidateRowRelease()
                rowsHold = true; rowsSlide = true; rowsLive = false; rowSlideDir = 1
            } }
            if let target { onJump(target) } else { onPage(dir) }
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
                    guard target != nil else { return }
                    // 300: programmatic page change (auto-next / skip into the next album) — make sure the new album's rows
                    // come in even if its tracks arrive late or a reveal flag was left off
                    ensureRowsVisible("jump settle")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { ensureRowsVisible("jump +0.6s") }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { ensureRowsVisible("jump +1.5s") }
                }
            }
        }
    }

    /// t347u: the case remains the tap target on both sides.
    private func coverTapped(user: Bool) {
        if user, !lyricsMode || lyricsParked {
            hintSession.tapped(album: collection?.id, lyrics: lyricsMode,
                               closed: crateCase && (lid?.value ?? pull) < 0.01)
        }
        // 325: never open / flip a case that is parked off-centre (any leftover pager offset glides back first)
        if !swipeBusy && swipeX != 0 {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { swipeX = 0 }
            dragPeek = false
        }
        onToggleArtwork()
    }

    @ViewBuilder
    private func albumActionIcon(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        if splitDetail {
            GlassCircleButton(systemImage: symbol, accessibilityText: label, ink: chromeIconInk,
                              replaceSymbol: true, action: action)
        } else {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: DS.barButtonGlyph - 2, weight: .medium))
                    .imageScale(.large)
                    .foregroundStyle(chromeIconInk)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: DS.barButtonSize, height: DS.barButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
        }
    }

    /// A single set of actions for both the stacked and two-column layouts.
    private var albumActions: some View {
        let layout = splitDetail ? AnyLayout(VStackLayout(spacing: DS.sideToolGap)) : AnyLayout(HStackLayout(spacing: 0))
        // The waveform owns lyrics playback. Leave the other three buttons in
        // their existing slots beside the lyrics, outside the scrolling column.
        let showActions = splitDetail || !lyricsMode
        let actionOpacity = !showActions || closing ? 0 : (sheetShow ? 1 : min(chromeIn, followAlpha))
        let actionsEnabled = showActions && !closing && !swipeBusy && coverControlsReady
        return layout {
            if chromeLive, collection != nil {
                let thisPlaying = music.isPlaying && pendingTrackID == nil && albumIsPlaying
                let canPlay = songs?.contains { $0.playParameters != nil } == true
                DetailPlaybackGlassButton(feedback: $coverPlaybackFeedback,
                                          isPlaying: thisPlaying, ink: theme.ink, iconOnly: splitDetail,
                                          rowRequestPending: pendingRowRequest != nil,
                                          autoplayPending: autoplayPending) {
                    requestCoverPlayback()
                }
                .sensoryFeedback(.impact(weight: .light), trigger: coverPlayTick)
                .opacity(lyricsMode || closing ? 0 : (sheetShow ? 1 : min(chromeIn, followAlpha)) * (canPlay || autoplayPending ? 1 : 0.4))
                .animation(.easeOut(duration: 0.15), value: closing)   // 321
                .allowsHitTesting((canPlay || autoplayPending) && !closing && !swipeBusy && !lyricsMode && coverControlsReady)
                .accessibilityHidden(lyricsMode)
            }
            if !splitDetail { Spacer(minLength: 0) }
            if chromeLive, let fc = followTarget {
                let following = music.isFollowing(fc)
                // The compact row briefly confirms a follow. The side rail
                // keeps the checkmark and offers the menu's unfollow action.
                let shown = !following || justFollowed || splitDetail
                let label = splitDetail && following ? L("取消关注")
                    : String(format: following ? L("已关注 %@") : L("关注 %@"), fc.artist)
                albumActionIcon(following ? "checkmark" : "plus", label: label) {
                    guard !followBusy, !following || splitDetail else { return }
                    followBusy = true
                    followTick += 1
                    justFollowed = !following
                    Task {
                        if following {
                            await music.toggleFollow(fc, forceVisibleUpdate: true)
                        } else {
                            await music.toggleFollow(fc)
                        }
                        followBusy = false
                        guard !following else { return }
                        try? await Task.sleep(for: .seconds(0.9))
                        withAnimation(.easeOut(duration: 0.25)) { justFollowed = false }
                    }
                }
                .accessibilityAddTraits(following ? .isSelected : [])
                .sensoryFeedback(.impact(weight: .light), trigger: followTick)
                .opacity(shown ? actionOpacity : 0)
                // 341 (user): album switch (swipe / jump) — 关注 fades out as the switch commits and back in once
                // it settles (the artist may change), instead of snapping; swipe curves untouched
                .opacity(swipeBusy ? 0 : 1)
                .animation(.easeOut(duration: swipeBusy ? 0.12 : 0.2), value: swipeBusy)
                // 328: 关注 leftmost of 关注/收藏/更多; hidden (followed) → its slot collapses to 0, no gap
                .frame(width: shown ? (splitDetail ? DS.sideToolSize : DS.barButtonSize) : 0, alignment: .trailing)
                .clipped()
                .animation(.easeOut(duration: 0.15), value: closing)   // 321
                .animation(.easeOut(duration: 0.25), value: shown)
                .allowsHitTesting(shown && actionsEnabled)
                .accessibilityHidden(!shown || !showActions)
            } else if chromeLive && splitDetail {
                // No artist target on playlists or before Apple Music authorization.
                GlassCircleButton(systemImage: "plus", accessibilityText: L("关注歌手"),
                                  ink: chromeIconInk, dimsContentWithOpacity: true) {}
                    .disabled(true)
                    .opacity(actionOpacity)
                    .accessibilityHidden(!showActions)
            }
            if chromeLive, let collection = actionCollection {
                let liked = music.isLoved(collection)
                albumActionIcon(liked ? "star.fill" : "star", label: liked ? L("取消收藏") : L("收藏")) {
                    Task { await music.toggleLove(collection) }
                }
                .sensoryFeedback(.impact(weight: .light), trigger: liked)
                .opacity(actionOpacity)
                .animation(.easeOut(duration: 0.15), value: closing)
                .allowsHitTesting(actionsEnabled)
                .accessibilityHidden(!showActions)
            }
            // 327 (user): 更多 moved from the top bar into this row, outermost — 328 order: 关注, 收藏, 更多
            if chromeLive, let collection {
                Group {
                    if splitDetail {
                        GlassCircleMenu(systemImage: "ellipsis", accessibilityText: L("更多"),
                                        ink: chromeIconInk) { detailMenu(collection) }
                    } else {
                        Menu { detailMenu(collection) } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: DS.barButtonGlyph - 2, weight: .medium))
                                .imageScale(.large)
                                .foregroundStyle(chromeIconInk)   // 328: 80% shared with collapse
                                .frame(width: DS.barButtonSize, height: DS.barButtonSize)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, -MoreGlyph.sideInset)
                        .accessibilityLabel(L("更多"))
                    }
                }
                .opacity(actionOpacity)
                .animation(.easeOut(duration: 0.15), value: closing)
                .allowsHitTesting(actionsEnabled)
                .accessibilityHidden(!showActions)
            }
        }
        // Keep the same controls mounted across the flip so their frames stay fixed.
        .animation(.easeOut(duration: lyricsMode ? 0.15 : 0.2), value: lyricsMode)
    }

    private var artworkPageWidth: CGFloat {
        // Changing the column center should not enlarge the open case.
        let width = splitDetail ? pageWidth / 2 : coverColumnWidth
        return crateCase ? bars.casePageWidth(width) : width
    }

    private var detailCaseScale: CGFloat {
        guard splitDetail, crateCase else { return crateCase ? bars.detailCaseScale : 1 }
        // The projector already removes both margins. Keep them clear after scaling
        // the case and its neighbours together, even in a narrower split window.
        let inset = 2 * DS.contentInset
        return min(DS.duoLandscapeDetailCaseScale, (coverColumnWidth - inset) / (artworkPageWidth - inset))
    }

    /// t2010u: Duo outer screen (side tools, not the unfolded display).
    private var duoOuterDetail: Bool { crateCase && bars.sideTools && bars.width == nil && !splitDetail }

    private var artworkTopInset: CGFloat {
        if duoOuterDetail {
            // Match the phone gap between the title and the closed case: the 0.81 case leaves more
            // empty slot above it, so remove that difference from the phone's 20 pt inset.
            // t2013u: the case shrinks around the slot centre, so its top edge moves down by
            // half the case height × (1 − scale), not by the empty slot margin × (1 − scale).
            return 20 - (1 - detailCaseScale) * JewelCase.detailCaseRect.height / 2
        }
        guard crateCase, bars.portraitTools else { return 20 }
        // The unscaled slot already contains half the difference above the case.
        return DS.duoPortraitCaseTopGap - (DS.sleeve - DS.duoPortraitClosedCaseSize.height) / 2
    }

    private var caseRenderScale: CGSize {
        guard crateCase, bars.portraitTools else {
            let scale = detailCaseScale
            return CGSize(width: scale, height: scale)
        }
        let fitted = JewelCaseOpen<EmptyView, EmptyView>.openPlacement(pageWidth: artworkPageWidth).size
        let target = DS.duoPortraitOpenCaseSize
        return CGSize(width: min(1, target.width / fitted.width),
                      height: min(1, target.height / fitted.height))
    }

    private var closedCaseAdjustment: CGSize {
        guard crateCase, splitDetail || bars.portraitTools else { return CGSize(width: 1, height: 1) }
        let base = JewelCase.detailCaseRect.size
        let target = splitDetail ? DS.duoLandscapeClosedCaseSize : DS.duoPortraitClosedCaseSize
        let scale = caseRenderScale
        // t1988u: the unfolded portrait closed case matches the phone detail case, so it may scale up as well as down.
        let capW: CGFloat = (!splitDetail && bars.portraitTools) ? .greatestFiniteMagnitude : 1
        let capH: CGFloat = (!splitDetail && bars.portraitTools) ? .greatestFiniteMagnitude : 1
        return CGSize(width: min(capW, target.width / (base.width * scale.width)),
                      height: min(capH, target.height / (base.height * scale.height)))
    }

    private var caseControlsY: CGFloat {
        guard crateCase else { return 0 }
        let center = DS.sleeve / 2
        let bottom = JewelCaseOpen<EmptyView, EmptyView>.lowestY(pageWidth: artworkPageWidth)
        if duoOuterDetail {
            // t2010u: the phone gap under the closed case is lowestY + 32 - closedBottom (lowestY is the
            // closed bottom on phone widths). Keep the same distance under the visible closed-case bottom.
            let closedBottom = center + JewelCase.detailCaseRect.height / 2
            // lowestY above is computed for this outer screen's width, where the open case can reach
            // below the closed bottom. The phone gap is 32 pt under the closed bottom, so use 32.
            return center + (closedBottom - center) * caseRenderScale.height + 32
        }
        return center + (bottom - center) * caseRenderScale.height + 32
    }

    @ViewBuilder private var pagerPeeks: some View {
        let w = coverColumnWidth > 0 ? coverColumnWidth : UIScreen.main.bounds.width
        if dragPeek {
            ZStack {
                ForEach([-1, 1], id: \.self) { dir in
                    if let n = neighbour(dir) {
                        SleeveArtwork(coverName: n.coverName, artwork: n.artwork, official: n.official,
                                      pull: n.discPulled ? 1 : 0, flip: 0,
                                      spin: .degrees(discClock.angle(Date())), pageWidth: artworkPageWidth,
                                      backInlaySeed: n.collectionID ?? n.coverName)
                        .frame(width: DS.sleeve, height: DS.sleeve)
                        .scaleEffect(caseRenderScale)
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

    /// t341u/t342u: now-playing bubble tap → back to the playing album. Any target with a known home-page position uses
    /// the normal directional swipe directly; only an album outside the pager uses the fade fallback.
    /// Never page through the albums in between. Already on the playing album: nothing.
    /// 410 (t1468u): direction follows the signed home-order offset, not the swipe heading.
    /// Swiped left (later pages, offset < 0) → playing album enters from the left, moving right (dir -1).
    /// Swiped right (earlier pages, offset > 0) → enters from the right, moving left (dir 1).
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

    private func commitJump(to c: MusicCollection, dir: Int = 1) {
        swipeBusy = true
        slideAlbum(dir: dir, target: c)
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

    private var innerTitle = SideATextFont(.title3, weight: .semibold)
    private var innerArtist = SideATextFont(.footnote)

    private var header: some View {
        HStack(spacing: 0) {
            if splitDetail || duoOuterDetail {
                // Balance the empty trailing slot when the control moves to the rail.
                // t2025u: Duo outer screen also moves collapse to the right side rail (sideCollapseButton).
                Color.clear.frame(width: DS.barButtonSize, height: 1).accessibilityHidden(true)
            } else {
                Button(action: collapseDetail) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: DS.barButtonGlyph, weight: .medium))
                        .imageScale(.large)
                        .foregroundStyle(chromeIconInk)
                        .frame(width: DS.barButtonSize, height: DS.barButtonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("关闭"))
            }

            // t129u：标题 / 艺人各限一行，超长在右侧以 … 截断；占满两按钮之间（两侧各留 10pt），绝不压到按钮
            VStack(spacing: bars.width == nil ? 2 : DS.albumHeadingGap) {
                // t188u：横滑换专辑时，标题 / 艺人与迷你播放条同款逐词上飘（FloatingText，同一组参数）；
                // 放不下时整行上飘 + 单行 … 截断；颜色跟随主题色
                // Resolve the lyric title, artist and animation key from the same song.
                let song = lyricsMode ? lyricsSong : nil
                let key = song.map { themeKey + "|lyrics|\($0.id)" } ?? themeKey
                FloatingText(key: key,
                             tokens: FloatingText.words(song?.title ?? title,
                                                        font: bars.width == nil ? .system(size: 16, weight: .semibold) : innerTitle.font),
                             color: theme.ink, alignment: .center, animateOnAppear: false)
                FloatingText(key: key,
                             tokens: FloatingText.words(song?.artistName ?? artist,
                                                        font: bars.width == nil ? .system(size: 12) : innerArtist.font),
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
            // t1915u: the appearance drawer entry sits in the top-right slot, level with the collapse chevron
            Color.clear.frame(width: DS.barButtonSize, height: 1).accessibilityHidden(true)
        }
        .padding(.horizontal, DS.contentInset)
    }

    private func collapseDetail() {
        if lyricsMode || flip >= 90 { onLyricsClose() } else { onClose() }
    }

    private var sideCollapseButton: some View {
        let leading = toolsEdge == .leading
        // Match the vertical status capsule and leave one button gap below its two slots.
        return GlassCircleButton(systemImage: "chevron.down", accessibilityText: L("关闭"),
                                 ink: chromeIconInk, action: collapseDetail)
            .environment(\.glassCircleSize, DS.sideToolSize)
            .accessibilityIdentifier("detail.collapse")
            .padding(leading ? .leading : .trailing, DS.contentInset)
            // t2033u: on the Duo outer screen the vertical system status bar (time, battery, Wi-Fi, dots) reaches
            // about 151 pt (device screenshot 15:34) and the button at 136 pt covered its battery / dots.
            // Move it down by 27 pt so its top sits at 163 pt, one gap below the status bar.
            .padding(.top, DS.sideBarEdgeInset + 2 * DS.sideToolSize + 2 * DS.miniPlayerGap + (duoOuterDetail ? 27 : 0))
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: leading ? .topLeading : .topTrailing)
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
        // Lid motion never restarts a running disc.
        if miniArtwork != nil, !landed { return false }
        if collection != nil { return albumIsPlaying && music.isPlaying }
        return music.demoPlaying
    }
    /// t397u: split out of body (type-checker budget); identical modifiers to the former TimelineView content
    private var sleeveView: some View {
        // 346 (user t1221u / t1222u: 点 CD 合起后翻到背面的那一下丢了): the live-lid sleeve is a value view (flip, hold,
        // page width are its own fields). 343's LidRead took a closure that captured them; SwiftUI can't compare
        // closures, so the wrapper was often treated as unchanged and its body (the SleeveArtwork with the new `flip`)
        // was not re-run — the animated flip to the lyrics side never reached the case; only lid writes re-rendered it.
        Group {
            if let lid {
                LiveSleeve(lid: lid, coverName: coverName, artwork: collection?.artwork, official: collection?.officialQuery,
                           snapshot: miniArtwork, flip: flip, spinClock: discClock, pageWidth: artworkPageWidth, hold: holdSleeveScale,
                           onCoverResolved: onThemeCoverResolved,
                           backTracks: backTracks,
                           backInlayAccent: backInlayAccent,
                           backInlaySeed: backInlaySeed,
                           backInlayFooter: backInlayFooter,
                           discLettering: discLetteringForPicker)
            } else {
                SleeveArtwork(coverName: coverName, artwork: collection?.artwork, official: collection?.officialQuery,
                              snapshot: miniArtwork,
                              pull: pull, flip: flip, spin: .zero, spinClock: discClock, pageWidth: artworkPageWidth,
                              holdPulledScale: holdSleeveScale, onCoverResolved: onThemeCoverResolved,
                              backTracks: backTracks,
                              backInlayAccent: backInlayAccent,
                              backInlaySeed: backInlaySeed,
                              backInlayFooter: backInlayFooter,
                              discLettering: discLetteringForPicker)
            }
        }
            .environment(\.discLettering, discLetteringForPicker)
            .frame(width: DS.sleeve, height: DS.sleeve)
            .modifier(AlbumTapFeedback(trigger: sleeveTap))
            // Parked: hit only the visible jewel-case silhouette (rotation / offset applied outside), not the 306 pt slot.
            .contentShape(lyricsParked ? AnyShape(JewelCaseHitShape()) : AnyShape(Rectangle()))
            // t597u: tapping the cover (or the disc) flips the sleeve to the lyrics side and back — the existing
            // merge + 3D flip (toggleArtwork). The album swipe is a DragGesture (≥ 10pt) and never fires on a tap.
            .onTapGesture {
                guard landed, !closing, !swipeBusy, !flipBusy, !lyricsClosePending, chromeIn > 0.5 else { return }
                sleeveTap = UUID()
                coverTapped(user: true)
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(lyricsMode ? L("返回封面") : L("歌词"))
    }


    /// Only the disc's TimelineView samples the curve each frame.
    private var discClock: DiscSpinClock {
        let reduce = reduceMotion, spin = discSpin
        return DiscSpinClock(paused: !isPresented || closing || reduce || spin.paused || scenePhase != .active) { date in
            reduce ? 0 : spin.angle(at: date)
        }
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
                              autoplayPending: autoplayPending,
                              // 296: the now-playing bubble is up from the start of the open, so it rides up with the bar
                              // into the detail page (and back down on close) instead of fading in after landing
                              landed: landed || (isPresented && !closing),
                              onReturnToPlaying: onReturnToPlaying, onPlayedAlbum: onPlayedAlbum)
    }

    /// 内置演示没有音频文件；若包内放入 demo-audio.m4a/.wav，则用 AVAssetReader 实测 RMS。
    @State private var demoLevels: [Double]? = nil

    // MARK: - 真实曲目表（Apple Music）

    private var realTrackTable: some View {
        let _ = TracklistProfile.count("TrackTable.builder")
        let page = collection?.id ?? "none"
        let ready = trackRows.isReady(for: songs, pageID: page)
        return ZStack(alignment: .top) {
            if ready, let songs {
                loadedTrackTable(songs)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            } else if loadingTracksPage == page {
                ProgressView()
                    .tint(theme.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("detail.tracks.loading")
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: ready)
        .task(id: ready ? nil : page) {
            // Cached tracks can prepare in the next frame. Never flash a spinner
            // for that frame or carry a pending indicator into another album.
            loadingTracksPage = nil
            guard !ready else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            loadingTracksPage = page
        }
    }

    /// MusicKit can accept a queue before publishing its new entry or playback state.
    /// Only bridge that gap for this tap, within the cover button's feedback lifetime.
    private var pendingTrackID: MusicItemID? {
        if let pendingRowRequest { return pendingRowRequest.song.id }
        guard coverPlaybackFeedback.target == true, coverPlaybackFeedback.accepted,
              let acceptedRow, music.isCurrentPlaybackRequest(acceptedRow.request),
              !music.isPlaying || !music.isCurrent(acceptedRow.song) else { return nil }
        return acceptedRow.song.id
    }

    private var miniEntryRow: MusicItemID? {
        guard locatePlayingTrack, !locatedPlayingTrack, isPresented, !closing,
              !swipeBusy, trackRows.isReady(for: songs, pageID: collection?.id ?? "none") else { return nil }
        let rows = trackRows.rows
        let exact = rows.first { $0.id == music.currentSongID || $0.id == music.currentSongCatalogID }
        return exact?.id ?? rows.first(where: { music.isCurrent($0.song) })?.id
    }

    private func loadedTrackTable(_ songs: [Song]) -> some View {
        let pendingID = pendingTrackID
        return VStack(alignment: .leading, spacing: 0) {
            trackTableHeader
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
                            realRow(row, in: songs, pendingID: pendingID)
                                .modifier(TrackRowRise(
                                    index: row.index + 1,
                                    shown: (rowsLive || (sheetShow && !rowsSlide)) && !rowsHold,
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
                // Only the initial mini-bar open should scroll. Later song
                // changes and manual paging leave the list under user control.
                .onChange(of: miniEntryRow, initial: true) { _, id in
                    guard let id else { return }
                    locatedPlayingTrack = true
                    if id != trackRows.rows.first?.id { proxy.scrollTo(id, anchor: .center) }
                }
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
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .accessibilityIdentifier("detail.tracks.content")
    }

    private func trackHeaderColumns(_ middle: Text) -> some View {
        HStack(spacing: 0) {
            Text(L("Side"))
                .font(.system(size: TL.header, weight: .regular))
                .foregroundStyle(theme.ink)
                .frame(width: TL.sideW, alignment: .leading)
            middle
                .font(.system(size: TL.header, weight: .regular))
                .foregroundStyle(theme.header)
                .frame(width: TL.bpmW, alignment: .leading)
            Color.clear.frame(width: TL.glyphW, height: 1)
            Text(L("Tracklist"))
                .font(.system(size: TL.header, weight: .regular))
                .foregroundStyle(theme.ink)
            Spacer(minLength: 0)
        }
    }

    private var trackTableHeader: some View {
        trackHeaderColumns(Text(L("Time")))
            .padding(.horizontal, DS.contentInset)
            .padding(.bottom, TL.headerGap)
            .id("detail-track-header")
    }

    /// t233u / t616u: 「更多」菜单 = the shared AlbumMenuContent (identical to the home long-press menu)
    private func detailMenu(_ c: MusicCollection) -> some View {
        // Favorite, follow and share the recording. Hiding still targets the visible home CD.
        Group {
        AlbumMenuContent(c: actionCollection ?? c, isPlayingAlbum: albumIsPlaying,
                         loadedTrackCount: songs?.count,
                         showHide: !music.hiddenHome.contains(c.id),
                         hideTitle: L("在首页隐藏"), showPlay: false, showPin: false,
                         forceHomeRefreshOnUnfollow: true,
                         favoriteTitle: L("收藏"), unfavoriteTitle: L("取消收藏"),
                         play: {
                             onPlayedAlbum(c)
                             Task { await music.playCollection(c, shuffle: false) }
                         },
                         hide: { hideCandidate = c })
        }
    }


    /// Use the space normally occupied by the repeated artist for the version.
    /// Some single releases only put the remix credit on the album.
    private func versionTitle(_ song: Song) -> String? {
        guard let release = singleVersionAlbums[song.id] else { return nil }
        guard HomeFeed.singleVersionLabel(song.title) == nil,
              let label = HomeFeed.singleVersionLabel(release.title),
              !song.title.localizedCaseInsensitiveContains(label) else { return song.title }
        return "\(song.title) (\(label))"
    }

    private func realRow(_ row: TrackRowModel, in songs: [Song], pendingID: MusicItemID?) -> some View {
        TracklistProfile.count("TrackRow.builder")
        let song = row.song
        // MusicKit keeps reporting the outgoing queue entry while it prepares the next one.
        // The pending tap owns the row state during that interval, so two rows never look active.
        let pending = pendingID == song.id
        let current = (pendingID == nil || pending) && music.isCurrent(song)
            && (singleVersionAlbums.isEmpty || currentVersionID == song.id)
        let displayActive = current || pending
        return Button {
            // Synchronous local feedback precedes Task creation and every await.
            // Never optimistically change the store's actual playback state.
            guard pendingRowRequest?.song.id != song.id else { return }
            OpenHaptic.fire()
            requestRowPlayback(song, in: songs, current: current)
        } label: {
            TrackRowLabel(side: row.side, time: row.time, title: row.title,
                          current: current, playing: current && music.isPlaying, pending: pending,
                          ink: theme.ink, mid: theme.mid)
                .equatable()
                .truncationMode(singleVersionAlbums.isEmpty ? .tail : .middle)
        }
        .buttonStyle(.plain)
        // 不再随 isPreparing 整表禁用（plain 按钮禁用会整体变淡 = 切歌时「闪一下」）；
        // 点击由本页请求队列串行处理，播放器准备上一张专辑时也不会丢失新选择。
        .disabled(!row.playable)
        .opacity(row.playable ? 1 : 0.45)
        // Song rows support tap-to-play and scrolling only; no long-press context/share menu.
        .accessibilityLabel("\(displayActive && (music.isPlaying || pending) ? L("暂停") : L("播放")) \(singleVersionAlbums.isEmpty ? song.title : row.title)，\(song.artistName)")
    }

    private func requestCoverPlayback() {
        guard let songs else { return }
        let current = albumIsPlaying
        let target = current ? songs.first(where: { music.isCurrent($0) })
                             : songs.first(where: { $0.playParameters != nil })
        guard let target else { return }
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
                // Give SwiftUI a turn before any synchronous MusicKit queue work.
                await Task.yield()
                guard pendingRowRequest?.token == request.token else { continue }
                let ready = await music.waitForPlaybackRequest(request.playbackRequest)
                guard pendingRowRequest?.token == request.token else { continue }
                guard ready else {
                    pendingRowRequest = nil
                    coverPlaybackFeedback.finish(accepted: false)
                    continue
                }
                let accepted: Bool
                if request.toggleCurrent && music.isCurrent(request.song) {
                    await music.togglePlayback(request: request.playbackRequest)
                    accepted = music.playbackRequestAccepted
                } else {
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
                    if accepted, request.expandAfterAcceptance || !request.toggleCurrent,
                       let c = request.collection {
                        onPlayedAlbum(c)
                    }
                    if coverPlaybackFeedback.generation == request.feedbackGeneration {
                        acceptedRow = accepted ? (request.song, request.playbackRequest) : nil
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
        static let idle      = DS.secondary          // 非当前曲目：灰（0x8B8783），当前曲目：DS.ink 黑
    }

    private var trackTable: some View {
        VStack(alignment: .leading, spacing: 0) {
            trackHeaderColumns(Text("BPM"))
                .padding(.bottom, TL.headerGap)
                .modifier(rowReveal(0))

            ForEach(AlbumData.tracks) { track in
                let index = AlbumData.tracks.firstIndex { $0.id == track.id } ?? 0
                // t131u：灰色「正在播放」行只出现在真正在播放的那张专辑里
                let current = music.demoTrack == index && music.demoCoverName == coverName
                Button {
                    OpenHaptic.fire()
                    music.selectDemo(index, cover: coverName)
                } label: {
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

    func isReady(for songs: [Song]?, pageID: String) -> Bool {
        guard let songs else { return false }
        if songs.isEmpty { return true }
        return !rows.isEmpty && motion.isCurrent(pageID: pageID, generation: motion.generation)
    }

    func prepare(_ songs: [Song], pageID: String, versionTitle: (Song) -> String? = { _ in nil }) {
        let pageChanged = motion.begin(pageID: pageID)
        guard pageChanged || source != songs else { return }
        source = songs
        TracklistProfile.count("TrackRows.prepare")
        let half = CaseTrackPage.sideBStart(count: songs.count)
        var indices: [MusicItemID: Int] = [:]
        rows = songs.enumerated().map { offset, song in
            let index = indices[song.id] ?? offset
            indices[song.id] = index
            return TrackRowModel(song: song, index: index,
                                 side: index == 0 ? "A" : (index == half && songs.count > 1 ? "B" : ""),
                                 time: musicTime(song.duration ?? 0),
                                 title: versionTitle(song) ?? "\(ArtistNames.display(id: song.id.rawValue, raw: song.artistName)) - \(song.title)",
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
    var autoplayPending = false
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
                        levels: Waveform.playbackLevels((idle ? first?.id.rawValue : loaded?.rawValue) ?? collection?.id ?? "idle"),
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
                        playbackDisabled: autoplayPending,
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
                        seek: idle ? nil : { f in music.seek(to: f * music.duration) },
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
    /// t2055u: `.bottom` mirrors the same fade at the viewport's bottom edge (single-album sleeve lyrics).
    var edge: VerticalEdge = .top

    func body(content: Content) -> some View {
        content.mask {
            VStack(spacing: 0) {
                if edge == .bottom {
                    Color.black
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                LinearGradient(stops: edge == .bottom ? [
                    .init(color: Color.black, location: 0),
                    .init(color: Color.black.opacity(0.62), location: 0.34),
                    .init(color: Color.black.opacity(0.12), location: 0.80),
                    .init(color: Color.clear, location: 1)
                ] : [
                    .init(color: Color.clear, location: 0),
                    .init(color: Color.black.opacity(0.12), location: 0.20),
                    .init(color: Color.black.opacity(0.62), location: 0.66),
                    .init(color: Color.black, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
                if edge == .top {
                    Color.black
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// t231u：歌词顶部渐变模糊（封面下缘 → 歌词溶开；与 BottomFade 同手法，方向相反）
enum LyricsTopFade {
    static let height: CGFloat = 38
    /// t247u：延伸到封面下缘的内容 alpha：封面下缘 0 → 带底 1（smoothstep，startPoint .bottom）——完全溶开，没有可见边
    static let spanAlphaStops: [Gradient.Stop] = (0...12).map { i in
        let x = Double(i) / 12; let u = 1 - x; let y = u * u * (3 - 2 * u)
        return .init(color: .black.opacity(y), location: x)
    }
}

enum BottomFade {
    static let above: CGFloat = 110                     // 播放条顶部往上延伸
    static let height: CGFloat = 42 + 10 + above        // 162 + 安全区
}

// MARK: - t172u 专辑主题色

/// 详情页文字配色：ink = 主文字；dim = 次级（非当前行 / 未唱歌词）；mid = 当前行时间；header = 表头 Time 列
struct DetailTheme: Equatable {
    var ink: Color, dim: Color, mid: Color, header: Color
    /// t180u：时间条未播放竖条
    var track: Color
    static let standard = DetailTheme(ink: DS.ink, dim: DS.secondary, mid: Color(hex: 0xB0ACA8),
                                      header: DS.secondary, track: Color(hex: 0x5C5854))
    /// t640u: white text on the blurred album colours
    static let onColor = DetailTheme(ink: .white, dim: .white.opacity(0.6), mid: .white.opacity(0.75),
                                     header: .white.opacity(0.6), track: .white.opacity(0.3))
    static func tinted(_ c: Color) -> DetailTheme {
        DetailTheme(ink: c, dim: c.opacity(0.45), mid: c.opacity(0.62), header: c.opacity(0.55), track: c.opacity(0.3))
    }

    /// The detail page and the playing row on a black dot-matrix sleeve share one ink.
    @MainActor static func playback(for collection: MusicCollection?, image: CGImage?, themeKey: String) async -> DetailTheme {
        // A fixed RGB white mix leaves yellows much brighter than blues.
        // Normalize OKLCH lightness after selecting the playhead colour.
        // Keep the existing dim / mid / header opacity hierarchy.
        if let (playhead, src) = PlayheadColor.inkRGB(for: collection) {
            let ink = ThemeColor.uniformPlaybackInk(playhead)
            ZoomLog.log("THEME \(themeKey): playhead \(src) \(playhead.hex) → \(ink.hex), OKLCH L=\(ThemeColor.playbackTextLightness)")
            return DetailTheme.tinted(ThemeColor.color(ink))
        }
        guard let image else {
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
}

private struct DetailThemeKey: EnvironmentKey { static let defaultValue = DetailTheme.standard }
/// t2006u: optional lyric size override (single-album sleeve lyrics use 34pt); nil = the user's LyricsFontSize setting.
private struct LyricsFontSizeOverrideKey: EnvironmentKey { static let defaultValue: CGFloat? = nil }
extension EnvironmentValues {
    var lyricsFontSizeOverride: CGFloat? {
        get { self[LyricsFontSizeOverrideKey.self] }
        set { self[LyricsFontSizeOverrideKey.self] = newValue }
    }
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
    /// Match DS.paper (#1C1B1A) before the artwork arrives.
    static let pageLuminance = RGB(r: 28.0 / 255, g: 27.0 / 255, b: 26.0 / 255).luminance
    static let minContrast: CGFloat = 4.5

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
}

/// Slide the full-size reverse into the upper-right corner, keeping the
/// printed track list on the visible left edge of the case.
enum LyricsCoverPark {
    static let turn: Double = 18
    static let visibleRatio: CGFloat = 0.52
    static let dy: CGFloat = -55
    static let slotHeight: CGFloat = 104
    static let park = Animation.spring(duration: 0.34, bounce: 0.06)
    static let unparkDuration: Double = 0.32
    static let unpark = Animation.spring(duration: unparkDuration, bounce: 0)
    static func dx(_ pageWidth: CGFloat) -> CGFloat {
        let restLeft = (pageWidth - DS.sleeve) / 2
        let onScreen = DS.sleeve * visibleRatio
        return (pageWidth - onScreen) - restLeft
    }
    /// t2036u: horizontal mirror of `dx` — same visible ratio, parked against the left edge.
    static func dxLeft(_ pageWidth: CGFloat) -> CGFloat {
        let restLeft = (pageWidth - DS.sleeve) / 2
        let onScreen = DS.sleeve * visibleRatio
        return (onScreen - DS.sleeve) - restLeft
    }
    struct Effect: ViewModifier {
        let active: Bool
        let pageWidth: CGFloat
        /// t2036u: Duo outer screen parks the case in the upper-left corner instead of the upper-right.
        var mirrorLeft = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        func body(content: Content) -> some View {
            content
                .rotationEffect(.degrees(active ? (mirrorLeft ? -turn : turn) : 0))
                .offset(x: active ? (mirrorLeft ? dxLeft(pageWidth) : dx(pageWidth)) : 0, y: active ? dy : 0)
                .frame(height: DS.sleeve, alignment: .top)
                // Keep the spring attached across layout passes and match the direction of the transition.
                .animation(reduceMotion ? nil : (active ? LyricsCoverPark.park : LyricsCoverPark.unpark), value: active)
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
    static let flip: Double = 0.5          // Forward and return Y turns share their haptic duration.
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
    static let dragDistance: CGFloat = 6
    /// Both gestures on a sleeve must choose the same axis on the first sample.
    static func isHorizontalDrag(_ translation: CGSize) -> Bool {
        abs(translation.width) > 1.15 * abs(translation.height)
    }
    static let barSlide: Double = 0.35        // time bar out / back spring
    static let fling: Double = 0.6            // finger-up deceleration spring
    static let barDirThreshold: CGFloat = 8   // t280u: finger travel before the bar hides / shows
    static let manualOpacity: Double = 0.75   // non-current lines while scrolling by hand
    static let idleReturn: Double = 5         // t302u/t303u: the one knob — no touch for this long after the finger lifts → auto-follow resumes
    /// t252u：换行上滚时，离当前行越远的行越晚起步（每步 28ms，最多 100ms）——瀑布式延迟，不是整块硬滚
    static let staggerStep: Double = 0.028
    static let staggerMax: Double = 0.100
    static func staggerDelay(_ distance: Int) -> Double {
        min(staggerMax, Double(max(0, distance)) * staggerStep)
    }
    // Delay only a single playback step. A seek or a tall wrapped row can
    // travel farther in one delay interval than the gap between two rows.
    static func canStagger(from: Int, to: Int, distance: CGFloat) -> Bool {
        from >= 0 && to == from + 1 && distance < 0 && -distance <= 3 * lineGap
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
        if t == 0 { return 0 }
        if t == 1 { return 1 }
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
    let wordTimingUpdated = PassthroughSubject<String, Never>()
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
                let store = LyricsStore.shared
                let key = store.keys(title, artist, album: album, duration: d.flatMap { $0 > 0 ? $0 : nil })[0]
                store.memory[key] = entry
                store.wordTimingUpdated.send(key)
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

    func upgradedFetch(key: String, title: String, artist: String, album: String?, duration: Double?) -> LyricsFetch? {
        guard keys(title, artist, album: album, duration: duration).contains(key),
              let entry = memory[key], entry.valid(at: Date()), LyricsRepository.hasWordTiming(entry.value) else { return nil }
        if let duration, let matched = entry.value.matchedDuration,
           abs(matched - duration) > LyricsRecord.durationTolerance { return nil }
        return entry.value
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
        let todo = songs.filter {
            peek($0.title, $0.artistName, album: $0.albumTitle, duration: DemoLibrary.lyricsDuration(for: $0)) == nil
        }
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
                                                                album: s.albumTitle,
                                                                duration: DemoLibrary.lyricsDuration(for: s),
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
        var protected = Path()
        for frame in textFrames {
            let area = frame.insetBy(dx: -6, dy: -4).intersection(rect)
            if !area.isEmpty { protected.addRect(area) }
        }
        // Non-zero winding keeps overlaps protected while two rows move past each other.
        return protected.isEmpty ? Path(rect) : Path(rect).subtracting(protected, eoFill: false)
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

/// 歌词面板：普通行和逐字填色使用相同字体与居中排版。
struct LyricsPanel: View {
    /// A sleeve may show a browsable song before playback has started.
    enum Presentation { case detail, sleeve, sleevePreview }

    @EnvironmentObject private var music: AppleMusicStore
    @EnvironmentObject private var timeline: PlaybackTimeline
    @Environment(\.detailTheme) private var theme
    @Environment(\.lyricsFontSizeOverride) private var fontSizeOverride
    private var lyricFont: Font { fontSizeOverride.map { .system(size: $0, weight: .bold) } ?? Lyrics.font }
    private var lyricEstimatedLineH: CGFloat {
        fontSizeOverride.map { (32 * $0 / 22).rounded() } ?? Lyrics.estimatedLineH
    }
    let song: Song
    let songs: [Song]
    let collection: MusicCollection
    let albumTitle: String
    let fromCatalog: Bool
    var presentation: Presentation = .detail
    var onPlayedAlbum: (MusicCollection) -> Void = { _ in }
    var onReady: () -> Void = {}
    /// Fixed extra clearance for the full-screen sleeve's top fade.
    var topExtend: CGFloat = 0
    /// Offset the contents within the moving mask, without resizing the scroll viewport.
    var restOffset: CGFloat = 0
    var restInset: CGFloat = 0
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
    /// Resets even if the system cancels the drag without calling onEnded.
    @GestureState private var dragAxis: Axis?
    /// t280u: bar visibility follows finger direction (up = hide, down = show), 8pt hysteresis
    @State private var barHidden = false
    @State private var dirRef: CGFloat = 0
    @State private var loadedFetch: LyricsFetch?
    @State private var pendingTiming: LyricsFetch?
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
    // Only short, adjacent advances contribute to per-row motion. All other
    // movement is a single translation of the complete, measured lyric stack.
    @State private var cascadeY: CGFloat = 0
    @State private var lineHeights: [Int: CGFloat] = [:]
    @State private var measuredContent: (count: Int, height: CGFloat)?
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
        lines[i].endTime(next: i + 1 < lines.count ? lines[i + 1].time : nil)
    }

    static var emptyText: some View { EmptyLyrics() }

    private static var retryLabel: AttributedString {
        var label = AttributedString(L("歌词加载失败\n点击重试"))
        if let newline = label.characters.firstIndex(of: "\n") {
            let actionStart = label.characters.index(after: newline)
            label[actionStart...].swiftUI.underlineStyle = .single
        }
        return label
    }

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
        case .synced(let lines)? where InstrumentalLyrics.isPlaceholder(lines.lazy.map(\.text)): return LyricsResult.none
        case .plain(let text)? where InstrumentalLyrics.isPlaceholder(text.components(separatedBy: .newlines)): return LyricsResult.none
        default: return r
        }
    }

    private var lyricFetch: LyricsFetch? {
        if loadedID == song.id { return loadedFetch }
        return LyricsStore.shared.peekFetch(song.title, song.artistName, album: song.albumTitle ?? albumTitle,
                                            duration: DemoLibrary.lyricsDuration(for: song))
            .map { DemoLibrary.playbackLyrics($0, for: song) }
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
                        .font(lyricFont)
                        .foregroundStyle(theme.ink.opacity(0.85))
                        .lineSpacing(Lyrics.lineGap)
                        .multilineTextAlignment(.center)
                        .anchorPreference(key: LyricTouchBoundsKey.self, value: .bounds) { [$0] }
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, DS.contentInset)
                        .padding(.top, Lyrics.topInset + topExtend)
                        .padding(.bottom, Lyrics.bottomGap)
                        .offset(y: restInset)
                }
                .opacity(contentReadiness.isVisible ? 1 : 0)
            case .none?:
                Self.emptyText
                    .offset(y: -restOffset / 2)
                    .opacity(contentReadiness.isVisible ? 1 : 0)
            case nil:
                if loadedID == song.id && loadFailed {
                    Button {
                        _ = contentReadiness.begin()
                        loadFailed = false
                        loadedFetch = nil
                        loadedID = nil
                        pendingTiming = nil
                        retryID = UUID()
                    } label: {
                        Text(Self.retryLabel)
                            .font(.system(size: 14))   // 310: match the 14pt empty state
                            .foregroundStyle(theme.dim)
                            .anchorPreference(key: LyricTouchBoundsKey.self, value: .bounds) { [$0] }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 80)
                    .offset(y: -restOffset / 2)
                    .opacity(contentReadiness.isVisible ? 1 : 0)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.bottom, 80)
                        .offset(y: -restOffset / 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlayPreferenceValue(LyricTouchBoundsKey.self) { anchors in
            GeometryReader { geometry in
                let enabled = blankPullEnabled && exitState.snapshot == nil
                LyricsBlankPullArea(textFrames: enabled ? anchors.map { geometry[$0] } : [],
                                    enabled: enabled,
                                    onPull: onBlankPull, onCancel: onBlankPullCancel,
                                    onClose: onBlankPullClose)
            }
        }
        .modifier(LyricsViewportMask(height: Lyrics.topViewportFade))
        // Notify the sleeve after the unanimated layout transaction has committed.
        .onChange(of: contentReadiness.isVisible) { _, ready in
            if ready { onReady() }
        }
        // t401u: anchor at the sample's read time (was Date() at delivery / appearance → up to one 250ms sample late,
        // then a forward correction at the next sample)
        .onChange(of: timeline.position) { _, p in
            guard exitState.snapshot == nil else { return }
            // A queued pre-resume sample must not overwrite the fresh player read.
            guard timeline.sampledAt >= anchorDate else { return }
            // A real player sample moving backwards is a seek, not the small
            // correction between a forward sample and its extrapolated time.
            if p < anchorPos { lineHold.reset() }
            anchorPos = p
            anchorDate = timeline.sampledAt
            if let tappedLine, !tappedLine.contains(p) {
                self.tappedLine = nil
                lineHold.reset()
            }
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
        .onChange(of: timeline.isAdvancing) { _, _ in
            readPlaybackAnchor()
        }
        .onReceive(LyricsStore.shared.wordTimingUpdated) { key in
            guard let full = LyricsStore.shared.upgradedFetch(key: key, title: song.title, artist: song.artistName,
                        album: song.albumTitle ?? albumTitle, duration: DemoLibrary.lyricsDuration(for: song)) else { return }
            let improved = DemoLibrary.playbackLyrics(full, for: song)
            offerTiming(improved)
        }
        .onChange(of: canApplyTiming) { _, canApply in
            if canApply { applyPendingTiming() }
        }
        .task(id: timingRequestID.map { "\($0.rawValue):\(retryID)" }) {
            guard let requestID = timingRequestID,
                  let catalogID = Self.appleTrackID(song) else { return }
            do {
                let extra = try await AMLLTiming.load(catalogID: catalogID, duration: song.duration)
                guard !Task.isCancelled, timingRequestID == requestID, let extra else { return }
                LyricsTrace.log("AMLL hit \(catalogID)")
                offerTiming(extra)
            } catch {
                if !Task.isCancelled { LyricsTrace.log("AMLL unavailable: \(error.localizedDescription)") }
            }
        }
        // t319u: new track → old lyrics cleared at once, clock re-anchored; the .task below restarts (old one cancelled)
        .onChange(of: song.id) { _, _ in
            pendingTiming = nil
            loadedFetch = nil; loadedID = nil; loadFailed = false
            lineHeights = [:]
            measuredContent = nil
            _ = contentReadiness.begin()
            beginFollowRecovery()
        }
        .task(id: "\(song.id.rawValue):\(retryID)") {
            let requestID = song.id
            loadFailed = false
            LyricsTrace.log("panel task \(song.title)")
            if FlipProbe.fakeLyrics {   // 350: simulator probe — long synced lyric when network lyrics are unavailable
                loadedFetch = LyricsFetch(
                    result: .synced((0..<90).map { LyricLine(id: $0, time: Double($0) * 2.5, text: "第\($0)行 测试歌词 这是一行比较长的歌词用来测量") }),
                    source: "debug", recordID: nil, matchedDuration: song.duration
                )
                loadedID = requestID; return
            }
            if let hit = LyricsStore.shared.peekFetch(song.title, song.artistName, album: song.albumTitle ?? albumTitle,
                                                       duration: DemoLibrary.lyricsDuration(for: song)) {
                LyricsTrace.log("panel peek HIT \(song.title) → \(LyricsTrace.kind(hit.result))")
                present(fetch: hit, for: requestID)
                return
            }
            do {
                let fetch = try await LyricsStore.shared.lyricsFetch(title: song.title, artist: song.artistName,
                                                                      album: song.albumTitle ?? albumTitle,
                                                                      duration: DemoLibrary.lyricsDuration(for: song))
                guard !Task.isCancelled else { return }
                LyricsTrace.log("panel result \(song.title) → \(LyricsTrace.kind(fetch.result)) source=\(fetch.source) recordID=\(fetch.recordID ?? "nil")")
                present(fetch: fetch, for: requestID)
            } catch {
                guard !Task.isCancelled, loadedID != requestID || loadedFetch == nil else { return }
                LyricsTrace.log("panel FAILED \(song.title): \(error.localizedDescription)")
                withoutAnimation {
                    loadedFetch = nil
                    loadedID = requestID
                    loadFailed = true
                }
                revealStaticContent()
            }
        }
    }

    // Never send a library, preview or queue ID. Requests are restricted to
    // the current song while the lyrics panel is on screen, never prefetch.
    private static func appleTrackID(_ song: Song) -> String? {
        if DemoLibrary.isDemo(song) { return nil }
        if AMLLTiming.isCatalogID(song.id.rawValue) { return song.id.rawValue }
        guard let params = song.playParameters, let data = try? JSONEncoder().encode(params),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["catalogId"] as? String, AMLLTiming.isCatalogID(id) else { return nil }
        return id
    }

    private var timingRequestID: MusicItemID? {
        guard !FlipProbe.fakeLyrics, scenePhase == .active, exitState.snapshot == nil, music.isCurrent(song),
              loadedID != song.id || loadedFetch?.source != AMLLTiming.source else { return nil }
        return song.id
    }

    private var canApplyTiming: Bool {
        exitState.snapshot == nil && music.isCurrent(song)
            && !manual && !dragging && tappedLine == nil && scenePhase == .active
    }

    private func offerTiming(_ improved: LyricsFetch) {
        guard exitState.snapshot == nil, music.isCurrent(song),
              case .synced = improved.result else { return }
        if let pendingTiming, !improved.improvesTiming(over: pendingTiming) { return }
        pendingTiming = improved
        applyPendingTiming()
    }

    private func applyPendingTiming() {
        guard canApplyTiming, let improved = pendingTiming else { return }
        pendingTiming = nil
        if let current = lyricFetch, !improved.improvesTiming(over: current) { return }
        // Providers can split a verse differently. Land directly on the
        // audible position, including after a manual scroll or lyric seek.
        withoutAnimation {
            lineHold.reset()
            lineHeights = [:]
            measuredContent = nil
            loadedFetch = improved
            loadedID = song.id
            loadFailed = false
            readPlaybackAnchor()
            followRecovery.begin()
        }
        LyricsTrace.log("applied word timing from \(improved.source)")
    }

    private func present(fetch: LyricsFetch, for requestID: MusicItemID) {
        guard requestID == song.id else { return }
        let playback = DemoLibrary.playbackLyrics(fetch, for: song)
        // The exact-ID request can finish before the title search, including
        // on retry. A later result must never downgrade visible word timing.
        if loadedID == requestID, let current = loadedFetch {
            if playback.improvesTiming(over: current) { offerTiming(playback) }
            return
        }
        withoutAnimation {
            loadedFetch = playback
            loadedID = requestID
        }
        if case .synced = Self.display(playback.result) { return }
        revealStaticContent()
    }

    private func revealStaticContent() {
        let contentGeneration = contentReadiness.generation
        Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                FrameRamp.nextFrame { continuation.resume() }
            }
            guard !Task.isCancelled else { return }
            withoutAnimation {
                _ = contentReadiness.reveal(contentGeneration)
            }
        }
    }

    private var lyricClockRunning: Bool {
        music.isPlaying && timeline.isAdvancing && scenePhase == .active
    }

    /// t297u: the line switch uses the extrapolated clock (not the raw 4 Hz sample) + `switchLead`;
    /// `boundaryTick` re-renders exactly at the next line's boundary between samples.
    private func currentIndex(_ lines: [LyricLine]) -> Int {
        guard music.isCurrent(song) else { return -1 }
        _ = boundaryTick
        let base = LyricsTiming.legacy ? timeline.position
            : LyricsTiming.playbackTime(anchorPos: anchorPos, anchorDate: anchorDate, at: Date(), playing: lyricClockRunning)
        if !lyricClockRunning { lineHold.reset() }
        if let tappedLine, tappedLine.contains(base) { return tappedLine.id }
        let t = base + LyricsTiming.switchLead
        guard let first = lines.first, t >= first.time else { return -1 }
        var lo = 0, hi = lines.count - 1
        while lo < hi { let mid = (lo + hi + 1) / 2; if lines[mid].time <= t { lo = mid } else { hi = mid - 1 } }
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
        // Keep the first row in place during the intro, dim until the first timestamp.
        let liveFocus = liveCurrent < 0 && music.isCurrent(song) && !lines.isEmpty ? 0 : liveCurrent
        // The player is shared, but an exiting group must not adopt the next song's timeline or scroll position.
        let frozen = exitState.snapshot ?? (!music.isCurrent(song) && presentation != .sleevePreview
            ? LyricsExitState.Snapshot(focus: lastVisibleFocus, followY: followY)
            : nil)
        let current = frozen?.focus ?? liveCurrent
        let focus = frozen?.focus ?? liveFocus
        let reading = manual || presentation == .sleevePreview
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
                                            playing: frozen == nil && lyricClockRunning)
                                    .transition(.identity)
                            } else {
                                Text(verbatim: line.text)
                                    .foregroundStyle(theme.ink)
                                    .transaction { $0.animation = nil }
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
                        .opacity(isCurrent ? 1 : (reading ? Lyrics.manualOpacity : (focus < 0 ? Lyrics.unsungOpacity : Lyrics.dimOpacity)))
                        .blur(radius: manual ? 0 : Lyrics.blur(distance: d))
                        .offset(y: cascadeY)
                        .animation(frozen == nil && canAnimateFollow ? Lyrics.scroll.delay(Lyrics.staggerDelay(d)) : nil, value: cascadeY)
                    }
                }
                .font(lyricFont)
                .padding(.horizontal, DS.contentInset)
                .padding(.top, Lyrics.topInset + topExtend)
                .padding(.bottom, Lyrics.bottomGap)
                .animation(frozen == nil && canAnimateFollow ? Lyrics.scroll : nil, value: focus)
                .frame(maxWidth: .infinity, alignment: .top)
                .offset(y: renderedFollowY - cascadeY + manualY)
                // Rebuild only the lyric rows to discard animations frozen mid-flight by scene suspension.
                .id(followRecovery.generation)
                .transaction { transaction in
                    if frozen != nil || !canAnimateFollow {
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
                }
                // Preserve the focus anchor relative to the *visible* height even
                // when the rows have frozen their own animations for a song change.
                .offset(y: focus < 0 ? restInset : -restOffset * Lyrics.anchor.y)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .contentShape(Rectangle())
            .simultaneousGesture(manualDrag(lines))
            .allowsHitTesting(frozen == nil)
            .onDisappear { if barHidden { barHidden = false; onManual(false) } }
            // 342 (lyrics sometimes stop following): a drag the system cancels (another gesture — album swipe, edge
            // close — takes over, an alert, the app going inactive) never calls onEnded → `dragging` stayed true and the
            // idle return was never scheduled → the panel stayed in manual mode (no follow, no blur) until a track change
            .onChange(of: dragAxis) { _, axis in
                guard axis == nil, dragging else { return }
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
                guard presentation != .sleevePreview, !music.isCurrent(song) else { return }
                exitState.freeze(focus: lastVisibleFocus, followY: followY)
            }
            .task(id: "\(anchorDate.timeIntervalSince1970)-\(current)") {
                // t297u: wake exactly when the extrapolated clock crosses the next line's start
                guard frozen == nil, lyricClockRunning, !LyricsTiming.legacy,
                      music.isCurrent(song), current + 1 < lines.count else { return }
                guard let wait = LyricsTiming.boundaryDelay(next: lines[current + 1].time,
                    anchorPos: anchorPos, anchorDate: anchorDate, at: Date()) else { return }
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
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
            .task(id: "\(song.id.rawValue):\(followRecovery.generation):\(current)") {
                // t289u diagnostic (--log-lyrics): is the panel song recognised as the playing one, and what drives the wipe
                guard LyricsTrace.on else { return }
                while !Task.isCancelled {
                    let c = lines.indices.contains(current) ? current : -1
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
                withoutAnimation {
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
            .onPreferenceChange(LyricHeightKey.self) { heights in
                guard frozen == nil else { return }
                lineHeights.merge(heights) { _, n in n }
                // An incomplete layout still depends on the current font size.
                // Only keep a total when every height came from this layout.
                measuredContent = heights.count == lines.count
                    ? (lines.count, contentHeight(lines, heights: heights)) : nil
                snapFollow(focusIndex(lines), lines: lines, animated: false)
            }
            .onChange(of: focus) { previous, i in
                guard frozen == nil else { return }
                snapFollow(i, lines: lines, animated: !manual && i >= 0 && canAnimateFollow, previous: previous)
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
        withoutAnimation {
            followRecovery.suspend()
            idleToken &+= 1
            seekGeneration &+= 1
            dragging = false
        }
    }

    private func beginFollowRecovery() {
        guard exitState.snapshot == nil else { return }
        guard scenePhase == .active else { suspendFollow(); return }
        withoutAnimation {
            music.refreshPlaybackState()
            followRecovery.begin()
            idleToken &+= 1
            seekGeneration &+= 1
            tappedLine = nil
            lineHold.reset()
            dragging = false
            manualY = 0; dragBase = 0; manual = false
            cascadeY = 0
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
        DragGesture(minimumDistance: Lyrics.dragDistance, coordinateSpace: presentation == .detail ? .local : .global)
            .updating($dragAxis) { value, axis, _ in
                guard axis == nil else { return }
                axis = presentation != .detail && Lyrics.isHorizontalDrag(value.translation) ? .horizontal : .vertical
            }
            .onChanged { v in
                guard presentation == .detail || dragAxis == .vertical else { return }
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
                guard dragging else { return }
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
        let start: Double
        let end: Double

        func contains(_ position: Double) -> Bool {
            position >= start - LyricsSeek.tolerance && position < end
        }
    }

    private func seek(to line: LyricLine, in lines: [LyricLine]) {
        // A cancelled sleeve pan can deliver a line tap before its drag state resets.
        guard presentation == .detail || (dragAxis == nil && !dragging) else { return }
        guard line.time.isFinite else { return }
        let target = LyricsTiming.audibleTime(for: line.time, duration: song.duration)
        let tappedLine = TappedLine(id: line.id, start: target,
                                    end: LyricsTiming.audibleTime(for: lineEnd(lines, line.id), duration: song.duration))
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
            // Detail starts its disc animation on tap. A sleeve updates the mini player only on acceptance.
            if presentation == .detail { onPlayedAlbum(collection) }
            let accepted = await music.play(song, in: songs, fromCatalog: fromCatalog, collection: collection, request: request)
            guard accepted, music.isCurrentPlaybackRequest(request) else { return }
            if presentation != .detail { onPlayedAlbum(collection) }
            guard generation == seekGeneration, music.isCurrent(song) else { return }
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
            // A word-timed upgrade may have changed the line indices during
            // the seek. Retain the player's time without pinning a stale row.
            guard case .synced(let displayed)? = lyricFetch?.result,
                  displayed.indices.contains(line.id), displayed[line.id] == line else {
                readPlaybackAnchor()
                resumeFollow()
                return
            }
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

    private func contentHeight(_ lines: [LyricLine], heights: [Int: CGFloat]) -> CGFloat {
        return lines.reduce(CGFloat(0)) { $0 + (heights[$1.id] ?? lyricEstimatedLineH) }
            + Lyrics.lineGap * CGFloat(max(0, lines.count - 1))
    }

    private func clampManual(_ y: CGFloat, lines: [LyricLine]) -> CGFloat {
        let contentH = measuredContent.flatMap { $0.count == lines.count ? $0.height : nil }
            ?? contentHeight(lines, heights: lineHeights)
        let top = viewportH / 3                       // first line can come down to 1/3 of the viewport
        let bottom = -(contentH - viewportH / 3)      // last line can go up to 1/3 of the viewport
        let total = min(top, max(bottom, followY + y))
        return total - followY
    }

    private func followOffset(_ current: Int, lines: [LyricLine]) -> CGFloat {
        guard lines.indices.contains(current), viewportH > 0 else { return 0 }
        var y = Lyrics.topInset + topExtend
        for i in 0..<current {
            y += (lineHeights[i] ?? lyricEstimatedLineH) + Lyrics.lineGap
        }
        y += (lineHeights[current] ?? lyricEstimatedLineH) / 2
        return viewportH * Lyrics.anchor.y - y
    }

    private func snapFollow(_ current: Int, lines: [LyricLine], animated: Bool, previous: Int = -1) {
        let target = followOffset(current, lines: lines)
        let delta = target - followY
        guard abs(delta) >= 0.5 else { return }
        if animated && tappedLine == nil && Lyrics.canStagger(from: previous, to: current, distance: delta) {
            cascadeY += delta
            followY = target
        } else if animated {
            withAnimation(Lyrics.scroll) { followY = target }
        } else {
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) {
                followY = target
                if manual {
                    // Keep the finger over the same line while the clock or measured heights change.
                    manualY -= delta
                    dragBase -= delta
                }
            }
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

/// t297u: every lyric-timing knob and the time source in one place.
/// Time source: the 4 Hz `PlaybackTimeline.position` sample (ApplicationMusicPlayer.playbackTime) extrapolated with
/// elapsed time since the sample. Highlight and line changes share one offset so
/// the last syllable can finish before the new line becomes active.
enum LyricsTiming {
    /// Use the audio timestamps by default, with an optional diagnostic override.
    static var lead: Double = {
        if let a = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--lyrics-lead=") }),
           let v = Double(a.dropFirst("--lyrics-lead=".count)) { return v }
        return 0
    }()
    static let maxExtrapolate: Double = 0.5
    /// `--lyrics-timing-legacy`: Build 180 behaviour (line switch on the raw 4 Hz sample + 0.15s, wipe with no lead)
    static let legacy = ProcessInfo.processInfo.arguments.contains("--lyrics-timing-legacy")

    static func playbackTime(anchorPos: Double, anchorDate: Date, at date: Date, playing: Bool) -> Double {
        guard playing else { return anchorPos }
        return anchorPos + min(maxExtrapolate, max(0, date.timeIntervalSince(anchorDate)))
    }

    /// A task can start after its line boundary on a busy frame. Wake immediately
    /// in that case, but never advance past the clock's buffering limit.
    static func boundaryDelay(next: Double, anchorPos: Double, anchorDate: Date, at date: Date) -> Double? {
        let boundary = next - switchLead
        guard boundary <= anchorPos + maxExtrapolate else { return nil }
        let now = playbackTime(anchorPos: anchorPos, anchorDate: anchorDate, at: date, playing: true)
        return max(0, boundary - now)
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
    static var switchLead: Double { legacy ? 0.15 : wipeLead }
    static func audibleTime(for lineTime: Double, duration: Double?) -> Double {
        min(max(0, lineTime - userOffset), duration ?? .greatestFiniteMagnitude)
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

    /// Finish each glyph inside its own sung interval. A trailing 2.5-glyph
    /// ramp left a finished syllable dim until the next syllable was sung.
    static func highlight(progress: Double, start: Double, glyphWidth: Double = 1) -> Double {
        let u = max(0, min(1, (progress - start) / glyphWidth))
        return u * u * (3 - 2 * u)
    }

    var body: some View {
        let highlight = LyricHighlight(line: line, end: end)
        let lead = LyricsTiming.wipeLead
        let count = line.text.count
        // 343 perf: 60 Hz cap (the wipe band moves a few px per frame; 120 Hz doubled the work while lyrics play)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !playing || !live)) { tl in
            let t = LyricsTiming.playbackTime(anchorPos: anchorPos, anchorDate: anchorDate, at: tl.date, playing: playing)
            let filled = highlight.progress(at: t + lead)
            let n = clock.monotonic(filled, line: line.id,
                                    sample: anchorPos, playing: playing)
            if #available(iOS 18.0, *) {
                Text(verbatim: line.text)
                    .foregroundStyle(theme.ink)
                    .textRenderer(KaraokeRenderer(n: n, count: count))
            } else {
                legacy(n)
            }
        }
    }

    private func legacy(_ n: Double) -> Text {
        do {
            let cs = chars
            let lit = max(0, min(cs.count, Int(floor(n))))
            let dimStart = max(lit, min(cs.count, Int(ceil(n))))
            let hi = theme.ink, lo = theme.ink.opacity(Lyrics.unsungOpacity)
            var text = Text(verbatim: String(cs[0..<lit])).foregroundColor(hi)
            for i in lit..<dimStart {
                let k = Self.highlight(progress: n, start: Double(i))
                let o = Lyrics.unsungOpacity + (1 - Lyrics.unsungOpacity) * k
                text = Text("\(text)\(Text(verbatim: String(cs[i])).foregroundColor(theme.ink.opacity(o)))")
            }
            if dimStart < cs.count {
                text = Text("\(text)\(Text(verbatim: String(cs[dimStart...])).foregroundColor(lo))")
            }
            return text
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
    private var lastSample: Double = 0
    func monotonic(_ n: Double, line: Int, sample: Double, playing: Bool) -> Double {
        defer { lastSample = sample }
        if line != lineID || !playing || sample < lastSample {
            lineID = line
            last = n
            return n
        }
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

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        let runs = layout.joined()
        let glyphs = runs.reduce(0) { $0 + $1.count }
        let scale = Double(max(1, count)) / Double(max(1, glyphs))
        for (g, slice) in runs.joined().enumerated() {
            let i = Double(g) * scale
            let k = KaraokeLine.highlight(progress: n, start: i, glyphWidth: scale)
            var c = ctx
            // t253u：上浮用曲线进度；不做 shadow（避免字形视觉中心与浮动错位）
            let rise = Lyrics.liftProgress(k)
            c.opacity = Lyrics.unsungOpacity + (1 - Lyrics.unsungOpacity) * k
            c.translateBy(x: 0, y: -Lyrics.lift * rise)
            c.draw(slice)
        }
    }
}

/// t343u: pager peek + one-time swipe hint values
struct PagerPeek {
    let coverName: String
    let artwork: Artwork?
    let official: OfficialCoverQuery?
    var collectionID: String? = nil
    var hasCollection = false   // t363u: has a play button slot
    var discPulled = false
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
            .overlay { Color.black.opacity(image == nil ? 0.45 : veil) }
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
        return Color(white: 0.16)
    }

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
    /// The one-cover wall keeps its own bitmap but uses the detail's contrast for white lyrics.
    @MainActor static func dimming(for key: String) -> Double { max(0.3, cache[key]?.1 ?? 0.45) }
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
                    if source == nil, url.scheme?.hasPrefix("http") == true || url.scheme == "vinyl-demo" {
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
    private static var catalogPages: [String: (storefront: String, id: String)] = [:]
    private static var wallCache: [String: (until: Date, artwork: AlbumMotionPage.Artwork?)] = [:]
    static var loggedKeys = false

    /// Only the settled full-screen wall uses the page fallback. Never perform
    /// web lookups for the library survey, the shelf or adjacent scroll targets.
    static func wallArtwork(for c: MusicCollection) async -> AlbumMotionPage.Artwork? {
        guard case .album = c else { return nil }
        if let cached = wallCache[c.id], cached.until > Date() { return cached.artwork }
        let page: (storefront: String, id: String)?
        if let track = DemoLibrary.songs(for: c)?.first {
            // Bundled preview IDs are local, not Apple Music catalog IDs.
            let sf = Locale.current.region?.identifier.lowercased() ?? "us"
            let id = await AlbumMotionPage.previewID(album: c.title, track: track.title, artist: track.artistName)
            page = id.map { (sf, $0) }
        } else {
            if let official = await url(for: c) { return .init(url: official, lightBackground: false) }
            page = catalogPages[c.id]
        }
        guard !Task.isCancelled, let page else { return nil }
        do {
            let result = try await AlbumMotionPage.fetch(storefront: page.storefront, albumID: page.id)
            guard !Task.isCancelled else { return nil }
            wallCache[c.id] = (Date().addingTimeInterval(1800), result)
            return result
        } catch {
            // Don't cache a network failure as a missing video.
            return nil
        }
    }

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
            if catalogID == nil, !DemoLibrary.isDemo(c),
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
            catalogPages[k] = (sf, catalogID)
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

/// The public album header can contain motion art when the catalog omits it.
/// Read only the requested album's own header. Missing fields mean static art.
enum AlbumMotionPage {
    struct Artwork: Sendable {
        let url: URL
        let lightBackground: Bool
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        return URLSession(configuration: config)
    }()

    // Match the English preview metadata in its source catalog. The actual
    // motion page always uses the listener's storefront.
    static func previewID(album: String, track: String, artist: String) async -> String? {
        var query = URLComponents(string: "https://itunes.apple.com/search")
        query?.queryItems = [
            .init(name: "term", value: "\(track) \(artist)"), .init(name: "country", value: "us"),
            .init(name: "entity", value: "song"), .init(name: "media", value: "music"), .init(name: "limit", value: "12")
        ]
        guard let url = query?.url, let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, response.url?.host == "itunes.apple.com",
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let songs = json["results"] as? [[String: Any]] else { return nil }
        let match = songs.first {
            $0["collectionName"] as? String == album && $0["trackName"] as? String == track
                && $0["artistName"] as? String == artist
        }
        return (match?["collectionId"] as? Int).map(String.init)
    }

    static func fetch(storefront: String, albumID: String, followStorefront: Bool = true) async throws -> Artwork? {
        guard storefront.count == 2, storefront.allSatisfy(\.isLetter),
              !albumID.isEmpty, albumID.allSatisfy(\.isNumber),
              let url = URL(string: "https://music.apple.com/\(storefront)/album/\(albumID)") else { return nil }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.host == "music.apple.com", response.url?.scheme == "https" else {
            throw URLError(.badServerResponse)
        }
        try Task.checkCancellation()
        // When locale and storefront differ Apple can redirect to /<country>/new.
        // Retry the same ID once in that storefront, never read the landing page.
        if followStorefront, let path = response.url?.pathComponents, path.count == 3,
           path[2] == "new", path[1] != storefront {
            return try await fetch(storefront: path[1], albumID: albumID, followStorefront: false)
        }
        guard response.url?.lastPathComponent == albumID else { throw URLError(.badServerResponse) }
        return video(in: data, albumID: albumID)
    }

    static func video(in data: Data, albumID: String) -> Artwork? {
        typealias Object = [String: Any]
        guard data.count < 4_000_000, let html = String(data: data, encoding: .utf8),
              let marker = html.range(of: #"id="serialized-server-data""#),
              let start = html[marker.upperBound...].firstIndex(of: ">"),
              let end = html[start...].range(of: "</script>")?.lowerBound else { return nil }
        let body = Data(html[html.index(after: start)..<end].utf8)
        guard let json = try? JSONSerialization.jsonObject(with: body) as? Object,
              let page = (json["data"] as? [Object])?.first?["data"] as? Object,
              let sections = page["sections"] as? [Object],
              let header = sections.lazy.compactMap({ $0["items"] as? [Object] }).joined()
                .first(where: { $0["id"] as? String == "album-detail-header - \(albumID)" }) else { return nil }
        for field in ["tallVideoArtwork", "videoArtwork"] {
            guard let artwork = header[field] as? Object,
                  let variants = artwork["dictionary"] as? [String: Object] else { continue }
            for key in ["motionDetailTall", "motionTallVideo3x4", "motionDetailSquare", "motionSquareVideo1x1"] {
                guard let path = variants[key]?["video"] as? String,
                      let url = URL(string: path), url.scheme == "https", url.pathExtension == "m3u8",
                      let host = url.host, host.hasSuffix(".itunes.apple.com") || host.hasSuffix(".mzstatic.com")
                else { continue }
                let preview = variants[key]?["previewFrame"] as? Object
                return Artwork(url: url, lightBackground: preview?["textColor1"] as? String == "000000")
            }
        }
        return nil
    }
}

/// muted, looping AVPlayerLayer; `active` false → paused and the item released
struct MotionArtworkVideo: UIViewRepresentable {
    let url: URL
    let active: Bool
    var onReady: (() -> Void)? = nil

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
        var url: URL?
        var readyObs: NSKeyValueObservation?

        func clear() {
            readyObs = nil
            player?.pause()
            looper?.disableLooping()
            player?.removeAllItems()
            playerLayer.player = nil
            player = nil
            looper = nil
            url = nil
        }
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
                v.clear()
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
                // Local scenes already display their first frame. Observe only for a fade or diagnostics.
                let ready = onReady
                if ready != nil || ZoomLog.enabled {
                    v.readyObs = v.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak v] layer, _ in
                        guard layer.isReadyForDisplay else { return }
                        DispatchQueue.main.async { [weak v] in
                            guard let v, v.url == url, v.readyObs != nil else { return }
                            v.readyObs = nil
                            ZoomLog.log("VIDEO ready \(url.lastPathComponent)")
                            ready?()
                        }
                    }
                }
                ZoomLog.log("VIDEO start \(url.lastPathComponent)")
            }
            if v.player?.timeControlStatus == .paused { v.player?.play() }
        } else if let p = v.player, p.timeControlStatus != .paused {
            ZoomLog.log("VIDEO pause")
            p.pause()   // released when the layer leaves the hierarchy (dismantleUIView)
        }
    }

    static func dismantleUIView(_ v: PlayerView, coordinator: ()) {
        v.clear()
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
        // t1868u: only leave the page (active) clears the layer. scenePhase inactive
        // pauses the player via active: on; keep shown so resume does not fade in again.
        .onChange(of: active) { _, now in
            if !now { withAnimation(.easeOut(duration: 0.25)) { shown = false } }
        }
        .onChange(of: collection?.id) { _, _ in
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { shown = false }
        }
    }
}


/// Center the CD in the wide column and keep pager peeks out of the track list.
private struct DetailArtworkColumn: ViewModifier {
    let width: CGFloat?
    let topInset: CGFloat

    func body(content: Content) -> some View {
        if let width {
            content
                .frame(width: width)
                .padding(.vertical, DS.contentInset)
                .clipped()
        } else {
            content.padding(.top, topInset)
        }
    }
}

/// the cover buttons' placement — 320: with the jewel case, a static spot at the track list's top-left: the content
/// inset on the left, 32 pt under the lower of the open and closed case edges, above the list;
/// otherwise the old sleeve's bottom-left
private struct CaseOrSleeveAnchor: ViewModifier {
    let caseMode: Bool
    let pageWidth: CGFloat
    let caseControlsY: CGFloat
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
                    y: caseControlsY)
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
    var backTracks: CaseTrackPage? = nil
    var backInlayAccent: Color = .white
    var backInlaySeed: String = ""
    var backInlayFooter: [String] = []
    var discLettering: DiscLettering = .init()
    var body: some View {
        SleeveArtwork(coverName: coverName, artwork: artwork, official: official, snapshot: snapshot,
                      pull: lid.value, flip: flip, spin: .zero, spinClock: spinClock, pageWidth: pageWidth,
                      holdPulledScale: hold, onCoverResolved: onCoverResolved,
                      backTracks: backTracks,
                      backInlayAccent: backInlayAccent,
                      backInlaySeed: backInlaySeed,
                      backInlayFooter: backInlayFooter,
                      discLettering: discLettering)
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
        // detail page sits open playing.
        // t1868u: keep one TimelineView and pause it. Swapping the TimelineView out for a static surface on
        // scenePhase != .active (background) and back in on foreground rebuilt the opaque async Canvas for a
        // blank frame — the whole wash flashed. Disc/mini TimelineViews already use paused:; match them.
        let base = baseColor ?? colors.min { lum($0) < lum($1) } ?? SIMD3(0.1, 0.1, 0.1)
        let fill = color(base * 0.7)
        let gradients = colors.map { rgb in
            let c = color(rgb)
            return Gradient(stops: [.init(color: c.opacity(0.9), location: 0),
                                    .init(color: c.opacity(0.45), location: 0.45),
                                    .init(color: c.opacity(0), location: 1)])
        }
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: isPaused)) { tl in
            surface(at: phase.time(at: tl.date.timeIntervalSince(Self.t0)), fill: fill, gradients: gradients)
        }
        .onAppear {
            phase.setPaused(isPaused, at: Date().timeIntervalSince(Self.t0))
        }
        .onChange(of: isPaused) { _, value in
            phase.setPaused(value, at: Date().timeIntervalSince(Self.t0))
        }
    }

    private func surface(at t: TimeInterval, fill: Color, gradients: [Gradient]) -> some View {
        Canvas(opaque: true, rendersAsynchronously: true) { ctx, size in
                ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(fill))
                let R = max(size.width, size.height)
                for (i, g) in gradients.enumerated() {
                    let fi = Double(i)
                    let px = 0.5 + 0.38 * sin(t * (0.16 + 0.03 * fi) + fi * 1.9)
                    let py = 0.45 + 0.36 * cos(t * (0.12 + 0.025 * fi) + fi * 2.7)
                    let center = CGPoint(x: px * size.width, y: py * size.height)
                    let r = R * (0.55 + 0.12 * sin(t * 0.09 + fi))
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
    let iconOnly: Bool
    var rowRequestPending = false
    var autoplayPending = false
    let action: () -> Void
    var body: some View {
        let displayed = feedback.displayed(actual: isPlaying)
        let disabled = autoplayPending || feedback.target != nil
        GlassCircleButton(systemImage: displayed ? "pause.fill" : "play.fill",
                          accessibilityText: displayed ? L("暂停") : L("播放"),
                          ink: ink, replaceSymbol: true,
                          caption: iconOnly ? nil : (displayed ? L("暂停") : L("播放")),
                          dimsContentWithOpacity: true) {
            // The page captures this intent and updates feedback synchronously before starting its worker.
            action()
        }
        .disabled(disabled)
        .overlay {
            // The button is offset below the sleeve. Keep taps inside its
            // visible bounds, even when the native control is disabled.
            Color.clear.contentShape(Rectangle())
                .onTapGesture { if !disabled { action() } }
                .accessibilityHidden(true)
        }
        .accessibilityLabel(displayed ? L("暂停") : L("播放"))
        .onChange(of: music.playbackRequestRevision) { _, _ in
            guard !rowRequestPending else { return }
            feedback.finish(accepted: music.playbackRequestAccepted)
        }
        .modifier(PlaybackFeedbackLifecycle(feedback: $feedback, isPlaying: isPlaying))
    }
}
