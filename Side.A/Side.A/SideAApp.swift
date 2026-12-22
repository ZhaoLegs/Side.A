import SwiftUI

/// Authorization work follows real foreground visits. A permission sheet or
/// Control Center can make the scene inactive without moving it to background.
struct ForegroundAccessCheck {
    private var pending = true
    private(set) var visit = 0

    mutating func update(_ phase: ScenePhase) {
        switch phase {
        case .background:
            pending = true
        case .active where pending:
            pending = false
            visit &+= 1
        default:
            break
        }
    }
}

@main
struct SideAApp: App {
    @StateObject private var spotify = SpotifySession.shared

    init() {
        if ProcessInfo.processInfo.arguments.contains("--reset-swipe-hint") {
            DetailHintHistory.reset()
        }
        if ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle") {
            setbuf(stdout, nil)
            if ProcessInfo.processInfo.arguments.contains("--debug-mini-official"),
               let image = UIImage(named: "cover_06") {
                OfficialCoverStore.shared.seedMiniDiagnostic(image)
            }
        }
        // iOS 26 分支只设置 tintColor，绝不覆盖 UITabBarAppearance 的
        // backgroundEffect / backgroundColor —— 那会把系统原生 Liquid Glass
        // 降格成一层平涂模糊。系统 TabView 自己会渲染折射玻璃胶囊。
        AppLanguage.install()   // 295: in-app language override
        TabBarAppearance.configure()
        LyricsTrace.wipeIfCold()
        if LyricsTrace.on { setbuf(stdout, nil) }
    }

    var body: some Scene {
        WindowGroup {
            MusicHome(spotify: spotify.isConnected ? spotify : nil)
                .id(spotify.isConnected)
                .environmentObject(spotify)
        }
    }
}

private struct MusicHome: View {
    @EnvironmentObject private var spotify: SpotifySession
    @StateObject private var music: AppleMusicStore

    init(spotify: SpotifySession?) {
        _music = StateObject(wrappedValue: AppleMusicStore(spotify: spotify))
    }
    @State private var accessCheck = ForegroundAccessCheck()
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var language = AppLanguageStore.shared   // 295
    private var recordingDemo: Bool {
        ProcessInfo.processInfo.arguments.contains("--record-demo")
            || ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle")
    }
    private var usesLiveMusic: Bool {
        !recordingDemo && !GridScrollProfile.enabled && !TracklistProfile.enabled
            && !ProcessInfo.processInfo.arguments.contains("--no-connect")
    }

    var body: some View {
        let accessVisit = accessCheck.visit
        Group {
            if TracklistProfile.enabled { TracklistProfileView() }
            else {
                ContentView()
                    .modifier(MusicServiceOnboarding(eligible: !music.usesSpotify && usesLiveMusic && !DemoMode.enabled
                        && !music.authorized))
            }
        }
            // 295: live language switch — locale for formatters / Text keys, root re-identified so every
            // L() lookup re-runs (the music store above survives; playback keeps going)
            .preferredColorScheme(.dark)
            .environment(\.locale, AppLanguage.locale)
            .id(language.appliedID)
            .onChange(of: scenePhase, initial: true) { _, phase in
                music.setSleepTimerForeground(phase == .active)
                music.setForegroundWorkActive(phase == .active)
                accessCheck.update(phase)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                // Reconcile before the scene becomes visible, not in the later active-scene task.
                var quiet = Transaction(animation: nil)
                quiet.disablesAnimations = true
                withTransaction(quiet) { music.refreshPlaybackState() }
            }
            .task(id: music.authorized && scenePhase == .active) {
                guard !music.usesSpotify, usesLiveMusic, music.authorized, scenePhase == .active else { return }
                await music.observeSubscription()
            }
            .task(id: accessVisit) {
                guard accessVisit > 0, !Task.isCancelled else { return }
                if music.usesSpotify {
                    await music.refreshSpotifyIfNeeded()
                    return
                }
                guard usesLiveMusic, music.connectionRequested, !music.isConnecting else { return }
                await music.refreshAccess()
            }
            .task(id: scenePhase) {
                if scenePhase == .active, GridScrollProfile.enabled,
                   ProcessInfo.processInfo.arguments.contains("--verify-perf") {
                    await GridScrollProfile.verify(music)
                    return
                }
                guard scenePhase == .active, usesLiveMusic || music.usesSpotify else { return }
                // Progress and lyrics resume independently of any library request.
                await music.observePlayback()
            }
            .background { MusicErrorAlertHost() }
            .environmentObject(music)
            .environmentObject(music.timeline)
            .environmentObject(music.sleep)
            // t275u/t278u diagnostic: --debug-sleep=album | --debug-sleep=<minutes>, applied at launch
            // (was inside the --debug-open handler, so a plain home launch never set it)
            .task {
                guard let a = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--debug-sleep=") }),
                      !music.sleep.isActive else { return }
                let v = String(a.dropFirst("--debug-sleep=".count))
                music.sleep.set(v == "album" ? .album : .minutes(Int(v) ?? 15))
            }
            .onDisappear {
                if music.usesSpotify {
                    music.setForegroundWorkActive(false)
                    return
                }
                guard spotify.isConnected else { return }
                music.pausePlayback()
                if music.sleep.isActive { music.sleep.cancel() }
                music.setForegroundWorkActive(false)
            }
    }
}
