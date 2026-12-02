import SwiftUI

@main
struct VinylApp: App {
    @StateObject private var music = AppleMusicStore()
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var language = AppLanguageStore.shared   // 295
    private var recordingDemo: Bool {
        ProcessInfo.processInfo.arguments.contains("--record-demo")
            || ProcessInfo.processInfo.arguments.contains("--debug-mini-cycle")
    }
    init() {
        SideATelemetry.initialize()
        if SwipeHint.resetRequested {
            DetailHintHistory.reset()
            SwipeHint.resetRequested = false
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
            Group {
                if TracklistProfile.enabled { TracklistProfileView() }
                else { ContentView() }
            }
                // 295: live language switch — locale for formatters / Text keys, root re-identified so every
                // L() lookup re-runs (the music store above survives; playback keeps going)
                .environment(\.locale, AppLanguage.locale)
                .id(language.appliedID)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    music.setSleepTimerForeground(phase == .active)
                    music.setForegroundWorkActive(phase == .active)
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    // Reconcile before the scene becomes visible, not in the later active-scene task.
                    var quiet = Transaction(animation: nil)
                    quiet.disablesAnimations = true
                    withTransaction(quiet) { music.refreshPlaybackState() }
                }
                .task(id: music.authorized && scenePhase == .active) {
                    guard music.authorized, scenePhase == .active, !recordingDemo,
                          !GridScrollProfile.enabled, !TracklistProfile.enabled,
                          !ProcessInfo.processInfo.arguments.contains("--no-connect") else { return }
                    await music.observeSubscription()
                }
                .task(id: scenePhase) {
                    if scenePhase == .active, GridScrollProfile.enabled,
                       ProcessInfo.processInfo.arguments.contains("--verify-perf") {
                        await GridScrollProfile.verify(music)
                        return
                    }
                    guard scenePhase == .active, !recordingDemo, !GridScrollProfile.enabled, !TracklistProfile.enabled,
                          !ProcessInfo.processInfo.arguments.contains("--no-connect") else { return }   // debug: simulator screenshots without the auth prompt
                    // The first connection guide requests authorization on tap; foreground returns recheck it.
                    // 342 (user t1201u: lyrics sometimes don't play): the 4 Hz playback clock (observePlayback) used to start
                    // only AFTER refreshAccess() — subscription check + a home refresh (recently played / loved / rebuild,
                    // network) on EVERY return to the foreground. Until that finished nothing sampled the player: the
                    // lyrics' clock froze (extrapolation stops at 0.5s), track changes made while away weren't seen (old
                    // song's lyrics), the progress bar stood still. Now the clock runs from the first moment, in parallel.
                    async let clock: Void = music.observePlayback()
                    if music.connectionRequested, !music.isConnecting { await music.refreshAccess() }
                    await clock
                }
                .background { MusicErrorAlertHost() }
                .overlay { ConfettiOverlay(token: music.confettiToken) }   // 295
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
        }
    }
}
