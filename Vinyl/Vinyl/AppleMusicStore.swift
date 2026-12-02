import Foundation
import AVFoundation
import MediaPlayer
import MusicKit
import SwiftUI

/// Catalog relationships establish ownership independently of localized display names.
/// Name matching is only a fallback for library albums without a catalog relationship.
enum HomeFollowFilter {
    private static func normalized(_ name: String) -> String {
        (name.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? name)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func allows(_ collection: MusicCollection, followedArtistNames: [String]) -> Bool {
        followedArtistNames.isEmpty || followedArtistNames.contains {
            normalized($0) == normalized(collection.artist)
        }
    }

    static func filter(_ collections: [MusicCollection],
                       followedArtistNames: [String]) -> [MusicCollection] {
        collections.filter { allows($0, followedArtistNames: followedArtistNames) }
    }

    static func filterCatalog(_ collections: [MusicCollection],
                              artistIDsByCollection: [String: Set<String>],
                              followedArtistIDs: Set<String>) -> [MusicCollection] {
        collections.filter {
            !(artistIDsByCollection[$0.id] ?? []).isDisjoint(with: followedArtistIDs)
        }
    }

    static func scoped(_ collections: [MusicCollection], onlyFollowed: Bool,
                       followedArtistNames: [String: String],
                       artistOwnership: [String: Set<String>]) -> [MusicCollection] {
        guard onlyFollowed else { return collections }
        let followedIDs = Set(followedArtistNames.keys)
        guard !followedIDs.isEmpty else { return [] }
        let names = Array(followedArtistNames.values)
        return collections.filter { collection in
            if let owners = artistOwnership[collection.id], !owners.isEmpty {
                return !owners.isDisjoint(with: followedIDs)
            }
            if let artistID = collection.catalogArtistID, !artistID.isEmpty {
                return followedIDs.contains(artistID)
            }
            return allows(collection, followedArtistNames: names)
        }
    }
}

/// The published shelf is the navigation source, including an explicitly empty scope.
enum HomePlaybackOrder {
    static func neighbor(in items: [MusicCollection], ownerID: String?, ownerTitle: String,
                         next: Bool) -> MusicCollection? {
        func key(_ title: String) -> String {
            title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let title = key(ownerTitle)
        guard let index = items.firstIndex(where: { $0.id == ownerID })
            ?? (title.isEmpty ? nil : items.firstIndex(where: { key($0.title) == title })) else { return nil }
        var candidate = index + (next ? 1 : -1)
        while items.indices.contains(candidate) {
            let item = items[candidate]
            if case .librarySongs = item { }
            else if title.isEmpty || key(item.title) != title { return item }
            candidate += next ? 1 : -1
        }
        return nil
    }
}

/// Speculation accepts only a complete single metadata page. Nil preserves normal pagination.
enum TrackPrewarmBudget {
    static func accepts(count: Int, hasNext: Bool, maximumSongs: Int?) -> Bool {
        guard let maximumSongs else { return true }
        return count <= maximumSongs && !hasNext
    }
}

/// Preserve catalog ownership so a live source refresh can reuse the complete launch cache.
enum HomeFollowOwnership {
    static let defaultsKey = "vinyl.homeFollowOwnership.v1"

    static func load(defaults: UserDefaults = .standard) -> [String: Set<String>] {
        guard MusicAuthorization.currentStatus == .authorized,
              let data = defaults.data(forKey: defaultsKey) else { return [:] }
        return (try? JSONDecoder().decode([String: Set<String>].self, from: data)) ?? [:]
    }

    static func save(_ ownership: [String: Set<String>], defaults: UserDefaults = .standard) {
        guard MusicAuthorization.currentStatus == .authorized,
              let data = try? JSONEncoder().encode(ownership) else { return }
        defaults.set(data, forKey: defaultsKey)
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: defaultsKey)
    }
}

/// Permission alone does not mean the first connection has a usable library.
/// Remember successful live use separately so empty later refreshes never restart onboarding.
enum DemoPresentationPolicy {
    static let authorizedKey = "vinyl.appleMusicAuthorizedOnce"
    static let liveLibraryKey = "vinyl.appleMusicLiveLibrary.v1"

    static func prepareLaunch(isAuthorized: Bool, hasCachedLibrary: @autoclosure () -> Bool,
                              defaults: UserDefaults = .standard) {
        if defaults.object(forKey: liveLibraryKey) == nil {
            let existingLibrary = hasCachedLibrary()
            defaults.set(existingLibrary, forKey: liveLibraryKey)
            if existingLibrary { recordAuthorization(isAuthorized: true, defaults: defaults) }
        }
        recordAuthorization(isAuthorized: isAuthorized, defaults: defaults)
    }

    static func recordAuthorization(isAuthorized: Bool, defaults: UserDefaults = .standard) {
        if isAuthorized, !defaults.bool(forKey: authorizedKey) {
            defaults.set(true, forKey: authorizedKey)
        }
    }

    static func recordLiveLibrary(available: Bool, defaults: UserDefaults = .standard) {
        if available, !defaults.bool(forKey: liveLibraryKey) {
            defaults.set(true, forKey: liveLibraryKey)
        }
    }

    static func shouldShow(isAuthorized: Bool, preferred: Bool?,
                           defaults: UserDefaults = .standard) -> Bool {
        // Bundled preview does not require Apple Music consent or a subscription.
        return preferred ?? (!isAuthorized || !defaults.bool(forKey: liveLibraryKey))
    }
}

/// Access permission and catalog subscription are separate system states.
enum MusicAccessPromptPolicy {
    enum Kind { case unauthorized, noSubscription }

    static func kind(authorization: MusicAuthorization.Status, showingDemo: Bool,
                     subscriptionKnown: Bool, isChecking: Bool,
                     canPlayCatalog: Bool, canBecomeSubscriber: Bool) -> Kind? {
        guard !showingDemo else { return nil }
        if authorization == .denied || authorization == .restricted { return .unauthorized }
        guard authorization == .authorized, subscriptionKnown, !isChecking,
              !canPlayCatalog, canBecomeSubscriber else { return nil }
        return .noSubscription
    }
}

/// A small durable bookmark, independent of the disposable home-feed cache.
enum PlaybackAlbumHistory {
    static let key = "vinyl.lastPlayedAlbum.v1"

    private static func valid(_ selection: CratePlaybackSelection) -> Bool {
        !selection.trackID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (selection.collectionID?.isEmpty == false
                || !selection.albumTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    static func load(defaults: UserDefaults = .standard) -> CratePlaybackSelection? {
        guard let data = defaults.data(forKey: key),
              let selection = try? JSONDecoder().decode(CratePlaybackSelection.self, from: data),
              valid(selection) else { return nil }
        return selection
    }

    static func updated(_ selection: CratePlaybackSelection?, playing: Bool,
                        previous: CratePlaybackSelection?,
                        defaults: UserDefaults = .standard) -> CratePlaybackSelection? {
        guard playing, let selection, valid(selection), selection != previous,
              let data = try? JSONEncoder().encode(selection) else { return previous }
        defaults.set(data, forKey: key)
        return selection
    }
}

/// Only progress displays observe the four-times-per-second playback clock.
@MainActor
final class PlaybackTimeline: ObservableObject {
    @Published var position: TimeInterval = 0
    /// t401u: wall-clock time the current `position` sample was read from the player (not published). Lyrics anchor
    /// their extrapolation here instead of at the later SwiftUI onChange delivery / view appearance.
    var sampledAt = Date()
    @Published var demoElapsed: Double = 0.18 * AppleMusicStore.demoDuration
}

enum LyricsSeek {
    static let tolerance: Double = 0.35
    static let timeout: Double = 1.25
    static let poll: Double = 0.075
}

/// t275u: sleep timer. Published only when the mode is set / cleared (the countdown text uses its own TimelineView).
@MainActor
final class SleepTimer: ObservableObject {
    enum Mode: Equatable { case album, minutes(Int) }
    @Published private(set) var mode: Mode?
    /// Wall-clock deadline, reconciled on wake as well as by the scene-independent task.
    @Published private(set) var deadline: Date?
    var isActive: Bool { mode != nil }
    var onChange: (@MainActor () -> Void)?
    var onExpire: (@MainActor () -> Void)?
    private var expirationTask: Task<Void, Never>?
    private var revision = 0
    private var expirationDelivered = false

    func set(_ m: Mode?, now: Date = Date()) {
        expirationTask?.cancel()
        expirationTask = nil
        revision &+= 1
        expirationDelivered = false
        mode = m
        if case .minutes(let n)? = m { deadline = now.addingTimeInterval(Double(max(0, n)) * 60) } else { deadline = nil }
        onChange?()
        guard let deadline else { return }
        let revision = revision
        // This task survives scenePhase changes. iOS may still suspend the process:
        // a Swift task is not a system wall-clock alarm.
        expirationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                guard let self, revision == self.revision else { return }
                self.checkDeadline()
                if self.expirationDelivered || revision != self.revision { return }
            }
        }
    }
    func cancel() { set(nil) }

    func checkDeadline(now: Date = Date()) {
        guard !expirationDelivered, let deadline, now >= deadline else { return }
        expirationDelivered = true
        onExpire?()
    }

    static func remainingText(_ s: TimeInterval) -> String {
        let t = max(0, Int(s.rounded(.up)))
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}


/// t83u: in-flight set for the background empty-album probe (Sendable, not actor-isolated).
private final class EmptyVerifyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var inflight = Set<String>()
    func begin(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return inflight.insert(id).inserted
    }
    func end(_ id: String) {
        lock.lock(); inflight.remove(id); lock.unlock()
    }
}

/// One player for the entire app. Authorization is requested only after a tap.
@MainActor
final class AppleMusicStore: ObservableObject {
    @Published private(set) var authorization: MusicAuthorization.Status = .notDetermined
    @Published private(set) var albums: [Album] = []
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var songs: [Song] = []
    @Published private(set) var recentlyPlayed: [MusicCollection] = []
    /// t477u: album of the last song played from search — shown first on home (this session)
    private var pinnedFront: MusicCollection?
    /// Apple Music 推荐（个性化推荐，失败 / 为空时退回曲库排行榜）
    @Published private(set) var recommended: [MusicCollection] = []
    /// 仅在数据变化时合并首页，避免播放时钟每次更新都重新排序整个资料库。
    /// t193u：启动时先用上次的首页（磁盘缓存）立即渲染，后台刷新后按 id 原位替换
    @Published private(set) var collections: [MusicCollection] = GridScrollProfile.collections()
        ?? (DemoLibrary.shouldShow ? DemoLibrary.homeCollections : HomeCache.load()) { didSet { listRevision &+= 1 } }   // 343: demo albums until authorized; Settings toggle uses shouldShow
    /// Bumped when home / 收藏 items or followed-artist identity and ownership change.
    private var listRevision = 0
    /// The home presentation cache reads this without introducing another
    /// published update while the list itself is already notifying SwiftUI.
    var homeListRevision: Int { listRevision }
    private var nextAlbumMemo: (key: String, pick: MusicCollection?)?
    private var homePlaybackItems: [MusicCollection]?
    private var homePlaybackRevision = 0

    private var playbackOrderRevision: Int {
        queueOwner?.favorites == true ? listRevision : homePlaybackRevision
    }

    private var playbackAlbumItems: [MusicCollection] {
        queueOwner?.favorites == true ? displayedLovedItems : (homePlaybackItems ?? collections)
    }

    func setHomePlaybackOrder(_ items: [MusicCollection]) {
        let changed = homePlaybackItems?.map(\.id) != items.map(\.id)
        if let existingPlayer, !demoAudio.active { resolveAppendedAlbum(from: existingPlayer.queue) }
        homePlaybackItems = items
        guard changed else { return }
        homePlaybackRevision &+= 1
        guard queueOwner?.favorites != true else { return }
        nextAlbumMemo = nil
        hasNextKey = ""
        endArmed = false
        guard let existingPlayer, !demoAudio.active else { return }
        if let appended = appendedNext, appended.id != nextAlbumAfterCurrent()?.id {
            removeUpcomingEntries(appended.entryIDs, from: existingPlayer.queue)
            appendedNext = nil
        }
        trackAutoNextQueue()
    }
    @Published private(set) var homePageRevision = 0
    /// t600u: albums pinned to the top of home (newest pin first, ≤ maxTopPins), persisted with full item data
    @Published private(set) var topPins: [MusicCollection] = GridScrollProfile.enabled || DemoLibrary.shouldShow ? [] : HomeCache.loadTopPins()
    /// t283 收藏 tab: starred (☆, Apple Music rating "love") albums, newest star first, persisted with full item data
    @Published private(set) var lovedItems: [MusicCollection] = GridScrollProfile.enabled ? Array((GridScrollProfile.collections() ?? []).prefix(30)) : (DemoLibrary.shouldShow ? DemoLibrary.collections : HomeCache.loadLoved()) { didSet { listRevision &+= 1 } }   // 332: simulator profiling fixture
    /// t77u: bumped when the confirmed-empty display set changes so 收藏 can refresh without mutating loved storage.
    @Published private(set) var emptyAlbumRevision = 0
    /// 运行时实际成功的请求：MusicPersonalRecommendationsRequest / MusicCatalogChartsRequest / 空
    @Published private(set) var recommendationSource = ""
    @Published private(set) var isLoading = false
    /// t158u：首页至少完整加载过一次（之前显示占位格，之后才显示「空 / 失败」提示）
    @Published private(set) var homeLoadedOnce = false
    @Published private(set) var isConnecting = false
    @Published private(set) var canPlayCatalog = false
    @Published private(set) var subscriptionKnown = false
    @Published private(set) var canBecomeSubscriber = false
    @Published private(set) var isCheckingSubscription = false
    private var subscriptionRevision = 0
    private var subscriptionRefreshRevision = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isPreparing = false {
        didSet { if !isPreparing { startPendingSkips() } }
    }
    @Published private(set) var currentTitle = ""
    @Published private(set) var currentArtist = ""
    @Published private(set) var currentArtwork: Artwork?
    /// t226u：当前曲目所属专辑名（歌单里的歌 → mini player 显示它自己专辑的封面）
    @Published private(set) var currentAlbumTitle = ""
    @Published private(set) var currentSongID: MusicItemID?
    /// 队列条目自身的 ID（有时与 Song ID 不同）
    @Published private(set) var currentCatalogID: MusicItemID?
    /// t289u: catalog id of the playing *library* song (from its playParameters). The detail page swaps a library
    /// album's tracks for the full catalog tracklist (t284u), whose ids — and often localized artist names — differ
    /// from the library song that is playing, so without this the lyrics panel never saw its song as current:
    /// no active line, no wipe, no follow.
    @Published private(set) var currentSongCatalogID: MusicItemID?
    /// t304u: the playing Song itself (lyrics for a track from another album than the one being browsed)
    @Published private(set) var currentSong: Song?
    @Published private(set) var lastPlayedAlbum = PlaybackAlbumHistory.load()
    @Published private(set) var rememberedPlayback: PlaybackBookmark?
    @Published private(set) var isRestoringPlayback = false
    private var playbackMemoryGate = PlaybackMemoryGate()
    private var playbackMemoryContext: PlaybackMemoryContext?
    private var playbackMemoryContextKey = ""
    private var playbackMemoryRevision = 0
    private var playbackMemoryLoadStarted = false
    let timeline = PlaybackTimeline()
    let sleep = SleepTimer()
    private(set) var position: TimeInterval {
        get { timeline.position }
        set { if timeline.position != newValue { timeline.sampledAt = Date(); timeline.position = newValue } }
    }
    @Published private(set) var duration: TimeInterval = 0
    private var errorMessageRevision = 0
    @Published var errorMessage: String? { didSet { errorMessageRevision &+= 1 } }
    private var playbackErrorRequest = 0
    private var pendingUserPlaybackRequest: Int?
    private var playbackFailureNotice: PlaybackFailureNotice?
    @Published private(set) var playbackRequestRevision = 0
    @Published private(set) var playbackRequestAccepted = false
    func finishPlaybackFeedback(accepted: Bool) {
        syncPlayback()
        playbackRequestAccepted = accepted
        playbackRequestRevision &+= 1
    }
    // 307: ON by default for fresh installs; an explicit choice (stored key) is kept
    @Published private(set) var crossfadeEnabled: Bool = UserDefaults.standard.object(forKey: "vinyl.crossfadeEnabled") as? Bool ?? true
    /// t646u: 播完自动播放下一张专辑 (default off = the album finishes and stops)
    /// t704u: 下一首 has a target (a later queue entry, or the next album with 自动播放下一张专辑 on)
    @Published private(set) var hasNextTrack = true
    /// t293: hasNextTrack is recomputed only when the current entry / setting changes, 0.8s later — reading
    /// player.queue.entries on every 4 Hz sync (291/292) ran on the main thread during the open flight
    private var hasNextKey = ""
    private var hasNextTask: Task<Void, Never>?
    private func scheduleHasNext(_ key: String) {
        guard key != hasNextKey else { return }
        hasNextKey = key
        hasNextTask?.cancel()
        hasNextTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard let self, !Task.isCancelled else { return }
            let hn = self.queueHasNextEntry ||
                (self.sleep.mode != .album && self.autoNextAlbum && self.nextAlbumAfterCurrent() != nil)
            if self.hasNextTrack != hn { self.hasNextTrack = hn }
        }
    }
    /// t744u: one playback-mode button — 0 repeat (all) · 1 repeat one · 2 shuffle (+ repeat all); persisted, applied to
    /// the real player on every change and on every new queue. With 自动播放下一张专辑 on, "all" becomes no-repeat so the
    /// album can end and hand over to the next album (otherwise it would loop forever and auto-next could never fire).
    @Published private(set) var playMode: Int = min(2, max(0, UserDefaults.standard.integer(forKey: "vinyl.playMode")))
    func cyclePlayMode() { setPlayMode((playMode + 1) % 3) }
    func setPlayMode(_ m: Int) {
        playMode = m
        UserDefaults.standard.set(m, forKey: "vinyl.playMode")
        applyPlayMode()
    }
    private func applyPlayMode() {
        player.state.shuffleMode = playMode == 2 ? .songs : .off
        player.state.repeatMode = sleep.mode == .album ? MusicPlayer.RepeatMode.none
            : (playMode == 1 ? .one : (autoNextAlbum ? MusicPlayer.RepeatMode.none : .all))
    }
    /// t720u: 0 off · 1 all · 2 one (player repeat mode)
    @Published private(set) var repeatState = 0
    func cycleRepeat() {
        guard sleep.mode != .album else { return }
        let next = (repeatState + 1) % 3
        player.state.repeatMode = next == 0 ? MusicPlayer.RepeatMode.none : (next == 1 ? .all : .one)
        repeatState = next
    }
    private var queueHasNextEntry: Bool {
        let entries = player.queue.entries
        guard let cur = player.queue.currentEntry, let i = entries.firstIndex(where: { $0.id == cur.id }) else { return false }
        return i < entries.count - 1
    }
    /// t692u: player shuffle state (detail bar shuffle button)
    @Published private(set) var shuffleOn = false
    /// t692u: shuffle within the current album — toggles the player's shuffle when this album is playing,
    /// otherwise starts it shuffled
    func toggleShuffle(_ c: MusicCollection?, albumIsPlaying: Bool) async {
        if albumIsPlaying {
            let on = player.state.shuffleMode != .songs
            player.state.shuffleMode = on ? .songs : .off
            shuffleOn = on
        } else if let c {
            await playCollection(c, shuffle: true)
            shuffleOn = true
        }
    }
    @Published private(set) var autoNextAlbum: Bool = UserDefaults.standard.bool(forKey: "vinyl.autoNextAlbum")
    func setAutoNextAlbum(_ on: Bool) {
        if autoNextAlbum != on {
            SideATelemetry.signal(.preferenceChanged, parameters: ["setting": "auto_next_album", "enabled": String(on)])
        }
        autoNextAlbum = on
        UserDefaults.standard.set(on, forKey: "vinyl.autoNextAlbum")
        if !on {
            endArmed = false
            removeAutoAppendedAlbum()
        }
        applyPlayMode()   // t744u
        if on, resumeAutoNextAtQueueEnd() { return }
        if on { trackAutoNextQueue() }
    }
    /// When browsing detail albums horizontally, optionally replace the queue with the new album's first track.
    @Published private(set) var playFirstTrackOnAlbumSwipe = UserDefaults.standard.bool(forKey: "vinyl.playFirstTrackOnAlbumSwipe")
    func setPlayFirstTrackOnAlbumSwipe(_ on: Bool) {
        if playFirstTrackOnAlbumSwipe != on {
            SideATelemetry.signal(.preferenceChanged, parameters: ["setting": "swipe_plays_first_track", "enabled": String(on)])
        }
        playFirstTrackOnAlbumSwipe = on
        UserDefaults.standard.set(on, forKey: "vinyl.playFirstTrackOnAlbumSwipe")
    }
    /// t646u: the 收藏 page is the one on screen (set by ContentView) → an album started now continues in 收藏 order
    var browsingFavorites = false
    /// t646u: the album / playlist that owns the current queue + whether it was started from 收藏
    private var queueOwner: (id: String, title: String, favorites: Bool)?
    private var queueOwnerCollection: MusicCollection?
    private var queueOwnerSongIDs = Set<MusicItemID>()
    private var queueOwnerEntryIDs = Set<MusicKit.MusicPlayer.Queue.Entry.ID>()
    /// t646u: the last entry was seen playing within its final second (a natural finish, not a skip past the end)
    private var endArmed = false
    private var autoNextBusy = false
    private var playbackPauseRequested = false
    /// A hidden home album must not be republished from a stopped queue's
    /// current entry while the user has not explicitly started something new.
    private var playbackDisplayDismissed = false

    // 演示专辑（无音频文件）的播放状态：选中曲目、播放 / 暂停、模拟的播放时钟
    static let demoDuration: Double = 300
    @Published private(set) var demoTrack = 0
    @Published private(set) var demoPlaying = true
    private(set) var demoElapsed: Double {
        get { timeline.demoElapsed }
        set { if timeline.demoElapsed != newValue { timeline.demoElapsed = newValue } }
    }
    /// 点演示曲目：点当前行 = 暂停 / 继续；点其它行 = 切到该曲并开始播放
    func seekDemo(_ fraction: Double) {
        demoElapsed = min(1, max(0, fraction)) * Self.demoDuration
    }

    /// t126u：正在播放的演示专辑封面（迷你播放条小唱片中心标签用）
    @Published private(set) var demoCoverName = DS.coverName(AlbumData.featuredIndex)

    /// t132u：演示专辑的「下一首」—— 专辑队列中的下一曲（末曲后回到第一首），并开始播放
    func nextDemo() {
        let n = max(1, AlbumData.tracks.count)
        demoTrack = (demoTrack + 1) % n
        demoPlaying = true
        demoElapsed = 0
    }

    func selectDemo(_ index: Int, cover: String? = nil) {
        defer { finishPlaybackFeedback(accepted: true) }
        if let cover, cover != demoCoverName {
            demoCoverName = cover
            if index == demoTrack { demoPlaying = true; demoElapsed = 0; return }
        }
        if index == demoTrack { demoPlaying.toggle() }
        else { demoTrack = index; demoPlaying = true; demoElapsed = 0 }
    }
    /// 迷你播放条第一行：只显示歌名（不带 A1 · 面序前缀）
    var demoMiniTitle: String {
        let tracks = AlbumData.tracks
        guard tracks.indices.contains(demoTrack) else { return "" }
        return tracks[demoTrack].title.components(separatedBy: " - ").last ?? tracks[demoTrack].title
    }
    @Published var showingPlayer = false

    // MusicKit's player requires a provisioned app identity. Do not initialize it
    // while simply displaying onboarding (including unsigned CI launches).
    private var existingPlayer: ApplicationMusicPlayer?
    private var player: ApplicationMusicPlayer {
        if let existingPlayer { return existingPlayer }
        let created = ApplicationMusicPlayer.shared
        existingPlayer = created
        applyCrossfade()
        return created
    }
    private var libraryLoaded = false
    private let pageSize = 50
    private var albumCursor = MusicPageCursor(pageSize: 50)
    private var playlistCursor = MusicPageCursor(pageSize: 50)
    private var songCursor = MusicPageCursor(pageSize: 200)
    private var accessGeneration = 0
    private var nextHomeSource = 0

    private enum RecommendationPage {
        case groups(MusicItemCollection<MusicPersonalRecommendation>)
        case albums(MusicItemCollection<Album>)
        case playlists(MusicItemCollection<Playlist>)
    }
    private var recommendationPages: [RecommendationPage] = []
    private static let connectionKey = "appleMusicConnectionRequested"
    private static let firstConnectionPendingKey = "vinyl.firstConnectionGuidePending"
    private static let firstConnectionCompleteKey = "vinyl.firstConnectionGuideComplete"
    @Published private(set) var showingFirstConnectionGuide = !UserDefaults.standard.bool(forKey: firstConnectionCompleteKey)
        && (!UserDefaults.standard.bool(forKey: connectionKey) || UserDefaults.standard.bool(forKey: firstConnectionPendingKey))
    var authorized: Bool { authorization == .authorized || GridScrollProfile.enabled }   // 332: profiling fixture (simulator only)

    init() {
        sleep.onChange = { [weak self] in self?.sleepTimerDidChange() }
        sleep.onExpire = { [weak self] in self?.fireSleepTimer() }
        demoAudio.onQueueEnd = { [weak self] in self?.syncDemoPlayback() }
        ConfirmedEmptyAlbums.onDisplayChange = { [weak self] in self?.applyConfirmedEmptyDisplay() }
        // t83u: do not block first frame; start a limited background check of albums already on screen.
        Task { [weak self] in
            await Task.yield()
            self?.scheduleEmptyAlbumVerification()
        }
    }

    /// Displayed 收藏. Storage and the 收藏 tab keep starred albums even if they have no playable tracks.
    var displayedLovedItems: [MusicCollection] { lovedItems }

    /// t77u: drop confirmed-empty albums from home display lists. Never writes 收藏 or the Apple Music library.
    /// If the library feed is already loaded, rebuild so a later-restored album can reappear.
    func applyConfirmedEmptyDisplay() {
        emptyAlbumRevision &+= 1
        listRevision &+= 1
        if libraryLoaded {
            rebuildHome()
            HomeCache.save(collections)
            homePageRevision += 1
            return
        }
        let filtered = ConfirmedEmptyAlbums.displayed(collections)
        if filtered.map(\.id) != collections.map(\.id) {
            collections = filtered
            HomeCache.save(collections)
            homePageRevision += 1
        }
    }

    /// t83u / 393: 361 only recorded emptiness when `songs()` ran (detail / play / a few debug prefetches),
    /// so albums the user never opened stayed visible forever. Probe displayed home + 收藏 (+ optional
    /// search extras) in the background, a few at a time. `songs()` still does the confirm
    /// (0 playable tracks = empty, throw = unknown). Metadata `trackCount >= 1` is no longer
    /// skipped — some catalog albums report a count but load no playable songs. First frame is not waited on.
    /// Confirmed-empty albums are dropped from the 首页 feed only; 收藏 is not filtered.
    private let emptyVerifyGate = EmptyVerifyGate()
    private var emptyVerificationPending = [MusicCollection]()
    private var emptyVerificationQueued = Set<String>()
    private var emptyVerificationTask: Task<Void, Never>?
    private var emptyVerificationGeneration = 0
    private var foregroundWorkActive = false

    /// Bulk checks are low-priority, paced work. An inactive scene cancels the
    /// worker; returning resumes unknown albums through the same deduplicated queue.
    func setForegroundWorkActive(_ active: Bool) {
        guard foregroundWorkActive != active else { return }
        foregroundWorkActive = active
        updateNextAlbumPrewarm()
        if active {
            scheduleEmptyAlbumVerification()
        } else {
            syncPlayback()
            checkpointPlaybackMemory(force: true)
            emptyVerificationGeneration &+= 1
            emptyVerificationTask?.cancel()
            emptyVerificationTask = nil
        }
    }

    func scheduleEmptyAlbumVerification(extra: [MusicCollection] = []) {
        let listed = collections + lovedItems + extra
        for c in listed.reversed() {
            guard ConfirmedEmptyAlbums.needsVerification(c),
                  emptyVerificationQueued.insert(c.id).inserted else { continue }
            emptyVerificationPending.append(c)
        }
        guard foregroundWorkActive, emptyVerificationTask == nil,
              !emptyVerificationPending.isEmpty else { return }
        emptyVerificationGeneration &+= 1
        let generation = emptyVerificationGeneration
        emptyVerificationTask = Task(priority: .background) { [weak self] in
            // Let the first home load and its visible album prefetch complete.
            do { try await Task.sleep(for: .seconds(3)) }
            catch { return }
            guard let self else { return }
            defer {
                if generation == self.emptyVerificationGeneration {
                    self.emptyVerificationTask = nil
                }
            }
            await self.verifyPendingAlbumsForEmptiness(generation: generation)
        }
    }

    private func verifyPendingAlbumsForEmptiness(generation: Int) async {
        while !Task.isCancelled, foregroundWorkActive,
              generation == emptyVerificationGeneration,
              let c = emptyVerificationPending.popLast() {
            emptyVerificationQueued.remove(c.id)
            guard authorized || DemoLibrary.isDemo(c),
                  ConfirmedEmptyAlbums.needsVerification(c),
                  emptyVerifyGate.begin(c.id) else { continue }
            _ = try? await c.songs()
            emptyVerifyGate.end(c.id)
            do {
                try await Task.sleep(for: .milliseconds(750))
            } catch {
                return
            }
        }
    }
    var connectionRequested: Bool { UserDefaults.standard.bool(forKey: Self.connectionKey) }
    var firstConnectionGuideStarted: Bool {
        UserDefaults.standard.bool(forKey: Self.firstConnectionPendingKey)
    }

    func connectFromFirstConnectionGuide() async {
        UserDefaults.standard.set(true, forKey: Self.firstConnectionPendingKey)
        await connect()
    }

    func finishFirstConnectionGuide() {
        UserDefaults.standard.set(true, forKey: Self.firstConnectionCompleteKey)
        UserDefaults.standard.removeObject(forKey: Self.firstConnectionPendingKey)
        showingFirstConnectionGuide = false
    }
    /// 343 (user): Apple Music not authorized (declined / not yet asked) → home and 收藏 show the bundled demo albums
    var showingDemo: Bool { collections.first.map(DemoLibrary.isDemo) ?? false }
    /// Settings ▸ 演示数据. Automatic preview lasts until the first usable live connection.
    var demoLibraryEnabled: Bool { DemoLibrary.shouldShow }
    func setDemoLibraryEnabled(_ on: Bool) {
        DemoLibrary.preferred = on
        applyDemoLibraryPreference()
    }

    /// Demo hint bar above the mini player. Starts visible at the beginning of each demo session
    /// (including a cold launch already on demo), then hides after 15s. Body refreshes do not
    /// restart the clock; turning demo off and on again shows it once more. Hiding never exits demo.
    @Published private(set) var demoBannerVisible = DemoLibrary.shouldShow
    private var demoBannerSessionActive = false
    private var demoBannerHideTask: Task<Void, Never>?

    func beginDemoBannerIfNeeded() {
        guard DemoLibrary.shouldShow else {
            demoBannerHideTask?.cancel()
            demoBannerHideTask = nil
            demoBannerSessionActive = false
            if demoBannerVisible { demoBannerVisible = false }
            return
        }
        guard !demoBannerSessionActive else { return }
        demoBannerSessionActive = true
        if !demoBannerVisible { demoBannerVisible = true }
        demoBannerHideTask?.cancel()
        demoBannerHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) { demoBannerVisible = false }
        }
    }
    /// In-memory snapshot of the real on-screen state. Never written to HomeCache / UserDefaults.
    private var demoDisplayStash: DemoDisplayStash?
    private struct DemoDisplayStash {
        var collections, lovedItems, topPins, favPins, recentlyPlayed, recommended: [MusicCollection]
        var albums: [Album]
        var playlists: [Playlist]
        var songs: [Song]
        var wasPlaying: Bool
    }

    /// Full display isolation. HomeCache / lovedCollections / pins on disk are not written or cleared.
    private func applyDemoLibraryPreference() {
        if DemoLibrary.shouldShow {
            stashRealDisplayIfNeeded()
            if isPlaying, !demoAudio.active { player.pause() }
            collections = DemoLibrary.homeCollections
            lovedItems = DemoLibrary.collections
            topPins = []
            favPins = []
            recentlyPlayed = []
            recommended = []
            albums = []
            playlists = []
            songs = []
            showingPlayer = false
            if !demoAudio.active { clearPlaybackDisplay() }
            homePageRevision += 1
            beginDemoBannerIfNeeded()
            scheduleEmptyAlbumVerification()
            return
        }
        if demoAudio.active { demoAudio.stop(); demoUnavailable = false }
        restoreRealDisplay()
        syncPlayback()
        beginDemoBannerIfNeeded()   // shouldShow is false here → clears the session so a later on-switch can show again
        if authorized {
            Task { await refreshHome(reloadLibrary: true, reloadRecommendations: true) }
        }
    }

    private func stashRealDisplayIfNeeded() {
        guard demoDisplayStash == nil else { return }
        if collections.first.map(DemoLibrary.isDemo) == true,
           lovedItems.first.map(DemoLibrary.isDemo) == true,
           !hasCurrentTrack || demoAudio.active {
            // Already on bundled demo (typical unauthorized launch) — still stash empty real lists so a later
            // off-switch can restore cache, not leave demo on screen.
            demoDisplayStash = .init(
                collections: HomeCache.load(), lovedItems: HomeCache.loadLoved(),
                topPins: HomeCache.loadTopPins(), favPins: HomeCache.loadFavPins(),
                recentlyPlayed: [], recommended: [], albums: [], playlists: [], songs: [],
                wasPlaying: false)
            return
        }
        demoDisplayStash = .init(
            collections: collections.filter { !DemoLibrary.isDemo($0) },
            lovedItems: lovedItems.filter { !DemoLibrary.isDemo($0) },
            topPins: topPins, favPins: favPins,
            recentlyPlayed: recentlyPlayed, recommended: recommended,
            albums: albums, playlists: playlists, songs: songs,
            wasPlaying: isPlaying && !demoAudio.active)
    }

    private func restoreRealDisplay() {
        guard authorized, MusicAuthorization.currentStatus == .authorized else {
            demoDisplayStash = nil
            collections = []
            lovedItems = []
            topPins = []
            favPins = []
            homePageRevision += 1
            return
        }
        if let s = demoDisplayStash {
            collections = s.collections.isEmpty ? HomeCache.load() : s.collections
            lovedItems = s.lovedItems.isEmpty ? HomeCache.loadLoved() : s.lovedItems
            topPins = s.topPins
            favPins = s.favPins
            recentlyPlayed = s.recentlyPlayed
            recommended = s.recommended
            albums = s.albums
            playlists = s.playlists
            songs = s.songs
            demoDisplayStash = nil
            if s.wasPlaying {
                let generation = accessGeneration
                Task {
                    guard canApply(generation) else { return }
                    try? await player.play()
                }
            }
        } else if lovedItems.first.map(DemoLibrary.isDemo) == true || collections.first.map(DemoLibrary.isDemo) == true {
            collections = HomeCache.load()
            lovedItems = HomeCache.loadLoved()
            topPins = HomeCache.loadTopPins()
            favPins = HomeCache.loadFavPins()
        }
        homePageRevision += 1
    }

    func reorderLoved(_ items: [MusicCollection]) {
        guard DemoLibrary.shouldShow || (authorized && MusicAuthorization.currentStatus == .authorized) else { return }
        // t77u: the displayed cascade omits confirmed-empty albums; splice them back so reorder is not a delete.
        let hiddenLoved = lovedItems.filter { hidden in
            ConfirmedEmptyAlbums.contains(hidden) && !items.contains { Self.sameItem(hidden, $0) }
        }
        let next = items + hiddenLoved
        lovedItems = next
        // Demo albums are never stored; persist only real 收藏 so a later session (and turning demo off) stays consistent.
        guard !next.allSatisfy(DemoLibrary.isDemo) else { return }
        HomeCache.saveLoved(next)
    }

    private func clearPlaybackDisplay() {
        if !currentTitle.isEmpty { currentTitle = "" }
        if !currentArtist.isEmpty { currentArtist = "" }
        if currentArtwork != nil { currentArtwork = nil }
        if currentSongID != nil { currentSongID = nil }
        if currentCatalogID != nil { currentCatalogID = nil }
        if currentSongCatalogID != nil { currentSongCatalogID = nil }
        if currentSong != nil { currentSong = nil }
        if !currentAlbumTitle.isEmpty { currentAlbumTitle = "" }
        position = 0
        if duration != 0 { duration = 0 }
        if isPlaying { isPlaying = false }
    }
    /// 343: bundled demo tracks play through AVPlayer (never MusicKit)
    let demoAudio = DemoAudioPlayer()
    /// 347: a streamed demo track couldn't load (offline) → the hint line says so; tapping play retries
    @Published private(set) var demoUnavailable = false
    var hasMoreHome: Bool {
        authorized && (albumCursor.hasMore || playlistCursor.hasMore
                       || songCursor.hasMore || !recommendationPages.isEmpty)
    }

    /// t312u: 最近播放 → 资料库（最近添加 → 资料库歌曲 → 歌单 → 专辑）→ 为你推荐；跨来源只显示一次（专辑 ID / 曲库 ID）。
    /// 无订阅（canPlayCatalogContent = false / 未知）时只显示资料库。
    private var catalogHome: Bool { subscriptionKnown && canPlayCatalog }
    /// t502u: while a detail is open / closing, home order must not change under the push-away and close flight
    /// (follow / new releases / recently played refreshes used to reorder tiles mid-animation). Rebuilt on release.
    var homeFrozen = false {
        didSet {
            guard !homeFrozen, homeDirty else { return }
            homeDirty = false
            rebuildHome()
            HomeFollowOwnership.save(followedReleaseArtistIDs)
            HomeCache.save(collections)
            homePageRevision += 1
        }
    }
    private var homeDirty = false
    /// Home is a release timeline. Rebuilds always return it to the same global newest-to-oldest order.
    private func rebuildHome(bypassFreeze: Bool = false) {
        // Keep both automatic and manual preview intact until live content is available.
        if DemoLibrary.shouldShow {
            publishHomeDisplay(DemoLibrary.homeCollections, loved: DemoLibrary.collections)
            scheduleEmptyAlbumVerification()
            return
        }
        guard authorized, MusicAuthorization.currentStatus == .authorized else {
            publishHomeDisplay([], loved: [])
            return
        }
        if homeFrozen && !bypassFreeze { homeDirty = true; return }
        let libraryAlbums = albums.map { MusicCollection.album($0, catalog: false) }
        let libraryPlaylists = playlists.map { MusicCollection.playlist($0) }
        let recentlyAdded = HomeFeed.latest(libraryAlbums + libraryPlaylists,
                                            date: \.libraryAddedDate, limit: 24)
        let catalog = catalogHome
        let followedArtistIDs = Set(followedArtists.map(\.id))
        let followedReleases = HomeFollowFilter.filterCatalog(newReleases,
            artistIDsByCollection: followedReleaseArtistIDs, followedArtistIDs: followedArtistIDs)
        _ = (recentlyAdded, libraryPlaylists)
        let pin: [MusicCollection] = pinnedFront.map { [$0] } ?? []
        // Apple Music discovery stays visible alongside followed artists. These
        // collections only feed the home shelf; they never change follow state.
        func isAlbum(_ c: MusicCollection) -> Bool { if case .album = c { return true } else { return false } }
        let recs = Array(recommended.filter(isAlbum).prefix(Self.homeRecsCap))
        let recents = catalog ? HomeOrder.dailyRecents(recentlyPlayed.filter(isAlbum)) : []
        let releases: [MusicCollection] = catalog ? followedReleases : []
        let merged = HomeFeed.merged(
            groups: [topPins.filter(isAlbum), pin.filter(isAlbum), releases, libraryAlbums, recents, recs],
            identityKeys: { [$0.id] },
            // 每个 Apple Music 条目独立显示；同一个 ID 优先使用资料库记录。
            preferredItems: libraryPlaylists + libraryAlbums
        ).filter { !hiddenHome.contains($0.id) }   // t192u：本地「从首页隐藏」
        // t77u: confirmed-empty albums only (successful zero-track load). Unknown / error stay.
        let mergedVisible = ConfirmedEmptyAlbums.displayed(merged)
        let fresh = HomeOrder.newestFirst(mergedVisible)
        // Explicitly pinned albums remain a user-controlled exception; every other entry follows release date.
        publishHomeDisplay(Self.uniqueItems(topPinsFirst(fresh)))
        scheduleEmptyAlbumVerification()
    }

    /// Skip no-op home publishes so a foreground refresh does not bump
    /// `listRevision` when the visible shelf (order, titles, artwork) is unchanged.
    @discardableResult
    private func publishHomeDisplay(_ items: [MusicCollection], loved: [MusicCollection]? = nil) -> Bool {
        var changed = false
        if !HomeDisplayIdentity.unchanged(collections, items) {
            collections = items
            changed = true
        }
        if let loved, !HomeDisplayIdentity.unchanged(lovedItems, loved) {
            lovedItems = loved
            changed = true
        }
        if changed { ArtistPileWidgetBridge.schedulePublish(from: self) }
        return changed
    }
    /// t600u: pinned albums lead home in pin order (most recently pinned first)
    private func topPinsFirst(_ list: [MusicCollection]) -> [MusicCollection] {
        guard !topPins.isEmpty else { return list }
        var used = Set<String>()
        let front: [MusicCollection] = topPins.compactMap { p in
            guard let hit = list.first(where: { $0.id == p.id }), used.insert(hit.id).inserted else { return nil }
            return hit
        }
        return front + list.filter { !used.contains($0.id) }
    }
    static func sameItem(_ a: MusicCollection, _ b: MusicCollection) -> Bool {
        a.id == b.id || !Set(a.identityKeys).isDisjoint(with: b.identityKeys)
    }
    /// Each Apple Music ID gets its own CD, including editions, remixes and library copies.
    /// Repeated occurrences of that exact ID share one slot in the crate.
    static func uniqueItems(_ list: [MusicCollection]) -> [MusicCollection] {
        var seen = Set<String>()
        var result: [MusicCollection] = []
        result.reserveCapacity(list.count)
        for c in list {
            guard seen.insert(c.id).inserted else { continue }
            result.append(c)
        }
        return result
    }

    /// 4 Hz while a real or synthetic track is displayed; slower only when
    /// the timeline has nothing to advance. Sleep / auto-next stay on the 4 Hz path.
    static func playbackClockInterval(hasCurrentTrack: Bool, demoPlaying: Bool) -> Duration {
        (hasCurrentTrack || demoPlaying) ? .milliseconds(250) : .seconds(1)
    }

    /// t596u: most recommended albums shown on home while nothing is followed
    static let homeRecsCap = 60
    /// t526u: followed artists' albums released in the last 90 days (badge or not) — kept at the front of home
    private var recentReleaseIDs: Set<String> = []

    // MARK: - 333 收藏置顶：收藏页顶部的叠卡（最多 3 个，第 4 个顶掉最早的；newest first）
    static let maxFavPins = 3
    @Published private(set) var favPins: [MusicCollection] = GridScrollProfile.enabled ? Array((GridScrollProfile.collections() ?? []).prefix(3)) : (DemoLibrary.shouldShow ? [] : HomeCache.loadFavPins())   // 334: profiling fixture pins 3
    func isFavPinned(_ c: MusicCollection) -> Bool { favPins.contains { Self.sameItem($0, c) } }
    func toggleFavPin(_ c: MusicCollection) {
        guard DemoLibrary.shouldShow || (authorized && MusicAuthorization.currentStatus == .authorized) else { return }
        if isFavPinned(c) {
            favPins.removeAll { Self.sameItem($0, c) }
        } else {
            favPins.insert(c, at: 0)
            if favPins.count > Self.maxFavPins { favPins.removeLast(favPins.count - Self.maxFavPins) }   // oldest out
        }
        HomeCache.saveFavPins(favPins)
    }

    // MARK: - t600u 置顶（长按菜单，最多 6 个，持久化完整条目以便不在当前列表里也能显示）
    static let maxTopPins = 6
    func isTopPinned(_ c: MusicCollection) -> Bool { topPins.contains { $0.id == c.id } }
    var canTopPin: Bool { topPins.count < Self.maxTopPins }
    func toggleTopPin(_ c: MusicCollection) {
        guard DemoLibrary.shouldShow || (authorized && MusicAuthorization.currentStatus == .authorized) else { return }
        if isTopPinned(c) {
            topPins.removeAll { $0.id == c.id }
        } else {
            guard canTopPin else { return }
            topPins.insert(c, at: 0)
        }
        HomeCache.saveTopPins(topPins)
        rebuildHome()
        homePageRevision += 1
        HomeCache.save(collections)
    }

    // MARK: - t493u 关注歌手
    struct FollowedArtist: Codable, Hashable { var id: String; var name: String }
    @Published private(set) var followedArtists: [FollowedArtist] = {
        guard let d = UserDefaults.standard.data(forKey: "vinyl.followedArtists") else { return [] }
        return (try? JSONDecoder().decode([FollowedArtist].self, from: d)) ?? []
    }() {
        didSet {
            if oldValue != followedArtists { listRevision &+= 1 }
        }
    }
    /// The follows-only home can have no visible albums while the first artist catalog request is in flight.
    @Published private(set) var isRefreshingFollowedHome = false
    private var followedHomeRefreshTokens = Set<UUID>()
    /// Includes artist resolution, before the followed-artist list can change.
    @Published private(set) var homeFollowAdditionRevision = 0
    @Published private(set) var isAddingHomeFollows = false
    private var homeFollowAdditionTokens = [String: UUID]()
    private var followedHomeRequestRevision = 0
    private var followedHomeRefreshTask: Task<Void, Never>?
    /// All albums from followed artists, newest first (session only; refreshed with home).
    private lazy var newReleases: [MusicCollection] = collections.filter {
        followedReleaseArtistIDs[$0.id] != nil
    }
    /// An album can belong to multiple followed artists; its display credit can use any language.
    private var followedReleaseArtistIDs: [String: Set<String>] = HomeFollowOwnership.load() {
        didSet {
            if oldValue != followedReleaseArtistIDs { listRevision &+= 1 }
        }
    }
    var homeArtistOwnership: [String: Set<String>] { followedReleaseArtistIDs }
    /// New-release tiles the user has already opened (the 新 badge goes away)
    private var seenNewReleases: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "vinyl.seenNewReleases") ?? [])
    @Published private(set) var newReleaseIDs: Set<String> = []

    func isFollowing(_ artistName: String, catalogArtistID: String? = nil) -> Bool {
        if let catalogArtistID, !catalogArtistID.isEmpty {
            return followedArtists.contains { $0.id == catalogArtistID }
        }
        let key = Self.followArtistNameKey(artistName)
        return followedArtists.contains { Self.followArtistNameKey($0.name) == key }
    }
    /// Same identity as search: catalog artist ID first, then the followed-home
    /// ownership map, then the localized display name.
    func isFollowing(_ collection: MusicCollection) -> Bool {
        if let id = followCatalogArtistID(for: collection),
           followedArtists.contains(where: { $0.id == id }) {
            return true
        }
        if let owned = followedReleaseArtistIDs[collection.id],
           followedArtists.contains(where: { owned.contains($0.id) }) {
            return true
        }
        return isFollowing(collection.artist)
    }
    func followCatalogArtistID(for collection: MusicCollection) -> String? {
        if let id = collection.catalogArtistID, !id.isEmpty { return id }
        guard let owned = followedReleaseArtistIDs[collection.id] else { return nil }
        let hits = followedArtists.map(\.id).filter(owned.contains)
        return hits.count == 1 ? hits[0] : hits.first
    }
    nonisolated private static func followArtistNameKey(_ raw: String) -> String {
        let simplified = raw.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? raw
        return simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func isNewRelease(_ c: MusicCollection) -> Bool { newReleaseIDs.contains(c.id) }
    func markNewReleaseSeen(_ c: MusicCollection) {
        guard newReleaseIDs.contains(c.id) else { return }
        newReleaseIDs.remove(c.id)
        seenNewReleases.insert(c.id)
        UserDefaults.standard.set(Array(seenNewReleases), forKey: "vinyl.seenNewReleases")
    }
    private func saveFollowed() {
        UserDefaults.standard.set(try? JSONEncoder().encode(followedArtists), forKey: "vinyl.followedArtists")
    }

    struct RecentArtistChoice: Identifiable, Sendable {
        let id: String
        let name: String
        let artwork: Artwork?
    }

    func loadFirstConnectionArtists() async -> [RecentArtistChoice] {
        let generation = accessGeneration
        guard canApply(generation) else { return [] }
        var request = MusicRecentlyPlayedRequest<Song>()
        request.limit = 10
        let tracks = (try? await request.response()).map { Array($0.items) } ?? []
        guard canApply(generation) else { return [] }

        var sources = tracks.map { (name: $0.artistName, artists: $0.artists, artwork: $0.artwork) }
        for case .album(let album, _) in recentlyPlayed {
            sources.append((name: album.artistName, artists: album.artists, artwork: album.artwork))
        }
        var seenNames = Set<String>()
        let unique = sources.filter { source in
            let key = Self.followArtistNameKey(source.name)
            return !key.isEmpty && seenNames.insert(key).inserted
        }.prefix(18)
        let choices = await withTaskGroup(of: (Int, RecentArtistChoice?).self) { group in
            for (index, source) in unique.enumerated() {
                group.addTask {
                    let key = Self.followArtistNameKey(source.name)
                    let artist: Artist?
                    if let match = source.artists?.first(where: { Self.followArtistNameKey($0.name) == key }) {
                        artist = match
                    } else {
                        var search = MusicCatalogSearchRequest(term: source.name, types: [Artist.self])
                        search.limit = 5
                        artist = (try? await search.response())?.artists.first {
                            Self.followArtistNameKey($0.name) == key
                        }
                    }
                    guard let artist else { return (index, nil) }
                    return (index, RecentArtistChoice(id: artist.id.rawValue, name: artist.name,
                                                      artwork: artist.artwork ?? source.artwork))
                }
            }
            var ordered: [(Int, RecentArtistChoice?)] = []
            for await result in group { ordered.append(result) }
            return ordered.sorted { $0.0 < $1.0 }.compactMap(\.1)
        }
        guard canApply(generation) else { return [] }
        var seenIDs = Set<String>()
        return choices.filter { seenIDs.insert($0.id).inserted && !isFollowing($0.name, catalogArtistID: $0.id) }
    }

    func followFirstConnectionArtists(_ artists: [RecentArtistChoice]) {
        guard canApply(accessGeneration) else { return }
        var existingIDs = Set(followedArtists.map(\.id))
        let additions = artists.filter { existingIDs.insert($0.id).inserted }
        guard !additions.isEmpty else { return }
        followedArtists.append(contentsOf: additions.map { .init(id: $0.id, name: $0.name) })
        saveFollowed()
        SideATelemetry.signal(.artistFollowChanged, parameters: ["enabled": "true"])
        Task { await refreshNewReleases() }
    }

    /// Remove unfollowed artists from the visible home feed before the catalog
    /// refresh returns. A detail close defers this until its source-CD handoff ends.
    private func applyUnfollowToHome(forceVisibleUpdate: Bool) {
        rebuildHome(bypassFreeze: forceVisibleUpdate)
        guard !homeFrozen || forceVisibleUpdate else { return }
        HomeCache.save(collections)
        homePageRevision += 1
    }

    /// Follow / unfollow the artist of an album. The catalog artist is resolved by name.
    func toggleFollow(artistName: String, catalogArtistID: String? = nil,
                      forceVisibleUpdate: Bool = false, followOnly: Bool = false) async {
        if isFollowing(artistName, catalogArtistID: catalogArtistID) {
            guard !followOnly else { return }
            followedArtists.removeAll {
                if let catalogArtistID, !catalogArtistID.isEmpty { return $0.id == catalogArtistID }
                return Self.followArtistNameKey($0.name) == Self.followArtistNameKey(artistName)
            }
            saveFollowed()
            SideATelemetry.signal(.artistFollowChanged, parameters: ["enabled": "false"])
            applyUnfollowToHome(forceVisibleUpdate: forceVisibleUpdate)
            if followedArtists.isEmpty {
                // Re-enter discovery mode with fresh Apple Music history and recommendations.
                // These collections are not persisted as followed artists.
                Task { await refreshHome(reloadLibrary: false, reloadRecommendations: true) }
            } else {
                Task { await refreshNewReleases() }
            }
            return
        }
        let generation = accessGeneration
        guard canApply(generation) else { return }
        let nameKey = Self.followArtistNameKey(artistName)
        guard !nameKey.isEmpty else { return }
        guard homeFollowAdditionTokens[nameKey] == nil else { return }
        let additionToken = UUID()
        homeFollowAdditionTokens[nameKey] = additionToken
        isAddingHomeFollows = true
        homeFollowAdditionRevision &+= 1
        defer {
            if homeFollowAdditionTokens[nameKey] == additionToken {
                homeFollowAdditionTokens[nameKey] = nil
            }
            isAddingHomeFollows = !homeFollowAdditionTokens.isEmpty
        }
        let resolvedID: String
        if let catalogArtistID, !catalogArtistID.isEmpty {
            resolvedID = catalogArtistID
        } else {
            var req = MusicCatalogSearchRequest(term: artistName, types: [Artist.self])
            req.limit = 5
            guard let r = try? await req.response(),
                  let artist = r.artists.first(where: { Self.followArtistNameKey($0.name) == nameKey })
            else { return }
            resolvedID = artist.id.rawValue
        }
        guard canApply(generation), !Task.isCancelled,
              homeFollowAdditionTokens[nameKey] == additionToken,
              !isFollowing(artistName, catalogArtistID: catalogArtistID),
              !followedArtists.contains(where: { $0.id == resolvedID }) else { return }
        followedArtists.append(.init(id: resolvedID, name: artistName))
        saveFollowed()
        SideATelemetry.signal(.artistFollowChanged, parameters: ["enabled": "true"])
        await refreshNewReleases()
    }

    func toggleFollow(_ collection: MusicCollection, forceVisibleUpdate: Bool = false,
                      followOnly: Bool = false) async {
        await toggleFollow(artistName: collection.artist,
                           catalogArtistID: followCatalogArtistID(for: collection),
                           forceVisibleUpdate: forceVisibleUpdate,
                           followOnly: followOnly)
    }

    func refreshNewReleases() async {
        guard authorized, !followedArtists.isEmpty else {
            newReleases = []
            followedReleaseArtistIDs = [:]
            HomeFollowOwnership.clear()
            newReleaseIDs = []
            recentReleaseIDs = []
            rebuildHome()
            return
        }
        let generation = accessGeneration
        guard canApply(generation) else { return }
        let refreshToken = UUID()
        followedHomeRefreshTokens.insert(refreshToken)
        isRefreshingFollowedHome = true
        defer {
            followedHomeRefreshTokens.remove(refreshToken)
            isRefreshingFollowedHome = !followedHomeRefreshTokens.isEmpty
        }
        followedHomeRequestRevision &+= 1
        if let followedHomeRefreshTask {
            await followedHomeRefreshTask.value
            return
        }
        let refreshTask = Task { @MainActor in
            defer {
                if generation == accessGeneration { followedHomeRefreshTask = nil }
            }
            await loadFollowedHomeAlbums(generation: generation)
        }
        followedHomeRefreshTask = refreshTask
        await refreshTask.value
    }

    /// A shared worker carries already fetched artists into a newer request.
    /// Only the latest complete artist set may replace the home feed.
    private func loadFollowedHomeAlbums(generation: Int) async {
        var resolved = [String: [Album]]()
        while canApply(generation), !Task.isCancelled {
            let revision = followedHomeRequestRevision
            let artists = followedArtists
            for artist in artists where resolved[artist.id] == nil {
                guard canApply(generation), !Task.isCancelled else { return }
                if let albums = await loadFollowedArtistAlbums(artist, generation: generation) {
                    resolved[artist.id] = albums
                } else {
                    // Failed refreshes keep the previous albums for this artist.
                    resolved[artist.id] = newReleases.compactMap { collection in
                        guard case let .album(album, _) = collection,
                              followedReleaseArtistIDs[collection.id]?.contains(artist.id) == true else { return nil }
                        return album
                    }
                }
            }
            guard canApply(generation), !Task.isCancelled else { return }
            guard revision == followedHomeRequestRevision, artists == followedArtists else { continue }
            var seen = Set<MusicItemID>()
            var artistIDsByCollection = [String: Set<String>]()
            for artist in artists {
                for album in resolved[artist.id] ?? [] {
                    artistIDsByCollection[MusicCollection.album(album, catalog: true).id, default: []].insert(artist.id)
                }
            }
            let found = artists.flatMap { resolved[$0.id] ?? [] }
                .filter { ($0.releaseDate ?? .distantPast) <= Date() && seen.insert($0.id).inserted }
                .sorted { ($0.releaseDate ?? .distantPast) > ($1.releaseDate ?? .distantPast) }
            let cutoff = Calendar.current.date(byAdding: .day, value: -90, to: Date()) ?? .distantPast
            newReleases = found.map { .album($0, catalog: true) }
            followedReleaseArtistIDs = artistIDsByCollection
            let recent = found.filter { ($0.releaseDate ?? .distantPast) >= cutoff }
                .map { MusicCollection.album($0, catalog: true).id }
            newReleaseIDs = Set(recent).subtracting(seenNewReleases)
            recentReleaseIDs = Set(recent)
            rebuildHome()
            if !homeFrozen {
                HomeFollowOwnership.save(followedReleaseArtistIDs)
                HomeCache.save(collections)
                homePageRevision += 1
            }
            for artist in artists {
                let visibleCount = collections.reduce(0) { count, collection in
                    count + (followedReleaseArtistIDs[collection.id]?.contains(artist.id) == true ? 1 : 0)
                }
                print("[follow-home] artistID=\(artist.id) fetched=\(resolved[artist.id]?.count ?? 0) visible=\(visibleCount)")
            }
            print("[t493u] new releases from \(artists.count) followed artists: \(newReleases.count)")
            return
        }
    }

    private func loadFollowedArtistAlbums(_ followedArtist: FollowedArtist, generation: Int) async -> [Album]? {
        // t504u/t505u: every album of each followed artist goes on home (newest first); only the last 90 days get 新
        guard let artist = try? await MusicCatalogResourceRequest<Artist>(
            matching: \.id, equalTo: MusicItemID(followedArtist.id)).response().items.first,
              canApply(generation), !Task.isCancelled,
              let full = try? await artist.with([.albums]),
              var page = full.albums else { return nil }
        var all = Array(page)
        while page.hasNextBatch {
            guard canApply(generation), !Task.isCancelled,
                  let next = try? await page.nextBatch() else { return nil }
            all += next
            page = next
        }
        return canApply(generation) && !Task.isCancelled ? all : nil
    }

    /// t480u: retain a collection opened from search in the chronological home feed.
    func pinToFront(_ c: MusicCollection) {
        pinnedFront = c
        rebuildHome()
        PinLog.write("pinToHome \(c.title) → index=\(collections.firstIndex(where: { $0.id == c.id }).map(String.init) ?? "nil")")
    }

    /// t477u: a song played from search → its album is retained in the chronological home feed.
    @discardableResult
    func pinAlbumToFront(of song: Song, fromCatalog: Bool) async -> MusicCollection? {
        // t478u: library songs often come back without the albums relationship → fall back to the home / library
        // album with the same title, then a catalog album search.
        var entry: MusicCollection?
        if let album = (try? await song.with([.albums]))?.albums?.first { entry = .album(album, catalog: fromCatalog) }
        if entry == nil, let title = song.albumTitle, !title.isEmpty {
            func same(_ a: Album) -> Bool { a.title == title }
            entry = collections.first { if case let .album(a, _) = $0 { return same(a) }; return false }
            if entry == nil, let a = albums.first(where: same) { entry = .album(a, catalog: false) }
            if entry == nil {
                var req = MusicCatalogSearchRequest(term: "\(title) \(song.artistName)", types: [Album.self])
                req.limit = 5
                if let r = try? await req.response(), let a = r.albums.first(where: same) ?? r.albums.first {
                    entry = .album(a, catalog: true)
                }
            }
        }
        PinLog.write("pin song=\(song.title) albumTitle=\(song.albumTitle ?? "nil") fromCatalog=\(fromCatalog) → \(entry?.title ?? "nil")")
        guard let entry else { return nil }
        pinnedFront = entry
        rebuildHome()
        let homeEntry = collections.first { $0.id == entry.id }
        PinLog.write("after rebuild entry=\(homeEntry?.title ?? "nil") count=\(collections.count) albums=\(albums.count) hidden=\(hiddenHome.contains(entry.id))")
        return homeEntry
    }

    /// 授权撤销后，即使旧请求迟到，也不能重新填回个人数据。
    private func canApply(_ generation: Int) -> Bool {
        generation == accessGeneration && authorized
            && MusicAuthorization.currentStatus == .authorized && !Task.isCancelled
    }
    var hasCurrentTrack: Bool { !currentTitle.isEmpty }

    /// 这首歌是否为正在播放（或暂停中的）当前曲目。
    /// 资料库 Song 与播放队列条目的 ID 可能不同（资料库 ID vs 曲库 ID），
    /// 所以先比 ID，再退回比「标题 + 艺人」。
    /// t308u: the artist to show for the current track (localized via the album's tracklist merge)
    var currentArtistDisplay: String { ArtistNames.display(id: currentSongID?.rawValue, raw: currentArtist) }

    func isCurrent(_ song: Song) -> Bool {
        guard hasCurrentTrack else { return false }
        if let id = currentSongID, id == song.id { return true }
        if let id = currentCatalogID, id == song.id { return true }
        if let id = currentSongCatalogID, id == song.id { return true }
        guard song.title == currentTitle else { return false }
        if currentArtist.isEmpty || song.artistName == currentArtist { return true }
        // 342: catalog tracklists often carry a localized artist name ("Jay Chou" vs "周杰伦") and a library song
        // without a catalogId in its playParameters has no ID link → same title + same length (±2s) is the same track
        // (the lyrics panel otherwise never saw it as playing: no active line, no follow)
        if let d = song.duration, d > 0, duration > 0, abs(d - duration) <= 2 { return true }
        return false
    }

    /// iOS 18+ 可通过 `ApplicationMusicPlayer.transition` 打开或关闭交叉淡入淡出。
    func setCrossfadeEnabled(_ on: Bool) {
        if crossfadeEnabled != on {
            SideATelemetry.signal(.preferenceChanged, parameters: ["setting": "crossfade", "enabled": String(on)])
        }
        crossfadeEnabled = on
        UserDefaults.standard.set(on, forKey: "vinyl.crossfadeEnabled")
        applyCrossfade()
    }

    static let crossfadeSeconds: TimeInterval = 6
    private func applyCrossfade() {
        guard existingPlayer != nil else { return }
        if #available(iOS 18.0, *) {
            // 299: explicit 6s (the system default overlap was barely audible)
            existingPlayer?.transition = crossfadeEnabled ? .crossfade(duration: Self.crossfadeSeconds) : .none
            ZoomLog.log("CROSSFADE transition=\(crossfadeEnabled ? "crossfade \(Int(Self.crossfadeSeconds))s" : "none")")
        }
    }

    /// 295: bumps once when Apple Music authorization newly succeeds (ConfettiOverlay at the app root)
    @Published var confettiToken = 0

    static let firstAuthConfettiKey = "vinyl.firstAuthConfettiShown"   // UserDefaults: wiped with the app → once per install
    /// 307: the first time this install sees `.authorized`, play the window-level confetti once. Logs every decision.
    @discardableResult
    func fireFirstAuthConfettiIfNeeded(source: String) -> Bool {
        let shown = UserDefaults.standard.bool(forKey: Self.firstAuthConfettiKey)
        guard authorization == .authorized else {
            ZoomLog.log("CONFETTI first-auth skip (\(source)): status=\(authorization)"); return false
        }
        guard !shown else { ZoomLog.log("CONFETTI first-auth skip (\(source)): already shown this install"); return false }
        guard !DemoMode.enabled else { ZoomLog.log("CONFETTI first-auth skip (\(source)): demo mode"); return false }
        UserDefaults.standard.set(true, forKey: Self.firstAuthConfettiKey)
        ZoomLog.log("CONFETTI first authorization → fire (\(source)) reduceMotion=\(UIAccessibility.isReduceMotionEnabled)")
        ConfettiCenter.fire()
        return true
    }

    func connect() async {
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        UserDefaults.standard.set(true, forKey: Self.connectionKey)
        let before = MusicAuthorization.currentStatus
        ZoomLog.log("CONFETTI connect: status before=\(before) shownThisInstall=\(UserDefaults.standard.bool(forKey: Self.firstAuthConfettiKey)) reduceMotion=\(UIAccessibility.isReduceMotionEnabled)")
        authorization = await MusicAuthorization.request()
        let telemetryAuthorization: String
        switch authorization {
        case .authorized: telemetryAuthorization = "authorized"
        case .denied: telemetryAuthorization = "denied"
        case .restricted: telemetryAuthorization = "restricted"
        case .notDetermined: telemetryAuthorization = "not_determined"
        @unknown default: telemetryAuthorization = "not_determined"
        }
        SideATelemetry.signal(.musicAuthorizationCompleted, parameters: ["authorization": telemetryAuthorization])
        ZoomLog.log("CONFETTI connect: status after=\(authorization)")
        // 295: first successful authorization → confetti on the current page first (~1.3s), then the covers load
        // 307: was `before != .authorized && !reduceMotion` — silently skipped when the permission was already granted
        // at launch (survived the reinstall) or Reduce Motion is on. Now: once per install, the first time we see authorized.
        // 332 (user): only the real first grant — the system prompt went notDetermined → authorized (flag: once ever)
        if before == .notDetermined, fireFirstAuthConfettiIfNeeded(source: "connect") {
            try? await Task.sleep(for: .seconds(1.3))
        }
        await refreshAccess()
    }

    private func applySubscription(_ subscription: MusicSubscription) {
        subscriptionRevision &+= 1
        if canPlayCatalog != subscription.canPlayCatalogContent { canPlayCatalog = subscription.canPlayCatalogContent }
        if canBecomeSubscriber != subscription.canBecomeSubscriber { canBecomeSubscriber = subscription.canBecomeSubscriber }
        if !subscriptionKnown { subscriptionKnown = true }
    }

    private func resetSubscriptionState() {
        subscriptionRevision &+= 1
        subscriptionRefreshRevision &+= 1
        canPlayCatalog = false
        canBecomeSubscriber = false
        subscriptionKnown = false
        isCheckingSubscription = false
    }

    /// An older foreground/play check cannot replace a newer system update.
    func refreshSubscription() async throws {
        let generation = accessGeneration
        guard canApply(generation) else { return }
        subscriptionRefreshRevision &+= 1
        let request = subscriptionRefreshRevision
        let revision = subscriptionRevision
        if !isCheckingSubscription { isCheckingSubscription = true }
        defer {
            if request == subscriptionRefreshRevision { isCheckingSubscription = false }
        }
        do {
            let subscription = try await MusicSubscription.current
            guard canApply(generation), request == subscriptionRefreshRevision,
                  revision == subscriptionRevision else { return }
            applySubscription(subscription)
        } catch {
            guard canApply(generation), request == subscriptionRefreshRevision,
                  revision == subscriptionRevision else { return }
            subscriptionRevision &+= 1
            subscriptionKnown = false
            canBecomeSubscriber = false
            throw error
        }
    }

    /// Runs at the active app root, including while the prompt itself is absent.
    func observeSubscription() async {
        for await subscription in MusicSubscription.subscriptionUpdates {
            guard !Task.isCancelled else { return }
            guard authorized, connectionRequested, MusicAuthorization.currentStatus == .authorized else { continue }
            applySubscription(subscription)
        }
    }

    /// Recheck on returning from Settings; discard personal data after revocation.
    func refreshAccess() async {
        // A first launch is just onboarding. Once the user has requested a
        // connection, always consult the system again; this flag is not consent.
        guard connectionRequested else { return }
        let previousAuthorization = authorization
        authorization = MusicAuthorization.currentStatus
        DemoPresentationPolicy.recordAuthorization(isAuthorized: authorized)
        // 332: no confetti here any more — only connect()'s notDetermined → authorized grant fires it
        guard authorized else {
            accessGeneration += 1
            ArtistPileWidgetBridge.clearOnAuthorizationLoss()
            clearPlaybackMemory()
            resetSubscriptionState()
            playbackPauseRequested = true
            cancelPendingSkips()
            parkedSleepEntries = nil
            sleepManualBoundary = nil
            invalidatePlaybackQueue()
            await TrackPrefetch.shared.reset()
            demoDisplayStash = nil
            emptyVerificationGeneration &+= 1
            emptyVerificationTask?.cancel()
            emptyVerificationTask = nil
            emptyVerificationPending = []
            emptyVerificationQueued = []
            Self.lovedCache = []
            UserDefaults.standard.removeObject(forKey: Self.lovedKey)
            HomeCache.clear()
            showingPlayer = false
            albums = []
            playlists = []
            songs = []
            recentlyPlayed = []
            recommended = []
            topPins = []
            favPins = []
            pinnedFront = nil
            newReleases = []
            followedReleaseArtistIDs = [:]
            newReleaseIDs = []
            recentReleaseIDs = []
            followedHomeRefreshTokens = []
            isRefreshingFollowedHome = false
            followedHomeRefreshTask?.cancel()
            followedHomeRefreshTask = nil
            followedHomeRequestRevision &+= 1
            homeFollowAdditionTokens = [:]
            isAddingHomeFollows = false
            collections = GridScrollProfile.enabled ? [] : (DemoLibrary.shouldShow ? DemoLibrary.homeCollections : [])
            lovedItems = GridScrollProfile.enabled ? [] : (DemoLibrary.shouldShow ? DemoLibrary.collections : [])
            recommendationPages = []
            recommendationSource = ""
            libraryLoaded = false
            homeLoadedOnce = false
            albumCursor = MusicPageCursor(pageSize: pageSize)
            playlistCursor = MusicPageCursor(pageSize: pageSize)
            songCursor = MusicPageCursor(pageSize: 200)
            nextHomeSource = 0
            isLoading = false
            homePageRevision += 1
            existingPlayer?.stop()
            if demoAudio.active, DemoLibrary.shouldShow {
                syncDemoPlayback()
            } else {
                demoAudio.stop()
                demoUnavailable = false
                clearPlaybackDisplay()
            }
            beginDemoBannerIfNeeded()
            if showingDemo { ArtistPileWidgetBridge.schedulePublish(from: self) }
            return
        }
        if previousAuthorization != .authorized { accessGeneration += 1 }
        let generation = accessGeneration
        Task { [weak self] in await self?.loadPlaybackMemory() }
        do {
            try await refreshSubscription()
        } catch {
            // Library playback can still be available for purchased/local music.
        }
        guard canApply(generation) else { return }
        // t158u：首页加载放进非结构化 Task —— scenePhase 抖动会取消外层 .task，
        // 原来请求被一起取消（-999）而 isLoading 又挡住了重试，首页就一直停在空 / 假数据。
        let reloadLibrary = !libraryLoaded, reloadRecs = recommended.isEmpty
        await Task { await self.refreshHome(reloadLibrary: reloadLibrary, reloadRecommendations: reloadRecs) }.value
    }

    func refreshHome(reloadLibrary: Bool = true, reloadRecommendations: Bool = true) async {
        if DemoLibrary.preferred == true { return }
        guard authorized, !isLoading else { return }
        let generation = accessGeneration
        guard canApply(generation) else { return }
        isLoading = true
        errorMessage = nil
        defer { if generation == accessGeneration { isLoading = false } }
        // t312u: the grid paints from HomeCache; library, recently played and For You load in parallel and are
        // applied in one rebuild (no extra grid revisions)
        let catalog = catalogHome
        async let library: Void = reloadLibrary ? loadLibrary(generation: generation) : ()
        async let loved: Void = resolveLovedItems()   // t283 收藏 tab
        async let recent: Void = catalog ? loadRecentlyPlayed(generation: generation) : ()
        async let recs: Void = catalog && reloadRecommendations ? loadRecommendations(generation: generation) : ()
        _ = await (library, recent, recs, loved)
        guard canApply(generation) else { return }
        if !catalog { recentlyPlayed = []; recommended = []; recommendationPages = [] }
        print("[t312u] home sources: recentlyPlayed \(recentlyPlayed.count), library albums \(albums.count) / playlists \(playlists.count) / songs \(songs.count), recommendations \(recommended.count) via \(recommendationSource.isEmpty ? "-" : recommendationSource), catalog \(catalog) (subscription known \(subscriptionKnown), canPlay \(canPlayCatalog))")
        let wasPreview = lovedItems.contains(where: DemoLibrary.isDemo)
            || collections.contains(where: DemoLibrary.isDemo)
        DemoPresentationPolicy.recordLiveLibrary(
            available: catalog || !albums.isEmpty || !playlists.isEmpty || !songs.isEmpty)
        if wasPreview, !DemoLibrary.shouldShow {
            lovedItems = HomeCache.loadLoved()
            topPins = HomeCache.loadTopPins()
            favPins = HomeCache.loadFavPins()
            demoDisplayStash = nil
            if demoAudio.active {
                demoAudio.stop()
                demoUnavailable = false
                clearPlaybackDisplay()
            }
        }
        nextHomeSource = 0
        let firstHomeLoad = !homeLoadedOnce
        let previousDisplay = HomeDisplayIdentity.keys(collections)
        rebuildHome()
        beginDemoBannerIfNeeded()
        homeLoadedOnce = true
        if catalog { Task { await refreshNewReleases() } }   // t493u
        if catalog { MotionSurvey.surveyOnce(albums.map { .album($0, catalog: false) }) }   // 333: motion cover count
        // Keep subscription / library / recently-played fetches. Only skip
        // the page revision and disk rewrite when the visible shelf is identical.
        if firstHomeLoad || previousDisplay != HomeDisplayIdentity.keys(collections) {
            homePageRevision += 1
            HomeCache.save(collections)
        }
        print("[t158u] home loaded: \(collections.count) items at \(String(format: "%.2f", Date().timeIntervalSince(createdAt)))s since store init")
    }
    private let createdAt = Date()

    /// t148u：同一会话里同类提示最多出现一次（不反复弹）
    private var reportedActions = Set<String>()

    /// t148u：Apple Music API `GET /v1/me/recent/played` 的 limit 上限是 10（原来传 24 → 400 Invalid Parameter Value）。
    /// 每页 10 条，用 nextBatch 翻页凑满 24；失败重试一次，仍失败就静默不显示「最近播放」分组（首页还有资料库 / 推荐）。
    private func loadRecentlyPlayed(generation: Int) async {
        guard canApply(generation) else { return }
        var lastError: Error?
        for attempt in 0..<2 {
            do {
                var request = MusicRecentlyPlayedContainerRequest()
                request.limit = 10
                var batch = try await request.response().items
                var all = Array(batch)
                // 翻页失败不影响已取到的第一页（try?）
                while all.count < 24, batch.hasNextBatch, let next = try? await batch.nextBatch(limit: 10) {
                    batch = next
                    all += Array(next)
                }
                guard canApply(generation) else { return }
                recentlyPlayed = HomeFeed.merged(groups: [all.compactMap { item in
                    switch item {
                    case .album(let album): return .album(album, catalog: true)
                    case .playlist(let playlist): return .playlist(playlist)
                    case .station: return nil
                    @unknown default: return nil
                    }
                }], identityKeys: { [$0.id] })
                return
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, !MusicRequestFailure.isCancellation(error) else { return }
                lastError = error
                print("[Vinyl] MusicRecentlyPlayedContainerRequest attempt \(attempt + 1) failed: \(String(reflecting: error))")
                if attempt == 0 { try? await Task.sleep(for: .seconds(1.5)) }
                guard canApply(generation) else { return }
            }
        }
        // Keep the last successful feed; an optional discovery request cannot clear it.
        if let lastError, canApply(generation), !Task.isCancelled {
            reportOnce(lastError, action: L("读取最近播放失败"))
        }
    }

    private func recommendationContent(_ groups: MusicItemCollection<MusicPersonalRecommendation>)
        -> (items: [MusicCollection], pages: [RecommendationPage]) {
        var items: [MusicCollection] = []
        var pages: [RecommendationPage] = []
        for group in groups {
            items += group.albums.map { .album($0, catalog: true) }
            items += group.playlists.map { .playlist($0) }
            if group.albums.hasNextBatch { pages.append(.albums(group.albums)) }
            if group.playlists.hasNextBatch { pages.append(.playlists(group.playlists)) }
        }
        if groups.hasNextBatch { pages.append(.groups(groups)) }
        return (items, pages)
    }

    /// 先取个性化推荐（专辑 + 歌单，各个 ID 独立保留）；失败或为空时退回当前地区的排行榜。
    private func loadRecommendations(generation: Int) async {
        guard canApply(generation) else { return }
        do {
            var request = MusicPersonalRecommendationsRequest()
            request.limit = 12
            let response = try await request.response()
            guard canApply(generation) else { return }
            let content = recommendationContent(response.recommendations)
            if !content.items.isEmpty {
                recommended = HomeFeed.merged(groups: [content.items], identityKeys: { [$0.id] })
                recommendationPages = content.pages
                recommendationSource = "MusicPersonalRecommendationsRequest"
                return
            }
        } catch is CancellationError { return
        } catch { /* 无订阅 / 无推荐：退回排行榜 */ }
        guard canApply(generation) else { return }
        do {
            var request = MusicCatalogChartsRequest(kinds: [.mostPlayed], types: [Album.self, Playlist.self])
            request.limit = 24
            let response = try await request.response()
            guard canApply(generation) else { return }
            var items: [MusicCollection] = []
            var pages: [RecommendationPage] = []
            for chart in response.albumCharts {
                items += chart.items.map { .album($0, catalog: true) }
                if chart.items.hasNextBatch { pages.append(.albums(chart.items)) }
            }
            for chart in response.playlistCharts {
                items += chart.items.map { .playlist($0) }
                if chart.items.hasNextBatch { pages.append(.playlists(chart.items)) }
            }
            recommended = HomeFeed.merged(groups: [items], identityKeys: { [$0.id] })
            recommendationPages = pages
            recommendationSource = items.isEmpty ? "" : "MusicCatalogChartsRequest"
        } catch is CancellationError {
        } catch {
            if canApply(generation) { report(error, action: L("读取推荐失败")) }
        }
    }

    private func loadLibrary(generation: Int) async {
        guard canApply(generation) else { return }
        do {
            var albumRequest = MusicLibraryRequest<Album>()
            albumRequest.limit = pageSize
            albumRequest.sort(by: \.libraryAddedDate, ascending: false)
            var playlistRequest = MusicLibraryRequest<Playlist>()
            playlistRequest.limit = pageSize
            playlistRequest.sort(by: \.libraryAddedDate, ascending: false)
            var songRequest = MusicLibraryRequest<Song>()
            songRequest.limit = songCursor.pageSize
            let albumResponse = try await albumRequest.response()
            let playlistResponse = try await playlistRequest.response()
            let songResponse = try? await songRequest.response()
            guard canApply(generation) else { return }
            albums = HomeFeed.merged(groups: [Array(albumResponse.items)], identityKeys: { [$0.id.rawValue] })
            playlists = HomeFeed.merged(groups: [Array(playlistResponse.items)], identityKeys: { [$0.id.rawValue] })
            songs = HomeFeed.merged(groups: [songResponse.map { Array($0.items) } ?? []],
                                    identityKeys: { [$0.id.rawValue] })
            albumCursor = MusicPageCursor(pageSize: pageSize)
            playlistCursor = MusicPageCursor(pageSize: pageSize)
            songCursor = MusicPageCursor(pageSize: 200)
            albumCursor.consume(albumResponse.items.count)
            playlistCursor.consume(playlistResponse.items.count)
            songCursor.consume(songResponse?.items.count ?? 0)
            libraryLoaded = true
        } catch is CancellationError {
        } catch {
            if canApply(generation) { report(error, action: L("读取资料库失败")) }
        }
    }

    /// 每次轮流取一个来源的一页，歌曲或重复页不会让网格底部的加载触发器停住。
    func loadMoreHome() async {
        guard hasMoreHome, !isLoading else { return }
        let generation = accessGeneration
        guard canApply(generation) else { return }
        let available = [playlistCursor.hasMore, albumCursor.hasMore,
                         !recommendationPages.isEmpty, songCursor.hasMore]
        guard let source = (0..<available.count).map({ (nextHomeSource + $0) % available.count })
            .first(where: { available[$0] }) else { return }
        isLoading = true
        defer { if generation == accessGeneration { isLoading = false } }
        do {
            switch source {
            case 0:
                var request = MusicLibraryRequest<Playlist>()
                request.limit = pageSize
                request.offset = playlistCursor.offset
                request.sort(by: \.libraryAddedDate, ascending: false)
                let items = try await request.response().items
                guard canApply(generation) else { return }
                playlists = HomeFeed.merged(groups: [playlists, Array(items)], identityKeys: { [$0.id.rawValue] })
                playlistCursor.consume(items.count)
            case 1:
                var request = MusicLibraryRequest<Album>()
                request.limit = pageSize
                request.offset = albumCursor.offset
                request.sort(by: \.libraryAddedDate, ascending: false)
                let items = try await request.response().items
                guard canApply(generation) else { return }
                albums = HomeFeed.merged(groups: [albums, Array(items)], identityKeys: { [$0.id.rawValue] })
                albumCursor.consume(items.count)
            case 2:
                try await loadMoreRecommendations(generation: generation)
            default:
                var request = MusicLibraryRequest<Song>()
                request.limit = songCursor.pageSize
                request.offset = songCursor.offset
                let items = try await request.response().items
                guard canApply(generation) else { return }
                songs = HomeFeed.merged(groups: [songs, Array(items)], identityKeys: { [$0.id.rawValue] })
                songCursor.consume(items.count)
            }
            guard canApply(generation) else { return }
            nextHomeSource = (source + 1) % available.count
            rebuildHome()
            homePageRevision += 1
        } catch is CancellationError {
        } catch {
            if canApply(generation) { report(error, action: L("加载更多失败")) }
        }
    }

    private func loadMoreRecommendations(generation: Int) async throws {
        guard let page = recommendationPages.first else { return }
        var items: [MusicCollection] = []
        var pages: [RecommendationPage] = []
        switch page {
        case .groups(let groups):
            if let next = try await groups.nextBatch(limit: 12) {
                let content = recommendationContent(next)
                items = content.items
                pages = content.pages
            }
        case .albums(let albums):
            if let next = try await albums.nextBatch(limit: pageSize) {
                items = next.map { .album($0, catalog: true) }
                if next.hasNextBatch { pages.append(.albums(next)) }
            }
        case .playlists(let playlists):
            if let next = try await playlists.nextBatch(limit: pageSize) {
                items = next.map { .playlist($0) }
                if next.hasNextBatch { pages.append(.playlists(next)) }
            }
        }
        guard canApply(generation) else { return }
        recommendationPages.removeFirst()
        recommendationPages += pages
        recommended = HomeFeed.merged(groups: [recommended, items], identityKeys: { [$0.id] })
    }

    private func isQueuePreparationFailure(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == "MPMusicPlayerControllerErrorDomain" && nsError.code == 6
    }

    private struct PlaybackQueueContext: Equatable {
        let fromCatalog: Bool
        let collectionID: String?
        let favorites: Bool
    }
    private struct PreparedPlaybackQueue {
        let identity: ObjectIdentifier
        let context: PlaybackQueueContext
        let songIDs: [MusicItemID]
        let entries: [MusicItemID: MusicKit.MusicPlayer.Queue.Entry]
    }
    private var playbackQueueContext = PlaybackQueueContext(fromCatalog: false, collectionID: nil, favorites: false)
    private var preparedQueue: PreparedPlaybackQueue?
    private var queueGeneration = 0

    private func invalidatePlaybackQueue() {
        queueGeneration &+= 1
        preparedQueue = nil
    }

    private func rememberPreparedQueue(_ songs: [Song]) {
        guard player.isPreparedToPlay else { return }
        let queue = player.queue
        let entries = Array(queue.entries)
        let songIDs = songs.map(\.id)
        let entrySongIDs = entries.map { entry -> MusicItemID? in
            if case .song(let song)? = entry.item { return song.id }
            return (entry.transientItem as? Song)?.id
        }
        guard entrySongIDs == songIDs.map(Optional.some), Set(songIDs).count == songIDs.count else { return }
        preparedQueue = PreparedPlaybackQueue(identity: ObjectIdentifier(queue), context: playbackQueueContext,
            songIDs: songIDs, entries: Dictionary(uniqueKeysWithValues: zip(songIDs, entries)))
    }

    private func reusePlaybackQueue(_ songs: [Song], startingAt song: Song, context: PlaybackQueueContext) async throws -> Bool {
        guard player.isPreparedToPlay, playMode != 2, player.state.shuffleMode != .songs,
              let preparedQueue, preparedQueue.identity == ObjectIdentifier(player.queue),
              preparedQueue.context == context, preparedQueue.songIDs == songs.map(\.id),
              let entry = preparedQueue.entries[song.id] else { return false }
        endArmed = false
        if player.queue.currentEntry?.id == entry.id {
            player.restartCurrentEntry()
        } else {
            player.queue.currentEntry = entry
        }
        try await player.play()
        return true
    }

    private func startPlaybackQueue(_ songs: [Song], startingAt song: Song) async throws {
        invalidatePlaybackQueue()
        let generation = queueGeneration
        applyCrossfade()
        player.queue = ApplicationMusicPlayer.Queue(for: songs, startingAt: song)
        queueOwnerEntryIDs = Set(player.queue.entries.map(\.id))
        appendedNext = nil
        parkedSleepEntries = nil
        sleepManualBoundary = nil
        sleepAlbumSawPlayback = false
        applyPlayMode()
        endArmed = false
        try await player.play()
        if generation == queueGeneration, authorized { rememberPreparedQueue(songs) }
    }

    private func retryQueuePreparation(_ songs: [Song], startingAt song: Song) async throws {
        let request = playbackErrorRequest
        player.stop()
        await Task.yield()
        guard isCurrentPlaybackRequest(request) else { throw CancellationError() }
        try PlaybackAudioSession.activate()
        try await startPlaybackQueue(songs, startingAt: song)
    }

    @discardableResult
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection? = nil,
              favoritesContext: Bool? = nil, tappedAt: TimeInterval? = nil, request: Int? = nil) async -> Bool {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        var accepted = false
        defer { if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) } }
        guard await waitForPlaybackRequest(request) else { return false }
        // 343: a bundled demo track → AVPlayer (works without Apple Music authorization)
        if DemoLibrary.isDemo(song) {
            SideATelemetry.signal(.playbackRequested, parameters: ["source": "demo"])
            cancelPendingSkips()
            invalidatePlaybackQueue()
            playbackDisplayDismissed = false
            if existingPlayer?.state.playbackStatus == .playing { existingPlayer?.pause() }
            queueOwner = collection.map { c in
                (c.id, c.title, favoritesContext ?? (browsingFavorites && lovedItems.contains { $0.id == c.id }))
            }
            queueOwnerCollection = collection
            queueOwnerSongIDs = Set(songs.map(\.id))
            demoAudio.play(songs.filter(DemoLibrary.isDemo), startingAt: song)
            accepted = !demoAudio.unavailable
            SideATelemetry.signal(.playbackRequestFinished, parameters: ["source": "demo", "result": accepted ? "accepted" : "failed"])
            syncPlayback()
            return accepted
        }
        guard authorized, !isPreparing else { return false }
        let performance = PlaybackPerformance.begin(songID: song.id.rawValue, tappedAt: tappedAt)
        defer { PlaybackPerformance.mark(performance, stage: accepted ? "apiAccepted" : "notAccepted") }
        let errorRequest = request
        let telemetrySource = fromCatalog ? "catalog" : "library"
        SideATelemetry.signal(.playbackRequested, parameters: ["source": telemetrySource])
        // A queue retry remains one request. "accepted" means MusicKit returned
        // successfully; it does not prove audio was audible.
        var telemetryResult = "cancelled"
        defer {
            SideATelemetry.signal(.playbackRequestFinished,
                                  parameters: ["source": telemetrySource, "result": telemetryResult])
        }
        let generation = accessGeneration
        if demoAudio.active { demoAudio.stop(); demoUnavailable = false }   // 343: real playback replaces a demo track
        guard song.playParameters != nil else {
            telemetryResult = "unavailable"
            errorMessage = L("这首歌曲当前无法播放，可能尚未在你的地区上架。")
            return false
        }
        playbackDisplayDismissed = false
        playbackPauseRequested = false
        isPreparing = true
        defer { isPreparing = false; syncPlayback() }
        do {
            if fromCatalog {
                // Launch/foreground refresh already resolves active subscriptions.
                // Unknown or denied status still gets checked on an explicit play.
                if !subscriptionKnown || !canPlayCatalog {
                    try await refreshSubscription()
                    guard canApply(generation), isCurrentPlaybackRequest(request) else { return false }
                }
                guard canPlayCatalog else {
                    telemetryResult = "subscription_required"
                    errorMessage = L("播放 Apple Music 曲库歌曲需要有效订阅。你仍可尝试播放资料库中的已购音乐。")
                    return false
                }
            }
            guard canApply(generation), isCurrentPlaybackRequest(request) else { return false }
            try PlaybackAudioSession.activate()
            PlaybackPerformance.mark(performance, stage: "queueSubmission")
            // 298: Apple: "set the desired transition before setting the queue" — it was only set when the player was
            // first created / when the toggle changed, so it never reached later queues reliably. Re-apply each time.
            // t646u: remember where this queue came from (nil = a loose song, e.g. from search)
            queueOwner = collection.map { c in
                (c.id, c.title, favoritesContext ?? (browsingFavorites && lovedItems.contains { $0.id == c.id }))
            }
            queueOwnerCollection = collection
            queueOwnerSongIDs = Set(songs.map(\.id))
            let context = PlaybackQueueContext(fromCatalog: fromCatalog, collectionID: collection?.id,
                                              favorites: queueOwner?.favorites ?? false)
            let reused = try await reusePlaybackQueue(songs, startingAt: song, context: context)
            if playbackPauseRequested { player.pause() }
            guard isCurrentPlaybackRequest(request) else { return false }
            PlaybackPerformance.mark(performance, stage: reused ? "queueReused" : "queueRebuild")
            if !reused {
                playbackQueueContext = context
                try await startPlaybackQueue(songs, startingAt: song)
            } else {
                queueOwnerEntryIDs = Set(player.queue.entries.map(\.id))
            }
            if playbackPauseRequested { player.pause() }
            guard canApply(generation), isCurrentPlaybackRequest(request) else { return false }
            telemetryResult = "accepted"
            accepted = true
            return true
        } catch {
            guard canApply(generation), !playbackPauseRequested,
                  errorRequest == playbackErrorRequest, !Task.isCancelled else { return false }
            if playbackAlreadyStarted(songID: song.id) {
                telemetryResult = "accepted"; accepted = true
                return true
            }
            if isQueuePreparationFailure(error) {
                do {
                    try await retryQueuePreparation(songs, startingAt: song)
                    if playbackPauseRequested { player.pause() }
                    guard canApply(generation), isCurrentPlaybackRequest(request) else { return false }
                    telemetryResult = "accepted"
                    accepted = true
                    return true
                } catch {
                    guard canApply(generation), !playbackPauseRequested,
                          errorRequest == playbackErrorRequest, !Task.isCancelled else { return false }
                    if playbackAlreadyStarted(songID: song.id) {
                        telemetryResult = "accepted"; accepted = true
                        return true
                    }
                    telemetryResult = "failed"
                    reportPlaybackFailure(error, action: L("播放失败"), songID: song.id, request: errorRequest)
                    return false
                }
            }
            telemetryResult = "failed"
            reportPlaybackFailure(error, action: L("播放失败"), songID: song.id, request: errorRequest)
            return false
        }
    }

    /// Waits through an older queue preparation, then starts this request only while its caller still owns the page.
    @discardableResult
    func playWhenReady(_ song: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection? = nil,
                       request: Int? = nil,
                       isStillDesired: @escaping @MainActor () -> Bool) async -> Bool {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        guard await waitForPlaybackRequest(request), isStillDesired() else { return false }
        return await play(song, in: songs, fromCatalog: fromCatalog, collection: collection, request: request)
    }

    private var sleepAlbumEndArmed = false
    private var sleepAlbumSawPlayback = false
    private var parkedSleepEntries: (queue: ApplicationMusicPlayer.Queue, entries: [MusicKit.MusicPlayer.Queue.Entry])?
    private var sleepManualBoundary: (queue: ApplicationMusicPlayer.Queue, entryID: MusicKit.MusicPlayer.Queue.Entry.ID)?
    private var sleepInBackground = false
    private var sleepBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    private func sleepTimerDidChange() {
        sleepAlbumEndArmed = false
        sleepAlbumSawPlayback = existingPlayer?.state.playbackStatus == .playing
        sleepManualBoundary = nil
        endArmed = false
        hasNextKey = ""
        if sleep.mode == .album {
            existingPlayer?.state.repeatMode = MusicPlayer.RepeatMode.none
            if !demoAudio.active {
                removeAutoAppendedAlbum()
                captureSleepManualBoundary()
                parkSleepAlbumTail()
            }
        } else {
            restoreSleepAlbumTail()
            if existingPlayer != nil { applyPlayMode() }
        }
        updateSleepBackgroundTask()
    }

    /// A manually queued track can be playing after the original album ended.
    /// In that case finish the track playing when the timer was armed.
    private func captureSleepManualBoundary() {
        guard let queue = existingPlayer?.queue, let current = queue.currentEntry,
              let currentIndex = queue.entries.firstIndex(where: { $0.id == current.id }) else { return }
        if let ownerEnd = currentAlbumLastEntryID,
           let ownerIndex = queue.entries.firstIndex(where: { $0.id == ownerEnd }),
           currentIndex <= ownerIndex { return }
        sleepManualBoundary = (queue, current.id)
    }

    private var sleepAlbumLastEntryID: MusicKit.MusicPlayer.Queue.Entry.ID? {
        if let boundary = sleepManualBoundary, boundary.queue === player.queue { return boundary.entryID }
        return currentAlbumLastEntryID
    }

    /// Keep MusicKit's queue finite even if the app is suspended. The parked
    /// entries stay in order and return to the same queue if the timer ends.
    private func parkSleepAlbumTail() {
        guard let queue = existingPlayer?.queue,
              let last = sleepAlbumLastEntryID,
              let boundary = queue.entries.firstIndex(where: { $0.id == last }) else { return }
        var entries = queue.entries
        let firstParked = entries.index(after: boundary)
        let suffix = entries[firstParked...]
        guard !suffix.isEmpty,
              !suffix.contains(where: { $0.id == queue.currentEntry?.id }) else { return }
        parkSleepEntries(Array(suffix), in: queue, asNext: true)
        entries.removeSubrange(firstParked...)
        queue.entries = entries
        preparedQueue = nil
        hasNextKey = ""
    }

    private func parkSleepEntries(_ entries: [MusicKit.MusicPlayer.Queue.Entry],
                                  in queue: ApplicationMusicPlayer.Queue, asNext: Bool) {
        if parkedSleepEntries?.queue !== queue { parkedSleepEntries = (queue, []) }
        if asNext { parkedSleepEntries?.entries.insert(contentsOf: entries, at: 0) }
        else { parkedSleepEntries?.entries.append(contentsOf: entries) }
    }

    private func restoreSleepAlbumTail() {
        guard let parked = parkedSleepEntries else { return }
        parkedSleepEntries = nil
        guard existingPlayer?.queue === parked.queue else { return }
        parked.queue.entries.append(contentsOf: parked.entries)
        preparedQueue = nil
        hasNextKey = ""
    }

    func setSleepTimerForeground(_ active: Bool) {
        sleepInBackground = !active
        sleep.checkDeadline()
        updateSleepBackgroundTask()
    }

    private func updateSleepBackgroundTask() {
        guard sleepInBackground, sleep.deadline != nil else {
            endSleepBackgroundTask()
            return
        }
        guard sleepBackgroundTask == .invalid else { return }
        // Finite grace for near deadlines, not an assertion that lasts for 15/30/60 minutes.
        sleepBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Sleep deadline") { [weak self] in
            guard let self else { return }
            self.sleep.checkDeadline()
            self.endSleepBackgroundTask()
            ZoomLog.log("SLEEP background execution expired; wall-clock stop awaits process execution")
        }
    }

    private func endSleepBackgroundTask() {
        guard sleepBackgroundTask != .invalid else { return }
        let task = sleepBackgroundTask
        sleepBackgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    /// Minute expiry has its own task; foreground reconciliation catches a suspended deadline.
    /// Album expiry relies on a finite native queue, without cutting off the final half second.
    private func checkSleepTimer() {
        guard let mode = sleep.mode else { return }
        switch mode {
        case .minutes:
            sleep.checkDeadline()
        case .album:
            if demoAudio.active {
                if demoAudio.finishedQueue { fireSleepTimer() }
                return
            }
            let entry = player.queue.currentEntry
            let last = sleepAlbumLastEntryID
            let atLast = last != nil && entry?.id == last
            let status = player.state.playbackStatus
            if status == .playing {
                sleepAlbumSawPlayback = true
                if atLast, duration > 0, position >= duration - 1 { sleepAlbumEndArmed = true }
                // An insert already in flight can resolve just as playback
                // crosses the boundary. Pause if MusicKit has advanced past it.
                if let last, let entry, last != entry.id {
                    let entries = player.queue.entries
                    if let boundary = entries.firstIndex(where: { $0.id == last }),
                       entries.dropFirst(boundary + 1).contains(where: { $0.id == entry.id }) {
                        fireSleepTimer()
                    }
                }
                return
            }
            guard !playbackPauseRequested else { return }
            if (status == .stopped && sleepAlbumSawPlayback && (atLast || entry == nil))
                || (atLast && duration > 0 && position >= duration - 0.05)
                || (entry == nil && sleepAlbumEndArmed) {
                fireSleepTimer()
            }
        }
    }

    private func fireSleepTimer() {
        _ = beginPlaybackErrorRequest()
        playbackPauseRequested = true
        cancelPendingSkips()
        endArmed = false
        demoPlaying = false
        if demoAudio.active { demoAudio.pause() }
        existingPlayer?.pause()
        if isPlaying { isPlaying = false }
        sleep.cancel()
        endSleepBackgroundTask()
        ZoomLog.log("SLEEP stopped playback and invalidated pending requests")
    }

    /// An explicit pause must never resume a paused player, including a queue
    /// whose asynchronous preparation completes after the detail is hidden.
    func pausePlayback() {
        _ = beginPlaybackErrorRequest()
        if isPlaying || isPreparing {
            SideATelemetry.signal(.playbackPaused)
        }
        playbackPauseRequested = true
        cancelPendingSkips()
        endArmed = false
        demoPlaying = false
        if demoAudio.active { demoAudio.pause() }
        existingPlayer?.pause()
        syncPlayback()
    }

    /// Stop the hidden album's queue and remove its displayed metadata. A later
    /// explicit play is the only action that may make this bar visible again.
    func discardPlaybackForHiddenHome() {
        _ = beginPlaybackErrorRequest()
        clearPlaybackMemory()
        playbackDisplayDismissed = true
        playbackPauseRequested = true
        cancelPendingSkips()
        parkedSleepEntries = nil
        sleepManualBoundary = nil
        invalidatePlaybackQueue()
        endArmed = false
        queueOwner = nil
        queueOwnerCollection = nil
        appendedNext = nil
        if demoAudio.active {
            demoAudio.stop()
            demoUnavailable = false
        }
        existingPlayer?.stop()
        if hasNextTrack { hasNextTrack = false }
        clearPlaybackDisplay()
    }

    func togglePlayback(request: Int? = nil) async {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        guard isCurrentPlaybackRequest(request) else { return }
        var accepted = false
        defer { if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) } }
        if demoAudio.active {
            let wasPlaying = isPlaying
            demoAudio.toggle()
            accepted = !demoAudio.unavailable
            SideATelemetry.signal(wasPlaying ? .playbackPaused : .playbackResumeFinished,
                                  parameters: wasPlaying ? ["source": "demo"] : ["source": "demo", "result": accepted ? "accepted" : "failed"])
            syncPlayback(); return
        }   // 343
        if isPreparing || isPlaying {
            pausePlayback()
            finishPlaybackFeedback(accepted: true)
            return
        }
        guard authorized, hasCurrentTrack else { return }
        let errorRequest = request
        let access = accessGeneration
        let resumeSongID: MusicItemID? = {
            if case .song(let song) = player.queue.currentEntry?.item { return song.id }
            return nil
        }()
        if player.state.playbackStatus == .playing {
            playbackPauseRequested = true
            cancelPendingSkips()
            endArmed = false   // t646u: a user pause in the last second is not a natural finish
            player.pause()
            SideATelemetry.signal(.playbackPaused)
            accepted = true
        } else {
            playbackPauseRequested = false
            isPreparing = true
            defer { isPreparing = false }
            do {
                try PlaybackAudioSession.activate()
                try await player.play()
                if playbackPauseRequested { player.pause() }
                SideATelemetry.signal(.playbackResumeFinished,
                                      parameters: ["result": playbackPauseRequested ? "cancelled" : "accepted"])
                accepted = isCurrentPlaybackRequest(request)
            }
            catch {
                guard canApply(access), !playbackPauseRequested,
                      errorRequest == playbackErrorRequest, !Task.isCancelled else { return }
                if let resumeSongID, playbackAlreadyStarted(songID: resumeSongID) {
                    accepted = true
                } else {
                    reportPlaybackFailure(error, action: L("继续播放失败"), songID: resumeSongID, request: errorRequest)
                }
                SideATelemetry.signal(.playbackResumeFinished, parameters: ["result": accepted ? "accepted" : "failed"])
            }
        }
        syncPlayback()
    }

    func skip(next: Bool) async {
        if demoAudio.active {   // 343: within the demo album; past the last track → the next demo album (auto-next on)
            SideATelemetry.signal(.trackSkipRequested, parameters: ["direction": next ? "next" : "previous", "source": "demo"])
            if next, !demoAudio.hasNext, sleep.mode != .album,
               autoNextAlbum, let album = nextAlbumAfterCurrent(), DemoLibrary.isDemo(album) {
                let from = queueOwner?.id
                let fromCollection = queueOwnerCollection
                await playCollection(album, shuffle: false)
                autoAdvanceFromCollection = fromCollection
                autoAdvanceFrom = from; autoAdvanceTo = album; autoAdvanceToken &+= 1
            } else { demoAudio.skip(next: next) }
            syncPlayback(); return
        }
        guard authorized, hasCurrentTrack || isPreparing else { return }
        _ = beginPlaybackErrorRequest()
        SideATelemetry.signal(.trackSkipRequested, parameters: ["direction": next ? "next" : "previous"])
        playbackPauseRequested = false
        await withCheckedContinuation { completion in
            pendingSkips.append(PendingSkip(next: next, completion: completion))
            startPendingSkips()
        }
    }

    private struct PendingSkip {
        let next: Bool
        let completion: CheckedContinuation<Void, Never>
    }
    private var pendingSkips: [PendingSkip] = []
    private var skipTask: Task<Void, Never>?
    private var skipGeneration = 0

    private func cancelPendingSkips() {
        skipGeneration &+= 1
        skipTask?.cancel()
        skipTask = nil
        let cancelled = pendingSkips
        pendingSkips.removeAll()
        cancelled.forEach { $0.completion.resume() }
    }

    private func startPendingSkips() {
        guard !isPreparing, skipTask == nil, !pendingSkips.isEmpty,
              authorized, !playbackPauseRequested else { return }
        let generation = skipGeneration
        skipTask = Task { @MainActor in await drainPendingSkips(generation: generation) }
    }

    private func drainPendingSkips(generation: Int) async {
        defer {
            if generation == skipGeneration {
                skipTask = nil
                startPendingSkips()
            }
        }
        while generation == skipGeneration, !Task.isCancelled, authorized,
              !playbackPauseRequested, !isPreparing, !pendingSkips.isEmpty {
            let next = pendingSkips[0].next
            var count = 1
            var target: MusicKit.MusicPlayer.Queue.Entry?
            // Reuse the prepared linear queue for one tap or a queued final target.
            // Shuffle and queue boundaries still use MusicKit's native skip.
            if next, player.isPreparedToPlay, playMode != 2, player.state.shuffleMode != .songs {
                let entries = Array(player.queue.entries)
                if let current = player.queue.currentEntry,
                   let index = entries.firstIndex(where: { $0.id == current.id }) {
                    let consecutive = pendingSkips.prefix { $0.next }.count
                    count = max(1, min(consecutive, entries.count - index - 1))
                    if count >= 1, index + count < entries.count { target = entries[index + count] }
                }
            }
            let requests = Array(pendingSkips.prefix(count))
            pendingSkips.removeFirst(count)
            await performSkip(next: next, target: target)
            requests.forEach { $0.completion.resume() }
        }
    }

    private func performSkip(next: Bool, target: MusicKit.MusicPlayer.Queue.Entry?) async {
        guard authorized, !playbackPauseRequested else { return }
        if sleep.mode == .album, next, player.state.shuffleMode != .songs, !queueHasNextEntry { return }
        let request = playbackErrorRequest
        let adjacentAlbum = next
            ? (sleep.mode != .album && !queueHasNextEntry && autoNextAlbum ? nextAlbumAfterCurrent() : nil)
            : previousAlbumAtQueueStart()
        if let album = adjacentAlbum {
            let generation = queueGeneration
            let access = accessGeneration
            let order = playbackOrderRevision
            let from = queueOwner?.id
            let fromCollection = queueOwnerCollection
            let favorites = queueOwner?.favorites ?? false
            let wasPlaying = player.state.playbackStatus == .playing
            let songs = await playable(album)
            guard authorized, access == accessGeneration, generation == queueGeneration,
                  order == playbackOrderRevision, isCurrentPlaybackRequest(request),
                  let song = next ? songs.first : songs.last else { return }
            guard await play(song, in: songs, fromCatalog: album.isCatalog, collection: album,
                             favoritesContext: favorites, request: request) else { return }
            if let owner = queueOwner, owner.id == album.id {
                queueOwner = (owner.id, owner.title, favorites)
            }
            if !wasPlaying { player.pause(); syncPlayback() }
            guard authorized, !playbackPauseRequested, !Task.isCancelled else { return }
            // 301: the detail page follows this too (album swipe), like the natural end
            autoAdvanceFromCollection = fromCollection
            autoAdvanceFrom = from
            autoAdvanceTo = album
            autoAdvanceToken &+= 1
            return
        }
        if !next, autoNextAlbum, atCurrentAlbumStart, player.playbackTime <= 3 {
            player.restartCurrentEntry()
            syncPlayback()
            return
        }
        if next { ZoomLog.log("AUTONEXT next tapped: queueHasNext=\(queueHasNextEntry) autoNext=\(autoNextAlbum) appended=\(appendedNext?.title ?? "nil")") }
        isPreparing = true
        defer { isPreparing = false; syncPlayback() }
        do {
            if player.state.playbackStatus == .playing { try PlaybackAudioSession.activate() }
            if let target {
                let wasPlaying = player.state.playbackStatus == .playing
                player.queue.currentEntry = target
                if wasPlaying { try await player.play() }
            } else if next {
                ZoomLog.log("AUTONEXT next: skipToNextEntry (owner=\(queueOwner?.title ?? "nil"), appended=\(appendedNext?.title ?? "nil"))")
                try await player.skipToNextEntry()
            }
            else { try await player.skipToPreviousEntry() }
            if playbackPauseRequested { player.pause() }
        } catch {
            cancelPendingSkips()
            report(error, action: L("切换歌曲失败"))
        }
    }

    private var atCurrentAlbumStart: Bool {
        guard playMode != 2, player.state.shuffleMode != .songs, queueOwner != nil,
              let current = player.queue.currentEntry else { return false }
        let entries = Array(player.queue.entries)
        guard let index = entries.firstIndex(where: { $0.id == current.id }) else { return false }
        if index > 0 {
            guard case .song(let previous)? = entries[index - 1].item,
                  !queueOwnerSongIDs.isEmpty, !queueOwnerSongIDs.contains(previous.id) else { return false }
        }
        return true
    }

    private func previousAlbumAtQueueStart() -> MusicCollection? {
        guard autoNextAlbum, atCurrentAlbumStart, player.playbackTime <= 3,
              let owner = queueOwner else { return nil }
        return HomePlaybackOrder.neighbor(in: playbackAlbumItems, ownerID: owner.id,
                                          ownerTitle: owner.title, next: false)
    }

    /// t297u: the player clock read right now (diagnostics only; the UI uses the 4 Hz sample + extrapolation)
    var livePlaybackTime: Double { demoAudio.active ? demoAudio.time : player.playbackTime }

    func seek(to value: Double) {
        guard hasCurrentTrack, duration > 0, value.isFinite else { return }
        _ = beginPlaybackErrorRequest()
        let target = min(duration, max(0, value))
        if demoAudio.active { demoAudio.seek(target); syncPlayback(); return }   // 343
        player.playbackTime = target
        // `playbackTime` can still report the pre-seek value in this runloop.
        // Publish the requested target now; the regular player poll will reconcile it.
        position = target
        checkpointPlaybackMemory(force: true)
    }

    /// Requests a lyric-line seek without publishing an optimistic clock sample. A returned value is a real player
    /// reading close enough to the requested position; nil means MusicKit never acknowledged this seek in time.
    func seekAndConfirm(to value: Double) async -> Double? {
        guard hasCurrentTrack, duration > 0, value.isFinite else { return nil }
        let request = beginPlaybackErrorRequest()
        SideATelemetry.signal(.lyricSeekRequested)
        let target = min(duration, max(0, value))
        if demoAudio.active {
            demoAudio.seek(target)
            syncPlayback()
            return demoAudio.time
        }

        player.playbackTime = target
        let deadline = Date().addingTimeInterval(LyricsSeek.timeout)
        while !Task.isCancelled && request == playbackErrorRequest {
            let actual = player.playbackTime
            if actual.isFinite, abs(actual - target) <= LyricsSeek.tolerance {
                position = max(0, actual)
                checkpointPlaybackMemory(force: true)
                return actual
            }
            guard Date() < deadline else { break }
            do {
                try await Task.sleep(for: .seconds(LyricsSeek.poll))
            } catch {
                return nil
            }
        }
        syncPlayback()
        return nil
    }

    /// Poll only while an active scene exists. Track changes and interruption state
    /// come from MusicKit, never from optimistic button state.
    func observePlayback() async {
        let verifiesAudio = ProcessInfo.processInfo.arguments.contains("--verify-audio")
        var diagnosticSample = 0
        while !Task.isCancelled {
            syncPlayback()
            if verifiesAudio {
                if diagnosticSample < 240, diagnosticSample.isMultiple(of: 4) {
                    let session = AVAudioSession.sharedInstance()
                    let outputs = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
                    let status = demoAudio.active
                        ? (demoAudio.isPlaying ? "playing" : "paused")
                        : String(describing: player.state.playbackStatus)
                    print("[audio-check] status=\(status) time=\(String(format: "%.2f", position)) volume=\(session.outputVolume) category=\(session.category.rawValue) outputs=\(outputs)")
                }
                diagnosticSample += 1
            }
            // The synthetic clock is only displayed without a loaded track.
            // Real and bundled-audio tracks use timeline.position instead.
            // Keep demoPlaying's launch/selection semantics unchanged.
            if demoPlaying && !hasCurrentTrack {
                demoElapsed += 0.25
                if demoElapsed >= Self.demoDuration { demoElapsed = 0 }
            }
            do { try await Task.sleep(for: Self.playbackClockInterval(hasCurrentTrack: hasCurrentTrack, demoPlaying: demoPlaying)) }
            catch { return }
        }
    }

    /// Reconcile MusicKit's queue immediately when the app returns from the background.
    /// The system can cross an already-appended album boundary while this process is suspended.
    func refreshPlaybackState() {
        syncPlayback()
    }

    private func syncPlayback() {
        defer { updateNextAlbumPrewarm() }
        sleep.checkDeadline()
        if playbackDisplayDismissed {
            clearPlaybackDisplay()
            return
        }
        if DemoLibrary.shouldShow {
            if demoAudio.active { syncDemoPlayback(); return }
            clearPlaybackDisplay()
            return
        }
        if demoAudio.active { syncDemoPlayback(); return }   // 343
        guard authorized else {
            clearPlaybackDisplay()
            return
        }
        // t624u: while a new queue is being prepared the player briefly reports stopped / an empty entry. Publishing that
        // flipped isPlaying / the current track off and on (play⇄pause glyph, disc tucked in and slid out = the flash).
        // Hold the last state until the new queue is actually playing (the defer in play() syncs again at the end).
        if isPreparing && player.state.playbackStatus != .playing { return }
        let shuf = player.state.shuffleMode == .songs
        if shuffleOn != shuf { shuffleOn = shuf }
        // t704u: is there anything for 下一首 to go to? (debounced, see scheduleHasNext)
        scheduleHasNext("\(player.queue.currentEntry?.id ?? "")|\(autoNextAlbum)|\(playbackOrderRevision)|\(sleep.mode == .album)")
        let rm = player.state.repeatMode
        let rs = rm == .one ? 2 : (rm == .all ? 1 : 0)
        if repeatState != rs { repeatState = rs }
        let entry = player.queue.currentEntry
        // Prefer the Song's own title when the entry is a song. Queue `entry.title`
        // can be the album name ("Toxic Pony - Single") while `song.title` is the
        // track ("Toxic Pony"); swapping them on a later sync made the 收起 bar copy
        // and the primary bar disagree with no song change.
        let songItem: Song? = { if case .song(let song) = entry?.item { return song } else { return nil } }()
        let title = {
            if let songItem, !songItem.title.isEmpty { return songItem.title }
            return entry?.title ?? ""
        }()
        let artist = entry?.subtitle ?? ""
        let artwork = entry?.artwork
        let catalogID = entry.map { MusicItemID($0.id) }
        if currentTitle != title { currentTitle = title }
        if currentArtist != artist { currentArtist = artist }
        if currentArtwork != artwork { currentArtwork = artwork }
        if currentCatalogID != catalogID { currentCatalogID = catalogID }
        let songID: MusicItemID?
        let songDuration: TimeInterval
        if case .song(let song) = entry?.item {
            songID = song.id
            songDuration = song.duration ?? 0
            if currentAlbumTitle != (song.albumTitle ?? "") { currentAlbumTitle = song.albumTitle ?? "" }
        } else {
            songID = nil
            songDuration = 0
        }
        if currentSongID != songID {
            currentSongID = songID
            if case .song(let song) = entry?.item { currentSong = song } else { currentSong = nil }
            var cid: MusicItemID?
            if case .song(let song) = entry?.item, let pp = song.playParameters,
               let data = try? JSONEncoder().encode(pp),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let raw = (obj["catalogId"] as? String) ?? (obj["purchasedId"] as? String), !raw.isEmpty {
                cid = MusicItemID(raw)
            }
            if currentSongCatalogID != cid { currentSongCatalogID = cid }
            ArtistPileWidgetBridge.schedulePublish(from: self)
        }
        if duration != songDuration { duration = songDuration }
        let time = player.playbackTime
        position = time.isFinite ? max(0, time) : 0
        let playing = player.state.playbackStatus == .playing
        PlaybackPerformance.observe(songID: songID?.rawValue, position: position, playing: playing)
        if isPlaying != playing { isPlaying = playing }
        reconcilePlaybackFailure(playing: playing, songID: songID?.rawValue)
        checkSleepTimer()
        checkAutoNextAlbum(playing: player.state.playbackStatus == .playing)
        trackAutoNextQueue()   // 294
        rememberPlayedAlbum()
        checkpointPlaybackMemory()
    }

    private func loadPlaybackMemory() async {
        guard !playbackMemoryLoadStarted, authorization == .authorized,
              MusicAuthorization.currentStatus == .authorized else { return }
        playbackMemoryLoadStarted = true
        let revision = playbackMemoryRevision
        let bookmark = await PlaybackMemoryDisk.shared.load()
        guard revision == playbackMemoryRevision, authorization == .authorized,
              MusicAuthorization.currentStatus == .authorized, !hasCurrentTrack,
              !isPreparing, !isRestoringPlayback else { return }
        rememberedPlayback = bookmark
    }

    private func clearPlaybackMemory() {
        playbackMemoryLoadStarted = true
        playbackMemoryRevision &+= 1
        let revision = playbackMemoryRevision
        rememberedPlayback = nil
        playbackMemoryContext = nil
        playbackMemoryContextKey = ""
        playbackMemoryGate = PlaybackMemoryGate()
        Task { await PlaybackMemoryDisk.shared.clear(revision: revision) }
    }

    private func checkpointPlaybackMemory(force: Bool = false) {
        guard authorized, !demoAudio.active, !DemoLibrary.shouldShow, !playbackDisplayDismissed,
              !isPreparing, !isRestoringPlayback, let song = currentSong,
              duration > 0, position.isFinite else { return }
        let key = "\(song.id.rawValue)|\(queueGeneration)|\(queueOwner?.id ?? "")"
        guard playbackMemoryGate.shouldSave(songID: key, position: position, playing: isPlaying,
            now: ProcessInfo.processInfo.systemUptime, force: force) else { return }
        if playbackMemoryContextKey != key {
            let queue = player.queue
            let parked = parkedSleepEntries?.queue === queue ? parkedSleepEntries?.entries ?? [] : []
            let queued = (Array(queue.entries) + parked).compactMap { entry -> Song? in
                if case .song(let song)? = entry.item { return song }
                return entry.transientItem as? Song
            }
            guard let index = queued.firstIndex(where: { $0.id == song.id }) else { return }
            let lower = queued.count > PlaybackMemoryContext.maximumSongs ? max(0, index - 20) : 0
            let retained = Array(queued.dropFirst(lower).prefix(PlaybackMemoryContext.maximumSongs))
            let owner = queueOwnerSongIDs.contains(song.id) ? queueOwnerCollection : nil
            playbackMemoryContext = PlaybackMemoryContext(songs: retained, collection: owner,
                fromCatalog: owner?.isCatalog ?? playbackQueueContext.fromCatalog,
                favorites: queueOwner?.favorites ?? false, complete: retained.count == queued.count)
            playbackMemoryContextKey = key
        }
        guard let context = playbackMemoryContext else { return }
        let checkpoint = PlaybackMemoryCheckpoint(contextID: context.id, songID: song.id.rawValue,
            position: min(position, duration), duration: duration, playMode: playMode, savedAt: Date())
        let bookmark = PlaybackBookmark(context: context, checkpoint: checkpoint)
        guard bookmark.isValid else { return }
        rememberedPlayback = bookmark
        playbackMemoryRevision &+= 1
        let revision = playbackMemoryRevision
        // Give the tiny final write time to finish when the scene is leaving foreground.
        let backgroundTask = force ? UIApplication.shared.beginBackgroundTask(withName: "Playback checkpoint") : .invalid
        Task {
            await PlaybackMemoryDisk.shared.save(bookmark, revision: revision)
            if backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(backgroundTask) }
        }
    }

    /// Cold launches show a suggestion only. This explicit action alone restores its queue and position.
    @discardableResult
    func resumeRememberedPlayback(next: Bool = false) async -> Bool {
        let request = reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        var accepted = false
        defer { if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) } }
        syncPlayback()
        guard authorized, !DemoLibrary.shouldShow, !hasCurrentTrack, !isPreparing,
              !isRestoringPlayback, let bookmark = rememberedPlayback, bookmark.isValid else { return false }
        isRestoringPlayback = true
        playbackPauseRequested = false
        defer {
            isRestoringPlayback = false
            playbackMemoryGate = PlaybackMemoryGate()
        }
        let access = accessGeneration
        let context = bookmark.context
        var songs = context.songs
        if !context.complete {
            songs = await playable(context.collection)
        }
        guard canApply(access), request == playbackErrorRequest, !playbackPauseRequested,
              !hasCurrentTrack, !isPreparing,
              let index = songs.firstIndex(where: { $0.id.rawValue == bookmark.checkpoint.songID }) else { return false }
        let targetIndex = next ? index + 1 : index
        guard songs.indices.contains(targetIndex), songs[targetIndex].playParameters != nil else { return false }
        let song = songs[targetIndex]
        setPlayMode(bookmark.checkpoint.playMode)
        guard await play(song, in: songs, fromCatalog: context.fromCatalog,
                         collection: context.collection, favoritesContext: context.favorites, request: request) else { return false }
        // play owns exactly one new request. Pause, skip or a newer direct selection invalidates this seek.
        let ownedRequest = request
        let target = next ? 0 : bookmark.resumePosition
        let deadline = Date().addingTimeInterval(1)
        var requestedSeek = false
        while canApply(access), playbackErrorRequest == ownedRequest, !playbackPauseRequested {
            let entry = player.queue.currentEntry
            let actualSong: Song?
            if case .song(let resolved)? = entry?.item { actualSong = resolved }
            else { actualSong = entry?.transientItem as? Song }
            if let actualSong {
                guard actualSong.id == song.id else { return false }
                if !requestedSeek {
                    player.playbackTime = target
                    requestedSeek = true
                }
                let actual = player.playbackTime
                if actual.isFinite, abs(actual - target) <= 0.75 {
                    position = max(0, actual)
                    accepted = true
                    return true
                }
            }
            guard Date() < deadline else { break }
            do { try await Task.sleep(for: .milliseconds(50)) }
            catch { return false }
        }
        if canApply(access), playbackErrorRequest == ownedRequest, !playbackPauseRequested {
            pausePlayback()
            errorMessage = L("继续播放失败")
        }
        return false
    }

    private func rememberPlayedAlbum() {
        // A queue/playlist owner can lag a newly playing song. Only retain its
        // ID when its title still matches; otherwise resolve by album + artist.
        let owner = queueOwner.flatMap {
            currentAlbumTitle.isEmpty || $0.title.caseInsensitiveCompare(currentAlbumTitle) == .orderedSame
                ? $0.id : nil
        }
        let selection = currentSongID.map {
            CratePlaybackSelection(trackID: $0.rawValue, collectionID: owner,
                                   albumTitle: currentAlbumTitle, artist: currentArtist)
        }
        let next = PlaybackAlbumHistory.updated(selection, playing: isPlaying, previous: lastPlayedAlbum)
        if lastPlayedAlbum != next { lastPlayedAlbum = next }
    }

    /// 343: publish the demo AVPlayer's state through the same fields the UI reads for MusicKit playback
    private func syncDemoPlayback() {
        guard let song = demoAudio.current else { return }
        if currentTitle != song.title { currentTitle = song.title }
        if currentArtist != song.artistName { currentArtist = song.artistName }
        if currentArtwork != song.artwork { currentArtwork = song.artwork }
        if currentCatalogID != song.id { currentCatalogID = song.id }
        if currentSongID != song.id { currentSongID = song.id; currentSong = song; currentSongCatalogID = nil }
        if currentAlbumTitle != (song.albumTitle ?? "") { currentAlbumTitle = song.albumTitle ?? "" }
        let d = demoAudio.duration > 0 ? demoAudio.duration : (song.duration ?? 0)
        if duration != d { duration = d }
        position = demoAudio.time
        if isPlaying != demoAudio.isPlaying { isPlaying = demoAudio.isPlaying }
        checkSleepTimer()
        let hn = demoAudio.hasNext ||
            (sleep.mode != .album && autoNextAlbum && nextAlbumAfterCurrent().map(DemoLibrary.isDemo) == true)
        if hasNextTrack != hn { hasNextTrack = hn }
        demoAudio.checkStall()
        if demoUnavailable != demoAudio.unavailable {
            demoUnavailable = demoAudio.unavailable
            if demoUnavailable {
                errorMessage = L("演示音乐暂时无法播放。请检查网络连接后重试。")
            }
        }
        rememberPlayedAlbum()
        // album end → the next demo album when 自动播放下一张专辑 is on
        if demoAudio.finishedQueue {
            demoAudio.finishedQueue = false
            if autoNextAlbum, sleep.mode != .album, !playbackPauseRequested,
               let album = nextAlbumAfterCurrent(), DemoLibrary.isDemo(album) {
                let from = queueOwner?.id
                let fromCollection = queueOwnerCollection
                Task { @MainActor in
                    await playCollection(album, shuffle: false)
                    autoAdvanceFromCollection = fromCollection
                    autoAdvanceFrom = from; autoAdvanceTo = album; autoAdvanceToken &+= 1
                }
            }
        }
    }

    /// t646u: when the queue's last entry finishes on its own (seen playing in its final second, then the player stops),
    /// start the next album of the list it was opened from (收藏 order if started there, else the home grid order).
    /// Not with repeat on, not after a skip past the end, not when the sleep timer ended the album. Stops at the list end.
    private func checkAutoNextAlbum(playing: Bool) {
        guard autoNextAlbum, sleep.mode != .album, !playbackPauseRequested,
              !autoNextBusy else { endArmed = false; return }
        let entry = player.queue.currentEntry
        // t293: the queue's entries are only read in the last second of a track / at the natural end (not at 4 Hz)
        func isLast() -> Bool { entry != nil && entry?.id == player.queue.entries.last?.id }
        if playing {
            let repeatOff = (player.state.repeatMode ?? MusicPlayer.RepeatMode.none) == MusicPlayer.RepeatMode.none
            endArmed = repeatOff && sleep.mode == nil && duration > 0 && position >= duration - 1.0 && isLast()
            return
        }
        guard endArmed else { return }
        endArmed = false
        guard entry == nil || isLast(), let next = nextAlbumAfterCurrent() else { return }
        print("[t646u] album finished → next album: \(next.title)")
        let favorites = queueOwner?.favorites ?? false
        let from = queueOwner?.id
        ZoomLog.log("AUTONEXT fallback (queue end seen in foreground) → \(next.title)")
        beginAutoNext(to: next, from: from, favorites: favorites, reason: "fallback")
    }

    // MARK: 294 — auto-next that also works while the app is suspended
    // The old path only started the next album when this app saw the queue end (4 Hz sync). With the screen locked /
    // the app in the background the app is suspended and never sees it, so on the phone the next album never came.
    // Now, while an album of ours is playing with 自动播放下一张专辑 on, the next album is appended to the player's own
    // queue, so the system keeps playing through it; when playback crosses into it, ownership moves on and the
    // following album is appended in turn.
    private var appendedNext: (id: String, title: String, collection: MusicCollection, songIDs: Set<MusicItemID>,
                               entryIDs: Set<MusicKit.MusicPlayer.Queue.Entry.ID>)?
    private var appendingNext = false
    private var lastNoAppendWhy = ""
    /// bumped when playback crossed from one of our albums into the appended next one (detail page follows)
    @Published private(set) var autoAdvanceToken = 0
    private(set) var autoAdvanceFrom: String?
    private(set) var autoAdvanceFromCollection: MusicCollection?
    private(set) var autoAdvanceTo: MusicCollection?

    /// Enables auto-next after the current album already stopped at its final track.
    /// This cannot use queue insertion because a stopped MusicKit queue will not advance itself.
    @discardableResult
    private func resumeAutoNextAtQueueEnd() -> Bool {
        let entry = player.queue.currentEntry
        let atLastEntry = entry == nil || entry?.id == player.queue.entries.last?.id
        guard autoNextAlbum, sleep.mode != .album, !playbackPauseRequested,
              !autoNextBusy, !isPreparing, appendedNext == nil,
              hasCurrentTrack, player.state.playbackStatus != .playing,
              duration > 0, position >= duration - 0.75, atLastEntry,
              let next = nextAlbumAfterCurrent() else { return false }
        let favorites = queueOwner?.favorites ?? false
        let from = queueOwner?.id
        ZoomLog.log("AUTONEXT enabled after queue end → start \(next.title)")
        beginAutoNext(to: next, from: from, favorites: favorites, reason: "enabled after end")
        return true
    }

    private func beginAutoNext(to next: MusicCollection, from: String?, favorites: Bool, reason: String) {
        guard !autoNextBusy, sleep.mode != .album, !playbackPauseRequested,
              pendingUserPlaybackRequest == nil else { return }
        let request = playbackErrorRequest
        autoNextBusy = true
        let generation = queueGeneration
        let order = playbackOrderRevision
        let fromCollection = queueOwnerCollection
        Task { @MainActor in
            defer {
                autoNextBusy = false
                if generation == queueGeneration, order != playbackOrderRevision, autoNextAlbum {
                    resumeAutoNextAtQueueEnd()
                }
            }
            let songs = await playable(next)
            guard generation == queueGeneration, order == playbackOrderRevision, autoNextAlbum,
                  sleep.mode != .album,
                  isCurrentPlaybackRequest(request), let song = songs.first else { return }
            guard await play(song, in: songs, fromCatalog: next.isCatalog, collection: next,
                             favoritesContext: favorites, request: request) else { return }
            autoAdvanceFromCollection = fromCollection
            autoAdvanceFrom = from
            autoAdvanceTo = next
            autoAdvanceToken &+= 1
            ZoomLog.log("AUTONEXT \(reason) → \(next.title) from=\(from ?? "nil")")
        }
    }

    private func removeUpcomingEntries(_ ids: Set<MusicKit.MusicPlayer.Queue.Entry.ID>,
                                       from queue: ApplicationMusicPlayer.Queue) {
        var entries = queue.entries
        let start: Int
        if let current = queue.currentEntry {
            guard let index = entries.firstIndex(where: { $0.id == current.id }) else { return }
            start = entries.distance(from: entries.startIndex, to: index) + 1
        } else { start = 0 }
        let removable = Set(entries.dropFirst(start)
            .filter { ids.contains($0.id) }.map(\.id))
        guard !removable.isEmpty else { return }
        entries.removeAll { removable.contains($0.id) }
        queue.entries = entries
        preparedQueue = nil
        hasNextKey = ""
    }

    private func removeAutoAppendedAlbum() {
        guard let queue = existingPlayer?.queue else { return }
        // If the system already crossed the boundary, that album is now the owner.
        resolveAppendedAlbum(from: queue)
        guard let appended = appendedNext else { return }
        removeUpcomingEntries(appended.entryIDs, from: queue)
        appendedNext = nil
    }

    private var currentAlbumLastEntryID: MusicKit.MusicPlayer.Queue.Entry.ID? {
        let entries = player.queue.entries
        if let exact = entries.last(where: { queueOwnerEntryIDs.contains($0.id) }) { return exact.id }
        return entries.last(where: { entry in
            guard !(appendedNext?.entryIDs.contains(entry.id) ?? false) else { return false }
            let song: Song?
            if case .song(let resolved)? = entry.item { song = resolved }
            else { song = entry.transientItem as? Song }
            guard let song else { return false }
            return queueOwnerSongIDs.contains(song.id) && !(appendedNext?.songIDs.contains(song.id) ?? false)
        })?.id
    }

    private func resolveAppendedAlbum(from queue: ApplicationMusicPlayer.Queue) {
        guard let a = appendedNext, let e = queue.currentEntry else { return }
        // MusicKit may rebuild queue-entry IDs during a system transition.
        // A song unique to the appended album still proves that playback crossed
        // the boundary. Shared songs require the exact inserted entry ID.
        let uniqueNextSong: Bool = {
            guard case .song(let song)? = e.item else { return false }
            return a.songIDs.contains(song.id) && !queueOwnerSongIDs.contains(song.id)
        }()
        if a.entryIDs.contains(e.id) || uniqueNextSong {
            let from = queueOwner?.id
            let fromCollection = queueOwnerCollection
            let fav = queueOwner?.favorites ?? false
            queueOwner = (a.id, a.title, fav)
            queueOwnerCollection = a.collection
            queueOwnerSongIDs = a.songIDs
            queueOwnerEntryIDs = a.entryIDs
            appendedNext = nil
            autoAdvanceFromCollection = fromCollection
            autoAdvanceFrom = from
            autoAdvanceTo = playbackAlbumItems.first { $0.id == a.id } ?? collections.first { $0.id == a.id } ?? a.collection
            autoAdvanceToken &+= 1
            ZoomLog.log("AUTONEXT album ended → next album started: \(a.title) from=\(from ?? "nil") resolved=\(autoAdvanceTo != nil)")
            if !a.entryIDs.contains(e.id) {
                ZoomLog.log("AUTONEXT regenerated entry resolved by song membership")
            }
            ZoomLog.log("CROSSFADE boundary (appended queue) enabled=\(crossfadeEnabled)")
        }
    }

    private func trackAutoNextQueue() {
        resolveAppendedAlbum(from: player.queue)
        // 301: was `playMode == 0` only — after 随机播放 (which persists play mode 2) no next album was ever appended, so
        // the album played out, the queue ended (sound stopped) and, with the app in the background, nothing followed.
        // Now every mode except 单曲循环 appends. Each refusal is logged once per queue/owner so the reason is visible.
        guard autoNextAlbum, sleep.mode != .album, !playbackPauseRequested, pendingUserPlaybackRequest == nil,
              playMode != 1, appendedNext == nil, !appendingNext, !autoNextBusy, queueOwner != nil,
              hasCurrentTrack, !isPreparing, let next = nextAlbumAfterCurrent() else {
            if hasCurrentTrack, !isPreparing, !appendingNext, appendedNext == nil {
                let why = "autoNext=\(autoNextAlbum) playMode=\(playMode) owner=\(queueOwner?.title ?? "nil") next=\(nextAlbumAfterCurrent()?.title ?? "nil")"
                if why != lastNoAppendWhy { lastNoAppendWhy = why; ZoomLog.log("AUTONEXT no append: \(why)") }
            }
            return
        }
        lastNoAppendWhy = ""
        appendingNext = true
        let generation = queueGeneration
        let order = playbackOrderRevision
        let queue = player.queue
        let owner = queueOwner?.id
        let request = playbackErrorRequest
        Task { @MainActor in
            defer {
                appendingNext = false
                if authorized, generation == queueGeneration, order != playbackOrderRevision {
                    trackAutoNextQueue()
                }
            }
            let songs = await playable(next)
            guard authorized, generation == queueGeneration, queue === player.queue,
                  order == playbackOrderRevision, owner == queueOwner?.id,
                  request == playbackErrorRequest, !playbackPauseRequested,
                  autoNextAlbum, sleep.mode != .album, playMode != 1, appendedNext == nil,
                  !songs.isEmpty else { return }
            do {
                applyCrossfade()   // 299: re-applied before the next album is appended (album boundary)
                preparedQueue = nil
                let previousIDs = Set(queue.entries.map(\.id))
                try await queue.insert(songs, position: .tail)
                let insertedIDs = Set(queue.entries.map(\.id)).subtracting(previousIDs)
                guard authorized, queue === player.queue, owner == queueOwner?.id else { return }
                if sleep.mode == .album {
                    if generation == queueGeneration { removeUpcomingEntries(insertedIDs, from: queue) }
                    else { parkSleepAlbumTail() }
                    checkSleepTimer()
                    return
                }
                guard generation == queueGeneration else { return }
                if order != playbackOrderRevision || request != playbackErrorRequest || !autoNextAlbum
                    || playMode == 1 {
                    if let current = queue.currentEntry, insertedIDs.contains(current.id) {
                        appendedNext = (next.id, next.title, next, Set(songs.map(\.id)), insertedIDs)
                        resolveAppendedAlbum(from: queue)
                    } else {
                        removeUpcomingEntries(insertedIDs, from: queue)
                    }
                    return
                }
                appendedNext = (next.id, next.title, next, songIDs: Set(songs.map(\.id)), entryIDs: insertedIDs)
                hasNextKey = ""
                ZoomLog.log("AUTONEXT appended \(next.title) (\(songs.count) songs) after \(queueOwner?.title ?? "?")")
            } catch {
                ZoomLog.log("AUTONEXT append failed: \(error.localizedDescription)")
            }
        }
    }

    /// Metadata only: never prepare, mutate, or start the shared player's queue.
    /// Reuse the playback owner's home/favorites order, not the album being browsed.
    private func updateNextAlbumPrewarm() {
        guard foregroundWorkActive, authorized, !DemoLibrary.shouldShow, !demoAudio.active,
              !isPreparing, !playbackDisplayDismissed, !playbackPauseRequested,
              existingPlayer?.state.playbackStatus == .playing, queueOwner != nil,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              ProcessInfo.processInfo.thermalState == .nominal || ProcessInfo.processInfo.thermalState == .fair,
              let next = nextAlbumAfterCurrent(), case .album(let album, _) = next,
              (1...100).contains(album.trackCount), !DemoLibrary.isDemo(next) else {
            TrackPrefetch.shared.setPlaybackNext(nil, context: nil)
            return
        }
        let context = "\(accessGeneration)|\(queueGeneration)|\(playbackOrderRevision)|\(queueOwner?.id ?? "")|\(queueOwner?.favorites ?? false)"
        TrackPrefetch.shared.setPlaybackNext(next, context: context)
    }

    /// 343 perf (log: `AUTONEXT next album: skipped 1 copy …` every 250 ms): this ran from the 4 Hz playback sync
    /// (trackAutoNextQueue's refusal reason) — a scan of the whole home list with a lowercased / trimmed title per
    /// album and a file-log line, four times a second for as long as music played. Memoized per list revision +
    /// queue owner, so it (and its log line) runs once per change.
    private func nextAlbumAfterCurrent() -> MusicCollection? {
        let memoKey = "\(playbackOrderRevision)|\(queueOwner?.id ?? "")|\(queueOwner?.favorites ?? false)|\(queueOwner?.title ?? currentAlbumTitle)"
        if let m = nextAlbumMemo, m.key == memoKey { return m.pick }
        let pick = computeNextAlbumAfterCurrent()
        nextAlbumMemo = (memoKey, pick)
        return pick
    }

    private func computeNextAlbumAfterCurrent() -> MusicCollection? {
        HomePlaybackOrder.neighbor(in: playbackAlbumItems, ownerID: queueOwner?.id,
                                   ownerTitle: queueOwner?.title ?? currentAlbumTitle, next: true)
    }

    /// The profiling timer supplies a fixed queue snapshot at the real player's 4 Hz cadence.
    func profilePlayback(time: TimeInterval) {
        guard TracklistProfile.enabled, let song = TracklistProfile.songs.first else { return }
        if currentTitle != song.title { currentTitle = song.title }
        if currentArtist != song.artistName { currentArtist = song.artistName }
        if currentArtwork != nil { currentArtwork = nil }
        if currentSongID != song.id { currentSongID = song.id }
        if currentCatalogID != song.id { currentCatalogID = song.id }
        if duration != (song.duration ?? 0) { duration = song.duration ?? 0 }
        position = time
        if !isPlaying { isPlaying = true }
    }

    private func reconcilePlaybackFailure(playing: Bool, songID: String?) {
        if let notice = playbackFailureNotice,
           notice.recovered(playing: playing, songID: songID,
                            request: playbackErrorRequest, queue: queueGeneration) {
            clearOwnedPlaybackFailure()
        }
    }

    private func clearOwnedPlaybackFailure() {
        guard let notice = playbackFailureNotice else { return }
        playbackFailureNotice = nil
        // A library/permission/other error that replaced this notice must remain visible.
        if notice.messageRevision == errorMessageRevision { errorMessage = nil }
    }

    private func beginPlaybackErrorRequest() -> Int {
        clearOwnedPlaybackFailure()
        pendingUserPlaybackRequest = nil
        playbackErrorRequest &+= 1
        return playbackErrorRequest
    }

    /// Reserve at the user action, before metadata loading or animation delays.
    /// Background auto-next borrows the current request and cannot supersede a tap.
    func reservePlaybackRequest() -> Int {
        playbackPauseRequested = false
        cancelPendingSkips()
        let request = beginPlaybackErrorRequest()
        pendingUserPlaybackRequest = request
        return request
    }

    func releasePlaybackRequest(_ request: Int) {
        if pendingUserPlaybackRequest == request { pendingUserPlaybackRequest = nil }
    }

    func isCurrentPlaybackRequest(_ request: Int) -> Bool {
        request == playbackErrorRequest && !playbackPauseRequested && !Task.isCancelled
    }

    private func waitForPlaybackRequest(_ request: Int) async -> Bool {
        while isPreparing {
            guard isCurrentPlaybackRequest(request) else { return false }
            do { try await Task.sleep(for: .milliseconds(25)) }
            catch { return false }
        }
        return isCurrentPlaybackRequest(request)
    }

    private func playbackAlreadyStarted(songID: MusicItemID) -> Bool {
        guard player.state.playbackStatus == .playing,
              case .song(let actual) = player.queue.currentEntry?.item else { return false }
        return actual.id == songID
    }

    private func reportPlaybackFailure(_ error: Error, action: String, songID: MusicItemID?, request: Int) {
        guard request == playbackErrorRequest, !playbackPauseRequested,
              !Task.isCancelled, !MusicRequestFailure.isCancellation(error) else { return }
        report(error, action: action)
        playbackFailureNotice = PlaybackFailureNotice(request: request, queue: queueGeneration,
            songID: songID?.rawValue, messageRevision: errorMessageRevision)
    }

    private func report(_ error: Error, action: String) {
        guard !Task.isCancelled, !MusicRequestFailure.isCancellation(error) else { return }
        print("[Side A] \(action): \(String(reflecting: error))")
        if action == L("读取最近播放失败") {
            errorMessage = L("暂时无法读取最近播放。已保留现有专辑，请稍后重试。")
        } else {
            errorMessage = "\(action)\n\(MusicRequestFailure.message(error))"
        }
    }

    private func reportOnce(_ error: Error, action: String) {
        guard !Task.isCancelled, !MusicRequestFailure.isCancellation(error) else { return }
        guard !reportedActions.contains(action) else { return }
        reportedActions.insert(action)
        report(error, action: action)
    }
}

enum HomeDisplayIdentity {
    static func key(_ c: MusicCollection) -> String {
        let artwork = c.artwork?.url(width: 1, height: 1)?.absoluteString ?? ""
        return "\(c.id)|\(c.title)|\(c.artist)|\(artwork)"
    }
    static func keys(_ items: [MusicCollection]) -> [String] { items.map(key) }
    static func unchanged(_ old: [MusicCollection], _ new: [MusicCollection]) -> Bool {
        keys(old) == keys(new)
    }
}

/// Only evidence for the same failed request/queue/song may retire its error.
struct PlaybackFailureNotice {
    let request: Int
    let queue: Int
    let songID: String?
    let messageRevision: Int
    func recovered(playing: Bool, songID: String?, request: Int, queue: Int) -> Bool {
        playing && self.request == request && self.queue == queue
            && self.songID != nil && self.songID == songID
    }
}

enum MusicRequestFailure {
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        var current = error as NSError
        for _ in 0..<4 {
            if current.domain == NSURLErrorDomain && current.code == NSURLErrorCancelled { return true }
            guard let underlying = current.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
            if underlying is CancellationError { return true }
            current = underlying as NSError
        }
        return false
    }

    static func message(_ error: Error) -> String {
        let error = error as NSError
        if error.domain == NSURLErrorDomain {
            return L("请检查网络连接后重试。")
        }
        return L("服务暂时不可用，请稍后重试。")
    }
}

/// t77u: tracks property was not present after the request; not a confirmed-empty album.
private struct TracksRelationshipUnavailable: Error {}

/// Usable for this display, but never evidence of a complete list or an empty album.
struct IncompleteTracklist: Error {
    let songs: [Song]
}

/// Country language support is shared by album requests; no account region is changed.
private actor CatalogLanguageTags {
    static let shared = CatalogLanguageTags()
    private var cache: [String: [String]] = [:]
    private var tasks: [String: Task<[String]?, Never>] = [:]

    func supported(country: String) async -> [String] {
        if let hit = cache[country] { return hit }
        if let task = tasks[country] { return await task.value ?? [] }
        let task = Task<[String]?, Never> {
            guard let url = URL(string: "https://api.music.apple.com/v1/storefronts/\(country)") else { return nil }
            do {
                let response = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
                guard response.urlResponse.statusCode == 200,
                      let root = try JSONSerialization.jsonObject(with: response.data) as? [String: Any],
                      let rows = root["data"] as? [[String: Any]],
                      let attributes = rows.first?["attributes"] as? [String: Any],
                      let tags = attributes["supportedLanguageTags"] as? [String] else { return nil }
                return tags
            } catch { return nil }
        }
        tasks[country] = task
        let result = await task.value
        tasks[country] = nil
        if let result { cache[country] = result }
        return result ?? []
    }
}

enum MusicCollection: Identifiable {
    case album(Album, catalog: Bool)
    case playlist(Playlist)
    case librarySongs([Song])

    var id: String {
        switch self {
        case .album(let album, _): return "album-\(album.id)"
        case .playlist(let playlist): return "playlist-\(playlist.id)"
        case .librarySongs: return "library-songs"
        }
    }
    /// Search counts releases, so aliases collapse without merging album editions or remixes.
    var searchIdentityKeys: [String] {
        searchReleaseIdentityKeys
    }
    /// A library-only ID cannot disambiguate same-title catalog editions.
    var searchHasCatalogIdentity: Bool {
        guard case .album(_, let catalog) = self else { return false }
        return catalog || searchReleaseIdentityKeys.count > 1
    }
    var searchHasMultipleArtists: Bool {
        guard case .album(let album, _) = self else { return false }
        return (album.artists?.count ?? 0) > 1
    }
    /// Strong release links also identify localized artist names before search removes duplicate copies.
    var searchReleaseIdentityKeys: [String] {
        guard case .album(let album, _) = self else { return [id] }
        var keys = [id]
        if let upc = album.upc, !upc.isEmpty { keys.append("album-upc-\(upc)") }
        if let parameters = album.playParameters,
           let data = try? JSONEncoder().encode(parameters),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let catalogID = object["catalogId"] as? String, !catalogID.isEmpty {
            keys.append("album-\(catalogID)")
        }
        return keys
    }
    var identityKeys: [String] {
        switch self {
        case .album(let album, _):
            var keys = ["album-\(album.id)"]
            if let upc = album.upc, !upc.isEmpty { keys.append("album-upc-\(upc)") }
            keys.append(HomeFeed.albumIdentityKey(title: album.title,
                                                  artist: album.artistName,
                                                  releaseDate: album.releaseDate))
            // Library copies often have no UPC / release date → the strict key differs from the catalog copy.
            keys.append(HomeFeed.albumTitleArtistKey(title: album.title, artist: album.artistName))
            // Multi-track editions (Deluxe / Special Edition / Expanded) share the same cover → one CD.
            if let family = HomeFeed.albumEditionFamilyKey(title: album.title,
                                                           artist: album.artistName,
                                                           trackCount: album.trackCount) {
                keys.append(family)
            }
            // The Apple artwork token is shared by the library and catalog records of one release even
            // when their localized title / artist names differ, so it collapses those remaining aliases.
            // Live recordings often reuse the studio cover and stay a separate CD.
            if !HomeFeed.isLiveRecording(album.title),
               let token = Self.artworkIdentityKey(album.artwork) { keys.append(token) }
            return keys
        case .playlist, .librarySongs: return [id]
        }
    }
    var singleReleaseFamilyKey: String? {
        guard case .album(let album, _) = self else { return nil }
        return HomeFeed.singleReleaseFamilyKey(title: album.title,
                                               artist: album.artistName,
                                               trackCount: album.trackCount)
    }
    var isAlternateSingleRelease: Bool {
        singleReleaseFamilyKey != nil && HomeFeed.isAlternateSingleRelease(title)
    }
    /// One cover file, one CD: library copies carry the artwork path in `aat`, while catalog copies
    /// expose it as the `…/thumb/<path>/{w}x{h}bb.jpg` URL. Both map to the same fingerprint.
    static func artworkIdentityKey(_ artwork: Artwork?) -> String? {
        guard let url = artwork?.url(width: 1, height: 1),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if let token = components.queryItems?.first(where: { $0.name == "aat" })?.value,
           !token.isEmpty {
            return "album-art-\(token.removingPercentEncoding ?? token)"
        }
        guard let path = components.path.removingPercentEncoding,
              let marker = path.range(of: "/thumb/") else { return nil }
        let fingerprint = String(path[marker.upperBound...]).components(separatedBy: "/{w}").first ?? ""
        return fingerprint.isEmpty ? nil : "album-art-\(fingerprint)"
    }
    var libraryAddedDate: Date? {
        switch self {
        case .album(let album, _): return album.libraryAddedDate
        case .playlist(let playlist): return playlist.libraryAddedDate
        case .librarySongs: return nil
        }
    }
    /// t619u / t620u: known to hold a single track (MusicKit Album.trackCount, available without loading tracks).
    /// trackCount 0 = unknown → false, so shuffle stays available until we know better.
    var isSingleTrack: Bool {
        switch self {
        case .album(let album, _): return album.trackCount == 1
        case .playlist: return false
        case .librarySongs(let songs): return songs.count == 1
        }
    }
    /// t671u: home order key
    var releaseDate: Date? {
        if case .album(let album, _) = self { return album.releaseDate }
        return nil
    }
    var title: String {
        switch self {
        case .album(let album, _): return album.title
        case .playlist(let playlist): return playlist.name
        case .librarySongs: return L("资料库歌曲")
        }
    }
    var artist: String {
        switch self {
        case .album(let album, _): return album.artistName
        case .playlist(let playlist): return playlist.curatorName ?? "Apple Music"
        case .librarySongs(let songs): return String(format: L("%lld 首歌曲"), Int64(songs.count))
        }
    }
    var artwork: Artwork? {
        switch self {
        case .album(let album, _): return album.artwork
        case .playlist(let playlist): return playlist.artwork
        case .librarySongs(let songs): return songs.first(where: { $0.artwork != nil })?.artwork
        }
    }
    var isCatalog: Bool {
        switch self {
        case .album(_, let catalog): return catalog
        case .playlist(let playlist): return playlist.id.rawValue.hasPrefix("pl.")   // 曲库歌单 ID 以 pl. 开头
        case .librarySongs: return false
        }
    }

    /// t181u：读取曲目。每条路径失败都打印真实 MusicKit 错误；依次尝试：
    /// ① 对象自身 .with(.tracks) → ② 按 ID 重新请求（曲库：MusicCatalogResourceRequest；资料库：MusicLibraryRequest）再 .with(.tracks)
    /// → 整体失败 0.8s 后再重试一次。
    func songs() async throws -> [Song] {
        let language = AppLanguage.catalogLanguage
        if case .librarySongs(let songs) = self { return songs }
        if let demo = DemoLibrary.songs(for: self) {   // 343: bundled, no MusicKit
            await ConfirmedEmptyAlbums.recordLoadedTracks(self, songCount: demo.filter { $0.playParameters != nil }.count)
            return demo
        }
        do {
            let songs = try await loadSongs()
            guard language == AppLanguage.catalogLanguage else { throw CancellationError() }
            await ConfirmedEmptyAlbums.recordLoadedTracks(self, songCount: songs.filter { $0.playParameters != nil }.count)
            return songs
        } catch {
            if error is CancellationError { throw error }
            print("[t181u] songs() attempt 1 failed for \(title): \(error) | \(String(reflecting: error))")
            try await Task.sleep(for: .milliseconds(800))
            do {
                let songs = try await loadSongs()
                guard language == AppLanguage.catalogLanguage else { throw CancellationError() }
                await ConfirmedEmptyAlbums.recordLoadedTracks(self, songCount: songs.filter { $0.playParameters != nil }.count)
                return songs
            } catch {
                if error is CancellationError { throw error }
                print("[t181u] songs() attempt 2 failed for \(title): \(error) | \(String(reflecting: error))")
                throw error
            }
        }
    }

    /// Speculative metadata must be complete and fit one page; never cache a truncated queue.
    func prewarmSongs(maximumSongs: Int) async -> [Song]? {
        guard case .album(let album, let catalog) = self,
              (1...maximumSongs).contains(album.trackCount), !Task.isCancelled else { return nil }
        guard let library = try? await loadSongs(maximumSongs: maximumSongs), !library.isEmpty,
              library.count <= maximumSongs, !Task.isCancelled else { return nil }
        if catalog { return library }
        guard let full = await catalogSongs(librarySongs: library, maximumSongs: maximumSongs),
              !full.isEmpty, full.count <= maximumSongs, !Task.isCancelled else { return nil }
        return full
    }

    private func loadSongs(maximumSongs: Int? = nil) async throws -> [Song] {
        if case .album(let album, catalog: true) = self, !DemoLibrary.isDemo(self),
           let localized = await Self.localizedTracks(album, tag: "[metadata] \(album.title)",
                                                      maximumSongs: maximumSongs) {
            return localized
        }
        var tracks: MusicItemCollection<MusicKit.Track>?
        switch self {
        case .librarySongs: return []
        case .album(let album, let catalog):
            do { tracks = try await album.with(.tracks).tracks }
            catch {
                print("[t181u] album.with(.tracks) failed (\(album.id.rawValue), catalog=\(catalog)): \(error)")
                if catalog {
                    var r = MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: album.id); r.properties = [.tracks]
                    tracks = try await r.response().items.first?.tracks
                } else {
                    var r = MusicLibraryRequest<Album>(); r.filter(matching: \.id, equalTo: album.id)
                    tracks = try await r.response().items.first?.with(.tracks).tracks
                }
            }
        case .playlist(let playlist):
            do { tracks = try await playlist.with(.tracks).tracks }
            catch {
                print("[t181u] playlist.with(.tracks) failed (\(playlist.id.rawValue)): \(error)")
                if playlist.id.rawValue.hasPrefix("pl.") {
                    var r = MusicCatalogResourceRequest<Playlist>(matching: \.id, equalTo: playlist.id); r.properties = [.tracks]
                    tracks = try await r.response().items.first?.tracks
                } else {
                    var r = MusicLibraryRequest<Playlist>(); r.filter(matching: \.id, equalTo: playlist.id)
                    tracks = try await r.response().items.first?.with(.tracks).tracks
                }
            }
        }
        // t77u: a successful with(.tracks) that left the relationship nil is "not loaded", not confirmed empty.
        guard tracks != nil else { throw TracksRelationshipUnavailable() }
        var songs: [Song] = []
        while let batch = tracks {
            try Task.checkCancellation()
            // Only speculative reads reject pagination/oversized responses. Ordinary reads stay complete.
            if !TrackPrewarmBudget.accepts(count: batch.count, hasNext: batch.hasNextBatch, maximumSongs: maximumSongs) {
                throw CancellationError()
            }
            songs.append(contentsOf: batch.compactMap {
                if case .song(let song) = $0 { return song }
                return nil
            })
            if batch.hasNextBatch {
                do {
                    tracks = try await batch.nextBatch()
                    guard tracks != nil else { throw IncompleteTracklist(songs: songs) }
                } catch {
                    if error is CancellationError { throw error }
                    print("[t181u] tracks.nextBatch failed for \(title): \(error)")
                    throw IncompleteTracklist(songs: songs)
                }
            } else { tracks = nil }
        }
        return songs
    }
}


// MARK: - t192u：首页长按菜单动作

extension AppleMusicStore {
    private static let hiddenKey = "vinyl.hiddenHome"
    private static let lovedKey = "vinyl.lovedCollections"

    var hiddenHome: Set<String> { Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? []) }
    var hiddenCount: Int { hiddenHome.count }

    /// 只在本地记下 ID 并从首页移除，绝不改动 Apple Music 资料库
    func hideFromHome(_ c: MusicCollection) {
        var h = hiddenHome; h.insert(c.id)
        UserDefaults.standard.set(Array(h), forKey: Self.hiddenKey)
        collections.removeAll { $0.id == c.id }
        HomeCache.save(collections)   // t211u：缓存里也去掉，重启首帧不会再出现
    }
    func unhideAll() {
        UserDefaults.standard.removeObject(forKey: Self.hiddenKey)
        if DemoLibrary.shouldShow {
            collections = DemoLibrary.homeCollections
            homePageRevision += 1
            return
        }
        // t211u：资料库已载入 → 立即原位重建；否则（刚冷启动，只有缓存）后台完整刷新一次
        if libraryLoaded {
            rebuildHome()
            homePageRevision += 1
            HomeCache.save(collections)
        } else {
            Task { await refreshHome() }
        }
    }

    private func playable(_ c: MusicCollection) async -> [Song] {
        let request = playbackErrorRequest
        if let cached = await TrackPrefetch.shared.restored(c) {
            return cached.filter { $0.playParameters != nil }
        }
        if let joined = await TrackPrefetch.shared.inFlight(c) {
            return joined.filter { $0.playParameters != nil }
        }
        do {
            let songs = try await c.songs()
            if c.isCatalog { TrackPrefetch.shared.store(c, songs) }
            return songs.filter { $0.playParameters != nil }
        }
        catch {
            if request == playbackErrorRequest { report(error, action: L("读取曲目失败")) }
            return []
        }
    }

    /// 播放 / 随机播放整张专辑（ApplicationMusicPlayer）
    func playCollection(_ c: MusicCollection, shuffle: Bool, request: Int? = nil) async {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        var accepted = false
        defer { if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) } }
        let songs = await playable(c)
        guard isCurrentPlaybackRequest(request),
              let first = shuffle ? songs.randomElement() : songs.first else { return }
        if shuffle { setPlayMode(2) }   // t744u: 随机播放 = the shuffle play mode (play() applies it to the new queue)
        accepted = await play(first, in: songs, fromCatalog: c.isCatalog, collection: c, request: request)
    }

    /// 下一首播放（.afterCurrentEntry）/ 加到播放队列末尾（.tail）；当前没有队列时直接开始播放
    func enqueue(_ c: MusicCollection, next: Bool) async {
        let request = reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        let songs = await playable(c)
        guard isCurrentPlaybackRequest(request), !songs.isEmpty else { return }
        guard hasCurrentTrack else {
            await play(songs[0], in: songs, fromCatalog: c.isCatalog, collection: c, request: request)
            return
        }
        do {
            try await insertIntoPlaybackQueue(songs, next: next)
        }
        catch { report(error, action: next ? L("下一首播放失败") : L("加入播放队列失败")) }
    }

    // MARK: t229u：单曲动作（详情页歌曲长按菜单）
    func enqueue(_ s: Song, next: Bool, fromCatalog: Bool) async {
        guard s.playParameters != nil else { return }
        guard hasCurrentTrack else { await play(s, in: [s], fromCatalog: fromCatalog); return }
        do {
            try await insertIntoPlaybackQueue([s], next: next)
        }
        catch { report(error, action: next ? L("下一首播放失败") : L("加入播放队列失败")) }
    }

    private func insertIntoPlaybackQueue(_ songs: [Song], next: Bool) async throws {
        invalidatePlaybackQueue()
        let queue = player.queue
        if sleep.mode == .album, let last = sleepAlbumLastEntryID,
           !next || last == queue.currentEntry?.id {
            parkSleepEntries(songs.map { MusicKit.MusicPlayer.Queue.Entry($0) }, in: queue, asNext: next)
        } else {
            try await queue.insert(songs, position: next ? .afterCurrentEntry : .tail)
            if sleep.mode == .album, queue === player.queue { parkSleepAlbumTail() }
        }
    }
    /// 曲库歌曲（ID 不是资料库 i. 前缀）才显示「添加」
    func canAddToLibrary(_ s: Song, fromCatalog: Bool) -> Bool { fromCatalog && !s.id.rawValue.hasPrefix("i.") }
    func addToLibrary(_ s: Song) async {
        do { try await MusicLibrary.shared.add(s); print("[t229u] added song to library: \(s.title)") }
        catch { report(error, action: L("加到资料库失败")) }
    }
    func addToPlaylist(_ s: Song, playlist: Playlist) async {
        do { _ = try await MusicLibrary.shared.add(MusicKit.Track.song(s), to: playlist) }
        catch { report(error, action: L("加到歌单失败")) }
    }

    /// 资料库里的条目（ID 以 l. / p. 开头）不显示「加到资料库」
    func canAddToLibrary(_ c: MusicCollection) -> Bool {
        switch c {
        case .album(_, let catalog): return catalog
        case .playlist: return c.isCatalog
        case .librarySongs: return false
        }
    }
    func addToLibrary(_ c: MusicCollection) async {
        do {
            switch c {
            case .album(let a, _): try await MusicLibrary.shared.add(a)
            case .playlist(let p): try await MusicLibrary.shared.add(p)
            case .librarySongs: return
            }
            print("[t192u] added to library: \(c.title)")
        } catch { report(error, action: L("加到资料库失败")) }
    }

    /// 可编辑的资料库歌单（MusicLibrary.add(_:to:) 只能写用户自己的歌单）
    var editablePlaylists: [Playlist] { playlists.filter { !$0.id.rawValue.hasPrefix("pl.") } }

    func addToPlaylist(_ c: MusicCollection, playlist: Playlist) async {
        let songs = await playable(c)
        var n = 0
        for s in songs {
            do { _ = try await MusicLibrary.shared.add(MusicKit.Track.song(s), to: playlist); n += 1 }
            catch { report(error, action: L("加到歌单失败")); break }
        }
        print("[t192u] added \(n)/\(songs.count) tracks of \(c.title) to \(playlist.name)")
    }

    // MARK: 喜欢：MusicKit 没有「喜欢」API → 用 Apple Music API 的 ratings 端点（PUT/DELETE /v1/me/ratings/…，value 1 = 喜欢），同时本地记状态
    /// t573u: read UserDefaults once; isLoved runs for every home tile's context menu on every grid body pass
    private static var lovedCache: Set<String>?
    var lovedCollections: Set<String> {
        if let c = Self.lovedCache { return c }
        let s = Set(UserDefaults.standard.stringArray(forKey: Self.lovedKey) ?? [])
        Self.lovedCache = s
        return s
    }
    func isLoved(_ c: MusicCollection) -> Bool { DemoLibrary.isDemo(c) || lovedCollections.contains(c.id) }

    /// 收藏 tab: stars saved before the item list existed (IDs only) → resolve the albums via MusicKit (catalog, then
    /// library), append them after the ordered ones (no star date for those) and cache.
    func resolveLovedItems() async {
        guard authorized, DemoLibrary.preferred != true else { return }
        let generation = accessGeneration
        guard canApply(generation) else { return }
        let existing = DemoLibrary.shouldShow ? HomeCache.loadLoved() : lovedItems
        let have = Set(existing.flatMap { $0.identityKeys + [$0.id] })
        let missing = lovedCollections.filter { $0.hasPrefix("album-") && !$0.hasPrefix("album-upc-") && !have.contains($0) }
        guard !missing.isEmpty else { return }
        var found: [MusicCollection] = []
        for key in missing.sorted() {
            guard canApply(generation), DemoLibrary.preferred != true else { return }
            let raw = MusicItemID(String(key.dropFirst("album-".count)))
            if !raw.rawValue.hasPrefix("l."),
               let a = try? await MusicCatalogResourceRequest<Album>(matching: \.id, equalTo: raw).response().items.first {
                guard canApply(generation) else { return }
                found.append(.album(a, catalog: true)); continue
            }
            var req = MusicLibraryRequest<Album>()
            req.filter(matching: \.id, equalTo: raw)
            if let a = try? await req.response().items.first { found.append(.album(a, catalog: false)) }
        }
        guard canApply(generation), DemoLibrary.preferred != true else { return }
        print("[t283] loved albums resolved \(found.count)/\(missing.count)")
        let current = DemoLibrary.shouldShow ? HomeCache.loadLoved() : lovedItems
        let fresh = found.filter { f in
            lovedCollections.contains(f.id) && !current.contains { Self.sameItem($0, f) }
        }
        guard !fresh.isEmpty else { return }
        let resolved = current + fresh
        if !DemoLibrary.shouldShow { lovedItems = resolved }
        demoDisplayStash?.lovedItems = resolved
        HomeCache.saveLoved(resolved)
        scheduleEmptyAlbumVerification(extra: fresh)
    }

    func toggleLove(_ c: MusicCollection) async {
        guard authorized, MusicAuthorization.currentStatus == .authorized,
              !DemoLibrary.shouldShow, !DemoLibrary.isDemo(c) else { return }
        var set = lovedCollections
        let on = !set.contains(c.id)
        if on { set.insert(c.id) } else { set.remove(c.id) }
        Self.lovedCache = set
        UserDefaults.standard.set(Array(set), forKey: Self.lovedKey)
        SideATelemetry.signal(.collectionFavoriteChanged, parameters: ["enabled": String(on)])
        objectWillChange.send()
        // 收藏 tab list: newest star first; unstar drops it
        withAnimation(.spring(duration: 0.4, bounce: 0)) {
            lovedItems.removeAll { Self.sameItem($0, c) }
            if on { lovedItems.insert(c, at: 0) }
        }
        HomeCache.saveLoved(lovedItems)
        if on { scheduleEmptyAlbumVerification(extra: [c]) }
        let path: String
        switch c {
        case .album(let a, let catalog): path = (catalog ? "albums/" : "library-albums/") + a.id.rawValue
        case .playlist(let p): path = (c.isCatalog ? "playlists/" : "library-playlists/") + p.id.rawValue
        case .librarySongs: return
        }
        guard let url = URL(string: "https://api.music.apple.com/v1/me/ratings/" + path) else { return }
        var req = URLRequest(url: url)
        req.httpMethod = on ? "PUT" : "DELETE"
        if on {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = #"{"type":"rating","attributes":{"value":1}}"#.data(using: .utf8)
        }
        do {
            let r = try await MusicDataRequest(urlRequest: req).response()
            print("[t192u] rating \(req.httpMethod ?? "") \(path): HTTP \(r.urlResponse.statusCode)")
        } catch {
            print("[t192u] rating \(req.httpMethod ?? "") \(path) failed: \(error) — 只保留本地状态")
        }
    }
}

extension MusicCollection {
    /// t283u/t284u: a library album only lists the songs the user saved. Resolve its catalog album and read the
    /// full, paged tracklist. Routes, in order (each logged):
    ///  ① /v1/me/library/albums/{id}/catalog  ② a saved song's catalog ID (playParameters) → catalog song → .albums
    ///  ③ catalog search ("title artist", then title only), matched with Simplified/Traditional-, case- and
    ///     space-insensitive titles; artist may match either way; track count / release year break ties.
    /// nil = not a library album / not found / failed (callers keep the library tracks).
    func catalogSongs(librarySongs: [Song] = [], maximumSongs: Int? = nil) async -> [Song]? {
        let language = AppLanguage.catalogLanguage
        guard case .album(let album, let catalog) = self, !catalog, !DemoLibrary.isDemo(self) else { return nil }
        guard !Task.isCancelled else { return nil }
        let tag = "[t284u] \(album.title) / \(album.artistName)"
        var found: Album?

        // ① library → catalog relationship
        if let url = URL(string: "https://api.music.apple.com/v1/me/library/albums/\(album.id.rawValue)/catalog") {
            do {
                let r = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
                let items = try? JSONDecoder().decode(MusicItemCollection<Album>.self, from: r.data)
                print("\(tag) ① relationship HTTP \(r.urlResponse.statusCode), \(items?.count ?? -1) items: \(String(decoding: r.data.prefix(300), as: UTF8.self))")
                found = items?.first
            } catch { print("\(tag) ① relationship failed: \(error)") }
        }

        // Speculation uses only the authoritative relationship, never expensive fallback searches.
        if maximumSongs != nil && found == nil { return nil }
        // ② saved song → catalog song → its album
        guard !Task.isCancelled else { return nil }
        if found == nil {
            for song in librarySongs.prefix(3) {
                guard !Task.isCancelled else { return nil }
                guard let pp = song.playParameters, let data = try? JSONEncoder().encode(pp),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                let cid = (obj["catalogId"] as? String) ?? (obj["purchasedId"] as? String)
                print("\(tag) ② song \(song.title) playParameters=\(obj)")
                guard let cid, !cid.isEmpty else { continue }
                do {
                    var r = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(cid))
                    r.properties = [.albums]
                    let cs = try await r.response().items.first
                    let albums = cs?.albums.map(Array.init) ?? []
                    print("\(tag) ② catalog song \(cid) -> albums: \(albums.map { "\($0.title) / \($0.artistName) (\($0.trackCount))" })")
                    let want = Self.norm(album.title)
                    found = albums.first { Self.norm($0.title) == want } ?? albums.first
                    if found != nil { break }
                } catch { print("\(tag) ② catalog song \(cid) failed: \(error)") }
            }
        }

        // ③ search
        guard !Task.isCancelled else { return nil }
        if found == nil {
            for term in ["\(album.title) \(album.artistName)", album.title] {
                guard !Task.isCancelled else { return nil }
                var req = MusicCatalogSearchRequest(term: term, types: [Album.self])
                req.limit = 10
                do {
                    let res = try await req.response()
                    let list = Array(res.albums)
                    print("\(tag) ③ search '\(term)': \(list.map { "\($0.title) / \($0.artistName) (\($0.trackCount))" })")
                    found = Self.bestMatch(list, for: album, savedCount: librarySongs.count)
                    if found != nil { break }
                } catch { print("\(tag) ③ search '\(term)' failed: \(error)") }
            }
        }

        guard !Task.isCancelled else { return nil }
        guard let found else {
            print("\(tag) -> no catalog album")
            return nil
        }
        if let maximumSongs, !(1...maximumSongs).contains(found.trackCount) { return nil }
        var songs = await Self.localizedTracks(found, tag: tag, maximumSongs: maximumSongs) ?? []
        guard !Task.isCancelled else { return nil }
        if songs.isEmpty {
            var tracks = try? await found.with(.tracks).tracks
            while let batch = tracks {
                guard !Task.isCancelled else { return nil }
                if !TrackPrewarmBudget.accepts(count: batch.count, hasNext: batch.hasNextBatch, maximumSongs: maximumSongs) { return nil }
                songs.append(contentsOf: batch.compactMap { if case .song(let s) = $0 { return s }; return nil })
                if batch.hasNextBatch {
                    guard let next = try? await batch.nextBatch() else { return nil }
                    tracks = next
                } else { tracks = nil }
            }
        }
        print("\(tag) -> catalog \(found.id.rawValue) \(found.title) / \(found.artistName): \(songs.count) tracks")
        guard !songs.isEmpty, language == AppLanguage.catalogLanguage else { return nil }
        await Self.localizeArtists(songs, catalogAlbumArtist: found.artistName, header: album.artistName,
                                   librarySongs: librarySongs, tag: tag)
        guard language == AppLanguage.catalogLanguage else { return nil }
        return songs
    }

    /// t308u: MusicKit's catalog requests use the storefront's default language (no request here forces en/US,
    /// but a US storefront answers in English). Ask for tracks using the app's selected language
    /// on every page; follow the system only when that setting is selected.
    /// nil = failed (caller uses MusicKit's .with(.tracks)).
    private static func localizedTracks(_ album: Album, tag: String, maximumSongs: Int? = nil) async -> [Song]? {
        let preference = AppLanguage.catalogLanguage
        guard let cc = try? await MusicDataRequest.currentCountryCode else { return nil }
        let supported = await CatalogLanguageTags.shared.supported(country: cc)
        let lang = MusicCatalogLanguage.requestTag(preferred: preference, supported: supported)
        var path: String? = "/v1/catalog/\(cc)/albums/\(album.id.rawValue)/tracks?limit=100"
        var songs: [Song] = []
        var pages = 0
        while let p = path, pages < 5 {
            guard !Task.isCancelled, preference == AppLanguage.catalogLanguage,
                  let url = MusicCatalogLanguage.url(path: p, language: lang) else { return nil }
            do {
                let r = try await MusicDataRequest(urlRequest: URLRequest(url: url)).response()
                guard r.urlResponse.statusCode == 200 else {
                    print("\(tag) [t308u] tracks l=\(lang) HTTP \(r.urlResponse.statusCode)"); return nil
                }
                let page = try JSONDecoder().decode(MusicItemCollection<Song>.self, from: r.data)
                let obj = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any]
                path = obj?["next"] as? String
                if !TrackPrewarmBudget.accepts(count: page.count, hasNext: path != nil, maximumSongs: maximumSongs) { return nil }
                songs += page
                pages += 1
            } catch {
                print("\(tag) [t308u] tracks l=\(lang) failed: \(error)"); return nil
            }
        }
        print("\(tag) [t308u] storefront \(cc) l=\(lang): \(songs.count) tracks, artists \(Set(songs.map(\.artistName)).sorted())")
        // A page cap or invalid next URL is an incomplete response, never a full list.
        return path == nil && !songs.isEmpty && preference == AppLanguage.catalogLanguage ? songs : nil
    }

    /// t308u: library song's artist (matched by catalogId, else title + duration) > header name when the
    /// catalog artist is the catalog album artist > catalog artist. Registered in `ArtistNames.overrides`.
    @MainActor
    private static func localizeArtists(_ songs: [Song], catalogAlbumArtist: String, header: String,
                                        librarySongs: [Song], tag: String) {
        // Explicit catalog localization is authoritative. Library/header text may
        // have been loaded in another language before the user changed the setting.
        guard AppLanguage.current.isEmpty else {
            for song in songs { ArtistNames.overrides[song.id.rawValue] = nil }
            return
        }
        var byCatalogID: [String: String] = [:]
        for s in librarySongs {
            guard let pp = s.playParameters, let data = try? JSONEncoder().encode(pp),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let cid = (obj["catalogId"] as? String) ?? (obj["purchasedId"] as? String), !cid.isEmpty else { continue }
            byCatalogID[cid] = s.artistName
        }
        for song in songs {
            let library = byCatalogID[song.id.rawValue] ?? librarySongs.first {
                norm($0.title) == norm(song.title) && abs(($0.duration ?? 0) - (song.duration ?? 0)) < 2
            }?.artistName
            let name = ArtistNames.localized(catalog: song.artistName, catalogAlbumArtist: catalogAlbumArtist,
                                             header: header, library: library)
            ArtistNames.overrides[song.id.rawValue] = name != song.artistName ? name : nil
            print("\(tag) [t308u] row \(song.title): catalog '\(song.artistName)'\(library.map { ", library '\($0)'" } ?? "") → '\(name)'")
        }
    }

    /// Simplified/Traditional-, case-, width- and whitespace/punctuation-insensitive key.
    static func norm(_ s: String) -> String {
        let hans = s.applyingTransform(StringTransform("Hant-Hans"), reverse: false) ?? s
        let folded = hans.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static func bestMatch(_ list: [Album], for album: Album, savedCount: Int) -> Album? {
        let t = norm(album.title), a = norm(album.artistName)
        func artistOK(_ x: Album) -> Bool {
            let b = norm(x.artistName)
            return !a.isEmpty && !b.isEmpty && (a.contains(b) || b.contains(a))
        }
        let titled = list.filter { norm($0.title) == t }
        let candidates = titled.filter(artistOK).isEmpty ? (titled.count == 1 ? titled : []) : titled.filter(artistOK)
        let year = album.releaseDate.map { Calendar.current.component(.year, from: $0) }
        return candidates.max { l, r in
            func score(_ x: Album) -> Int {
                var s = 0
                if let y = year, let xd = x.releaseDate, Calendar.current.component(.year, from: xd) == y { s += 2 }
                if (x.trackCount) >= savedCount { s += 1 }
                return s
            }
            return score(l) < score(r)
        }
    }

    var shareURL: URL? {
        switch self {
        case .album(let a, _): return a.url
        case .playlist(let p): return p.url
        case .librarySongs: return nil
        }
    }
    var artistURL: URL? {
        if case .album(let a, _) = self { return a.artistURL }
        return nil
    }
    /// Unambiguous catalog artist ID for follow-state checks. Prefers a single
    /// MusicKit artist relationship; otherwise the numeric ID in `artistURL`.
    var catalogArtistID: String? {
        guard case .album(let album, _) = self else { return nil }
        if let artists = album.artists, artists.count == 1,
           let id = artists.first?.id.rawValue, !id.isEmpty {
            return id
        }
        return Self.catalogArtistID(fromArtistURL: album.artistURL)
    }
    /// Apple Music artist links end with the catalog artist ID
    /// (`/artist/<slug>/<id>` or `/artist/<id>`).
    static func catalogArtistID(fromArtistURL url: URL?) -> String? {
        guard let url else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let artistIdx = parts.firstIndex(of: "artist"), artistIdx + 1 < parts.count else { return nil }
        for part in parts[(artistIdx + 1)...].reversed() {
            if !part.isEmpty, part.allSatisfy({ $0.isNumber }) { return part }
        }
        return nil
    }
}


// MARK: - t193u：首页列表持久化（MusicKit 的 Album / Playlist / Song 都是 Codable，含封面 URL 与 Apple 封面颜色）

/// Home is a global release-date timeline, newest first.
enum HomeOrder {
    static var today: String {
        let f = DateFormatter(); f.calendar = Calendar(identifier: .gregorian); f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current; f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    static func newestFirst(_ list: [MusicCollection]) -> [MusicCollection] {
        list.enumerated().sorted { left, right in
            let a = left.element, b = right.element
            switch (a.releaseDate, b.releaseDate) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                let artist = a.artist.localizedStandardCompare(b.artist)
                if artist != .orderedSame { return artist == .orderedAscending }
                let title = a.title.localizedStandardCompare(b.title)
                if title != .orderedSame { return title == .orderedAscending }
                return left.offset < right.offset
            }
        }.map(\.element)
    }

    /// recently played changes as the user listens; the home row takes ONE set per day (the first one seen today),
    /// so it doesn't change during the day. A new day takes a new set.
    private static let recentsKey = "vinyl.homeDailyRecents"
    @MainActor static func dailyRecents(_ fresh: [MusicCollection]) -> [MusicCollection] {
        let d = UserDefaults.standard
        if let saved = d.dictionary(forKey: recentsKey), saved["day"] as? String == today, let ids = saved["ids"] as? [String] {
            let keep = Set(ids)
            return fresh.filter { keep.contains($0.id) }
        }
        guard !fresh.isEmpty else { return [] }
        d.set(["day": today, "ids": fresh.map(\.id)], forKey: recentsKey)
        return fresh
    }
}

enum HomeCache {
    private enum Item: Codable {
        case album(Album, Bool)
        case playlist(Playlist)
        case librarySongs([Song])
    }
    private static var url: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("home-feed.json")
    }
    static let launch = Date()
    private static let writeLock = NSLock()
    private static var generation = 0

    /// One-time migration evidence, before personal caches are hidden by an access guard.
    static var hasPersonalData: Bool {
        if (UserDefaults.standard.stringArray(forKey: "vinyl.lovedCollections") ?? [])
            .contains(where: { !DemoLibrary.isDemoID($0) }) { return true }
        return [url, lovedURL, pinsURL, favPinsURL].contains { file in
            guard let data = try? Data(contentsOf: file),
                  let items = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return false }
            return !items.isEmpty
        }
    }

    @MainActor static func load() -> [MusicCollection] {
        guard !DemoMode.enabled, MusicAuthorization.currentStatus == .authorized,
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        let decoded: [MusicCollection] = items.map {
            switch $0 {
            case .album(let a, let c): return .album(a, catalog: c)
            case .playlist(let p): return .playlist(p)
            case .librarySongs(let s): return .librarySongs(s)
            }
        }
        // t211u：缓存首帧同样过滤「从首页隐藏」
        let hidden = Set(UserDefaults.standard.stringArray(forKey: "vinyl.hiddenHome") ?? [])
        // Keep the launch cache in the same release-date order as the first rebuild.
        let pins = loadTopPins()
        // t77u: drop confirmed-empty IDs from the launch cache so they cannot flash on launch.
        let visible = HomeFeed.merged(
            groups: [decoded.filter { !hidden.contains($0.id) }],
            identityKeys: { [$0.id] }
        )
        let ordered = HomeOrder.newestFirst(ConfirmedEmptyAlbums.displayed(visible))
        let front = pins.compactMap { p in ordered.first { $0.id == p.id } }
        let list = HomeFeed.merged(groups: [front, ordered], identityKeys: { [$0.id] })
        print("[t193u] home cache: \(list.count) items decoded in \(String(format: "%.0f", Date().timeIntervalSince(launch) * 1000))ms")
        // 预取前 6 行封面（磁盘 → 内存），首屏直接命中内存
        let side = max(1, (UIScreen.main.bounds.width - 2 * DS.contentInset - CGFloat(DS.gridColumns - 1) * DS.coverGap) / CGFloat(DS.gridColumns))
        let pixels = max(1, Int((side * UIScreen.main.scale).rounded(.up)))
        let urls = list.prefix(24).compactMap { $0.artwork?.url(width: pixels, height: pixels) }
        ArtworkCache.shared.prefetch(urls, pixelSize: pixels)
        return list
    }

    /// t600u: pinned home items — Application Support (survives cache purges), same Codable item encoding
    private static var pinsURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("home-pins.json")
    }
    static func loadTopPins() -> [MusicCollection] {
        guard MusicAuthorization.currentStatus == .authorized,
              let data = try? Data(contentsOf: pinsURL),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items.map {
            switch $0 {
            case .album(let a, let c): return .album(a, catalog: c)
            case .playlist(let p): return .playlist(p)
            case .librarySongs(let s): return .librarySongs(s)
            }
        }
    }
    /// t283: 收藏 tab albums (starred), Application Support, same encoding as the pins
    private static var lovedURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("loved-albums.json")
    }
    static func loadLoved() -> [MusicCollection] {
        guard MusicAuthorization.currentStatus == .authorized,
              let data = try? Data(contentsOf: lovedURL),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items.compactMap {
            if case .album(let a, let c) = $0 { return .album(a, catalog: c) }
            return nil
        }
    }
    static func saveLoved(_ list: [MusicCollection]) {
        guard MusicAuthorization.currentStatus == .authorized, DemoLibrary.preferred != true else { return }
        let items: [Item] = list.filter { !DemoLibrary.isDemo($0) }.compactMap {
            if case .album(let a, let c) = $0 { return .album(a, c) }
            return nil
        }
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: lovedURL, options: .atomic) }
    }
    /// 333: 收藏 pins (albums only), Application Support
    private static var favPinsURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("favorite-pins.json")
    }
    static func loadFavPins() -> [MusicCollection] {
        guard MusicAuthorization.currentStatus == .authorized,
              let data = try? Data(contentsOf: favPinsURL),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items.compactMap {
            if case .album(let a, let c) = $0 { return .album(a, catalog: c) }
            return nil
        }
    }
    static func saveFavPins(_ list: [MusicCollection]) {
        guard MusicAuthorization.currentStatus == .authorized, DemoLibrary.preferred != true else { return }
        let items: [Item] = list.filter { !DemoLibrary.isDemo($0) }.compactMap {
            if case .album(let a, let c) = $0 { return .album(a, c) }
            return nil
        }
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: favPinsURL, options: .atomic) }
    }
    static func saveTopPins(_ list: [MusicCollection]) {
        guard MusicAuthorization.currentStatus == .authorized, DemoLibrary.preferred != true else { return }
        let items: [Item] = list.filter { !DemoLibrary.isDemo($0) }.map {
            switch $0 {
            case .album(let a, let c): return .album(a, c)
            case .playlist(let p): return .playlist(p)
            case .librarySongs(let s): return .librarySongs(Array(s.prefix(200)))
            }
        }
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: pinsURL, options: .atomic) }
    }

    static func save(_ list: [MusicCollection]) {
        guard MusicAuthorization.currentStatus == .authorized, !DemoLibrary.shouldShow else { return }
        let saveGeneration = writeLock.withLock {
            generation &+= 1
            return generation
        }
        let items: [Item] = list.filter { !DemoLibrary.isDemo($0) }.map {
            switch $0 {
            case .album(let a, let c): return .album(a, c)
            case .playlist(let p): return .playlist(p)
            case .librarySongs(let s): return .librarySongs(Array(s.prefix(200)))
            }
        }
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(items) else { return }
            writeLock.withLock {
                guard generation == saveGeneration, MusicAuthorization.currentStatus == .authorized else { return }
                try? data.write(to: url, options: .atomic)
            }
        }
    }
    static func clear() {
        HomeFollowOwnership.clear()
        writeLock.withLock {
            generation &+= 1
            for file in [url, lovedURL, pinsURL, favPinsURL] {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}


/// t479u: temporary on-device trace for the search → home pin (Documents/pin.log, pulled with devicectl)
enum PinLog {
    static func write(_ s: @autoclosure () -> String) {
        guard ZoomLog.enabled else { return }
        let s = s()
        print("[t479u] " + s)
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("pin.log")
        let line = "\(Date()) \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }
}

// MARK: - 333 motion artwork (Apple Music 动态封面)

/// 333: once-per-install survey of motion covers (AlbumDetailView's MotionArtwork does the lookups)
@MainActor
enum MotionSurvey {
    /// once per install: how many library albums have a motion cover (written to Documents/motion-artwork.log)
    static func surveyOnce(_ list: [MusicCollection]) {
        let flag = "motionArtwork.surveyed.v2"   // 335: re-run once with the catalog-search fallback
        guard !UserDefaults.standard.bool(forKey: flag), !list.isEmpty else { return }
        UserDefaults.standard.set(true, forKey: flag)
        Task(priority: .utility) {
            try? await Task.sleep(for: .seconds(6))
            var hits = 0, n = 0
            for c in list.prefix(150) {
                guard case .album = c else { continue }
                n += 1
                if await MotionArtwork.squareURL(for: c) != nil { hits += 1 }
            }
            MotionLog.write("SURVEY: \(hits) of \(n) library albums returned a motion cover")
        }
    }
}

enum MotionLog {
    static func write(_ s: String) {
        print("[motion333] \(s)")
        guard let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = dir.appendingPathComponent("motion-artwork.log")
        let line = Data((ISO8601DateFormatter().string(from: Date()) + " " + s + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line); try? h.close() }
        else { try? line.write(to: url) }
    }
}


// MARK: - 343 / 347 demo albums (streamed, public domain — see docs/DEMO_ALBUMS.md)

/// 343 (user): legally playable sample albums for a user who hasn't authorized Apple Music, so home and 收藏 are never
/// blank. 347 (user t1215u–t1218u: 多来一些 · 联网不要下载本地的): 38 full albums STREAMED from the Internet Archive —
/// Musopen recordings released as Public Domain Mark 1.0 (MusopenCollectionAsFlac) / CC0 1.0 (musopen-chopin). No audio
/// in the app bundle and none written to disk (AVPlayer streams over HTTP, its buffer is in memory). Covers: original
/// artwork made for Vinyl (bundled, ~50 KB each). Built as real MusicKit `Album` / `Song` values (decoded from
/// Apple-Music-API-shaped JSON) so every existing view shows them unchanged; ids start with `demo-`, artwork URLs use the
/// `vinyl-demo://` scheme (ArtworkCache reads the bundle).
enum DemoLibrary {
    struct Track { let title: String; let path: String; let seconds: Double }
    struct Spec { let n: Int; let title: String; let artist: String; let date: String; let genre: String; let item: String; let tracks: [Track] }
    static let specs: [Spec] = [
        Spec(n: 1, title: "Goldberg Variations, BWV 988", artist: "Johann Sebastian Bach", date: "1741-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "Aria", path: "Bach_GoldbergVariations/JohannSebastianBach-01-GoldbergVariationsBwv.988-Aria.mp3", seconds: 292.0),
            Track(title: "Variation 1", path: "Bach_GoldbergVariations/JohannSebastianBach-02-GoldbergVariationsBwv.988-Variation1.mp3", seconds: 114.0),
            Track(title: "Variation 2", path: "Bach_GoldbergVariations/JohannSebastianBach-03-GoldbergVariationsBwv.988-Variation2.mp3", seconds: 87.0),
            Track(title: "Variation 3 · Canon on the Unison", path: "Bach_GoldbergVariations/JohannSebastianBach-04-GoldbergVariationsBwv.988-Variation3.CanonOnTheUnison.mp3", seconds: 113.0),
            Track(title: "Variation 4", path: "Bach_GoldbergVariations/JohannSebastianBach-05-GoldbergVariationsBwv.988-Variation4.mp3", seconds: 53.0),
            Track(title: "Variation 5", path: "Bach_GoldbergVariations/JohannSebastianBach-06-GoldbergVariationsBwv.988-Variation5.mp3", seconds: 77.0),
            Track(title: "Variation 6 · Canon on the Second", path: "Bach_GoldbergVariations/JohannSebastianBach-07-GoldbergVariationsBwv.988-Variation6.CanonOnTheSecond.mp3", seconds: 62.0),
            Track(title: "Variation 7", path: "Bach_GoldbergVariations/JohannSebastianBach-08-GoldbergVariationsBwv.988-Variation7.mp3", seconds: 174.0)]),
        Spec(n: 2, title: "String Quartet No. 6, Op. 18", artist: "Ludwig van Beethoven", date: "1800-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro con brio", path: "Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-01-AllegroConBrio.mp3", seconds: 281.0),
            Track(title: "II. Adagio ma non troppo", path: "Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-02-AdagioMaNonTroppo.mp3", seconds: 421.0),
            Track(title: "III. Scherzo. Allegro", path: "Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-03-ScherzoAllegro.mp3", seconds: 252.0),
            Track(title: "IV. La Malinconia. Adagio", path: "Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-04-adagioLaMalinconia.mp3", seconds: 492.0)]),
        Spec(n: 3, title: "Symphony No. 3 \"Eroica\"", artist: "Ludwig van Beethoven", date: "1804-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro con brio", path: "Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-01-AllegroConBrio.mp3", seconds: 911.0),
            Track(title: "II. Marcia funebre. Adagio assai", path: "Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-02-MarciaFunebreAdagioAssai.mp3", seconds: 928.0),
            Track(title: "III. Scherzo. Allegro vivace", path: "Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-03-ScherzoAllegroVivace.mp3", seconds: 349.0),
            Track(title: "IV. Finale. Allegro molto", path: "Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-04-FinaleAllegroMolto.mp3", seconds: 704.0)]),
        Spec(n: 4, title: "String Quartet No. 1 in A major", artist: "Alexander Borodin", date: "1879-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro", path: "Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-01-Moderato-Allegro.mp3", seconds: 887.0),
            Track(title: "II. Andante con moto", path: "Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-02-AndanteConMoto.mp3", seconds: 517.0),
            Track(title: "III. Scherzo. Prestissimo", path: "Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-03-ScherzoPrestissimo.mp3", seconds: 114.0),
            Track(title: "IV. Allegro risoluto", path: "Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-04-Andante-AllegroRisoluto.mp3", seconds: 533.0)]),
        Spec(n: 5, title: "String Quartet No. 2 in D major", artist: "Alexander Borodin", date: "1881-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro moderato", path: "Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-01-AllegroModerato.mp3", seconds: 541.0),
            Track(title: "II. Scherzo. Allegro", path: "Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-02-ScherzoAllegro.mp3", seconds: 336.0),
            Track(title: "III. Notturno. Andante", path: "Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-03-NocturneAndante.mp3", seconds: 547.0),
            Track(title: "IV. Finale. Vivace", path: "Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-04-FinaleAndante-Vivace.mp3", seconds: 434.0)]),
        Spec(n: 6, title: "Symphony No. 1 in C minor", artist: "Johannes Brahms", date: "1876-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Un poco sostenuto – Allegro", path: "Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-01-UnPocoSostenuto-Allegro.mp3", seconds: 909.0),
            Track(title: "II. Andante sostenuto", path: "Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-02-AndanteSostenuto.mp3", seconds: 517.0),
            Track(title: "III. Un poco allegretto e grazioso", path: "Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-03-UnPocoAllegrettoEGrazioso.mp3", seconds: 295.0),
            Track(title: "IV. Adagio – Allegro non troppo ma con brio", path: "Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-04-Adagio-PiAndante-AllegroNonTroppoMaConBrio.mp3", seconds: 1016.0)]),
        Spec(n: 7, title: "Symphony No. 2 in D major", artist: "Johannes Brahms", date: "1877-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro non troppo", path: "Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-01-AllegroNonTroppo.mp3", seconds: 1000.0),
            Track(title: "II. Adagio non troppo", path: "Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-02-AdagioNonToppo.mp3", seconds: 556.0),
            Track(title: "III. Allegretto grazioso", path: "Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-03-AllegrettoGraziosotake1.mp3", seconds: 302.0),
            Track(title: "IV. Allegro con spirito", path: "Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-04-AllegroConSpirito.mp3", seconds: 585.0)]),
        Spec(n: 8, title: "Symphony No. 3 in F major", artist: "Johannes Brahms", date: "1883-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro con brio", path: "Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-01-AllegroConBrio.mp3", seconds: 605.0),
            Track(title: "II. Andante", path: "Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-02-Andante.mp3", seconds: 529.0),
            Track(title: "III. Poco allegretto", path: "Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-03-PocoAllegretto.mp3", seconds: 370.0),
            Track(title: "IV. Allegro", path: "Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-04-Allegro.mp3", seconds: 586.0)]),
        Spec(n: 9, title: "Symphony No. 4 in E minor", artist: "Johannes Brahms", date: "1885-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro non troppo", path: "Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-01-AllegroNonTroppo.mp3", seconds: 760.0),
            Track(title: "II. Andante moderato", path: "Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-02-AndanteModerato.mp3", seconds: 674.0),
            Track(title: "III. Allegro giocoso", path: "Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-03-AllegroGiocoso.mp3", seconds: 379.0),
            Track(title: "IV. Allegro energico e passionato", path: "Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-04-AllegroEnergicoEPassionato.mp3", seconds: 667.0)]),
        Spec(n: 10, title: "String Quartet No. 10, Op. 51", artist: "Antonín Dvořák", date: "1879-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro ma non troppo", path: "Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-01-AllegroMaNonTroppo.mp3", seconds: 675.0),
            Track(title: "II. Dumka", path: "Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-02-Dumka.mp3", seconds: 465.0),
            Track(title: "III. Romanza", path: "Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-03-Romanza.mp3", seconds: 367.0),
            Track(title: "IV. Finale. Allegro assai", path: "Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-04-FinaleAllegroAssai.mp3", seconds: 434.0)]),
        Spec(n: 11, title: "String Quartet \"American\"", artist: "Antonín Dvořák", date: "1893-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro ma non troppo", path: "Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-01-AllegroMaNonTroppo.mp3", seconds: 475.0),
            Track(title: "II. Lento", path: "Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-02-Lento.mp3", seconds: 471.0),
            Track(title: "III. Molto vivace", path: "Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-03-MoltoVivace.mp3", seconds: 250.0),
            Track(title: "IV. Finale. Vivace ma non troppo", path: "Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-04-Finale-VivaceMaNonTroppo.mp3", seconds: 351.0)]),
        Spec(n: 12, title: "Peer Gynt Suite", artist: "Edvard Grieg", date: "1875-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "Morning Mood", path: "Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-01-Morning.mp3", seconds: 229.0),
            Track(title: "Åse's Death", path: "Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-02-AasesDeath.mp3", seconds: 273.0),
            Track(title: "Anitra's Dance", path: "Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-03-AnitrasDream.mp3", seconds: 239.0),
            Track(title: "In the Hall of the Mountain King", path: "Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-04-InTheHallOfTheMountainKing.mp3", seconds: 154.0)]),
        Spec(n: 13, title: "String Quartet \"The Lark\"", artist: "Joseph Haydn", date: "1790-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro moderato", path: "Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-01-AllegroModerato.mp3", seconds: 371.0),
            Track(title: "II. Adagio cantabile", path: "Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-02-AdagioCantabile.mp3", seconds: 291.0),
            Track(title: "III. Menuetto. Allegretto", path: "Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-03-MenuettoAllegretto.mp3", seconds: 226.0),
            Track(title: "IV. Finale. Vivace", path: "Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-04-FinaleVivace.mp3", seconds: 91.0)]),
        Spec(n: 14, title: "Symphony No. 4 \"Italian\"", artist: "Felix Mendelssohn", date: "1833-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro vivace", path: "Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-01-AllegroVivace.mp3", seconds: 463.0),
            Track(title: "II. Andante con moto", path: "Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-02-AndanteConMoto.mp3", seconds: 347.0),
            Track(title: "III. Con moto moderato", path: "Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-03-ConMotoModerato.mp3", seconds: 425.0),
            Track(title: "IV. Saltarello. Presto", path: "Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-04-Saltarellopresto.mp3", seconds: 367.0)]),
        Spec(n: 15, title: "Symphony No. 3 \"Scottish\"", artist: "Felix Mendelssohn", date: "1842-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Andante con moto – Allegro", path: "Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-01-AndanteConMoto.mp3", seconds: 845.0),
            Track(title: "II. Vivace non troppo", path: "Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-02-VivaceNonTroppo.mp3", seconds: 264.0),
            Track(title: "III. Adagio", path: "Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-03-Adagio.mp3", seconds: 571.0),
            Track(title: "IV. Allegro vivacissimo", path: "Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-04-AllegroVivacissimo.mp3", seconds: 682.0)]),
        Spec(n: 16, title: "String Quartet No. 6 in F minor", artist: "Felix Mendelssohn", date: "1847-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro vivace assai", path: "Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-01-AllegroVivaceAssai.mp3", seconds: 461.0),
            Track(title: "II. Allegro assai", path: "Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-02-AllegroAssai.mp3", seconds: 298.0),
            Track(title: "III. Adagio", path: "Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-03-Adagio.mp3", seconds: 486.0),
            Track(title: "IV. Finale. Allegro molto", path: "Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-04-Fuga.mp3", seconds: 374.0)]),
        Spec(n: 17, title: "String Quartet in D minor, K. 421", artist: "Wolfgang Amadeus Mozart", date: "1783-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro moderato", path: "Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-01-AllegroModerato.mp3", seconds: 460.0),
            Track(title: "II. Andante", path: "Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-02-Andante.mp3", seconds: 315.0),
            Track(title: "III. Menuetto. Allegretto", path: "Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-03-Minuetto.mp3", seconds: 252.0),
            Track(title: "IV. Allegretto ma non troppo", path: "Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-04-AllegroMaNonTroppo.mp3", seconds: 397.0)]),
        Spec(n: 18, title: "String Quartet \"Dissonance\"", artist: "Wolfgang Amadeus Mozart", date: "1785-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Adagio – Allegro", path: "Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-01-AdagioAllegro.mp3", seconds: 513.0),
            Track(title: "II. Andante cantabile", path: "Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-02-AndanteCantabile.mp3", seconds: 461.0),
            Track(title: "III. Menuetto. Allegro", path: "Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-03-MinuettoAllegretto.mp3", seconds: 323.0),
            Track(title: "IV. Allegro molto", path: "Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-04-AllegroVolto.mp3", seconds: 351.0)]),
        Spec(n: 19, title: "Symphony No. 40 in G minor", artist: "Wolfgang Amadeus Mozart", date: "1788-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Molto allegro", path: "Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-01-MoltoAllegro.mp3", seconds: 358.0),
            Track(title: "II. Andante", path: "Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-02-Andante.mp3", seconds: 456.0),
            Track(title: "III. Menuetto. Allegretto", path: "Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-03-MenuettoAllegretto.mp3", seconds: 272.0),
            Track(title: "IV. Allegro assai", path: "Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-04-AllegroAssai.mp3", seconds: 284.0)]),
        Spec(n: 20, title: "Piano Sonata in A major, D. 664", artist: "Franz Schubert", date: "1819-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro moderato", path: "Schubert_SonataInAMajorD.664/FranzSchubert-SonataInAMajorD.664-01-AllegroModerato.mp3", seconds: 466.0),
            Track(title: "II. Andante", path: "Schubert_SonataInAMajorD.664/FranzSchubert-SonataInAMajorD.664-02-Andante.mp3", seconds: 290.0),
            Track(title: "III. Allegro", path: "Schubert_SonataInAMajorD.664/FranzSchubert-SonataInAMajorD.664-03-Allegro.mp3", seconds: 347.0)]),
        Spec(n: 21, title: "Piano Sonata in A minor, D. 784", artist: "Franz Schubert", date: "1823-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro giusto", path: "Schubert_SonataInAMinorD.784/FranzSchubert-SonataInAMinorD.784-01-AllegroGiusto.mp3", seconds: 529.0),
            Track(title: "II. Andante", path: "Schubert_SonataInAMinorD.784/FranzSchubert-SonataInAMinorD.784-02-Andante.mp3", seconds: 229.0),
            Track(title: "III. Allegro vivace", path: "Schubert_SonataInAMinorD.784/FranzSchubert-SonataInAMinorD.784-03-AllegroVivace.mp3", seconds: 371.0)]),
        Spec(n: 22, title: "Piano Sonata in A minor, D. 845", artist: "Franz Schubert", date: "1825-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Moderato", path: "Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-01-Moderato.mp3", seconds: 696.0),
            Track(title: "II. Andante poco mosso", path: "Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-02-AndantePocoMosso.mp3", seconds: 784.0),
            Track(title: "III. Scherzo. Allegro vivace", path: "Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-03-Scherzo.AllegroVivace-Trio.UnPocoPiuLento.mp3", seconds: 475.0),
            Track(title: "IV. Rondo. Allegro vivace", path: "Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-04-Rondo.AllegroVivace.mp3", seconds: 362.0)]),
        Spec(n: 23, title: "Piano Sonata in A major, D. 959", artist: "Franz Schubert", date: "1828-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro", path: "Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-01-Allegro.mp3", seconds: 690.0),
            Track(title: "II. Andantino", path: "Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-02-Andantino.mp3", seconds: 546.0),
            Track(title: "III. Scherzo. Allegro vivace", path: "Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-03-Scherzo.AllegroVivace.mp3", seconds: 325.0),
            Track(title: "IV. Rondo. Allegretto", path: "Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-04-Rondo.Allegretto.mp3", seconds: 714.0)]),
        Spec(n: 24, title: "Piano Sonata in C minor, D. 958", artist: "Franz Schubert", date: "1828-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro", path: "Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-01-Allegro.mp3", seconds: 710.0),
            Track(title: "II. Adagio", path: "Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-02-Adagio.mp3", seconds: 468.0),
            Track(title: "III. Menuetto. Allegro", path: "Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-03-MenuettoAllegro.mp3", seconds: 194.0),
            Track(title: "IV. Allegro", path: "Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-04-Allegro.mp3", seconds: 655.0)]),
        Spec(n: 25, title: "Piano Sonata in D major, D. 850", artist: "Franz Schubert", date: "1825-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro vivace", path: "Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-01-AllegroVivace.mp3", seconds: 578.0),
            Track(title: "II. Con moto", path: "Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-02-ConMoto.mp3", seconds: 726.0),
            Track(title: "III. Scherzo. Allegro vivace", path: "Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-03-Scherzo.AllegroVivace.mp3", seconds: 629.0),
            Track(title: "IV. Rondo. Allegro moderato", path: "Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-04-Rondo.AllegroModerato.mp3", seconds: 556.0)]),
        Spec(n: 26, title: "Piano Sonata in E-flat major, D. 568", artist: "Franz Schubert", date: "1826-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Allegro moderato", path: "Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-01-AllegroModerato.mp3", seconds: 647.0),
            Track(title: "II. Andante molto", path: "Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-02-AndanteMolto.mp3", seconds: 417.0),
            Track(title: "III. Menuetto. Allegretto", path: "Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-03-MenuettoAllegretto.mp3", seconds: 307.0),
            Track(title: "IV. Allegro moderato", path: "Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-04-AllegroModerato.mp3", seconds: 499.0)]),
        Spec(n: 27, title: "Symphony No. 6 \"Pathétique\"", artist: "Pyotr Ilyich Tchaikovsky", date: "1893-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "I. Adagio – Allegro non troppo", path: "Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-01-AdagioAllegroNonTroppo.mp3", seconds: 1051.0),
            Track(title: "II. Allegro con grazia", path: "Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-02-AllegroConGracia.mp3", seconds: 496.0),
            Track(title: "III. Allegro molto vivace", path: "Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-03-AllegroMoltoVivace.mp3", seconds: 593.0),
            Track(title: "IV. Finale. Adagio lamentoso", path: "Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-04-FinaleAdagioLamentoso.mp3", seconds: 619.0)]),
        Spec(n: 28, title: "Overtures", artist: "Beethoven · Mozart · Mendelssohn", date: "1810-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "Beethoven: Coriolan Overture", path: "Beethoven_CoriolanOverture/LudwigVanBeethoven-CoriolanOverture.mp3", seconds: 498.0),
            Track(title: "Beethoven: Egmont Overture", path: "Beethoven_EgmontOvertureOp.84/LudwigVanBeethoven-EgmontOvertureOp.84.mp3", seconds: 540.0),
            Track(title: "Mozart: The Magic Flute Overture", path: "Mozart_MagicFluteOverture/WolfgangAmadeusMozart-MagicFluteOverture.mp3", seconds: 400.0),
            Track(title: "Mozart: The Marriage of Figaro Overture", path: "Mozart_MarriageOfFigaro/WolfgangAmadeusMozart-MarriageOfFigaro.mp3", seconds: 241.0),
            Track(title: "Mendelssohn: The Hebrides", path: "Mendelssohn_Hebrides/FelixMendelssohn-HebridesOvertureFingalsCave.mp3", seconds: 682.0)]),
        Spec(n: 29, title: "Tone Poems", artist: "Smetana · Borodin · Brahms · Suk", date: "1880-01-01", genre: "Classical", item: "MusopenCollectionAsFlac", tracks: [
            Track(title: "Smetana: Vltava (The Moldau)", path: "Smetana_Vltava/BedichSmetana-MVlast-Vltava.mp3", seconds: 770.0),
            Track(title: "Borodin: In the Steppes of Central Asia", path: "Borodin_InTheSteppesOfCentralAsia/AlexanderBorodin-InTheSteppesOfCentralAsia.mp3", seconds: 458.0),
            Track(title: "Brahms: Tragic Overture", path: "Brahms_TragicOverture/JohannesBrahms-TragicOverture.mp3", seconds: 829.0),
            Track(title: "Rimsky-Korsakov: Russian Easter Festival Overture", path: "Rimsky-Korsakov_RussianOverture/NikolaiRimsky-korsakov-RussianEasterFestivalOvertureOp.36.mp3", seconds: 936.0),
            Track(title: "Suk: Meditation on an Old Czech Hymn", path: "Suk_Meditation/JosefSuk-Meditation.mp3", seconds: 405.0)]),
        Spec(n: 30, title: "Nocturnes", artist: "Frédéric Chopin", date: "1832-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Nocturne in E-flat major, Op. 9 No. 2", path: "Nocturne%20Op.%209%20no.%202%20in%20E%20flat%20major.mp3", seconds: 276.0),
            Track(title: "Nocturne in B-flat minor, Op. 9 No. 1", path: "NocturneOp.9No.1InBFlatMinor.mp3", seconds: 337.0),
            Track(title: "Nocturne in F major, Op. 15 No. 1", path: "Nocturne%20Op.%2015%20no.%201%20In%20F%20major.mp3", seconds: 305.0),
            Track(title: "Nocturne in C-sharp minor, Op. 27 No. 1", path: "Nocturne%20Op.%2027%20no.%201%20in%20C%20sharp%20minor.mp3", seconds: 352.0),
            Track(title: "Nocturne in D-flat major, Op. 27 No. 2", path: "NocturneOp27No2.mp3", seconds: 377.0),
            Track(title: "Nocturne in B major, Op. 32 No. 1", path: "Nocturne%20Op.%2032%20no.%201%20in%20B%20major.mp3", seconds: 301.0)]),
        Spec(n: 31, title: "Late Nocturnes", artist: "Frédéric Chopin", date: "1844-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Nocturne in C minor, Op. 48 No. 1", path: "Nocturne%20Op.%2048%20no.%201%20in%20C%20minor.mp3", seconds: 379.0),
            Track(title: "Nocturne in F-sharp minor, Op. 48 No. 2", path: "Nocturne%20Op.%2048%20no.%202%20in%20F%20sharp%20minor.mp3", seconds: 496.0),
            Track(title: "Nocturne in F minor, Op. 55 No. 1", path: "Nocturne%20Op.%2055%20no.%201%20in%20F%20minor.mp3", seconds: 316.0),
            Track(title: "Nocturne in E-flat major, Op. 55 No. 2", path: "Nocturne%20Op.%2055%20no.%202%20in%20E%20flat%20major.mp3", seconds: 309.0),
            Track(title: "Nocturne in E major, Op. 62 No. 2", path: "Nocturne%20Op.%2062%20no.%202%20in%20E%20major.mp3", seconds: 339.0),
            Track(title: "Nocturne in C-sharp minor, B. 49", path: "Nocturne%20B.%2049%20in%20C%20sharp%20minor%20%27Lento%20con%20gran%20espressione%27%20%281%29.mp3", seconds: 238.0)]),
        Spec(n: 32, title: "Préludes, Op. 28", artist: "Frédéric Chopin", date: "1839-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Prélude No. 1", path: "Prelude%20Op.%2028%20no.%201.mp3", seconds: 39.9),
            Track(title: "Prélude No. 3", path: "Prelude%20Op.%2028%20no.3.mp3", seconds: 57.8),
            Track(title: "Prélude No. 5", path: "Prelude%20Op.%2028%20no.%205.mp3", seconds: 38.9),
            Track(title: "Prélude No. 6", path: "Prelude%20Op.%2028%20no.%206.mp3", seconds: 108.2),
            Track(title: "Prélude No. 7", path: "Prelude%20Op.%2028%20no.%207.mp3", seconds: 155.3),
            Track(title: "Prélude No. 9", path: "Prelude%20Op.%2028%20no.%209.mp3", seconds: 79.0),
            Track(title: "Prélude No. 10", path: "Prelude%20Op.%2028%20no.%2010.mp3", seconds: 32.5),
            Track(title: "Prélude No. 11", path: "Prelude%20Op.%2028%20no.%2011.mp3", seconds: 46.6),
            Track(title: "Prélude No. 12", path: "Prelude%20Op.%2028%20no.%2012.mp3", seconds: 76.3),
            Track(title: "Prélude No. 13", path: "Prelude%20Op.%2028%20no.%2013.mp3", seconds: 166.8),
            Track(title: "Prélude No. 14", path: "Prelude%20Op.%2028%20no.%2014.mp3", seconds: 32.4),
            Track(title: "Prélude No. 15", path: "Prelude%20Op.%2028%20no.%2015.mp3", seconds: 295.3),
            Track(title: "Prélude No. 16", path: "Prelude%20Op.%2028%20no.%2016.mp3", seconds: 75.3),
            Track(title: "Prélude No. 17", path: "Prelude%20Op.%2028%20no.%2017.mp3", seconds: 179.7),
            Track(title: "Prélude No. 18", path: "Prelude%20Op.%2028%20no.%2018.mp3", seconds: 77.0),
            Track(title: "Prélude No. 19", path: "Prelude%20Op.%2028%20no.%2019.mp3", seconds: 256.7),
            Track(title: "Prélude No. 21", path: "Prelude%20Op.%2028%20no.%2021.mp3", seconds: 114.6),
            Track(title: "Prélude No. 22", path: "Prelude%20Op.%2028%20no.%2022.mp3", seconds: 56.9),
            Track(title: "Prélude No. 23", path: "Prelude%20Op.%2028%20no.%2023.mp3", seconds: 60.6),
            Track(title: "Prélude No. 24", path: "Prelude%20Op.%2028%20no.%2024.mp3", seconds: 157.1)]),
        Spec(n: 33, title: "Waltzes", artist: "Frédéric Chopin", date: "1835-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Grande valse brillante, Op. 18", path: "Grande%20Valse%20Brilliante%20Op.18%20In%20E%20flat%20major.mp3", seconds: 319.0),
            Track(title: "Waltz in D-flat major, Op. 64 No. 1 \"Minute\"", path: "Waltz%20Op.%2064%20no.%201%20in%20D%20flat%20major.mp3", seconds: 107.0),
            Track(title: "Waltz in C-sharp minor, Op. 64 No. 2", path: "Waltz%20Op.%2064%20no.%202%20in%20C%20sharp%20minor.mp3", seconds: 230.0),
            Track(title: "Waltz in A-flat major, Op. 64 No. 3", path: "Waltz%20no.8%20-%20Op.64%20no.3_%20Ab-major.mp3", seconds: 184.0),
            Track(title: "Waltz in A-flat major, Op. 69 No. 1", path: "Waltz%20Op.%2069%20no.%201%20in%20A%20flat%20major.mp3", seconds: 248.0),
            Track(title: "Waltz in B minor, Op. 69 No. 2", path: "Waltz%20Op.%2069%20no.%202%20in%20B%20minor.mp3", seconds: 215.0),
            Track(title: "Waltz in G-flat major, Op. 70 No. 1", path: "Waltz%20Op.%2070%20no.%201%20in%20G%20flat%20major.mp3", seconds: 100.0),
            Track(title: "Waltz in E minor, B. 56", path: "WaltzB.56InEMinor.mp3", seconds: 175.0)]),
        Spec(n: 34, title: "Mazurkas", artist: "Frédéric Chopin", date: "1846-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Mazurka in A minor, Op. 17 No. 4", path: "Mazurka%20Op.%2017%20no.%204%20in%20A%20minor.mp3", seconds: 299.0),
            Track(title: "Mazurka in C major, Op. 24 No. 2", path: "Mazurka%20Op.%2024%20no.%202%20in%20C%20major.mp3", seconds: 132.0),
            Track(title: "Mazurka in B-flat minor, Op. 24 No. 4", path: "Mazurka%20Op.%2024%20no.%204%20in%20B%20flat%20minor.mp3", seconds: 288.0),
            Track(title: "Mazurka in C-sharp minor, Op. 50 No. 3", path: "Mazurka%20Op.%2050%20no.%203%20in%20C%20sharp%20minor.mp3", seconds: 360.0),
            Track(title: "Mazurka in B major, Op. 56 No. 1", path: "Mazurka%20Op.%2056%20no.%201%20in%20B%20major.mp3", seconds: 317.0),
            Track(title: "Mazurka in A minor, Op. 59 No. 1", path: "Mazurka%20Op.%2059%20no.%201%20in%20A%20minor.mp3", seconds: 262.0),
            Track(title: "Mazurka in F-sharp minor, Op. 59 No. 3", path: "Mazurka%20Op.%2059%20no.%203%20in%20F%20sharp%20minor.mp3", seconds: 219.0)]),
        Spec(n: 35, title: "Polonaises", artist: "Frédéric Chopin", date: "1842-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Polonaise in A-flat major, Op. 53 \"Heroic\"", path: "PolonaiseOp.53InAFlatMajorheroic.mp3", seconds: 438.0),
            Track(title: "Polonaise in C-sharp minor, Op. 26 No. 1", path: "PolonaiseOp.26No.1.mp3", seconds: 508.0),
            Track(title: "Polonaise in E-flat minor, Op. 26 No. 2", path: "PolonaiseOp.26No.2.mp3", seconds: 480.0),
            Track(title: "Polonaise in C minor, Op. 40 No. 2", path: "Polonaise%20no.5%20-%20Op.40%20no.2_%20C-minor.mp3", seconds: 290.0),
            Track(title: "Polonaise in D minor, Op. 71 No. 1", path: "PolonaiseOp.71No.1InDMinor.mp3", seconds: 363.0)]),
        Spec(n: 36, title: "Ballades", artist: "Frédéric Chopin", date: "1842-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Ballade No. 1 in G minor, Op. 23", path: "Ballade%20no.%201%20-%20Op.%2023.mp3", seconds: 613.0),
            Track(title: "Ballade No. 2 in F major, Op. 38", path: "Ballade%20no.%202%20-%20Op.%2038.mp3", seconds: 494.0),
            Track(title: "Ballade No. 3 in A-flat major, Op. 47", path: "Ballade%20no.%203%20-%20Op.%2047.mp3", seconds: 507.0),
            Track(title: "Ballade No. 4 in F minor, Op. 52", path: "Ballade%20no.%204%20-%20Op.%2052.mp3", seconds: 762.0)]),
        Spec(n: 37, title: "Impromptus & Fantasies", artist: "Frédéric Chopin", date: "1842-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Fantaisie-Impromptu, Op. 66", path: "Fantasie%20Impromptu%20Op.%2066.mp3", seconds: 326.0),
            Track(title: "Impromptu No. 1, Op. 29", path: "Impromptu%20no.%201%20-%20Op.%2029.mp3", seconds: 280.0),
            Track(title: "Impromptu No. 2, Op. 36", path: "Impromptu%20no.%202%20-%20Op.%2036.mp3", seconds: 367.0),
            Track(title: "Impromptu No. 3, Op. 51", path: "Impromptu%20no.%203%20-%20Op.%2051.mp3", seconds: 388.0),
            Track(title: "Fantaisie in F minor, Op. 49", path: "Fantasy%20Op.%2049%20in%20F%20minor.mp3", seconds: 738.0)]),
        Spec(n: 38, title: "Cello Sonata in G minor", artist: "Frédéric Chopin", date: "1846-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "I. Allegro moderato", path: "Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20I.%20Allegro%20Moderato.mp3", seconds: 662.0),
            Track(title: "II. Scherzo", path: "Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20II.%20Scherzo.mp3", seconds: 281.0),
            Track(title: "III. Largo", path: "Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20III.%20Largo.mp3", seconds: 218.0),
            Track(title: "IV. Finale. Allegro", path: "Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20IV.%20Finale.%20Allegro.mp3", seconds: 379.0)]),
        Spec(n: 39, title: "Mazurkas II", artist: "Frédéric Chopin", date: "1845-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Mazurka in A-flat major, Op. 17 No. 3", path: "Mazurka%20Op.%2017%20no.%203%20in%20A%20flat%20major.mp3", seconds: 247.0),
            Track(title: "Mazurka in A-flat major, Op. 24 No. 3", path: "Mazurka%20Op.%2024%20no.%203%20in%20A%20flat%20major.mp3", seconds: 156.0),
            Track(title: "Mazurka in G major, Op. 50 No. 1", path: "Mazurka%20Op.%2050%20no.%201%20in%20G%20major.mp3", seconds: 171.0),
            Track(title: "Mazurka in A-flat major, Op. 50 No. 2", path: "Mazurka%20Op.%2050%20no.%202%20in%20A%20flat%20major.mp3", seconds: 198.0),
            Track(title: "Mazurka in C major, Op. 56 No. 2", path: "Mazurka%20Op.%2056%20no.%202%20in%20C%20major.mp3", seconds: 112.0),
            Track(title: "Mazurka in C minor, Op. 56 No. 3", path: "Mazurka%20Op.%2056%20no.%203%20in%20C%20minor.mp3", seconds: 375.0),
            Track(title: "Mazurka in A-flat major, Op. 59 No. 2", path: "Mazurka%20Op.%2059%20no.%202%20in%20A%20flat%20major.mp3", seconds: 167.0),
            Track(title: "Mazurka in F minor, Op. 7 No. 3", path: "Mazurka%20Op.%207%20no.%203%20in%20F%20minor.mp3", seconds: 148.0),
            Track(title: "Mazurka in A-flat major, Op. 7 No. 4", path: "Mazurka%20Op.%207%20no.%204%20in%20A%20flat%20major.mp3", seconds: 74.0)]),
        Spec(n: 40, title: "Early Polonaises", artist: "Frédéric Chopin", date: "1834-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Polonaise in B-flat minor, B. 13", path: "PolonaiseB.13InBFlatMinor.mp3", seconds: 349.0),
            Track(title: "Polonaise in G minor, B. 1", path: "PolonaiseB.1InGMinor.mp3", seconds: 236.0),
            Track(title: "Polonaise in G-flat major, B. 36", path: "PolonaiseB.36InG-flatMajor.mp3", seconds: 483.0),
            Track(title: "Polonaise in A-flat major, B. 5", path: "PolonaiseB.5InAFlatMajor.mp3", seconds: 294.0),
            Track(title: "Polonaise in G-sharp minor, B. 6", path: "PolonaiseB.6InG-sharpMinor.mp3", seconds: 421.0),
            Track(title: "Polonaise in B-flat major, Op. 71 No. 2", path: "PolonaiseOp.71No.2InBFlatMajor.mp3", seconds: 503.0)]),
        Spec(n: 41, title: "Posthumous Waltzes", artist: "Frédéric Chopin", date: "1849-01-01", genre: "Classical", item: "musopen-chopin", tracks: [
            Track(title: "Waltz in F minor, Op. 70 No. 2", path: "Waltz%20Op.%2070%20no.%202%20in%20F%20minor.mp3", seconds: 185.0),
            Track(title: "Waltz in D-flat major, Op. 70 No. 3", path: "Waltz%20Op.%2070%20no.%203%20in%20D%20flat%20major.mp3", seconds: 171.0),
            Track(title: "Waltz in E-flat major, B. 133", path: "Waltz%20B.%20133%20in%20E%20flat%20major.mp3", seconds: 105.0),
            Track(title: "Waltz in A minor, B. 150", path: "Waltz%20no.%2019%20-%20op.%20posth%3A%20A%20minor.mp3", seconds: 131.0),
            Track(title: "Waltz in A-flat major, B. 21", path: "WaltzB.21InAFlatMajor.mp3", seconds: 119.0),
            Track(title: "Waltz in E-flat major, B. 46", path: "WaltzB.46InEFlatMajor.mp3", seconds: 144.0),
            Track(title: "Waltz in A minor, Op. 34 No. 2", path: "WaltzOp.34No.2InAMinor.mp3", seconds: 303.0),
            Track(title: "Waltz in F major, Op. 34 No. 3", path: "WaltzOp.34No.3InFMajor.mp3", seconds: 126.0)]),
    ]
    static let folder = "DemoAlbums"

    private static let launchPolicyPrepared: Void = {
        DemoPresentationPolicy.prepareLaunch(
            isAuthorized: MusicAuthorization.currentStatus == .authorized,
            hasCachedLibrary: HomeCache.hasPersonalData)
    }()
    /// Bundled preview is available before the first usable live connection.
    static var showAtLaunch: Bool {
        guard !GridScrollProfile.enabled else { return false }
        _ = launchPolicyPrepared
        return DemoPresentationPolicy.shouldShow(
            isAuthorized: MusicAuthorization.currentStatus == .authorized, preferred: nil)
    }
    /// Nil = automatic. Real library stays in HomeCache when manual preview is on.
    static let prefKey = "vinyl.demoLibraryEnabled"
    static var preferred: Bool? {
        get {
#if DEBUG
            guard UserDefaults.standard.object(forKey: prefKey) != nil else { return nil }
            return UserDefaults.standard.bool(forKey: prefKey)
#else
            // The acceptance-test switch is hidden in Release; its old value cannot hide onboarding.
            return nil
#endif
        }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: prefKey) }
            else { UserDefaults.standard.removeObject(forKey: prefKey) }
        }
    }
    static var shouldShow: Bool {
        if GridScrollProfile.enabled { return false }
        _ = launchPolicyPrepared
        return DemoPresentationPolicy.shouldShow(
            isAuthorized: MusicAuthorization.currentStatus == .authorized, preferred: preferred)
    }

    static var homeCollections: [MusicCollection] {
        let hidden = Set(UserDefaults.standard.stringArray(forKey: "vinyl.hiddenHome") ?? [])
        return collections.filter { !hidden.contains($0.id) }
    }

    static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") || id.hasPrefix("album-demo-") }
    static func isDemo(_ c: MusicCollection) -> Bool { isDemoID(c.id) }
    static func isDemo(_ s: Song) -> Bool { s.id.rawValue.hasPrefix("demo-") }

    private static func artwork(_ n: Int) -> [String: Any] {
        ["width": 800, "height": 800, "url": "vinyl-demo://cover/demo\(n)/{w}x{h}.jpg",
         "bgColor": "1c1c1e", "textColor1": "ffffff"]
    }
    static let albums: [Album] = specs.compactMap { sp in
        let json: [String: Any] = ["id": "demo-\(sp.n)", "type": "albums", "attributes": [
            "name": sp.title, "artistName": sp.artist, "artwork": artwork(sp.n), "trackCount": sp.tracks.count,
            "isSingle": false, "isComplete": true, "releaseDate": sp.date, "genreNames": [sp.genre],
            "recordLabel": "Musopen (public domain)",
            "copyright": sp.item == "musopen-chopin" ? "CC0 1.0 · Musopen · Internet Archive" : "Public Domain Mark 1.0 · Musopen · Internet Archive"]]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(Album.self, from: data)
    }
    static let collections: [MusicCollection] = albums.map { .album($0, catalog: false) }

    private static let songsByAlbum: [String: [Song]] = {
        var out: [String: [Song]] = [:]
        for sp in specs {
            out["album-demo-\(sp.n)"] = sp.tracks.enumerated().compactMap { i, t in
                let json: [String: Any] = ["id": "demo-\(sp.n)-\(i + 1)", "type": "songs", "attributes": [
                    "name": t.title, "artistName": sp.artist, "albumName": sp.title, "durationInMillis": Int(t.seconds * 1000),
                    "trackNumber": i + 1, "discNumber": 1, "artwork": artwork(sp.n), "genreNames": [sp.genre],
                    "releaseDate": sp.date, "playParams": ["id": "demo-\(sp.n)-\(i + 1)", "kind": "song"]]]
                guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
                return try? JSONDecoder().decode(Song.self, from: data)
            }
        }
        return out
    }()
    static func songs(for c: MusicCollection) -> [Song]? { isDemo(c) ? songsByAlbum[c.id] : nil }

    /// 347: the stream URL for a demo song id `demo-<album>-<track>` (archive.org, HTTPS, range requests)
    static func streamURL(for song: Song) -> URL? {
        let parts = song.id.rawValue.split(separator: "-")
        guard parts.count == 3, let a = Int(parts[1]), let t = Int(parts[2]),
              let sp = specs.first(where: { $0.n == a }), sp.tracks.indices.contains(t - 1) else { return nil }
        return archiveURL(item: sp.item, path: sp.tracks[t - 1].path)
    }

    /// Track metadata contains both raw names and pre-escaped archive filenames.
    /// Decode each path segment first so `%20` stays one escape rather than `%2520`.
    private static func archiveURL(item: String, path: String) -> URL? {
        let encodedPath = path.split(separator: "/", omittingEmptySubsequences: false).map { segment in
            let decoded = String(segment).removingPercentEncoding ?? String(segment)
            return decoded.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String(segment)
        }.joined(separator: "/")
        var components = URLComponents()
        components.scheme = "https"
        components.host = "archive.org"
        components.percentEncodedPath = "/download/\(item)/\(encodedPath)"
        return components.url
    }
    /// `vinyl-demo://cover/demoN/{w}x{h}.jpg` → the bundled cover bytes (any requested size; ArtworkCache downsamples)
    /// Bundled JPEGs never change for a process: cache the file bytes and the decoded image so lock-screen
    /// now-playing updates and mini-player snapshots do not repeat main-thread I/O + decode.
    private static let coverLock = NSLock()
    private static var coverBytes: [String: Data] = [:]
    private static var coverImages: [String: UIImage] = [:]

    static func coverData(_ url: URL) -> Data? {
        guard url.scheme == "vinyl-demo", url.pathComponents.count >= 2 else { return nil }
        let name = url.pathComponents[1]
        if let hit = coverLock.withLock({ coverBytes[name] }) { return hit }
        guard let file = Bundle.main.url(forResource: name, withExtension: "jpg", subdirectory: folder),
              let data = try? Data(contentsOf: file) else { return nil }
        coverLock.withLock { coverBytes[name] = data }
        return data
    }

    /// Same decode as `UIImage(data: coverData(url))`, remembered per bundled file name.
    static func decodedCover(for url: URL) -> UIImage? {
        guard url.scheme == "vinyl-demo", url.pathComponents.count >= 2 else { return nil }
        let name = url.pathComponents[1]
        if let hit = coverLock.withLock({ coverImages[name] }) { return hit }
        guard let data = coverData(url), let image = UIImage(data: data) else { return nil }
        coverLock.withLock { coverImages[name] = image }
        return image
    }

    static func coverImage(for song: Song) -> UIImage? {
        guard let url = song.artwork?.url(width: 600, height: 600) else { return nil }
        return decodedCover(for: url)
    }
}

/// A small procedural fallback avoids an unusable demo when a network blocks every public-domain stream.
/// It is generated in Caches at runtime, so it does not add an opaque binary to the app bundle.
enum DemoFallbackAudio {
    private static let filename = "vinyl-demo-fallback-v1.wav"
    private static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }
    private enum AudioError: Error { case missingAudioTrack }

    static func fileURL(in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: url.path) { return url }

        let sampleRate = 22_050
        let frames = sampleRate * 2
        let bytesPerSample = 2
        let payloadBytes = frames * bytesPerSample
        var wav = Data()

        func append<T: FixedWidthInteger>(_ value: T) {
            var value = value.littleEndian
            withUnsafeBytes(of: &value) { wav.append(contentsOf: $0) }
        }

        wav.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + payloadBytes))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * bytesPerSample))
        append(UInt16(bytesPerSample))
        append(UInt16(16))
        wav.append(contentsOf: "data".utf8)
        append(UInt32(payloadBytes))

        for frame in 0..<frames {
            let time = Double(frame) / Double(sampleRate)
            let envelope = min(1, min(time * 5, (Double(frames - frame) / Double(sampleRate)) * 5))
            let tone = (sin(time * .pi * 2 * 220) * 0.46
                        + sin(time * .pi * 2 * 277.18) * 0.30
                        + sin(time * .pi * 2 * 329.63) * 0.24) * envelope
            append(Int16(max(-1, min(1, tone)) * Double(Int16.max)))
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try wav.write(to: url, options: .atomic)
        return url
    }

    @MainActor
    static func item(duration requested: TimeInterval?, in directory: URL? = nil) async throws -> (AVPlayerItem, TimeInterval) {
        let asset = AVURLAsset(url: try fileURL(in: directory ?? cacheDirectory))
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let period = try await asset.load(.duration)
        try Task.checkCancellation()
        let composition = AVMutableComposition()
        guard let source = tracks.first, period.isNumeric, period.seconds > 0,
              let output = composition.addMutableTrack(withMediaType: .audio,
                                                       preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AudioError.missingAudioTrack
        }
        let duration = requested ?? period.seconds
        let length = duration.isFinite && duration > 0 ? duration : period.seconds
        let end = CMTime(seconds: length, preferredTimescale: 22_050)
        var offset = CMTime.zero
        // Use a finite native item so its end notification arrives during
        // background audio playback, independently of the UI clock.
        while offset < end {
            let segment = min(period, end - offset)
            try output.insertTimeRange(CMTimeRange(start: .zero, duration: segment), of: source, at: offset)
            offset = offset + segment
        }
        return (AVPlayerItem(asset: composition), length)
    }
}

/// Plays network demo streams, with lock-screen / Control Center now-playing info and remote commands.
/// while it is the active source. The store reads its state in the 4 Hz sync (syncDemoPlayback).
@MainActor
final class DemoAudioPlayer {
    private let player = AVPlayer()
    private var fallbackActive = false
    private var fallbackPreparation: Task<Void, Never>?
    private(set) var queue: [Song] = []
    private(set) var index = 0
    /// the last track ended on its own (the store may continue with the next demo album)
    var finishedQueue = false
    var onQueueEnd: (() -> Void)?
    private var endObserver: NSObjectProtocol?
    private var commandTargets: [(MPRemoteCommand, Any)] = []
    private var streamURLs: [URL] = []
    private var streamAttempt = 0
    private var wantsPlayback = false

    var active: Bool { !queue.isEmpty }
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    var isPlaying: Bool {
        if fallbackPreparation != nil { return wantsPlayback }
        return !unavailable && (player.timeControlStatus != .paused || player.rate > 0)
    }
    var time: Double {
        if fallbackPreparation != nil { return resumeAt }
        let t = player.currentTime().seconds
        return t.isFinite ? max(0, t) : 0
    }
    var duration: Double {
        let d = player.currentItem?.duration.seconds ?? 0
        return d.isFinite && d > 0 ? d : (current?.duration ?? 0)
    }
    var hasNext: Bool { index + 1 < queue.count }

    func play(_ songs: [Song], startingAt song: Song) {
        guard !songs.isEmpty else { return }
        queue = songs
        index = songs.firstIndex { $0.id == song.id } ?? 0
        finishedQueue = false
        installCommands()
        load(play: true)
    }
    func toggle() {
        if unavailable { load(play: true, at: resumeAt); return }   // 347: retry the stream
        if fallbackPreparation != nil {
            wantsPlayback.toggle()
            updateNowPlaying()
            return
        }
        if isPlaying { wantsPlayback = false; player.pause() } else {
            guard activateSession(at: time) else { return }
            wantsPlayback = true
            if finishedQueue || time >= duration - 0.05 { finishedQueue = false; player.seek(to: .zero) }
            player.play()
        }
        updateNowPlaying()
    }
    func pause() {
        finishedQueue = false
        wantsPlayback = false
        player.pause()
        updateNowPlaying()
    }
    func skip(next: Bool) {
        if next {
            guard hasNext else { return }
            index += 1
        } else {
            if time > 3 || index == 0 {
                seek(0)
                return
            }
            index -= 1
        }
        load(play: true)
    }
    func seek(_ t: Double) {
        if fallbackPreparation != nil {
            resumeAt = max(0, min(duration, t))
            updateNowPlaying(at: resumeAt)
            return
        }
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        updateNowPlaying(at: t)
    }
    func stop() {
        wantsPlayback = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        stopFallback()
        queue = []; index = 0; finishedQueue = false; unavailable = false
        statusObservation = nil
        streamURLs = []; streamAttempt = 0; waitingSince = nil
        if let o = failObserver { NotificationCenter.default.removeObserver(o); failObserver = nil }
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        for (c, t) in commandTargets { c.removeTarget(t) }
        commandTargets = []
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    /// 347: the stream couldn't load / stalled for good (offline, host down). The store shows a calm line, playback is
    /// paused at its place; play again retries the same track.
    private(set) var unavailable = false
    private var statusObservation: NSKeyValueObservation?
    private var failObserver: NSObjectProtocol?

    private func load(play: Bool, at start: Double = 0) {
        stopFallback()
        guard let song = current, let url = DemoLibrary.streamURL(for: song) else {
            unavailable = true
            wantsPlayback = false
            player.pause()
            return
        }
        streamURLs = DemoStreamRoute.urls(for: url)
        streamAttempt = 0
        wantsPlayback = play
        unavailable = false
        resumeAt = start
        guard activateSession(at: start) else { return }
        loadStream(at: start)
    }

    private func activateSession(at start: Double) -> Bool {
        do {
            try PlaybackAudioSession.activate()
            return true
        } catch {
            print("[Side A] Demo audio session failed: \(error)")
            unavailable = true
            wantsPlayback = false
            player.pause()
            updateNowPlaying(at: start)
            return false
        }
    }

    private func loadStream(at start: Double) {
        guard streamURLs.indices.contains(streamAttempt) else { return }
        let url = streamURLs[streamAttempt]
        waitingSince = nil
        let item = AVPlayerItem(asset: AVURLAsset(url: url))   // streamed; nothing is written to disk
        item.preferredForwardBufferDuration = 2
        player.automaticallyWaitsToMinimizeStalling = false
        install(item, at: start)
    }

    private func install(_ item: AVPlayerItem, at start: Double) {
        player.volume = fallbackActive ? 0.22 : 1
        if let o = endObserver { NotificationCenter.default.removeObserver(o) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard self?.player.currentItem === item else { return }
                self?.ended()
            }
        }
        if let o = failObserver { NotificationCenter.default.removeObserver(o) }
        failObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.failed(item: item) }
        }
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            guard it.status == .failed else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.failed(item: it) } }
        }
        player.replaceCurrentItem(with: item)
        if start > 0 {
            player.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
        if wantsPlayback { player.playImmediately(atRate: 1) }
        updateNowPlaying(at: start)
    }
    private func failed(item: AVPlayerItem) {
        guard player.currentItem === item, !unavailable, fallbackPreparation == nil else { return }
        resumeAt = max(resumeAt, time)
        if fallbackActive {
            markUnavailable()
        } else if streamAttempt + 1 < streamURLs.count {
            streamAttempt += 1
            loadStream(at: resumeAt)
        } else {
            startFallback(replacing: item)
        }
    }

    private func markUnavailable() {
        unavailable = true
        wantsPlayback = false
        player.pause()
        updateNowPlaying()
    }
    private var resumeAt: Double = 0
    private var waitingSince: Date?
    /// Retry the same recording on another official host when its stream stalls.
    func checkStall() {
        guard !fallbackActive, fallbackPreparation == nil,
              wantsPlayback, !unavailable, let item = player.currentItem,
              player.timeControlStatus == .waitingToPlayAtSpecifiedRate || item.isPlaybackBufferEmpty && player.rate == 0
        else { waitingSince = nil; return }
        if let t = waitingSince {
            if Date().timeIntervalSince(t) > 8 { waitingSince = nil; failed(item: item) }
        }
        else { waitingSince = Date() }
    }
    private func ended() {
        guard wantsPlayback else { return }
        if hasNext {
            index += 1
            load(play: true)
            return
        }
        finishedQueue = true
        wantsPlayback = false
        player.pause()
        updateNowPlaying()
        onQueueEnd?()
    }

    private func startFallback(replacing failedItem: AVPlayerItem) {
        player.pause()
        fallbackPreparation = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let (item, length) = try await DemoFallbackAudio.item(duration: current?.duration)
                guard !Task.isCancelled, player.currentItem === failedItem else { return }
                fallbackPreparation = nil
                fallbackActive = true
                let start = resumeAt >= length ? 0 : resumeAt
                if wantsPlayback, !activateSession(at: start) { return }
                install(item, at: start)
                ZoomLog.log("DEMO stream unavailable → finite local fallback")
            } catch {
                guard !Task.isCancelled, player.currentItem === failedItem else { return }
                fallbackPreparation = nil
                print("[Side A] Demo fallback failed: \(error)")
                markUnavailable()
            }
        }
    }

    private func stopFallback() {
        fallbackPreparation?.cancel()
        fallbackPreparation = nil
        fallbackActive = false
    }

    private func updateNowPlaying(at t: Double? = nil) {
        guard let song = current else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.artistName,
            MPMediaItemPropertyAlbumTitle: song.albumTitle ?? "",
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: t ?? time,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let img = DemoLibrary.coverImage(for: song) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
    private func installCommands() {
        guard commandTargets.isEmpty else { return }
        let c = MPRemoteCommandCenter.shared()
        func add(_ cmd: MPRemoteCommand, _ f: @escaping @MainActor (MPRemoteCommandEvent) -> Void) {
            let t = cmd.addTarget { e in MainActor.assumeIsolated { f(e) }; return .success }
            commandTargets.append((cmd, t))
        }
        add(c.playCommand) { [weak self] _ in if self?.isPlaying == false { self?.toggle() } }
        add(c.pauseCommand) { [weak self] _ in if self?.isPlaying == true { self?.toggle() } }
        add(c.togglePlayPauseCommand) { [weak self] _ in self?.toggle() }
        add(c.nextTrackCommand) { [weak self] _ in self?.skip(next: true) }
        add(c.previousTrackCommand) { [weak self] _ in self?.skip(next: false) }
        add(c.changePlaybackPositionCommand) { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(e.positionTime) }
        }
    }
}

/// Music owns the shared audio session; muted artwork must never downgrade it.
@MainActor
enum PlaybackAudioSession {
    static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .default || !session.categoryOptions.isEmpty {
            try session.setCategory(.playback, mode: .default)
        }
        try session.setActive(true)
    }
}

/// Official Internet Archive mirrors of the exact demo file, followed by its redirecting URL.
enum DemoStreamRoute {
    static func urls(for url: URL) -> [URL] {
        guard url.host == "archive.org", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return [url]
        }
        let routes: [(String, String)] = [
            ("MusopenCollectionAsFlac", "/0/items/MusopenCollectionAsFlac"),
            ("musopen-chopin", "/26/items/musopen-chopin")
        ]
        for (item, directory) in routes {
            let prefix = "/download/\(item)/"
            guard parts.percentEncodedPath.hasPrefix(prefix) else { continue }
            let suffix = String(parts.percentEncodedPath.dropFirst(prefix.count))
            parts.percentEncodedPath = "\(directory)/\(suffix)"
            let hosts = item == "musopen-chopin"
                ? ["ia600404.us.archive.org", "ia800404.us.archive.org"]
                : ["ia600709.us.archive.org", "ia800709.us.archive.org"]
            return hosts.compactMap { host in
                parts.host = host
                return parts.url
            } + [url]
        }
        return [url]
    }
}
