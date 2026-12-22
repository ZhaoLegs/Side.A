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
    @State private var launchScreenCleared = AppLaunchPresentation.completed

    // Other destinations can open directly without running the hidden shelf's springs.
    private var launchContentReady: Bool {
        secondaryReady && (zoomModel.homeStartupReady || zoomModel.tab != .library
            || zoomModel.showSettings || zoomModel.presented)
    }

    /// t543u: no bottom tab bar — the 首页 / 收藏 switch is in the native top bar. Both pages stay alive.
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
            LibraryView(launchScreenCleared: launchScreenCleared)
        }
        // Animate the page opacity locally. A tab-wide transaction also
        // animates native safe-area/glass replacement and leaves an old bar
        // snapshot moving underneath the shared mini-player.
        // t646u: albums started while 收藏 is on screen auto-continue in 收藏 order
        .onChange(of: zoomModel.tab, initial: true) { _, t in music.browsingFavorites = t == .favorites }
        .tint(DS.ink)
        // t125u：详情页 + 飞行封面叠在整个页面之上
        .overlay { if secondaryReady { LibraryView(overlayMode: true) } }
        .overlay {
            if launchScreenVisible {
                AppLaunchPresentation.screen
                    .zIndex(100)
            }
        }
        .onChange(of: launchContentReady) { _, ready in
            guard ready, launchScreenVisible else { return }
            AppLaunchPresentation.completed = true
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                launchScreenVisible = false
            } completion: {
                launchScreenCleared = true
            }
        }
        .onChange(of: zoomModel.homeStartupReady) { _, ready in
            guard ready, !music.usesSpotify else { return }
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
            #if targetEnvironment(simulator)
            // Present from the shared host even when search replaces the tabs.
            if ProcessInfo.processInfo.arguments.contains("--debug-settings"), !DebugOnce.settings {
                DebugOnce.settings = true
                zoomModel.showSettings = true
            }
            #endif
        }
        // Keep the settings presenter stable when either tab rebuilds its top bar.
        .sheet(isPresented: $zoomModel.showSettings, onDismiss: { AppLanguageStore.shared.commit() }) {
            SettingsSheet(spotifyMode: music.usesSpotify)
                // 298: language switch re-renders the open sheet in place (no dismiss); root adopts it on close
                .environment(\.locale, AppLanguage.locale)
                .id(language.id)
                .environmentObject(music)
                .environmentObject(music.sleep)
                .preferredColorScheme(.dark)
                .presentationDetents([.large])   // t542u: full height straight away
                .presentationDragIndicator(.hidden)   // t565u: no grabber bar
        }
        .environmentObject(zoomModel)
        .onOpenURL { url in
            guard !music.usesSpotify else { return }
            ArtistPileWidgetBridge.open(url, music: music, zoom: zoomModel)
        }
        .onChange(of: music.homePageRevision) { _, _ in
            guard !music.usesSpotify else { return }
            ArtistPileWidgetBridge.consumePendingOpen(music: music, zoom: zoomModel)
        }
        .onAppear {
            guard !music.usesSpotify else { return }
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
}

@MainActor
enum AppLaunchPresentation {
    static var completed = false
    static var screen: some View {
        // Keep the artwork fixed inside the group. The single outer fade
        // applies to the background and wordmark together.
        AppLaunchScreen()
            .transaction { $0.animation = nil }
            .compositingGroup()
            .transition(.opacity)
    }
}

/// Static vector wordmark shared with the system launch screen; loading the live page
/// underneath does not animate or perform any work in this overlay.
private struct AppLaunchScreen: View {
    var body: some View {
        GeometryReader { viewport in
            Color("LaunchBackground")
                .overlay {
                    Image("SideAWordmark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: DS.launchWordmarkWidth(in: viewport.size.width))
                }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Side.A"))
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
