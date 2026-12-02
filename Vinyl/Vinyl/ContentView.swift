import SwiftUI
import UIKit

enum AppTab: Int, Hashable {
    case library = 0, favorites, search, settings
}

/// 底部导航全程使用苹果系统控件（TabView / Tab / UITabBar），无任何自定义 tab 视图。
/// t490u / t532u: 首页 / 收藏 / 搜索 两个 tab（首页 / 收藏）；搜索和设置都在首页右上角（t533u）。
/// 收藏和搜索里点开的专辑：切回首页，再用首页原来的放大动画打开（HomeRequest）。
struct ContentView: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var zoomModel = LibraryZoomModel()
    @ObservedObject private var language = AppLanguageStore.shared   // 298
    /// First scene-create must finish under the ~10s watchdog. Favorites + the detail overlay stay mounted
    /// afterwards (both pages remain alive); they are only deferred past the first committed frame.
    @State private var secondaryReady = false
    /// Process lifetime, so changing the app language does not replay launch.
    @State private var launchScreenVisible = !AppLaunchPresentation.completed

    private var showsFirstConnectionGuide: Bool {
        music.showingFirstConnectionGuide && !GridScrollProfile.enabled
            && !ProcessInfo.processInfo.arguments.contains("--no-connect")
            && !ProcessInfo.processInfo.arguments.contains("--record-demo")
            && !ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle")
    }

    /// t543u: no bottom tab bar — the 首页 / 收藏 switch is in the top bar (AppTopBar). Both pages stay alive.
    var body: some View {
        // t556u: 收藏 sits under 首页; on 收藏 the home grid / header / background go transparent and pass touches
        // through, so the same bottom bar (mini player) stays on both pages
        ZStack {
            // t573u: FavoritesHost holds only the model reference, so this body re-running on every zoom-model publish
            // no longer rebuilds the 收藏 page (its closures used to be new values every time)
            if secondaryReady {
                FavoritesHost(zm: zoomModel)
                    .opacity(showFavoritesUnderlay ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2),
                               value: showFavoritesUnderlay)
                    // Search chrome / results live in LibraryView above this host; don't
                    // let the cascade steal taps while the field is up.
                    .allowsHitTesting(zoomModel.tab == .favorites && !zoomModel.inlineSearch)
            }
            LibraryView()
        }
        // Animate the page opacity locally. A tab-wide transaction also
        // animates native safe-area/glass replacement and leaves an old bar
        // snapshot moving underneath the shared mini-player.
        // t646u: albums started while 收藏 is on screen auto-continue in 收藏 order
        .onChange(of: zoomModel.tab, initial: true) { _, t in music.browsingFavorites = t == .favorites }
        .tint(DS.ink)
        // t125u：详情页 + 飞行封面叠在整个页面之上
        .overlay { if secondaryReady { LibraryView(overlayMode: true) } }
        .accessibilityHidden(showsFirstConnectionGuide)
        .overlay {
            if showsFirstConnectionGuide { FirstConnectionGuide() }
        }
        .preferredColorScheme(showsFirstConnectionGuide ? .light : nil)
        .overlay {
            if launchScreenVisible {
                AppLaunchScreen()
                    .transition(.opacity)
                    .zIndex(100)
            }
        }
        .onChange(of: secondaryReady) { _, ready in
            guard ready, launchScreenVisible else { return }
            AppLaunchPresentation.completed = true
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { launchScreenVisible = false }
        }
        .onChange(of: zoomModel.homeStartupReady) { _, ready in
            guard ready else { return }
            ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoomModel)
        }
        // Keyboard overlays the shared page, instead of shrinking this parent
        // ZStack before its home/Favorites children can ignore keyboard avoidance.
        // This does not freeze sizes, offsets, scroll positions or normal layout.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
            ZoomLog.log("SEARCH382 shared-page frame=\(rect)")
        }
        .task {
            await Task.yield()
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { secondaryReady = true }
        }
        // Keep the settings presenter stable when either tab rebuilds its top bar.
        .sheet(isPresented: $zoomModel.showSettings, onDismiss: { AppLanguageStore.shared.commit() }) {
            SettingsSheet()
                // 298: language switch re-renders the open sheet in place (no dismiss); root adopts it on close
                .environment(\.locale, AppLanguage.locale)
                .id(language.id)
                .environmentObject(music)
                .environmentObject(music.sleep)
                // 496: hang off the app root and follow the system scheme, never
                // a child's preferredColorScheme (the crate must not turn this page black).
                .preferredColorScheme(nil)
                .presentationDetents([.large])   // t542u: full height straight away
                .presentationDragIndicator(.hidden)   // t565u: no grabber bar
        }
        .environmentObject(zoomModel)
        .onOpenURL { ArtistPileWidgetBridge.open($0, music: music, zoom: zoomModel) }
        .onChange(of: music.homePageRevision) { _, _ in
            ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoomModel)
        }
        .onAppear {
            ArtistPileWidgetBridge.schedulePublish(from: music)
            ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoomModel)
        }
    }


    /// t87u: 364 hid 收藏 for the whole inline-search session, so tapping search
    /// on 收藏 faded the cascade away (the results sheet only appears once there is text).
    /// Keep the pile visible for the empty field and under the results sheet.
    /// Hide it only while a search-originated detail is open or closing, so the shrink
    /// cannot punch through to the cascade. A 收藏-origin close keeps the live pile.
    private var showFavoritesUnderlay: Bool {
        guard zoomModel.tab == .favorites else { return false }
        let searchDetail = (zoomModel.presented || zoomModel.closing)
            && zoomModel.inlineSearch && !zoomModel.fromFavorites
        return !searchDetail
    }

    private var search: some View {
        LibrarySearchSheet(showsClose: false,
                           onOpen: { send(.open($0)) },
                           onPlay: { song, list, cat in send(.play(song, list, cat)) },
                           onOpenAt: { c, r in zoomModel.homeRequest = HomeRequest(kind: .openAt(c, r)) })   // t604u: paging list set by the sheet
            .modifier(MiniPlayerBar(open: { send(.nowPlaying) }))   // t528u
    }

    /// Switch to 首页 first so the cover flies from / back to the home grid, then hand the request over.
    private func send(_ kind: HomeRequest.Kind) {
        zoomModel.tab = .library
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            zoomModel.homeRequest = HomeRequest(kind: kind)
        }
    }

    /// Icon on screen, spoken name for VoiceOver. `.labelStyle(.iconOnly)` keeps the title out of the bar.
    @available(iOS 18.0, *)
    private func iconTab<V: View>(_ title: String, _ symbol: String, _ value: AppTab, @ViewBuilder content: () -> V) -> some TabContent<AppTab> {
        Tab(value: value) {
            content()
        } label: {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
        }
    }
}

private struct FirstConnectionGuide: View {
    @EnvironmentObject private var music: AppleMusicStore
    @Environment(\.openURL) private var openURL
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize: CGFloat = 32
    @State private var artists: [AppleMusicStore.RecentArtistChoice] = []
    @State private var artistsLoaded = false
    @State private var selected = Set<String>()
    @State private var hasSelectedAll = false
    private let guideInk = Color(hex: 0x0B1718)

    private var showsArtists: Bool {
        music.firstConnectionGuideStarted && music.authorized && !music.isConnecting
    }

    private var accessOff: Bool {
        music.authorization == .denied || music.authorization == .restricted
    }

    var body: some View {
        Group {
            if showsArtists { artistPage }
            else { connectPage }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if showsArtists || accessOff {
                Button(L("跳过"), action: music.finishFirstConnectionGuide)
                    .sideATextStyle(.subheadline, weight: .medium)
                    .padding(.horizontal, DS.contentInset)
                    .frame(minHeight: 44)
                    .buttonStyle(.plain)
            }
        }
        .overlay(alignment: .bottom) {
            if showsArtists {
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.62)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 105)
                    .ignoresSafeArea(edges: .bottom)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if showsArtists {
                primaryAction
                    .padding(.horizontal, DS.contentInset)
                    .padding(.bottom, 13)
            }
        }
        .foregroundStyle(showsArtists ? guideInk : Color.white)
        .background {
            Group {
                if showsArtists {
                    Color.white
                } else {
                    LinearGradient(stops: [
                        .init(color: Color(hex: 0x7AA297), location: 0),
                        .init(color: Color(hex: 0x538A8F), location: 0.28),
                        .init(color: Color(hex: 0x538A8F), location: 0.68),
                        .init(color: Color(hex: 0x8EAF9A), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
            }
            .ignoresSafeArea()
        }
        .contentShape(Rectangle())
        .task(id: showsArtists) {
            guard showsArtists else {
                artists = []
                artistsLoaded = false
                selected = []
                hasSelectedAll = false
                return
            }
            let choices = await music.loadFirstConnectionArtists()
            guard !Task.isCancelled, showsArtists else { return }
            artists = choices
            artistsLoaded = true
        }
    }

    private var connectPage: some View {
        GeometryReader { geometry in
            let width = min(max(geometry.size.width - DS.contentInset * 2, 1), 420)
            let artworkWidth = min(max(geometry.size.width, 1), 464)
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 22)
                    WelcomeAlbumCollage()
                        .frame(width: artworkWidth, height: artworkWidth * 0.61)
                        .padding(.bottom, 36)
                    VStack(spacing: 10) {
                        Text(accessOff ? L("Apple Music 访问已关闭") : L("连接 Apple Music"))
                            .font(.system(size: titleSize, weight: .bold))
                            .accessibilityAddTraits(.isHeader)
                        Text(accessOff ? L("在设置中允许访问，即可浏览并播放专辑。")
                                        : L("播放你的专辑，\n找到最近听过的歌手。"))
                            .font(.system(size: 14))
                    }
                    .multilineTextAlignment(.center)
                    .frame(width: width)
                    primaryAction
                        .frame(width: width)
                        .padding(.top, 24)
                    Spacer(minLength: 58)
                }
                .frame(minHeight: geometry.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var artistPage: some View {
        GeometryReader { geometry in
            let galleryWidth = max(1, geometry.size.width)
            ScrollView {
                if !artistsLoaded {
                    ProgressView()
                        .tint(guideInk)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                } else if artists.isEmpty {
                    Text(L("暂无可推荐的歌手"))
                        .sideATextStyle(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 28)
                } else {
                    artistGallery(width: galleryWidth)
                        .padding(.bottom, 88)
                }
            }
            .pageTopBar {
                VStack(spacing: 7) {
                    Text(L("最近听过"))
                        .font(.system(size: titleSize, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(L("关注后，专辑会出现在你的 CD 架上。"))
                        .font(.system(size: 14))
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, DS.contentInset)
                .padding(.top, 33)
                .padding(.bottom, 17)
            }
        }
    }

    private func artistGallery(width: CGFloat) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(stride(from: 0, to: artists.count, by: 3)), id: \.self) { first in
                artistGalleryRow(first: first, width: width)
            }
        }
    }

    @ViewBuilder
    private func artistGalleryRow(first: Int, width: CGFloat) -> some View {
        switch artists.count - first {
        case 1:
            artistTile(artists[first], side: width)
        case 2:
            HStack(spacing: 0) {
                artistTile(artists[first], side: width / 2)
                artistTile(artists[first + 1], side: width / 2)
            }
        default:
            let smallSide = width / 3
            let largeTile = artistTile(artists[first], side: 2 * smallSide)
            let smallTiles = VStack(spacing: 0) {
                artistTile(artists[first + 1], side: smallSide)
                artistTile(artists[first + 2], side: smallSide)
            }
            HStack(spacing: 0) {
                if first.isMultiple(of: 6) {
                    largeTile
                    smallTiles
                } else {
                    smallTiles
                    largeTile
                }
            }
        }
    }

    private func artistTile(_ artist: AppleMusicStore.RecentArtistChoice, side: CGFloat) -> some View {
        let checked = selected.contains(artist.id)
        return Button {
            if checked { selected.remove(artist.id) }
            else { selected.insert(artist.id) }
        } label: {
            ArtworkFill(artwork: artist.artwork, useDisplaySize: true)
                .frame(width: side, height: side)
                .clipped()
                .overlay {
                    if checked { Color.black.opacity(0.40).allowsHitTesting(false) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if checked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 23, height: 23)
                            .background(.white, in: Circle())
                            .padding(9)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(hasSelectedAll)
        .accessibilityLabel(artist.name)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    private var actionTitle: String {
        if showsArtists {
            return artists.isEmpty || !selected.isEmpty ? L("开启音乐之旅") : L("关注所有歌手")
        }
        return accessOff ? L("打开设置") : L("连接")
    }

    private func advance() {
        if showsArtists {
            if selected.isEmpty && !artists.isEmpty {
                selected = Set(artists.map(\.id))
                hasSelectedAll = true
            } else {
                music.followFirstConnectionArtists(artists.filter { selected.contains($0.id) })
                music.finishFirstConnectionGuide()
            }
        } else if accessOff {
            if let settings = URL(string: UIApplication.openSettingsURLString) { openURL(settings) }
        } else {
            Task { await music.connectFromFirstConnectionGuide() }
        }
    }

    @ViewBuilder private var primaryAction: some View {
        let busy = music.isConnecting || (showsArtists && !artistsLoaded)
        let control = Button(action: advance) {
            Group {
                if busy { ProgressView().tint(guideInk) }
                else { Text(actionTitle).sideATextStyle(.headline) }
            }
            .foregroundStyle(guideInk)
            .frame(maxWidth: .infinity, minHeight: 51)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
        .accessibilityLabel(actionTitle)
        Group {
            if #available(iOS 26.0, *) {
                control.glassEffect(.regular.tint(.white).interactive(), in: Capsule())
            } else {
                control.background(.white, in: Capsule())
            }
        }
        .overlay {
            if showsArtists {
                Capsule().strokeBorder(.black.opacity(0.10), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

private struct WelcomeAlbumCollage: View {
    private struct Album: Identifiable {
        let id: Int
        let x: CGFloat
        let y: CGFloat
        let diameter: CGFloat
    }

    // Authored demo covers are bundled, so the welcome art needs no account or network.
    private let albums = [
        Album(id: 15, x: 0.055, y: 0.48, diameter: 0.21),
        Album(id: 8, x: 0.27, y: 0.21, diameter: 0.20),
        Album(id: 7, x: 0.66, y: 0.16, diameter: 0.20),
        Album(id: 4, x: 0.90, y: 0.48, diameter: 0.25),
        Album(id: 21, x: 0.235, y: 0.74, diameter: 0.17),
        Album(id: 13, x: 0.685, y: 0.79, diameter: 0.135),
        Album(id: 30, x: 0.43, y: 0.87, diameter: 0.115),
        Album(id: 39, x: 0.505, y: 0.47, diameter: 0.265)
    ]

    var body: some View {
        GeometryReader { geometry in
            ForEach(albums) { album in
                if let url = URL(string: "vinyl-demo://cover/demo\(album.id)"),
                   let cover = DemoLibrary.decodedCover(for: url) {
                    let diameter = geometry.size.width * album.diameter
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFill()
                        .frame(width: diameter, height: diameter)
                        .clipShape(Circle())
                        .position(x: geometry.size.width * album.x,
                                  y: geometry.size.height * album.y)
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

@MainActor
private enum AppLaunchPresentation {
    static var completed = false
}

/// Static bitmap shared with the system launch screen; loading the live page
/// underneath does not animate or perform any work in this overlay.
private struct AppLaunchScreen: View {
    private static let caption = "Side.A - Start with an album"

    var body: some View {
        ZStack {
            Color.white
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 134.4, height: 134.4)
                .transaction { $0.animation = nil }
            VStack {
                Spacer(minLength: 0)
                Text(verbatim: Self.caption)
                    .font(.custom("Menlo-Regular", fixedSize: 12))
                    .foregroundStyle(.black)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 48)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.caption)
    }
}

/// t573u: the 收藏 page, built from a plain (not observed) model reference
private struct FavoritesHost: View {
    let zm: LibraryZoomModel
    var body: some View {
        FavoritesView(zm: zm, onOpen: { c in
                          // 393: never jump to 首页 and zoom. A missing frame still
                          // opens the 收藏 bottom sheet over the living pile.
                          zm.caseEntry = true
                          zm.fromFavorites = true
                          let screen = UIScreen.main.bounds
                          let r = CGRect(x: screen.midX - 40, y: screen.midY - 40, width: 80, height: 80)
                          zm.homeRequest = HomeRequest(kind: .openAt(c, r))
                      },
                      onOpenAt: { c, r, frames, list in
                          zm.extPushFrames = frames   // t513u
                          zm.extPageList = list       // t517u
                          zm.homeRequest = HomeRequest(kind: .openAt(c, r))
                      })
            .contentMargins(.bottom, 118, for: .scrollContent)   // t556u: room for the shared bottom bar (t631u: +8 for the 48pt mini player)
    }
}

struct SimplePage: View {
    let title: String
    let symbol: String

    var body: some View {
        ZStack {
            AuroraBackground()
            VStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(DS.secondary)
                Text(title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(DS.secondary)
                Text("该页面在原片中未出现，保留为系统 Tab 的空实现")
                    .font(.system(size: 11))
                    .foregroundStyle(DS.tertiary)
            }
        }
    }
}
