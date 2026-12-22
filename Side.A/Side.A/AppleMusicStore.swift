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
        // Only library albums without catalog ownership need Unicode folding.
        lazy var names = Set(followedArtistNames.values.map(normalized))
        var matches: [String: Bool] = [:]
        return collections.filter { collection in
            if let owners = artistOwnership[collection.id], !owners.isEmpty {
                return !owners.isDisjoint(with: followedIDs)
            }
            if let artistID = collection.catalogArtistID, !artistID.isEmpty {
                return followedIDs.contains(artistID)
            }
            let artist = collection.artist
            if let match = matches[artist] { return match }
            let match = names.contains(normalized(artist))
            matches[artist] = match
            return match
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
            else if !item.isStation && (title.isEmpty || key(item.title) != title) { return item }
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
                           canPlayCatalog: Bool? = nil,
                           defaults: UserDefaults = .standard) -> Bool {
        if let preferred { return preferred }
        // No paid membership → keep bundled ~30s previews even after a live-library flag.
        if canPlayCatalog == false { return true }
        // Bundled preview does not require Apple Music consent or a subscription.
        return !isAuthorized || !defaults.bool(forKey: liveLibraryKey)
    }
}

/// Access permission and catalog subscription are separate system states.
enum MusicAccessPromptPolicy {
    enum Kind { case unauthorized, noSubscription }

    static func kind(authorization: MusicAuthorization.Status, showingDemo: Bool,
                     subscriptionKnown: Bool,
                     canPlayCatalog: Bool, canBecomeSubscriber: Bool,
                     defaults: UserDefaults = .standard) -> Kind? {
        if !showingDemo {
            if authorization == .denied || authorization == .restricted { return .unauthorized }
            if authorization == .notDetermined {
                return defaults.bool(forKey: DemoPresentationPolicy.liveLibraryKey) ? nil : .unauthorized
            }
        }
        // Keep the last known layout while a subscription request is in flight.
        guard authorization == .authorized, subscriptionKnown,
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
    /// Playback intent can stay on while audio is buffering. Only extrapolate a running clock.
    @Published private(set) var isAdvancing = false
    /// t401u: wall-clock time the current `position` sample was read from the player (not published). Lyrics anchor
    /// their extrapolation here instead of at the later SwiftUI onChange delivery / view appearance.
    var sampledAt = Date()
    @Published var demoElapsed: Double = 0.18 * AppleMusicStore.demoDuration

    func setAdvancing(_ advancing: Bool) {
        guard isAdvancing != advancing else { return }
        // A resume can have the same position as the last paused sample.
        sampledAt = Date()
        isAdvancing = advancing
    }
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
    let actionFeedback = CollectionActionFeedback()
    @Published private(set) var authorization: MusicAuthorization.Status =
        UserDefaults.standard.bool(forKey: AppleMusicStore.connectionKey)
        ? MusicAuthorization.currentStatus : .notDetermined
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
        ?? (DemoLibrary.shouldShow ? DemoLibrary.homeCollections : HomeCache.load()) { didSet { listRevision &+= 1 } }
    /// Bumped when home / 收藏 items or followed-artist identity and ownership change.
    private var listRevision = 0
    /// The home presentation cache reads this without introducing another
    /// published update while the list itself is already notifying SwiftUI.
    var homeListRevision: Int { listRevision }
    private var nextAlbumMemo: (key: String, pick: MusicCollection?)?
    private(set) var homeSingleGroups = [String: HomeSingleGroup]()

    func groupHomeSingles(_ items: [MusicCollection]) -> [MusicCollection] {
        let result = HomeSingleGroup.grouped(items)
        var next = result.groups
        for (id, group) in result.groups {
            if let old = homeSingleGroups[id], old.releases.elementsEqual(group.releases, by: {
                $0.id == $1.id && $0.isCatalog == $1.isCatalog && $0.title == $1.title && $0.artist == $1.artist
            }) {
                next[id] = old
            }
        }
        homeSingleGroups = next
        return result.visible
    }

    private var homePlaybackItems: [MusicCollection]?
    private var homePlaybackRevision = 0

    private var playbackOrderRevision: Int {
        queueOwner?.favorites == true ? listRevision : homePlaybackRevision
    }

    private var playbackAlbumItems: [MusicCollection] {
        queueOwner?.favorites == true ? displayedLovedItems : (homePlaybackItems ?? collections)
    }

    func setHomePlaybackOrder(_ items: [MusicCollection]) {
        let changed = homePlaybackItems?.elementsEqual(items, by: {
            $0.id == $1.id && $0.mixLastModified == $1.mixLastModified
        }) != true
        if let existingPlayer, !demoAudio.active { resolveAppendedAlbum(from: existingPlayer.queue) }
        homePlaybackItems = items
        guard changed else { return }
        homePlaybackRevision &+= 1
        guard queueOwner?.favorites != true else { return }
        nextAlbumMemo = nil
        hasNextKey = ""
        endArmed = false
        guard let existingPlayer, !demoAudio.active else { return }
        if let appended = appendedNext {
            let next = nextAlbumAfterCurrent()
            if appended.id != next?.id || appended.collection.mixLastModified != next?.mixLastModified {
                removeUpcomingEntries(appended.entryIDs, from: existingPlayer.queue)
                appendedNext = nil
            }
        }
        trackAutoNextQueue()
    }
    @Published private(set) var homePageRevision = 0
    /// t600u: albums pinned to the top of home (newest pin first, ≤ maxTopPins), persisted with full item data
    @Published private(set) var topPins: [MusicCollection] = GridScrollProfile.enabled || DemoLibrary.shouldShow ? [] : HomeCache.loadTopPins()
    /// t283 收藏 tab: starred (☆, Apple Music rating "love") albums, newest star first, persisted with full item data
    @Published private(set) var lovedItems: [MusicCollection] = GridScrollProfile.enabled ? Array((GridScrollProfile.collections() ?? []).prefix(30)) : (DemoLibrary.shouldShow ? DemoLibrary.favoriteCollections : HomeCache.loadLoved()) {
        didSet {
            demoLovedIDs = nil
            listRevision &+= 1
        }
    }
    private var demoLovedIDs: Set<String>?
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
    private var subscriptionRevision = 0
    private var subscriptionRefreshRevision = 0
    // Sampled with the isPlaying edge. Only a natural stop lets the detail CD coast.
    private(set) var playbackEndedNaturally = false
    @Published private(set) var isPlaying = false
    @Published private(set) var isPreparing = false {
        didSet {
            if !isPreparing {
                startPendingSkips()
                wakePlaybackWaiters()
            }
        }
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
    private var playbackErrorRequest = 0 {
        didSet { wakePlaybackWaiters() }
    }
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
            let hn = self.queueHasNextEntry == true ||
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
        if let spotify {
            Task {
                do {
                    try await spotify.catalog.api.setPlayMode(m)
                    if spotify.session.isConnected { playMode = m }
                } catch { showSpotifyError(error) }
            }
            return
        }
        playMode = m
        UserDefaults.standard.set(m, forKey: "vinyl.playMode")
        applyPlayMode()
    }
    private func applyPlayMode(deferShuffle: Bool = false) {
        guard !usesSpotify, !isStationQueue else { return }
        player.state.shuffleMode = playMode == 2 && !deferShuffle ? .songs : .off
        player.state.repeatMode = sleep.mode == .album ? MusicPlayer.RepeatMode.none
            : (playMode == 1 ? .one : (autoNextAlbum ? MusicPlayer.RepeatMode.none : .all))
    }
    private var queueHasNextEntry: Bool? {
        if isStationQueue { return true }
        let entries = player.queue.entries
        guard let cur = player.queue.currentEntry, let i = entries.firstIndex(where: { $0.id == cur.id }) else { return nil }
        return i < entries.count - 1
    }
    private static let autoNextAlbumKey = "vinyl.autoNextAlbum"
    /// 未手动改过时：演示资料默认开，连接资料库后默认关。
    private static func resolvedAutoNextAlbum() -> Bool {
        if let stored = UserDefaults.standard.object(forKey: autoNextAlbumKey) as? Bool {
            return stored
        }
        return DemoLibrary.shouldShow
    }
    @Published private(set) var autoNextAlbum: Bool = resolvedAutoNextAlbum()
    /// 仅在用户还没亲自开关过时，跟演示/已连接状态同步默认值。
    private func syncAutoNextAlbumDefault() {
        guard UserDefaults.standard.object(forKey: Self.autoNextAlbumKey) == nil else { return }
        let on = DemoLibrary.shouldShow
        guard autoNextAlbum != on else { return }
        autoNextAlbum = on
        if !on {
            endArmed = false
            removeAutoAppendedAlbum()
        }
        applyPlayMode()
        if on, resumeAutoNextAtQueueEnd() { return }
        if on { trackAutoNextQueue() }
    }
    func setAutoNextAlbum(_ on: Bool) {
        autoNextAlbum = on
        UserDefaults.standard.set(on, forKey: Self.autoNextAlbumKey)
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
    private var playbackPauseRequested = false {
        didSet { if playbackPauseRequested { wakePlaybackWaiters() } }
    }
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
    private var clearedUnauthorizedLibrary = false
    private var nextHomeSource = 0

    private enum RecommendationPage {
        case groups(MusicItemCollection<MusicPersonalRecommendation>)
        case albums(MusicItemCollection<Album>)
        case playlists(MusicItemCollection<Playlist>)
        case stations(MusicItemCollection<Station>)
    }
    private var recommendationPages: [RecommendationPage] = []
    private var recommendationsDue = Date.distantPast
    private static let connectionKey = "appleMusicConnectionRequested"
    var authorized: Bool { usesSpotify || authorization == .authorized || GridScrollProfile.enabled }   // 332: profiling fixture (simulator only)

    private let spotify: SpotifySource?
    var spotifyCatalog: SpotifyCatalog? { spotify?.catalog }
    var usesSpotify: Bool { spotify != nil }
    @Published private(set) var spotifyHomeMessage: String?

    init(spotify session: SpotifySession? = nil) {
        spotify = session.map { SpotifySource(session: $0) }
        if session != nil {
            // Keep service-specific library data and playback state out of the Apple caches.
            collections = []
            lovedItems = []
            topPins = []
            followedArtists = []
            followedReleaseArtistIDs = [:]
            lastPlayedAlbum = nil
            demoBannerVisible = false
            return
        }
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
        guard !usesSpotify else { return }
        emptyAlbumRevision &+= 1
        listRevision &+= 1
        if libraryLoaded {
            rebuildHome()
            HomeCache.save(collections)
            homePageRevision += 1
            return
        }
        let filtered = ConfirmedEmptyAlbums.displayed(collections)
        if filtered.count != collections.count {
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
        if let spotify {
            if !active { spotify.recommendations.stop() }
            if !spotify.session.isConnected { SpotifyArtwork.clear() }
            return
        }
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
        guard !usesSpotify else { return }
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
    func markConnectionRequested() {
        UserDefaults.standard.set(true, forKey: Self.connectionKey)
    }
    /// 343 (user): Apple Music not authorized (declined / not yet asked) → home and 收藏 show the bundled demo albums
    var showingDemo: Bool { collections.first.map(DemoLibrary.isDemo) ?? false }
    /// Automatic preview lasts until the first usable live connection.
    var demoLibraryEnabled: Bool { !usesSpotify && DemoLibrary.shouldShow }

    /// Demo hint bar above the mini player. Stays visible for the whole demo session
    /// (including a cold launch already on demo). Turning demo off hides it; turning
    /// demo on again shows it once more. Hiding never exits demo.
    @Published private(set) var demoBannerVisible = DemoLibrary.shouldShow
    private var demoBannerSessionActive = false
    private var demoBannerHideTask: Task<Void, Never>?

    func beginDemoBannerIfNeeded() {
        guard !usesSpotify else { return }
        demoBannerHideTask?.cancel()
        demoBannerHideTask = nil
        guard DemoLibrary.shouldShow else {
            demoBannerSessionActive = false
            if demoBannerVisible { demoBannerVisible = false }
            return
        }
        demoBannerSessionActive = true
        if !demoBannerVisible { demoBannerVisible = true }
    }
    /// In-memory snapshot of the real on-screen state. Never written to HomeCache / UserDefaults.
    private var demoDisplayStash: DemoDisplayStash?
    private struct DemoDisplayStash {
        var collections, lovedItems, topPins, recentlyPlayed, recommended: [MusicCollection]
        var albums: [Album]
        var playlists: [Playlist]
        var songs: [Song]
        var wasPlaying: Bool
    }

    /// Full display isolation. HomeCache / lovedCollections / pins on disk are not written or cleared.
    private func applyDemoLibraryPreference() {
        syncAutoNextAlbumDefault()
        if DemoLibrary.shouldShow {
            stashRealDisplayIfNeeded()
            if isPlaying, !demoAudio.active { player.pause() }
            collections = DemoLibrary.homeCollections
            lovedItems = DemoLibrary.favoriteCollections
            topPins = []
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
           lovedItems.allSatisfy(DemoLibrary.isDemo),
           !hasCurrentTrack || demoAudio.active {
            // Already on bundled demo (typical unauthorized launch) — still stash empty real lists so a later
            // off-switch can restore cache, not leave demo on screen.
            demoDisplayStash = .init(
                collections: HomeCache.load(), lovedItems: HomeCache.loadLoved(),
                topPins: HomeCache.loadTopPins(),
                recentlyPlayed: [], recommended: [], albums: [], playlists: [], songs: [],
                wasPlaying: false)
            return
        }
        demoDisplayStash = .init(
            collections: collections.filter { !DemoLibrary.isDemo($0) },
            lovedItems: lovedItems.filter { !DemoLibrary.isDemo($0) },
            topPins: topPins,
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
            homePageRevision += 1
            return
        }
        if let s = demoDisplayStash {
            collections = s.collections.isEmpty ? HomeCache.load() : s.collections
            lovedItems = s.lovedItems.isEmpty ? HomeCache.loadLoved() : s.lovedItems
            topPins = s.topPins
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
        }
        homePageRevision += 1
    }

    func reorderLoved(_ items: [MusicCollection]) {
        if usesSpotify {
            if items.allSatisfy({ $0.isSpotify }) { lovedItems = items }
            return
        }
        if DemoLibrary.shouldShow {
            guard items.allSatisfy(DemoLibrary.isDemo) else { return }
            lovedItems = items
            DemoLibrary.favoriteCollections = items
            return
        }
        guard authorized, MusicAuthorization.currentStatus == .authorized,
              !items.contains(where: DemoLibrary.isDemo) else { return }
        // t77u: the displayed cascade omits confirmed-empty albums; splice them back so reorder is not a delete.
        let hiddenLoved = lovedItems.filter { hidden in
            ConfirmedEmptyAlbums.contains(hidden) && !items.contains { Self.sameItem(hidden, $0) }
        }
        let next = items + hiddenLoved
        lovedItems = next
        guard !next.isEmpty else { return }
        HomeCache.saveLoved(next)
    }

    private func clearPlaybackDisplay() {
        playbackEndedNaturally = false
        timeline.setAdvancing(false)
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
        if let spotify { return spotify.nextOffset != nil }
        return authorized && (albumCursor.hasMore || playlistCursor.hasMore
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
    /// Playable personal mixes lead the shelf in Apple's order, then pins and the release timeline.
    @discardableResult
    private func rebuildHome(bypassFreeze: Bool = false) -> Bool {
        if let spotify { displaySpotify(spotify); return true }
        // Keep both automatic and manual preview intact until live content is available.
        if DemoLibrary.shouldShow {
            let changed = publishHomeDisplay(DemoLibrary.homeCollections, loved: DemoLibrary.favoriteCollections)
            scheduleEmptyAlbumVerification()
            return changed
        }
        guard authorized, MusicAuthorization.currentStatus == .authorized else {
            return publishHomeDisplay([], loved: [])
        }
        if homeFrozen && !bypassFreeze { homeDirty = true; return false }
        let libraryAlbums = albums.map { MusicCollection.album($0, catalog: false) }
        let catalog = catalogHome
        let followedArtistIDs = Set(followedArtists.map(\.id))
        let followedReleases = HomeFollowFilter.filterCatalog(newReleases,
            artistIDsByCollection: followedReleaseArtistIDs, followedArtistIDs: followedArtistIDs)
        let pin: [MusicCollection] = pinnedFront.map { [$0] } ?? []
        // Apple Music discovery stays visible alongside followed artists. These
        // collections only feed the home shelf; they never change follow state.
        func isAlbum(_ c: MusicCollection) -> Bool { if case .album = c { return true } else { return false } }
        let recs = Array(recommended.filter(isAlbum).prefix(Self.homeRecsCap))
        let recents = catalog ? HomeOrder.dailyRecents(recentlyPlayed.filter(isAlbum)) : []
        let releases: [MusicCollection] = catalog ? followedReleases : []
        let hidden = hiddenHome
        let merged = HomeFeed.merged(
            groups: [topPins.filter(isAlbum), pin.filter(isAlbum), releases, libraryAlbums, recents, recs],
            identityKeys: { [$0.id] },
            // 每个 Apple Music 条目独立显示；同一个 ID 优先使用资料库记录。
            preferredItems: libraryAlbums
        ).filter { !hidden.contains($0.id) }   // t192u：本地「从首页隐藏」
        // t77u: confirmed-empty albums only (successful zero-track load). Unknown / error stay.
        let mergedVisible = ConfirmedEmptyAlbums.displayed(merged)
        let fresh = HomeOrder.newestFirst(mergedVisible)
        let mixes = catalog ? HomeMixAvailability.displayed(recommended, hidden: hidden) : []
        let changed = publishHomeDisplay(Self.uniqueItems(mixes + topPinsFirst(fresh)))
        scheduleEmptyAlbumVerification()
        return changed
    }

    /// Only a changed shelf needs a new home page revision and disk snapshot.
    /// Favorites-only changes still update the widget.
    private func publishHomeDisplay(_ items: [MusicCollection], loved: [MusicCollection]? = nil) -> Bool {
        let changed = !HomeDisplayIdentity.unchanged(collections, items)
        if changed { collections = items }
        if let loved, !HomeDisplayIdentity.unchanged(lovedItems, loved) {
            lovedItems = loved
        } else if !changed { return false }
        ArtistPileWidgetBridge.schedulePublish(from: self)
        return changed
    }
    /// t600u: pinned albums lead the release timeline in pin order (most recently pinned first)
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

    // MARK: - t600u 置顶（长按菜单，最多 6 个，持久化完整条目以便不在当前列表里也能显示）
    static let maxTopPins = 6
    func isTopPinned(_ c: MusicCollection) -> Bool { topPins.contains { $0.id == c.id } }
    var canTopPin: Bool { topPins.count < Self.maxTopPins }
    func toggleTopPin(_ c: MusicCollection) {
        if let spotify {
            guard c.isSpotify else { return }
            if isTopPinned(c) { topPins.removeAll { $0.id == c.id } }
            else if canTopPin { topPins.insert(c, at: 0) }
            displaySpotify(spotify)
            return
        }
        guard !c.isPersonalRecommendation else { return }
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
            if oldValue != followedArtists {
                followedNameCache = nil
                listRevision &+= 1
            }
        }
    }
    private var followedNameCache: [String: String]?
    var followedArtistNames: [String: String] {
        if let followedNameCache { return followedNameCache }
        let names = followedArtists.reduce(into: [String: String]()) { $0[$1.id] = $1.name }
        followedNameCache = names
        return names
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
    // Collection ID differs between a saved record and its catalog release.
    // Use the same resolved artist for the visible state and the menu action.
    func isFollowing(_ collection: MusicCollection) -> Bool {
        followedArtistForRelease(collection) != nil
    }

    func followCatalogArtistID(for collection: MusicCollection) -> String? {
        followedArtistForRelease(collection)?.id ?? collection.catalogArtistID
    }

    private func followedArtistForRelease(_ collection: MusicCollection) -> FollowedArtist? {
        guard !followedArtists.isEmpty else { return nil }
        if let id = collection.catalogArtistID, !id.isEmpty {
            return followedArtists.first { $0.id == id }
        }
        let owners = collection.searchReleaseIdentityKeys.reduce(into: Set<String>()) { result, key in
            if let ids = followedReleaseArtistIDs[key] { result.formUnion(ids) }
        }
        if let owner = followedArtists.first(where: { owners.contains($0.id) }) { return owner }

        let name = Self.followArtistNameKey(collection.artist)
        guard !name.isEmpty else { return nil }
        if let exact = followedArtists.first(where: { Self.followArtistNameKey($0.name) == name }) {
            return exact
        }
        guard !collection.searchHasMultipleArtists,
              let ids = releaseArtistAliases()[name], ids.count == 1 else { return nil }
        return followedArtists.first { ids.contains($0.id) }
    }

    private var followAliasCache: (revision: Int, aliases: [String: Set<String>])?

    /// Infer bilingual credits from linked releases before the shelf removes duplicates.
    /// Reuse search's collaboration exclusions. A shared alias must resolve to one artist.
    private func releaseArtistAliases() -> [String: Set<String>] {
        if let cache = followAliasCache, cache.revision == listRevision { return cache.aliases }
        let names = followedArtists.reduce(into: [String: String]()) { $0[$1.id] = $1.name }
        let solo = (collections + lovedItems).filter { !$0.searchHasMultipleArtists }
        let groups = SearchSoloAlbums.artistAliases(in: solo, query: "",
            followedArtistNames: names, artistIDsByCollection: followedReleaseArtistIDs)
        var idsByGroup = [String: Set<String>]()
        for artist in followedArtists {
            let key = Self.followArtistNameKey(artist.name)
            if let group = groups[key] { idsByGroup[group, default: []].insert(artist.id) }
        }
        let aliases = groups.compactMapValues { idsByGroup[$0] }
        followAliasCache = (listRevision, aliases)
        return aliases
    }

    nonisolated private static func followArtistNameKey(_ raw: String) -> String {
        enum ArtistNames {
            static let cache: NSCache<NSString, NSString> = {
                let cache = NSCache<NSString, NSString>()
                cache.countLimit = 512
                return cache
            }()
        }
        let key = raw as NSString
        if let hit = ArtistNames.cache.object(forKey: key) { return hit as String }
        let simplified = raw.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? raw
        let result = simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                        locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        ArtistNames.cache.setObject(result as NSString, forKey: key)
        return result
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
        guard !usesSpotify else { return }
        if isFollowing(artistName, catalogArtistID: catalogArtistID) {
            guard !followOnly else { return }
            followedArtists.removeAll {
                if let catalogArtistID, !catalogArtistID.isEmpty { return $0.id == catalogArtistID }
                return Self.followArtistNameKey($0.name) == Self.followArtistNameKey(artistName)
            }
            saveFollowed()
            actionFeedback.show(L("已取消关注"))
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
        actionFeedback.show(L("关注成功"))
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
        guard !usesSpotify else { return }
        let refreshToken = UUID()
        followedHomeRefreshTokens.insert(refreshToken)
        isRefreshingFollowedHome = true
        defer {
            followedHomeRefreshTokens.remove(refreshToken)
            isRefreshingFollowedHome = !followedHomeRefreshTokens.isEmpty
        }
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
        if let spotify {
            guard c.isSpotify else { return }
            spotify.items = Self.uniqueItems([c] + spotify.items)
            displaySpotify(spotify)
            return
        }
        pinnedFront = c
        rebuildHome()
        PinLog.write("pinToHome \(c.title) → index=\(collections.firstIndex(where: { $0.id == c.id }).map(String.init) ?? "nil")")
    }

    /// t477u: a song played from search → its album is retained in the chronological home feed.
    @discardableResult
    func pinAlbumToFront(of song: Song, fromCatalog: Bool) async -> MusicCollection? {
        if let spotify {
            let entry = spotify.catalog.collection(for: song)
            if let entry { pinToFront(entry) }
            return entry
        }
        let request = playbackErrorRequest
        // t478u: library songs often come back without the albums relationship → fall back to the home / library
        // album with the same title, then a catalog album search.
        var entry: MusicCollection?
        if let album = (try? await song.with([.albums]))?.albums?.first { entry = .album(album, catalog: fromCatalog) }
        if entry == nil, let title = song.albumTitle, !title.isEmpty {
            func same(_ a: Album) -> Bool {
                a.title.caseInsensitiveCompare(title) == .orderedSame &&
                    a.artistName.caseInsensitiveCompare(song.artistName) == .orderedSame
            }
            entry = collections.first { if case let .album(a, _) = $0 { return same(a) }; return false }
            if entry == nil, let a = albums.first(where: same) { entry = .album(a, catalog: false) }
            if entry == nil {
                var req = MusicCatalogSearchRequest(term: "\(title) \(song.artistName)", types: [Album.self])
                req.limit = 5
                if let r = try? await req.response(), let a = r.albums.first(where: same) {
                    entry = .album(a, catalog: true)
                }
            }
        }
        PinLog.write("pin song=\(song.title) albumTitle=\(song.albumTitle ?? "nil") fromCatalog=\(fromCatalog) → \(entry?.title ?? "nil")")
        guard let entry, request == playbackErrorRequest, !Task.isCancelled else { return nil }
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

    /// The confirmed queue owner, including grouped singles and appended albums.
    /// A pending request or an unrelated system entry cannot move the lyric reader.
    var currentQueueCollection: MusicCollection? {
        guard let owner = queueOwnerCollection, owner.id == queueOwner?.id else { return nil }
        if owner.isStation { return isStationQueue ? owner : nil }
        if let currentSongID {
            if queueOwnerSongIDs.contains(currentSongID) ||
                currentSongCatalogID.map(queueOwnerSongIDs.contains) == true { return owner }
        }
        // MusicKit may expose the queue entry before its library/catalog Song.
        guard !demoAudio.active, let entryID = currentCatalogID?.rawValue,
              queueOwnerEntryIDs.contains(entryID) else { return nil }
        return owner
    }

    var currentQueueAlbumID: String? { currentQueueCollection?.id }

    /// A playlist entry may not have loaded its album relationship. Resolve it
    /// without replacing the playlist queue, and discard late song responses.
    func loadQueueSongAlbum() async {
        guard !usesSpotify else { return }
        guard authorized, let owner = currentQueueCollection, let song = currentSong,
              song.albums?.first == nil, !DemoLibrary.isDemo(song) else { return }
        if case .album = owner { return }
        if owner.isPersonalMix { return }
        guard let resolved = try? await song.with([.albums]), resolved.albums?.first != nil,
              !Task.isCancelled, authorized, currentSongID == song.id,
              currentQueueCollection?.id == owner.id else { return }
        currentSong = resolved
    }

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

    static let crossfadeSeconds: TimeInterval = 6
    private func applyCrossfade() {
        guard existingPlayer != nil else { return }
        if #available(iOS 18.0, *) {
            // 299: explicit 6s (the system default overlap was barely audible)
            existingPlayer?.transition = crossfadeEnabled ? .crossfade(duration: Self.crossfadeSeconds) : .none
            ZoomLog.log("CROSSFADE transition=\(crossfadeEnabled ? "crossfade \(Int(Self.crossfadeSeconds))s" : "none")")
        }
    }

    private enum AppleAccessError: Error { case noPlayableLibrary }

    /// Check access without starting the Apple player or observers while Spotify is still active.
    static func prepareConnection() async throws -> Bool {
        let current = MusicAuthorization.currentStatus
        let status = current == .notDetermined ? await MusicAuthorization.request() : current
        guard status == .authorized else { return false }
        if (try? await MusicSubscription.current.canPlayCatalogContent) != true {
            try Task.checkCancellation()
            var request = MusicLibraryRequest<Album>()
            request.limit = 1
            let page = try await request.response()
            guard !page.items.isEmpty else { throw AppleAccessError.noPlayableLibrary }
        }
        try Task.checkCancellation()
        guard MusicAuthorization.currentStatus == .authorized else { return false }
        UserDefaults.standard.set(true, forKey: connectionKey)
        return true
    }

    func connect() async {
        guard !usesSpotify else { return }
        guard !isConnecting else { return }
        isConnecting = true
        defer { isConnecting = false }
        UserDefaults.standard.set(true, forKey: Self.connectionKey)
        authorization = await MusicAuthorization.request()
        await refreshAccess()
    }

    private func applySubscription(_ subscription: MusicSubscription) {
        subscriptionRevision &+= 1
        if canPlayCatalog != subscription.canPlayCatalogContent { canPlayCatalog = subscription.canPlayCatalogContent }
        if canBecomeSubscriber != subscription.canBecomeSubscriber { canBecomeSubscriber = subscription.canBecomeSubscriber }
        if !subscriptionKnown { subscriptionKnown = true }
        reconcileDemoForCatalogPlayability()
    }

    private func resetSubscriptionState() {
        subscriptionRevision &+= 1
        subscriptionRefreshRevision &+= 1
        canPlayCatalog = false
        canBecomeSubscriber = false
        subscriptionKnown = false
        reconcileDemoForCatalogPlayability()
    }

    /// Without a paid membership, automatic preview stays available so home is not an empty follow list.
    private func reconcileDemoForCatalogPlayability() {
        let before = DemoLibrary.shouldShow
        DemoLibrary.updateCatalogPlayability(subscriptionKnown ? canPlayCatalog : nil)
        guard DemoLibrary.shouldShow != before else { return }
        applyDemoLibraryPreference()
        beginDemoBannerIfNeeded()
    }

    var accessPrompt: MusicAccessPromptPolicy.Kind? {
        guard !usesSpotify else { return nil }
        return MusicAccessPromptPolicy.kind(authorization: authorization, showingDemo: showingDemo,
            subscriptionKnown: subscriptionKnown, canPlayCatalog: canPlayCatalog,
            canBecomeSubscriber: canBecomeSubscriber)
    }

    /// True when there is no membership and bundled preview is not on — freeze play / next.
    var freezesTransportWithoutMembership: Bool {
        freezesCatalogSearchWithoutMembership && !showingDemo
    }

    /// Catalog search is useless without membership; hide the bottom search button so the mini bar can expand.
    var freezesCatalogSearchWithoutMembership: Bool {
        accessPrompt == .noSubscription
    }

    /// An older foreground/play check cannot replace a newer system update.
    func refreshSubscription() async throws {
        guard !usesSpotify else { return }
        let generation = accessGeneration
        guard canApply(generation) else { return }
        subscriptionRefreshRevision &+= 1
        let request = subscriptionRefreshRevision
        let revision = subscriptionRevision
        do {
            let subscription = try await MusicSubscription.current
            guard canApply(generation), request == subscriptionRefreshRevision,
                  revision == subscriptionRevision else { return }
            applySubscription(subscription)
        } catch {
            guard canApply(generation), request == subscriptionRefreshRevision,
                  revision == subscriptionRevision else { return }
            // A network error does not change the system's last known entitlement.
            throw error
        }
    }

    /// Runs at the active app root, including while the prompt itself is absent.
    func observeSubscription() async {
        guard !usesSpotify else { return }
        for await subscription in MusicSubscription.subscriptionUpdates {
            guard !Task.isCancelled else { return }
            guard authorized, connectionRequested, MusicAuthorization.currentStatus == .authorized else { continue }
            applySubscription(subscription)
        }
    }

    /// Recheck on returning from Settings; discard personal data after revocation.
    func refreshAccess() async {
        guard !usesSpotify else { return }
        // A first launch is just onboarding. Once the user has requested a
        // connection, always consult the system again; this flag is not consent.
        guard connectionRequested else { return }
        let previousAuthorization = authorization
        let currentAuthorization = MusicAuthorization.currentStatus
        if currentAuthorization != previousAuthorization { authorization = currentAuthorization }
        DemoPresentationPolicy.recordAuthorization(isAuthorized: authorized)
        guard authorized else {
            guard !clearedUnauthorizedLibrary else { return }
            clearedUnauthorizedLibrary = true
            accessGeneration += 1
            let generation = accessGeneration
            ArtistPileWidgetBridge.clearOnAuthorizationLoss()
            clearPlaybackMemory()
            resetSubscriptionState()
            playbackPauseRequested = true
            cancelPendingSkips()
            parkedSleepEntries = nil
            sleepManualBoundary = nil
            invalidatePlaybackQueue()
            await TrackPrefetch.shared.reset()
            guard generation == accessGeneration, !authorized else { return }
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
            lovedItems = GridScrollProfile.enabled ? [] : (DemoLibrary.shouldShow ? DemoLibrary.favoriteCollections : [])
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
        clearedUnauthorizedLibrary = false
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
        let reloadLibrary = !libraryLoaded, reloadRecs = recommended.isEmpty || Date() >= recommendationsDue
        await Task { await self.refreshHome(reloadLibrary: reloadLibrary, reloadRecommendations: reloadRecs) }.value
    }

    func refreshHome(reloadLibrary: Bool = true, reloadRecommendations: Bool = true) async {
        if let spotify { await loadSpotify(spotify, offset: nil); return }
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
        syncAutoNextAlbumDefault()
        if wasPreview, !DemoLibrary.shouldShow {
            lovedItems = HomeCache.loadLoved()
            topPins = HomeCache.loadTopPins()
            demoDisplayStash = nil
            if demoAudio.active {
                demoAudio.stop()
                demoUnavailable = false
                clearPlaybackDisplay()
            }
        }
        nextHomeSource = 0
        if catalog && reloadRecommendations { refreshLovedMixes() }
        let firstHomeLoad = !homeLoadedOnce
        let displayChanged = rebuildHome()
        beginDemoBannerIfNeeded()
        homeLoadedOnce = true
        if catalog {
            // A followed-only shelf can still be empty between these two requests.
            // Mark it busy before isLoading clears, even if the task starts next frame.
            if !followedArtists.isEmpty { isRefreshingFollowedHome = true }
            Task { await refreshNewReleases() }
        }
        // Keep subscription / library / recently-played fetches. Only skip
        // the page revision and disk rewrite when the visible shelf is identical.
        if firstHomeLoad || displayChanged {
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
                print("[Side.A] MusicRecentlyPlayedContainerRequest attempt \(attempt + 1) failed: \(String(reflecting: error))")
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
            items += recommendedStations(group.stations)
            if group.albums.hasNextBatch { pages.append(.albums(group.albums)) }
            if group.playlists.hasNextBatch { pages.append(.playlists(group.playlists)) }
            if group.stations.hasNextBatch { pages.append(.stations(group.stations)) }
        }
        if groups.hasNextBatch { pages.insert(.groups(groups), at: 0) }
        return (items, pages)
    }

    /// Only Apple's personal recommendations supply stations. Names vary by listener and language.
    private func recommendedStations(_ stations: MusicItemCollection<Station>) -> [MusicCollection] {
        stations.compactMap { station in
            guard !station.isLive, station.playParameters != nil else { return nil }
            return .station(station)
        }
    }

    /// Only a complete negative lookup can hide a previously playable mix. Check
    /// tracks concurrently, then commit once under the same account generation.
    private func verifyHomeMixes(_ items: [MusicCollection], generation: Int) async {
        let mixes = Self.uniqueItems(items.filter(\.isPersonalMix))
        guard !mixes.isEmpty, canApply(generation) else { return }
        let results = await withTaskGroup(of: (Int, Bool?).self) { group in
            for (index, mix) in mixes.enumerated() {
                group.addTask { (index, try? await mix.hasPlayableMixSong()) }
            }
            var results: [(MusicCollection, Bool)] = []
            for await (index, playable) in group {
                if let playable { results.append((mixes[index], playable)) }
            }
            return results
        }
        guard canApply(generation) else { return }
        HomeMixAvailability.record(results)
        if results.count != mixes.count || results.contains(where: { !$0.1 }) {
            recommendationsDue = min(recommendationsDue, Date().addingTimeInterval(15 * 60))
        }
    }

    /// Refresh saved mixes and station artwork without moving favorites.
    private func refreshLovedMixes() {
        guard !DemoLibrary.shouldShow, lovedItems.contains(where: \.isPersonalRecommendation) else { return }
        var updated = lovedItems
        var changed = false
        for (index, item) in lovedItems.enumerated() where item.isPersonalRecommendation {
            guard let mix = recommended.first(where: { $0.isPersonalRecommendation && $0.id == item.id }),
                  HomeDisplayIdentity.key(item) != HomeDisplayIdentity.key(mix) else { continue }
            updated[index] = mix
            changed = true
        }
        if changed {
            lovedItems = updated
            HomeCache.saveLoved(updated)
        }
    }

    /// 先取个性化推荐（专辑、歌单和电台，各个 ID 独立保留）；失败或为空时退回当前地区的排行榜。
    private func loadRecommendations(generation: Int) async {
        guard canApply(generation) else { return }
        var fallbackMixes = collections.filter(\.isPersonalMix)
        do {
            var request = MusicPersonalRecommendationsRequest()
            request.limit = 12
            let response = try await request.response()
            guard canApply(generation) else { return }
            let content = recommendationContent(response.recommendations)
            if !content.items.isEmpty || !content.pages.isEmpty {
                let now = Date()
                let next = response.recommendations.compactMap(\.nextRefreshDate).filter { $0 > now }.min()
                recommendationsDue = min(next ?? .distantFuture, now.addingTimeInterval(86_400))
                await verifyHomeMixes(content.items, generation: generation)
                guard canApply(generation) else { return }
                recommended = HomeFeed.merged(groups: [content.items], identityKeys: { [$0.id] })
                recommendationPages = content.pages
                recommendationSource = "MusicPersonalRecommendationsRequest"
                return
            }
            // A successful empty response supersedes last refresh's recommendations.
            recommended = []
            recommendationPages = []
            fallbackMixes = []
        } catch is CancellationError { return
        } catch { /* 无订阅 / 无推荐：退回排行榜 */ }
        guard canApply(generation) else { return }
        // A temporary outage shouldn't replace a working personal shelf with the charts.
        recommendationsDue = Date().addingTimeInterval(15 * 60)
        if recommended.contains(where: \.isPersonalRecommendation) { return }
        if !fallbackMixes.isEmpty { recommended = fallbackMixes }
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
            await verifyHomeMixes(items, generation: generation)
            guard canApply(generation) else { return }
            recommended = HomeFeed.merged(groups: [fallbackMixes, items], identityKeys: { [$0.id] })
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
            let (albumQuery, playlistQuery, songQuery) = (albumRequest, playlistRequest, songRequest)
            async let albumPage = albumQuery.response()
            async let playlistPage = playlistQuery.response()
            async let songPage = songQuery.response()
            let albumResponse = try await albumPage
            let playlistResponse = try await playlistPage
            let songResponse = try? await songPage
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
            let pageRemaining = !libraryLoaded
            libraryLoaded = true
            // 首次载入资料库时继续翻页，合并后再发布首页。
            if pageRemaining {
                var seenAlbumIDs = Set(albums.map(\.id))
                var extraPages = 0
                while albumCursor.hasMore, canApply(generation), extraPages < 20 {
                    var more = MusicLibraryRequest<Album>()
                    more.limit = pageSize
                    more.offset = albumCursor.offset
                    more.sort(by: \.libraryAddedDate, ascending: false)
                    let items = try await more.response().items
                    guard canApply(generation) else { return }
                    let newAlbums = items.filter { seenAlbumIDs.insert($0.id).inserted }
                    if !newAlbums.isEmpty { albums.append(contentsOf: newAlbums) }
                    albumCursor.consume(items.count)
                    extraPages += 1
                    if items.isEmpty { break }
                }
            }
        } catch is CancellationError {
        } catch {
            if canApply(generation) { report(error, action: L("读取资料库失败")) }
        }
    }

    /// 每次轮流取一个来源的一页，歌曲或重复页不会让网格底部的加载触发器停住。
    func loadMoreHome() async {
        if let spotify {
            if let next = spotify.nextOffset { await loadSpotify(spotify, offset: next) }
            return
        }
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
            let changed = rebuildHome()
            if source == 2, changed, collections.contains(where: \.isPersonalRecommendation) {
                refreshLovedMixes()
                HomeCache.save(collections)
            }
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
        case .stations(let stations):
            if let next = try await stations.nextBatch(limit: pageSize) {
                items = recommendedStations(next)
                if next.hasNextBatch { pages.append(.stations(next)) }
            }
        }
        await verifyHomeMixes(items, generation: generation)
        guard canApply(generation) else { return }
        recommendationPages.removeFirst()
        recommendationPages += pages
        recommended = HomeFeed.merged(groups: [recommended, items], identityKeys: { [$0.id] })
    }

    private func isQueuePreparationFailure(_ error: Error, requiringTimeout: Bool = false) -> Bool {
        guard !MusicRequestFailure.isCancellation(error) else { return false }
        var nsError = error as NSError
        for _ in 0..<4 {
            if nsError.domain == "MPMusicPlayerControllerErrorDomain" && nsError.code == 6 {
                guard requiringTimeout else { return true }
                let cause = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
                return cause?.domain == nsError.domain && cause?.code == 9
            }
            guard let nested = nsError.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            nsError = nested
        }
        return false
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
        // MusicKit can return from play() before exposing all entries. Never
        // infer a song from its index. Recheck unresolved entries on the next tap.
        var entries: [MusicItemID: MusicKit.MusicPlayer.Queue.Entry]?

        mutating func resolve(_ snapshot: [MusicKit.MusicPlayer.Queue.Entry]) {
            guard snapshot.count == songIDs.count else { return }
            for (id, entry) in zip(songIDs, snapshot) {
                let resolved: MusicItemID?
                if case .song(let song)? = entry.item { resolved = song.id }
                else { resolved = (entry.transientItem as? Song)?.id }
                guard resolved == id else { return }
            }
            entries = Dictionary(uniqueKeysWithValues: zip(songIDs, snapshot))
        }

        func matchesPrefix(_ ids: [MusicKit.MusicPlayer.Queue.Entry.ID]) -> Bool {
            guard let entries, ids.count >= songIDs.count else { return false }
            return zip(songIDs, ids).allSatisfy { entries[$0.0]?.id == $0.1 }
        }
    }
    private var playbackQueueContext = PlaybackQueueContext(fromCatalog: false, collectionID: nil, favorites: false)
    private var preparedQueue: PreparedPlaybackQueue?
    private var queueGeneration = 0
    // MusicKit populates a station's tracks as it plays. No fixed set of
    // song or entry IDs can describe ownership across the next track.
    private var stationQueueGeneration: Int?
    private var isStationQueue: Bool { stationQueueGeneration == queueGeneration }

    private func invalidatePlaybackQueue() {
        queueGeneration &+= 1
        preparedQueue = nil
    }

    private func rememberPreparedQueue(_ songs: [Song]) {
        let queue = player.queue
        let songIDs = songs.map(\.id)
        guard Set(songIDs).count == songIDs.count else { return }
        var candidate = PreparedPlaybackQueue(identity: ObjectIdentifier(queue), context: playbackQueueContext,
                                              songIDs: songIDs)
        if player.isPreparedToPlay {
            candidate.resolve(Array(queue.entries))
            if let entries = candidate.entries { queueOwnerEntryIDs = Set(entries.values.map(\.id)) }
        }
        preparedQueue = candidate
    }

    private func reusePlaybackQueue(_ songs: [Song], startingAt song: Song, context: PlaybackQueueContext) async throws -> Bool {
        guard playMode != 2, var candidate = preparedQueue, candidate.context == context,
              candidate.songIDs.elementsEqual(songs.lazy.map(\.id)),
              player.isPreparedToPlay, player.state.shuffleMode != .songs,
              candidate.identity == ObjectIdentifier(player.queue) else { return false }
        if candidate.entries == nil {
            candidate.resolve(Array(player.queue.entries))
            guard let entries = candidate.entries else { return false }
            queueOwnerEntryIDs = Set(entries.values.map(\.id))
            preparedQueue = candidate
        }
        // MusicKit can replace entries without changing the queue object.
        // Never select a cached entry that is no longer in the live queue.
        guard let id = candidate.entries?[song.id]?.id,
              let entry = player.queue.entries.first(where: { $0.id == id }) else { return false }
        let replacing = player.state.playbackStatus == .playing
        endArmed = false
        if player.queue.currentEntry?.id == entry.id {
            player.restartCurrentEntry()
        } else {
            player.queue.currentEntry = entry
        }
        try await playSubmittedSong(song, replacingPlayback: replacing)
        return true
    }

    /// Keep the normal path to one play() call. Some failures arrive just before
    /// MusicKit publishes the selected entry. Only wait on the error path.
    private func playSubmittedSong(_ song: Song, prepareFirst: Bool = false,
                                   replacingPlayback: Bool = false) async throws {
        let request = playbackErrorRequest
        let generation = queueGeneration
        let access = accessGeneration
        let queue = player.queue
        func stillCurrent() -> Bool {
            generation == queueGeneration && canApply(access) && isCurrentPlaybackRequest(request)
                && player.queue === queue
        }
        do {
            if prepareFirst {
                try await player.prepareToPlay()
                guard stillCurrent(), player.state.playbackStatus != .interrupted else { throw CancellationError() }
            }
            try await player.play()
        } catch {
            guard !MusicRequestFailure.isCancellation(error) else { throw error }
            let timedOut = isQueuePreparationFailure(error, requiringTimeout: true)
            let checks = timedOut ? 14 : 4
            for step in 0...checks {
                guard stillCurrent() else { throw CancellationError() }
                if player.state.playbackStatus == .interrupted { throw error }
                if playbackAlreadyStarted(songID: song.id, target: song, requirePrepared: replacingPlayback || timedOut) { return }
                if step < checks { try await Task.sleep(for: .milliseconds(35)) }
            }
            throw error
        }
    }

    /// On a queue preparation timeout, prepare just the requested track. Keep
    /// its live entry when restoring both sides of the album before playback.
    private func prepareTimedOutQueue(_ queue: ApplicationMusicPlayer.Queue, songs: [Song],
                                      startingAt song: Song) async throws -> Set<MusicKit.MusicPlayer.Queue.Entry.ID> {
        enum RecoveryError: Error { case unexpectedEntry }
        let request = playbackErrorRequest, generation = queueGeneration, access = accessGeneration
        var failure: Error?
        do { try await player.prepareToPlay() }
        catch {
            if MusicRequestFailure.isCancellation(error) { throw error }
            failure = error
        }
        // A remote timeout can be delivered before the readiness notification.
        // prepareToPlay alone does not start audio. Accept late readiness only
        // on the owned single-song queue, never on an unrelated player error.
        let timedOut = failure.map { isQueuePreparationFailure($0, requiringTimeout: true) } ?? false
        let checks = timedOut ? 14 : 4
        for attempt in 0...checks {
            guard isCurrentPlaybackRequest(request), canApply(access), generation == queueGeneration,
                  player.queue === queue, player.state.playbackStatus != .interrupted else { throw CancellationError() }
            if player.isPreparedToPlay, let current = queue.currentEntry,
               matchesPlaybackEntry(current, songID: song.id, target: song),
               failure == nil || timedOut || player.state.playbackStatus == .playing {
                var entries = queue.entries
                guard entries.count == 1, entries.first?.id == current.id,
                      let index = songs.firstIndex(where: { $0.id == song.id }) else { throw RecoveryError.unexpectedEntry }
                if songs.count > 1 {
                    entries.insert(contentsOf: songs[..<index].map { MusicKit.MusicPlayer.Queue.Entry($0) }, at: entries.startIndex)
                    entries.append(contentsOf: songs.dropFirst(index + 1).map { MusicKit.MusicPlayer.Queue.Entry($0) })
                    queue.entries = entries
                    let restored = queue.entries
                    guard restored.elementsEqual(entries, by: { $0.id == $1.id }) else { throw RecoveryError.unexpectedEntry }
                    // Some queue updates select the first entry. Correct that
                    // only before playback and only with the original exact ID.
                    if queue.currentEntry?.id != current.id {
                        guard player.state.playbackStatus != .playing else { throw RecoveryError.unexpectedEntry }
                        queue.currentEntry = restored[index]
                        guard queue.currentEntry?.id == current.id else { throw RecoveryError.unexpectedEntry }
                    }
                }
                return Set(entries.map(\.id))
            }
            if attempt < checks { try await Task.sleep(for: .milliseconds(35)) }
        }
        throw failure ?? RecoveryError.unexpectedEntry
    }

    private func startPlaybackQueue(_ songs: [Song], startingAt song: Song, prepareFirst: Bool = false,
                                    timedOut: Bool = false) async throws {
        invalidatePlaybackQueue()
        let generation = queueGeneration
        let request = playbackErrorRequest
        applyCrossfade()
        // Snapshot ownership on the detached queue. Reading the live player's
        // entries immediately after assignment can stall submission on the main actor.
        // Album cover taps start at the first playable song. Avoid a redundant
        // explicit start descriptor when replacing an already playing album.
        let initial = timedOut ? [song] : songs
        let submitted = ApplicationMusicPlayer.Queue(for: initial, startingAt: initial.first?.id == song.id ? nil : song)
        var entryIDs = Set(submitted.entries.map(\.id))
        // MusicKit can reject an explicit startingAt while shuffling a new
        // multi-track queue (error 6, unexpected start item). Keep the full
        // album in order until play() accepts the selected song.
        let deferShuffle = (songs.count > 1 || timedOut) && playMode == 2
        if deferShuffle && player.state.shuffleMode == .songs { player.state.shuffleMode = .off }
        let replacingPlayback = player.state.playbackStatus == .playing
        player.queue = submitted
        // Restore entries on the queue the player actually adopted, even if
        // MusicKit copied the single-track queue during assignment.
        let activeQueue = player.queue
        appendedNext = nil
        parkedSleepEntries = nil
        sleepManualBoundary = nil
        sleepAlbumSawPlayback = false
        applyPlayMode(deferShuffle: deferShuffle)
        endArmed = false
        do {
            if timedOut {
                entryIDs = try await prepareTimedOutQueue(activeQueue, songs: songs, startingAt: song)
            }
            if !timedOut || !playbackAlreadyStarted(songID: song.id, target: song, requirePrepared: true) {
                try await playSubmittedSong(song, prepareFirst: prepareFirst && !timedOut, replacingPlayback: replacingPlayback)
            }
        } catch {
            // The old album can only own its own queue. A failed replacement
            // left in the player must not auto-append tracks from that album.
            if generation == queueGeneration, player.queue === activeQueue,
               player.state.playbackStatus != .playing {
                queueOwner = nil
                queueOwnerCollection = nil
                queueOwnerSongIDs.removeAll()
                queueOwnerEntryIDs.removeAll()
            }
            throw error
        }
        guard generation == queueGeneration, authorized, player.queue === activeQueue else { throw CancellationError() }
        // The caller still handles a pause issued during play(). A superseded
        // request must not publish its entries or shuffle its replacement.
        guard isCurrentPlaybackRequest(request) else { return }
        queueOwnerEntryIDs = entryIDs
        rememberPreparedQueue(songs)
        if deferShuffle && playMode == 2 { player.state.shuffleMode = .songs }
    }

    private func retryQueuePreparation(_ songs: [Song], startingAt song: Song, timedOut: Bool = false) async throws {
        let request = playbackErrorRequest
        let generation = queueGeneration
        let access = accessGeneration
        guard isCurrentPlaybackRequest(request), canApply(access),
              player.state.playbackStatus != .interrupted else { throw CancellationError() }
        // The first play can time out while its queue finishes preparing.
        // Don't throw away a ready album and start a second preparation.
        let queue = player.queue
        if timedOut, player.isPreparedToPlay, let current = queue.currentEntry,
           let index = songs.firstIndex(where: { $0.id == song.id }) {
            let entries = Array(queue.entries)
            if entries.count == songs.count, entries[index].id == current.id,
               zip(entries, songs).allSatisfy({ matchesPlaybackEntry($0, songID: $1.id, target: $1) }) {
                if player.state.playbackStatus != .playing {
                    try await playSubmittedSong(song, replacingPlayback: true)
                }
                guard generation == queueGeneration, canApply(access), player.queue === queue else { throw CancellationError() }
                guard isCurrentPlaybackRequest(request) else { return }
                queueOwnerEntryIDs = Set(entries.map(\.id))
                rememberPreparedQueue(songs)
                applyPlayMode()
                return
            }
        }
        player.stop()
        // stop() may still be draining the old album. Never revive a paused,
        // superseded or interrupted request while waiting for that transition.
        for _ in 0..<5 {
            try await Task.sleep(for: .milliseconds(30))
            guard isCurrentPlaybackRequest(request), canApply(access), generation == queueGeneration,
                  player.state.playbackStatus != .interrupted else { throw CancellationError() }
            if player.state.playbackStatus != .playing { break }
        }
        try PlaybackAudioSession.activate()
        try await startPlaybackQueue(songs, startingAt: song, prepareFirst: true, timedOut: timedOut)
    }

    /// Submit the station itself, leaving selection and replenishment to MusicKit.
    func playStation(_ collection: MusicCollection, request: Int? = nil) async {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        guard case .station(let station) = collection, !usesSpotify, authorized,
              await waitForPlaybackRequest(request) else {
            if request == playbackErrorRequest { finishPlaybackFeedback(accepted: false) }
            return
        }
        if currentQueueCollection?.id == collection.id, hasCurrentTrack {
            await togglePlayback(request: request)
            return
        }
        let access = accessGeneration
        var accepted = false
        isPreparing = true
        defer {
            isPreparing = false
            if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) }
            else { syncPlayback() }
        }
        var activatingAudio = false
        do {
            if !subscriptionKnown || !canPlayCatalog { try await refreshSubscription() }
            guard canApply(access), isCurrentPlaybackRequest(request) else { return }
            guard canPlayCatalog else {
                errorMessage = L("播放 Apple Music 曲库歌曲需要有效订阅。你仍可尝试播放资料库中的已购音乐。")
                return
            }
            guard station.playParameters != nil else {
                errorMessage = L("播放失败")
                return
            }
            activatingAudio = true
            try PlaybackAudioSession.activate(alreadyPlaying: player.state.playbackStatus == .playing)
            activatingAudio = false
            if demoAudio.active { demoAudio.stop(); demoUnavailable = false }
            playbackDisplayDismissed = false
            invalidatePlaybackQueue()
            let generation = queueGeneration
            stationQueueGeneration = generation
            queueOwner = nil
            queueOwnerCollection = nil
            queueOwnerSongIDs.removeAll()
            queueOwnerEntryIDs.removeAll()
            appendedNext = nil
            endArmed = false
            parkedSleepEntries = nil
            sleepManualBoundary = nil
            if sleep.mode == .album { sleep.cancel() }
            player.state.shuffleMode = .off
            player.state.repeatMode = MusicPlayer.RepeatMode.none
            player.queue = ApplicationMusicPlayer.Queue(for: [station])
            let activeQueue = player.queue
            try await player.play()
            guard generation == queueGeneration, player.queue === activeQueue else { return }
            if playbackPauseRequested { player.pause() }
            // A pause or a pending skip may supersede the tap while play()
            // is in flight. The accepted queue still belongs to the station.
            guard canApply(access),
                  isCurrentPlaybackRequest(request) || playbackPauseRequested || !pendingSkips.isEmpty else { return }
            queueOwner = (collection.id, collection.title, false)
            queueOwnerCollection = collection
            clearPlaybackMemory()
            hasNextKey = ""
            if !hasNextTrack { hasNextTrack = true }
            accepted = isCurrentPlaybackRequest(request)
        } catch {
            guard canApply(access), isCurrentPlaybackRequest(request),
                  !MusicRequestFailure.isCancellation(error) else { return }
            PlaybackFailureLog.record(error, stage: activatingAudio ? "audioSession" : "station")
            reportPlaybackFailure(error, action: L("播放失败"), songID: nil,
                                  request: request, activatingAudio: activatingAudio)
        }
    }

    @discardableResult
    func play(_ song: Song, in songs: [Song], fromCatalog: Bool, collection: MusicCollection? = nil,
              favoritesContext: Bool? = nil, tappedAt: TimeInterval? = nil, request: Int? = nil) async -> Bool {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        var accepted = false
        defer { if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) } }
        guard await waitForPlaybackRequest(request) else { return false }
        if let spotify {
            guard let action = spotify.catalog.action(for: song, in: collection) else { return false }
            accepted = await runSpotify(action, owner: collection, request: request)
            return accepted
        }
        // 343: a bundled demo track → AVPlayer (works without Apple Music authorization)
        if DemoLibrary.isDemo(song) {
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
            syncPlayback()
            return accepted
        }
        guard authorized, !isPreparing else { return false }
        let performance = PlaybackPerformance.begin(songID: song.id.rawValue, tappedAt: tappedAt)
        defer { PlaybackPerformance.mark(performance, stage: accepted ? "apiAccepted" : "notAccepted") }
        let errorRequest = request
        let generation = accessGeneration
        if demoAudio.active { demoAudio.stop(); demoUnavailable = false }   // 343: real playback replaces a demo track
        // Detail and home pass all display rows, including region-locked ones.
        // Use the same playable sequence for ownership, reuse and retries.
        let playableSongs = songs.filter { $0.playParameters != nil }
        guard song.playParameters != nil else {
            errorMessage = L("这首歌曲当前无法播放，可能尚未在你的地区上架。")
            return false
        }
        // A lyric tap can refer to a recording outside the displayed album.
        // Never submit startingAt for an item absent from the queue.
        let songs = playableSongs.contains(where: { $0.id == song.id }) ? playableSongs : [song]
        playbackDisplayDismissed = false
        playbackPauseRequested = false
        isPreparing = true
        defer {
            isPreparing = false
            // The request owner syncs in finishPlaybackFeedback. A superseded
            // request still needs the old post-preparation reconciliation.
            if request != playbackErrorRequest { syncPlayback() }
        }
        let owner = collection.map { c in
            (id: c.id, title: c.title, favorites: favoritesContext ?? (browsingFavorites && lovedItems.contains { $0.id == c.id }))
        }
        // The visible CD owns the queue. Subscription checks follow the selected release.
        let fromCatalog = collection.flatMap { homeSingleGroups[$0.id]?.sources[song.id]?.isCatalog } ?? fromCatalog
        let context = PlaybackQueueContext(fromCatalog: fromCatalog, collectionID: collection?.id,
                                           favorites: owner?.favorites ?? false)
        enum Stage: String { case subscription, audioSession, reuse, submission, retry }
        var stage = Stage.subscription
        var replacingPlayback = false
        do {
            if fromCatalog {
                // Launch/foreground refresh already resolves active subscriptions.
                // Unknown or denied status still gets checked on an explicit play.
                if !subscriptionKnown || !canPlayCatalog {
                    try await refreshSubscription()
                    guard canApply(generation), isCurrentPlaybackRequest(request) else { return false }
                }
                guard canPlayCatalog else {
                    errorMessage = L("播放 Apple Music 曲库歌曲需要有效订阅。你仍可尝试播放资料库中的已购音乐。")
                    return false
                }
            }
            guard canApply(generation), isCurrentPlaybackRequest(request) else { return false }
            stage = .audioSession
            PlaybackPerformance.mark(performance, stage: "audioSessionStart")
            try PlaybackAudioSession.activate(alreadyPlaying: player.state.playbackStatus == .playing)
            PlaybackPerformance.mark(performance, stage: "queueSubmission")
            stage = .reuse
            replacingPlayback = player.state.playbackStatus == .playing
            let reused = try await reusePlaybackQueue(songs, startingAt: song, context: context)
            if playbackPauseRequested { player.pause() }
            guard isCurrentPlaybackRequest(request) else { return false }
            PlaybackPerformance.mark(performance, stage: reused ? "queueReused" : "queueRebuild")
            if !reused {
                stage = .submission
                playbackQueueContext = context
                replacingPlayback = player.state.playbackStatus == .playing
                try await startPlaybackQueue(songs, startingAt: song)
            }
        } catch {
            guard canApply(generation), isCurrentPlaybackRequest(request),
                  !MusicRequestFailure.isCancellation(error) else { return false }
            let submitted = stage == .reuse || stage == .submission
            let timedOut = isQueuePreparationFailure(error, requiringTimeout: true)
            let requirePrepared = replacingPlayback || timedOut
            if !submitted || !playbackAlreadyStarted(songID: song.id, target: song, requirePrepared: requirePrepared) {
                PlaybackFailureLog.record(error, stage: stage.rawValue)
                guard submitted, isQueuePreparationFailure(error), player.state.playbackStatus != .interrupted else {
                    reportPlaybackFailure(error, action: L("播放失败"), songID: song.id, request: errorRequest,
                                          activatingAudio: stage == .audioSession, target: song, requirePrepared: requirePrepared)
                    return false
                }
                do {
                    stage = .retry
                    try await retryQueuePreparation(songs, startingAt: song, timedOut: timedOut)
                } catch {
                    guard canApply(generation), isCurrentPlaybackRequest(request),
                          !MusicRequestFailure.isCancellation(error) else { return false }
                    let retryRequiresPrepared = requirePrepared || isQueuePreparationFailure(error, requiringTimeout: true)
                    if timedOut || !playbackAlreadyStarted(songID: song.id, target: song, requirePrepared: retryRequiresPrepared) {
                        PlaybackFailureLog.record(error, stage: stage.rawValue)
                        reportPlaybackFailure(error, action: L("播放失败"), songID: song.id, request: errorRequest,
                                              target: song, requirePrepared: retryRequiresPrepared)
                        return false
                    }
                }
            }
        }
        if playbackPauseRequested { player.pause() }
        guard canApply(generation), isCurrentPlaybackRequest(request) else { return false }
        // A rejected replacement may leave the previous album playing.
        // Don't give it the destination's history or auto-next order.
        queueOwner = owner
        queueOwnerCollection = collection
        queueOwnerSongIDs = Set(songs.map(\.id))
        accepted = true
        return true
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
            if !demoAudio.active, !isStationQueue {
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
        if usesSpotify {
            guard isPlaying else { return }
            let request = beginPlaybackErrorRequest()
            Task { await runSpotify(.pause, request: request) }
            return
        }
        _ = beginPlaybackErrorRequest()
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
        if usesSpotify { pausePlayback(); clearPlaybackDisplay(); return }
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

    /// Recover an unprepared queue in place. Replacing it here would lose the
    /// pause position, inserted tracks, and the sleep timer's album boundary.
    private func resumeCurrentEntry(request: Int, access: Int) async throws {
        let queue = player.queue
        let entryID = queue.currentEntry?.id
        let generation = queueGeneration
        func stillCurrent() -> Bool {
            isCurrentPlaybackRequest(request) && canApply(access) && generation == queueGeneration
                && player.queue === queue && queue.currentEntry?.id == entryID
        }
        do {
            try await player.play()
        } catch {
            guard stillCurrent() else { throw CancellationError() }
            if entryID != nil, player.state.playbackStatus == .playing { return }
            guard entryID != nil, player.state.playbackStatus != .interrupted,
                  isQueuePreparationFailure(error) else { throw error }
            do {
                try await player.prepareToPlay()
                guard stillCurrent(), player.state.playbackStatus != .interrupted else {
                    throw CancellationError()
                }
                if player.state.playbackStatus != .playing { try await player.play() }
            } catch {
                guard stillCurrent() else { throw CancellationError() }
                throw error
            }
        }
    }

    func togglePlayback(request: Int? = nil) async {
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        guard isCurrentPlaybackRequest(request) else { return }
        var accepted = false
        defer { if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) } }
        if usesSpotify {
            accepted = await runSpotify(isPlaying ? .pause : .resume, request: request)
            return
        }
        if demoAudio.active {
            demoAudio.toggle()
            accepted = !demoAudio.unavailable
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
            let entry = player.queue.currentEntry
            if case .song(let song) = entry?.item { return song.id }
            return (entry?.transientItem as? Song)?.id
        }()
        if player.state.playbackStatus == .playing {
            playbackPauseRequested = true
            cancelPendingSkips()
            endArmed = false   // t646u: a user pause in the last second is not a natural finish
            player.pause()
            accepted = true
        } else {
            playbackPauseRequested = false
            isPreparing = true
            defer { isPreparing = false }
            var activatingAudio = true
            do {
                try PlaybackAudioSession.activate()
                activatingAudio = false
                try await resumeCurrentEntry(request: request, access: access)
                if playbackPauseRequested { player.pause() }
                accepted = canApply(access) && isCurrentPlaybackRequest(request)
            }
            catch {
                guard canApply(access), !playbackPauseRequested,
                      errorRequest == playbackErrorRequest, !Task.isCancelled else { return }
                if MusicRequestFailure.isCancellation(error) { return }
                if let resumeSongID, playbackAlreadyStarted(songID: resumeSongID) {
                    accepted = true
                } else {
                    PlaybackFailureLog.record(error, stage: activatingAudio ? "audioSession" : "resume")
                    reportPlaybackFailure(error, action: L("继续播放失败"), songID: resumeSongID,
                                          request: errorRequest, activatingAudio: activatingAudio)
                }
            }
        }
        syncPlayback()
    }

    func skip(next: Bool) async {
        if usesSpotify {
            await runSpotify(next ? .next : .previous, request: beginPlaybackErrorRequest())
            return
        }
        if demoAudio.active {   // 343: within the demo album; past the last track → the next demo album (auto-next on)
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
            if next, !isStationQueue, player.isPreparedToPlay, playMode != 2, player.state.shuffleMode != .songs {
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
        let hasNext = next ? queueHasNextEntry : nil
        if sleep.mode == .album, next, player.state.shuffleMode != .songs, hasNext != true { return }
        let request = playbackErrorRequest
        let adjacentAlbum = next
            ? (sleep.mode != .album && hasNext == false && autoNextAlbum ? nextAlbumAfterCurrent() : nil)
            : previousAlbumAtQueueStart()
        if let album = adjacentAlbum {
            let generation = queueGeneration
            let access = accessGeneration
            let order = playbackOrderRevision
            let from = queueOwner?.id
            let fromCollection = queueOwnerCollection
            let favorites = queueOwner?.favorites ?? false
            let wasPlaying = player.state.playbackStatus == .playing
            let songs = await playable(album, homeOrder: !favorites)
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
        if next { ZoomLog.log("AUTONEXT next tapped: queueHasNext=\(String(describing: hasNext)) autoNext=\(autoNextAlbum) appended=\(appendedNext?.title ?? "nil")") }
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
            // reservePlaybackRequest cancels the old skip task. Its late
            // failure must not clear skips queued against the next album.
            guard !Task.isCancelled, !playbackPauseRequested, authorized else { return }
            cancelPendingSkips()
            report(error, action: L("切换歌曲失败"))
        }
    }

    private var atCurrentAlbumStart: Bool {
        guard !isStationQueue, playMode != 2, player.state.shuffleMode != .songs, queueOwner != nil,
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
    var livePlaybackTime: Double { usesSpotify ? position : (demoAudio.active ? demoAudio.time : player.playbackTime) }

    func seek(to value: Double) {
        guard hasCurrentTrack, duration > 0, value.isFinite else { return }
        _ = beginPlaybackErrorRequest()
        let target = min(duration, max(0, value))
        if usesSpotify {
            let request = playbackErrorRequest
            Task { await runSpotify(.seek(Int(target * 1000)), request: request) }
            return
        }
        if demoAudio.active { demoAudio.seek(target); syncPlayback(); return }   // 343
        player.playbackTime = target
        // `playbackTime` can still report the pre-seek value in this runloop.
        // Publish the requested target now; the regular player poll will reconcile it.
        position = target
        checkpointPlaybackMemory(force: true)
    }

    /// Requests a lyric-line seek without publishing an optimistic clock sample. A returned value is a real player
    /// reading close enough to the requested position. AVPlayer can also report its old time immediately after seek.
    func seekAndConfirm(to value: Double) async -> Double? {
        guard hasCurrentTrack, duration > 0, value.isFinite else { return nil }
        let request = beginPlaybackErrorRequest()
        let target = min(duration, max(0, value))
        if usesSpotify {
            let ok = await runSpotify(.seek(Int(target * 1000)), request: request)
            return ok ? position : nil
        }
        let previewID = demoAudio.current?.id
        if previewID != nil { demoAudio.seek(target) }
        else { player.playbackTime = target }
        let deadline = Date().addingTimeInterval(LyricsSeek.timeout)
        while !Task.isCancelled && request == playbackErrorRequest {
            guard demoAudio.current?.id == previewID else { return nil }
            let actual = livePlaybackTime
            if actual.isFinite, abs(actual - target) <= LyricsSeek.tolerance {
                position = max(0, actual)
                if previewID == nil { checkpointPlaybackMemory(force: true) }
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
        if let spotify { await observeSpotify(spotify); return }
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
        guard !usesSpotify else { return }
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
        if isPreparing && (pendingUserPlaybackRequest != nil || player.state.playbackStatus != .playing) {
            timeline.setAdvancing(false)
            return
        }
        let entry = player.queue.currentEntry
        scheduleHasNext("\(entry?.id ?? "")|\(autoNextAlbum)|\(playbackOrderRevision)|\(sleep.mode == .album)")
        // Prefer the Song's own title when the entry is a song. Queue `entry.title`
        // can be the album name ("Toxic Pony - Single") while `song.title` is the
        // track ("Toxic Pony"); swapping them on a later sync made the 收起 bar copy
        // and the primary bar disagree with no song change.
        let wasAtEnd = isPlaying && duration > 0 && position >= duration - 1
        let songItem: Song? = {
            if case .song(let song) = entry?.item { return song }
            return entry?.transientItem as? Song
        }()
        // Don't publish an empty album between two live queue entries.
        if entry == nil, hasCurrentTrack, player.state.playbackStatus == .playing { return }
        let station = isStationQueue ? queueOwnerCollection : nil
        let title = {
            if let songItem, !songItem.title.isEmpty { return songItem.title }
            return entry?.title ?? station?.title ?? ""
        }()
        let artist: String
        let artwork: Artwork?
        if let station {
            artist = songItem?.artistName ?? entry?.subtitle ?? station.artist
            artwork = songItem?.artwork ?? entry?.artwork ?? station.artwork
        } else {
            artist = entry?.subtitle ?? songItem?.artistName ?? ""
            artwork = entry?.artwork ?? songItem?.artwork
        }
        let catalogID = entry.map { MusicItemID($0.id) }
        if currentTitle != title { currentTitle = title }
        if currentArtist != artist { currentArtist = artist }
        if currentArtwork != artwork { currentArtwork = artwork }
        if currentCatalogID != catalogID { currentCatalogID = catalogID }
        let songID = songItem?.id
        let songDuration = songItem?.duration ?? 0
        let albumTitle = songItem?.albumTitle ?? ""
        if currentAlbumTitle != albumTitle { currentAlbumTitle = albumTitle }
        if currentSongID != songID {
            currentSongID = songID
            currentSong = songItem
            let cid = songItem.flatMap(Self.alternateSongID)
            if currentSongCatalogID != cid { currentSongCatalogID = cid }
            ArtistPileWidgetBridge.schedulePublish(from: self)
        }
        if duration != songDuration { duration = songDuration }
        let time = player.playbackTime
        position = time.isFinite ? max(0, time) : 0
        let playing = player.state.playbackStatus == .playing
        timeline.setAdvancing(playing && time.isFinite && entry != nil)
        PlaybackPerformance.observe(songID: songID?.rawValue, position: position, playing: playing)
        if isPlaying != playing {
            let stopped = player.state.playbackStatus == .stopped || player.state.playbackStatus == .paused
            let reachedEnd = (duration > 0 && position >= duration - 0.05) ||
                (wasAtEnd && (entry == nil || player.state.playbackStatus == .stopped || position == 0))
            playbackEndedNaturally = !playing && stopped && reachedEnd &&
                !playbackPauseRequested && pendingUserPlaybackRequest == nil
            isPlaying = playing
        }
        reconcilePlaybackFailure(playing: playing, songID: songID?.rawValue, alternateID: currentSongCatalogID?.rawValue)
        checkSleepTimer()
        checkAutoNextAlbum(playing: player.state.playbackStatus == .playing)
        trackAutoNextQueue()   // 294
        rememberPlayedAlbum()
        checkpointPlaybackMemory()
    }

    private func loadPlaybackMemory() async {
        guard !usesSpotify else { return }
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
        guard authorized, !isStationQueue, !demoAudio.active, !DemoLibrary.shouldShow, !playbackDisplayDismissed,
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
        guard !usesSpotify else { return false }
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
        // A mix contains songs from different albums. Its confirmed queue identity
        // takes precedence over the individual recording's original album title.
        let owner = currentQueueCollection?.id ?? queueOwner.flatMap {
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
        guard let song = demoAudio.current else {
            timeline.setAdvancing(false)
            return
        }
        if currentTitle != song.title { currentTitle = song.title }
        if currentArtist != song.artistName { currentArtist = song.artistName }
        if currentArtwork != song.artwork { currentArtwork = song.artwork }
        if currentCatalogID != song.id { currentCatalogID = song.id }
        if currentSongID != song.id { currentSongID = song.id; currentSong = song; currentSongCatalogID = nil }
        if currentAlbumTitle != (song.albumTitle ?? "") { currentAlbumTitle = song.albumTitle ?? "" }
        let d = demoAudio.duration > 0 ? demoAudio.duration : (song.duration ?? 0)
        if duration != d { duration = d }
        position = demoAudio.time
        timeline.setAdvancing(demoAudio.isAdvancing)
        if isPlaying != demoAudio.isPlaying {
            playbackEndedNaturally = !demoAudio.isPlaying && demoAudio.atNaturalEnd
            isPlaying = demoAudio.isPlaying
        }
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
        guard !isStationQueue, autoNextAlbum, sleep.mode != .album, !playbackPauseRequested,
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
            let songs = await playable(next, homeOrder: !favorites)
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
            preparedQueue = nil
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
            let songs = await playable(next, homeOrder: queueOwner?.favorites != true)
            guard authorized, generation == queueGeneration, queue === player.queue,
                  order == playbackOrderRevision, owner == queueOwner?.id,
                  request == playbackErrorRequest, !playbackPauseRequested,
                  autoNextAlbum, sleep.mode != .album, playMode != 1, appendedNext == nil,
                  !songs.isEmpty else { return }
            do {
                applyCrossfade()   // 299: re-applied before the next album is appended (album boundary)
                let original = preparedQueue
                preparedQueue = nil
                let previousIDs = Set(queue.entries.map(\.id))
                try await queue.insert(songs, position: .tail)
                let orderedIDs = queue.entries.map(\.id)
                let insertedIDs = Set(orderedIDs).subtracting(previousIDs)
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
                // A verified, automatic tail leaves every current-album entry
                // intact. Keep only those original entries as playback targets.
                if let original, original.songIDs.count == previousIDs.count,
                   insertedIDs.count == songs.count, orderedIDs.count == previousIDs.count + songs.count,
                   original.matchesPrefix(orderedIDs) {
                    preparedQueue = original
                }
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
        guard !usesSpotify else { return }
        guard foregroundWorkActive, authorized, !DemoLibrary.shouldShow, !demoAudio.active,
              !isPreparing, !playbackDisplayDismissed, !playbackPauseRequested,
              existingPlayer?.state.playbackStatus == .playing, queueOwner != nil,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              ProcessInfo.processInfo.thermalState == .nominal || ProcessInfo.processInfo.thermalState == .fair,
              let next = nextAlbumAfterCurrent(), next.canPrewarmSongs(maximumSongs: 100),
              !DemoLibrary.isDemo(next) else {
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
        guard !isStationQueue else { return nil }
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
        timeline.setAdvancing(time.isFinite)
        if !isPlaying { isPlaying = true }
    }

    private func reconcilePlaybackFailure(playing: Bool, songID: String?, alternateID: String? = nil) {
        if let notice = playbackFailureNotice,
           notice.recovered(playing: playing, songID: songID, request: playbackErrorRequest,
                            queue: queueGeneration, alternateID: alternateID),
           !notice.requirePrepared || player.isPreparedToPlay {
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

    // Main-actor registration and removal ensure a cancellation racing a
    // completed preparation can never resume the same continuation twice.
    private var playbackWaiters: [UUID: (request: Int, continuation: CheckedContinuation<Bool, Never>)] = [:]

    private func wakePlaybackWaiters() {
        guard !playbackWaiters.isEmpty else { return }
        let pending = playbackWaiters.values
        playbackWaiters.removeAll()
        for waiter in pending { waiter.continuation.resume(returning: true) }
    }

    /// Discard only a queued tap when its page goes away. Never interrupt
    /// audio or queue submission that has already started.
    func cancelPlaybackWait(for request: Int) {
        for (id, waiter) in playbackWaiters where waiter.request == request {
            playbackWaiters.removeValue(forKey: id)?.continuation.resume(returning: false)
        }
    }

    func waitForPlaybackRequest(_ request: Int) async -> Bool {
        while isPreparing {
            guard isCurrentPlaybackRequest(request) else { return false }
            let id = UUID()
            let proceed: Bool = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    playbackWaiters[id] = (request, continuation)
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.playbackWaiters.removeValue(forKey: id)?.continuation.resume(returning: false)
                }
            }
            guard proceed else { return false }
        }
        return isCurrentPlaybackRequest(request)
    }

    private static func alternateSongID(_ song: Song) -> MusicItemID? {
        guard let parameters = song.playParameters,
              let data = try? JSONEncoder().encode(parameters),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let raw = (fields["catalogId"] as? String) ?? (fields["purchasedId"] as? String),
              !raw.isEmpty else { return nil }
        return MusicItemID(raw)
    }

    private func playbackAlreadyStarted(songID: MusicItemID, target: Song? = nil, requirePrepared: Bool = false) -> Bool {
        // After a failed queue swap the outgoing .playing status can coexist
        // with the new queue's provisional entry before it is ready to play.
        guard player.state.playbackStatus == .playing, !requirePrepared || player.isPreparedToPlay,
              let entry = player.queue.currentEntry else { return false }
        return matchesPlaybackEntry(entry, songID: songID, target: target)
    }

    private func matchesPlaybackEntry(_ entry: MusicKit.MusicPlayer.Queue.Entry, songID: MusicItemID, target: Song?) -> Bool {
        let actual: Song
        if case .song(let resolved) = entry.item { actual = resolved }
        else if let transient = entry.transientItem as? Song { actual = transient }
        else { return false }
        if actual.id == songID { return true }
        let alternate = Self.alternateSongID(actual)
        if alternate == songID { return true }
        guard let target, let requested = Self.alternateSongID(target) else { return false }
        return actual.id == requested || alternate == requested
    }

    private func reportPlaybackFailure(_ error: Error, action: String, songID: MusicItemID?, request: Int,
                                       activatingAudio: Bool = false, target: Song? = nil, requirePrepared: Bool = false) {
        guard request == playbackErrorRequest, !playbackPauseRequested,
              !Task.isCancelled, !MusicRequestFailure.isCancellation(error) else { return }
        if activatingAudio {
            errorMessage = L("暂时无法启用音频，请稍后重试。")
        } else {
            report(error, action: action)
        }
        playbackFailureNotice = PlaybackFailureNotice(request: request, queue: queueGeneration,
            songID: songID?.rawValue, messageRevision: errorMessageRevision,
            alternateID: target.flatMap(Self.alternateSongID)?.rawValue, requirePrepared: requirePrepared)
    }

    private func report(_ error: Error, action: String) {
        guard !Task.isCancelled, !MusicRequestFailure.isCancellation(error) else { return }
        print("[Side.A] \(action): \(String(reflecting: error))")
        if action == L("读取最近播放失败") {
            errorMessage = L("暂时无法读取最近播放。已保留现有专辑，请稍后重试。")
        } else {
            errorMessage = String(format: L("%@，%@"), action, MusicRequestFailure.message(error))
        }
    }

    private func reportOnce(_ error: Error, action: String) {
        guard !Task.isCancelled, !MusicRequestFailure.isCancellation(error) else { return }
        guard !reportedActions.contains(action) else { return }
        reportedActions.insert(action)
        report(error, action: action)
    }
}

/// A station plays a stream but cannot supply an album detail track list.
enum HomeMixAvailability {
    static let defaultsKey = "vinyl.playableHomeMixRevisions"

    private static func revision(_ item: MusicCollection) -> Double {
        item.mixLastModified?.timeIntervalSinceReferenceDate ?? 0
    }

    static func displayed(_ items: [MusicCollection], hidden: Set<String>) -> [MusicCollection] {
        let verified = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        var seen = Set<String>()
        return items.filter { mix in
            mix.isPersonalMix && !hidden.contains(mix.id) && seen.insert(mix.id).inserted
                && verified[mix.id] == revision(mix)
        }
    }

    @MainActor static func record(_ results: [(MusicCollection, Bool)]) {
        let previous = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        var verified = previous
        for (mix, playable) in results {
            verified[mix.id] = playable ? revision(mix) : nil
        }
        if previous != verified { UserDefaults.standard.set(verified, forKey: defaultsKey) }
    }
}

enum HomeDisplayIdentity {
    static func key(_ c: MusicCollection) -> String {
        let artwork = c.artwork?.url(width: 1, height: 1)?.absoluteString ?? ""
        let base = "\(c.id)|\(c.title)|\(c.artist)|\(artwork)"
        guard let revision = c.mixLastModified else { return base }
        return "\(base)|\(revision.timeIntervalSinceReferenceDate)"
    }
    static func unchanged(_ old: [MusicCollection], _ new: [MusicCollection]) -> Bool {
        old.count == new.count && old.elementsEqual(new) { key($0) == key($1) }
    }
}

/// Only evidence for the same failed request/queue/song may retire its error.
struct PlaybackFailureNotice {
    let request: Int
    let queue: Int
    let songID: String?
    let messageRevision: Int
    var alternateID: String? = nil
    var requirePrepared = false
    func recovered(playing: Bool, songID: String?, request: Int, queue: Int, alternateID: String? = nil) -> Bool {
        guard playing, self.request == request, self.queue == queue,
              let requested = self.songID, let songID else { return false }
        if requested == songID || requested == alternateID { return true }
        guard let other = self.alternateID else { return false }
        return other == songID || other == alternateID
    }
}

/// Local bounded error codes only. Never persist titles, song identifiers,
/// URLs, account details or the contents of userInfo.
private enum PlaybackFailureLog {
    private static let writer = DispatchQueue(label: "vinyl.playback-diagnostics", qos: .utility)
    static func record(_ error: Error, stage: String) {
        var current = error as NSError
        var codes: [String] = []
        for _ in 0..<4 {
            codes.append("\(current.domain):\(current.code)")
            guard let next = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = next
        }
        let record = "\(Date()) \(stage) \(codes.joined(separator: " > "))\n"
        writer.async {
            guard let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
            let file = directory.appendingPathComponent("last-playback-error.log")
            let previous = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let recent = previous.split(separator: "\n").suffix(15).map { String($0) + "\n" }.joined()
            try? Data((recent + record).utf8).write(to: file, options: .atomic)
        }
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
        var current = error as NSError
        for _ in 0..<4 {
            if current.domain == NSURLErrorDomain { return L("请检查网络连接后重试。") }
            guard let next = current.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            current = next
        }
        return L("请稍后重试。")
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

/// A home CD is a presentation of the original releases. Never put a combined
/// list in the per-release disk cache used by search, library and favorites.
@MainActor
final class HomeSingleGroup {
    let releases: [MusicCollection]
    private(set) var sources = [MusicItemID: MusicCollection]()

    init(_ releases: [MusicCollection]) { self.releases = releases }

    static func grouped(_ items: [MusicCollection]) -> (visible: [MusicCollection], groups: [String: HomeSingleGroup]) {
        var candidates = [MusicCollection]()
        var records = [HomeFeed.SingleVersion]()
        for item in items {
            guard case .album(let album, _) = item, album.trackCount == 1, album.isSingle != false else { continue }
            candidates.append(item)
            records.append(.init(title: item.title, artist: item.artist, trackCount: album.trackCount,
                                 isSingle: album.isSingle, artistID: item.catalogArtistID))
        }
        var groups = [String: HomeSingleGroup]()
        var hidden = Set<String>()
        for indices in HomeFeed.singleVersionGroups(records) {
            let members = indices.map { candidates[$0] }
            guard let original = members.first else { continue }
            groups[original.id] = HomeSingleGroup(members)
            hidden.formUnion(members.dropFirst().map(\.id))
        }
        return (hidden.isEmpty ? items : items.filter { !hidden.contains($0.id) }, groups)
    }

    private func assemble(_ lists: [[Song]]) -> [Song] {
        var songs = [Song]()
        var seen = Set<MusicItemID>()
        for (release, tracks) in zip(releases, lists) {
            for song in tracks where seen.insert(song.id).inserted {
                sources[song.id] = release
                songs.append(song)
            }
        }
        return songs
    }

    func cached() -> [Song]? {
        var lists = [[Song]]()
        for release in releases {
            guard let tracks = TrackPrefetch.shared.cached(release), !tracks.isEmpty else { return nil }
            lists.append(tracks)
        }
        return assemble(lists)
    }

    func load() async throws -> [Song] {
        try Task.checkCancellation()
        if let songs = cached() { return songs }
        // Complete out of order, publish in release order. A missing mix must
        // not discard playable versions, or poison its next lookup with [].
        var lists = Array(repeating: [Song](), count: releases.count)
        var failure: Error?
        await withTaskGroup(of: (Int, Result<[Song], Error>).self) { group in
            var pending = releases.enumerated().makeIterator()
            func enqueue() {
                guard !Task.isCancelled, let (index, release) = pending.next() else { return }
                group.addTask {
                    do { return (index, .success(try await TrackPrefetch.shared.firstSongs(release))) }
                    catch { return (index, .failure(error)) }
                }
            }
            for _ in 0..<min(4, releases.count) { enqueue() }
            for await (index, result) in group {
                switch result {
                case .success(let songs): lists[index] = songs
                case .failure(let error): failure = error
                }
                enqueue()
            }
        }
        try Task.checkCancellation()
        let songs = assemble(lists)
        if songs.isEmpty, let failure { throw failure }
        return songs
    }
}

enum MusicCollection: Identifiable {
    case album(Album, catalog: Bool)
    case playlist(Playlist)
    case station(Station)
    case librarySongs([Song])

    var isStation: Bool {
        if case .station = self { return true }
        return false
    }

    /// Retain station identity for playback and previously saved favorites.
    var isPersonalRecommendation: Bool { isStation || isPersonalMix }

    /// Use MusicKit's classification across storefronts, including Heavy Rotation.
    /// Some cached playlist summaries omit the kind but retain Apple's personal mix ID.
    var isPersonalMix: Bool {
        guard case .playlist(let playlist) = self else { return false }
        if let kind = playlist.kind { return kind == .personalMix }
        return playlist.id.rawValue.hasPrefix("pl.pm-")
    }

    var mixLastModified: Date? {
        guard case .playlist(let playlist) = self, isPersonalMix else { return nil }
        return playlist.lastModifiedDate
    }

    var id: String {
        switch self {
        case .album(let album, _): return "album-\(album.id)"
        case .playlist(let playlist): return "playlist-\(playlist.id)"
        case .station(let station): return "station-\(station.id)"
        case .librarySongs(let songs):
            // Isolate the mini player's single-track fallback in the track and cover caches.
            return songs.count == 1 ? "library-song-\(songs[0].id.rawValue)" : "library-songs"
        }
    }
    /// A catalog album already has its catalog ID. Only library records need
    /// the play-parameter lookup to link them to a catalog release.
    var homeAlbumRelease: (tracks: Int, identifiers: [String])? {
        guard case .album(let album, let catalog) = self else { return nil }
        var keys = catalog ? [id] : searchReleaseIdentityKeys
        if catalog, let upc = album.upc, !upc.isEmpty { keys.append("album-upc-\(upc)") }
        // Only strong release IDs here. Home resolves localized credits and
        // conflicting artist IDs before it falls back to matching names.
        return (album.trackCount, keys)
    }
    /// A candidate filter for spelling variants, never an album identity by itself.
    struct HomeCoverStamp: Hashable {
        let width, height: Int
        let colors: [CGColor]
    }
    var homeCoverStamp: HomeCoverStamp? {
        guard case .album(let album, _) = self, let art = album.artwork,
              art.maximumWidth > 0, art.maximumHeight > 0,
              let bg = art.backgroundColor, let one = art.primaryTextColor, let two = art.secondaryTextColor,
              let three = art.tertiaryTextColor, let four = art.quaternaryTextColor else { return nil }
        return HomeCoverStamp(width: art.maximumWidth, height: art.maximumHeight, colors: [bg, one, two, three, four])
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
        case .playlist, .station, .librarySongs: return [id]
        }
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
        case .station, .librarySongs: return nil
        }
    }
    /// t619u / t620u: known to hold a single track (MusicKit Album.trackCount, available without loading tracks).
    /// trackCount 0 = unknown → false, so shuffle stays available until we know better.
    var isSingleTrack: Bool {
        switch self {
        case .album(let album, _): return album.trackCount == 1
        case .playlist, .station: return false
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
        case .station(let station): return station.name
        case .librarySongs(let songs):
            if songs.count == 1 { return songs[0].albumTitle ?? songs[0].title }
            return L("资料库歌曲")
        }
    }
    var artist: String {
        switch self {
        case .album(let album, _): return album.artistName
        case .playlist(let playlist): return playlist.curatorName ?? "Apple Music"
        case .station(let station): return station.stationProviderName ?? "Apple Music"
        case .librarySongs(let songs):
            if songs.count == 1 { return songs[0].artistName }
            return String(format: L("%lld 首歌曲"), Int64(songs.count))
        }
    }
    var artwork: Artwork? {
        switch self {
        case .album(let album, _): return album.artwork
        case .playlist(let playlist): return playlist.artwork
        case .station(let station): return station.artwork
        case .librarySongs(let songs): return songs.first(where: { $0.artwork != nil })?.artwork
        }
    }
    var isCatalog: Bool {
        switch self {
        case .album(_, let catalog): return catalog
        case .playlist(let playlist): return isPersonalMix || playlist.id.rawValue.hasPrefix("pl.")
        case .station: return true
        case .librarySongs: return false
        }
    }

    /// t181u：读取曲目。每条路径失败都打印真实 MusicKit 错误；依次尝试：
    /// ① 对象自身 .with(.tracks) → ② 按 ID 重新请求（曲库：MusicCatalogResourceRequest；资料库：MusicLibraryRequest）再 .with(.tracks)
    /// → 整体失败 0.8s 后再重试一次。
    func songs() async throws -> [Song] {
        if isStation { return [] }
        if isSpotify { return try await SpotifySource.tracks(for: self) }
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

    func canPrewarmSongs(maximumSongs: Int) -> Bool {
        guard !isSpotify else { return false }
        if case .album(let album, _) = self { return (1...maximumSongs).contains(album.trackCount) }
        // Mixes have no declared count. loadSongs checks the actual page before caching.
        return isPersonalMix
    }

    /// Speculative metadata must be complete and fit one page; never cache a truncated queue.
    func prewarmSongs(maximumSongs: Int) async -> [Song]? {
        guard canPrewarmSongs(maximumSongs: maximumSongs), !Task.isCancelled else { return nil }
        guard let library = try? await loadSongs(maximumSongs: maximumSongs), !library.isEmpty,
              library.count <= maximumSongs, !Task.isCancelled else { return nil }
        if isCatalog { return library }
        guard let full = await catalogSongs(librarySongs: library, maximumSongs: maximumSongs),
              !full.isEmpty, full.count <= maximumSongs, !Task.isCancelled else { return nil }
        return full
    }

    fileprivate func hasPlayableMixSong() async throws -> Bool {
        let matches = try await loadSongs(firstPlayableOnly: true)
        return !matches.isEmpty
    }

    private func loadSongs(maximumSongs: Int? = nil, firstPlayableOnly: Bool = false) async throws -> [Song] {
        if case .album(let album, catalog: true) = self, !DemoLibrary.isDemo(self),
           let localized = await Self.localizedTracks(album, tag: "[metadata] \(album.title)",
                                                      maximumSongs: maximumSongs) {
            return localized
        }
        var tracks: MusicItemCollection<MusicKit.Track>?
        switch self {
        case .station, .librarySongs: return []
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
                if MusicRequestFailure.isCancellation(error) { throw CancellationError() }
                print("[t181u] playlist.with(.tracks) failed (\(playlist.id.rawValue)): \(error)")
            }
            if tracks == nil {
                try Task.checkCancellation()
                if isCatalog {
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
            for case .song(let song) in batch {
                if firstPlayableOnly {
                    if song.playParameters != nil { return [song] }
                } else {
                    songs.append(song)
                }
            }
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


// MARK: - Spotify data and transport for the same shelf, detail and playback controls

extension AppleMusicStore {
    func refreshSpotifyIfNeeded() async {
        guard let spotify, !homeFrozen,
              !homeLoadedOnce || collections.isEmpty || Date().timeIntervalSince(spotify.lastLoad) > 300 else { return }
        await loadSpotify(spotify, offset: nil)
    }

    private func displaySpotify(_ source: SpotifySource) {
        let next = topPinsFirst(source.items.filter { !source.hidden.contains($0.id) })
        if !HomeDisplayIdentity.unchanged(collections, next) { collections = next }
        homePageRevision &+= 1
    }

    private func loadSpotify(_ source: SpotifySource, offset: Int?) async {
        guard !isLoading, source.session.isConnected else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let result: SpotifyHome
            if let offset {
                let page = try await source.catalog.api.saved(offset: offset)
                guard page.nextOffset.map({ $0 > offset }) ?? true else { throw SpotifySession.Failure.invalidResponse }
                result = .saved(page)
            } else {
                result = try await source.home()
            }
            try Task.checkCancellation()
            guard source.session.isConnected else { return }
            source.nextOffset = nil
            spotifyHomeMessage = nil
            switch result {
            case .saved(let page):
                let albums = page.items.compactMap { source.catalog.collection($0) }
                source.items = Self.uniqueItems((offset == nil ? [] : source.items) + albums)
                source.nextOffset = page.nextOffset
            case .recent(let albums):
                source.items = albums.compactMap { source.catalog.collection($0) }
            case .recommended(let playlists):
                source.items = playlists.compactMap { source.catalog.collection($0) }
            case .needsSpotify:
                spotifyHomeMessage = String(localized: "Open Spotify on this device and play a song to load recommendations.", table: "Spotify")
            case .needsPermission:
                spotifyHomeMessage = String(localized: "Reconnect Spotify to see recent albums and recommendations.", table: "Spotify")
            }
            source.lastLoad = Date()
            displaySpotify(source)
            homeLoadedOnce = true
        } catch {
            guard !Task.isCancelled, source.session.isConnected else { return }
            if error is CancellationError { return }
            if offset != nil { source.nextOffset = nil }
            homeLoadedOnce = true
            spotifyHomeMessage = spotifyErrorMessage(error, connecting: true)
            if !collections.isEmpty { showSpotifyError(error) }
        }
    }

    private func showSpotifyError(_ error: Error) {
        guard spotify?.session.isConnected == true, !Task.isCancelled, !(error is CancellationError) else { return }
        errorMessage = spotifyErrorMessage(error)
    }

    @discardableResult
    private func runSpotify(_ action: SpotifyAction, owner: MusicCollection? = nil, request: Int) async -> Bool {
        guard let source = spotify, source.session.isConnected, request == playbackErrorRequest,
              !Task.isCancelled else { return false }
        source.revision &+= 1
        let revision = source.revision
        isPreparing = true
        defer { if revision == source.revision { isPreparing = false } }
        do {
            try await source.catalog.api.control(action)
            guard revision == source.revision, source.session.isConnected else { return false }
            // Spotify Connect acknowledges the command before the device updates its state.
            try await Task.sleep(for: .milliseconds(400))
            guard revision == source.revision else { return false }
            await sampleSpotify(source, owner: owner)
            return revision == source.revision && source.session.isConnected
        } catch {
            if revision == source.revision { showSpotifyError(error) }
            return false
        }
    }

    private func sampleSpotify(_ source: SpotifySource, owner: MusicCollection? = nil) async {
        let revision = source.revision
        source.nextPoll = Date().addingTimeInterval(15)
        do {
            let state = try await source.catalog.api.playback()
            guard revision == source.revision, !Task.isCancelled, source.session.isConnected else { return }
            guard let state, let item = state.item, let song = source.catalog.song(item) else {
                queueOwner = nil
                queueOwnerCollection = nil
                clearPlaybackDisplay()
                return
            }
            let context = state.contextURI.map { "album-" + $0.replacingOccurrences(of: ":", with: "-") }
            let album = owner ?? collections.first { $0.id == context } ?? source.catalog.collection(for: song)
            queueOwner = album.map { ($0.id, $0.title, browsingFavorites) }
            queueOwnerCollection = album
            queueOwnerSongIDs = [song.id]
            if currentSongID != song.id {
                currentTitle = song.title
                currentArtist = song.artistName
                currentAlbumTitle = song.albumTitle ?? album?.title ?? ""
                currentArtwork = song.artwork ?? album?.artwork
                currentSong = song
                currentSongID = song.id
                currentCatalogID = song.id
                duration = song.duration ?? 0
                hasNextTrack = true
            }
            if let mode = state.mode, playMode != mode { playMode = mode }
            if isPlaying != state.isPlaying { isPlaying = state.isPlaying }
            timeline.setAdvancing(state.isPlaying)
            source.sampledAt = Date()
            source.progress = Double(max(0, state.progressMs ?? 0)) / 1000
            position = source.progress
            let remaining = max(1, duration - position)
            source.nextPoll = Date().addingTimeInterval(state.isPlaying ? min(8, remaining) : 15)
        } catch {
            // A background poll shouldn't replace a working display with an alert.
            if revision == source.revision, !Task.isCancelled { source.nextPoll = Date().addingTimeInterval(30) }
        }
    }

    private func observeSpotify(_ source: SpotifySource) async {
        source.nextPoll = .distantPast
        while !Task.isCancelled && source.session.isConnected {
            if !isPreparing, Date() >= source.nextPoll {
                await sampleSpotify(source)
            }
            if isPlaying, duration > 0 {
                position = min(duration, source.progress + max(0, Date().timeIntervalSince(source.sampledAt)))
            }
            do { try await Task.sleep(for: isPlaying ? .milliseconds(250) : .seconds(1)) }
            catch { return }
        }
    }
}

// MARK: - t192u：首页长按菜单动作

extension AppleMusicStore {
    private static let hiddenKey = "vinyl.hiddenHome"
    private static let lovedKey = "vinyl.lovedCollections"

    var hiddenHome: Set<String> { spotify?.hidden ?? Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? []) }

    /// 只在本地记下 ID 并从首页移除，绝不改动 Apple Music 资料库
    func hideFromHome(_ c: MusicCollection) {
        if let spotify { spotify.hidden.insert(c.id); displaySpotify(spotify); return }
        var h = hiddenHome; h.insert(c.id)
        UserDefaults.standard.set(Array(h), forKey: Self.hiddenKey)
        collections.removeAll { $0.id == c.id }
        HomeCache.save(collections)   // t211u：缓存里也去掉，重启首帧不会再出现
    }
    func unhideAll() {
        if let spotify { spotify.hidden.removeAll(); displaySpotify(spotify); return }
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

    private func playable(_ c: MusicCollection, homeOrder: Bool = false) async -> [Song] {
        let request = playbackErrorRequest
        if homeOrder, let group = homeSingleGroups[c.id] {
            do { return try await group.load().filter { $0.playParameters != nil } }
            catch {
                if request == playbackErrorRequest { report(error, action: L("读取曲目失败")) }
                return []
            }
        }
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

    /// Resolve the album behind a home tap before committing its queue. A library
    /// album can initially show just the one recording saved by the listener.
    func playHomeTrack(in album: MusicCollection, startingAt selected: Song? = nil,
                       offset: Int = 0, loaded: [Song]? = nil, request: Int) async -> Bool {
        var submitted = false
        defer {
            if !submitted {
                releasePlaybackRequest(request)
                if isCurrentPlaybackRequest(request) { finishPlaybackFeedback(accepted: false) }
            }
        }
        do {
            let tracks: [Song]
            if let group = homeSingleGroups[album.id] {
                tracks = try await group.load()
            } else {
                let library: [Song]
                if let loaded, !loaded.isEmpty { library = loaded }
                else { library = try await TrackPrefetch.shared.firstSongs(album) }
                guard isCurrentPlaybackRequest(request) else { return false }
                if case .album(_, catalog: false) = album, !album.isSpotify, !DemoLibrary.isDemo(album),
                   let full = await TrackPrefetch.shared.completedCatalog(album, shown: library),
                   selected.map({ Self.homeRecording($0, in: full) != nil }) ?? true {
                    tracks = full
                } else {
                    tracks = library
                }
            }
            guard isCurrentPlaybackRequest(request) else { return false }
            let playable = tracks.filter { $0.playParameters != nil }
            let song: Song?
            if let selected {
                song = Self.homeRecording(selected, in: playable)
            } else {
                song = playable.isEmpty ? nil : playable[min(max(0, offset), playable.count - 1)]
            }
            guard let song else {
                errorMessage = L("暂无可播放的歌曲")
                return false
            }
            submitted = true // play owns the request and its completion feedback from here.
            return await play(song, in: tracks, fromCatalog: album.isCatalog, collection: album, request: request)
        } catch {
            if isCurrentPlaybackRequest(request), !MusicRequestFailure.isCancellation(error) {
                errorMessage = MusicRequestFailure.message(error)
            }
        }
        return false
    }

    private static func homeRecording(_ selected: Song, in tracks: [Song]) -> Song? {
        if let exact = tracks.first(where: { $0.id == selected.id }) { return exact }
        let catalogID = alternateSongID(selected) ?? selected.id
        return tracks.first { $0.id == catalogID || alternateSongID($0) == catalogID }
    }

    /// 播放 / 随机播放整张专辑（ApplicationMusicPlayer）
    func playCollection(_ c: MusicCollection, shuffle: Bool, request: Int? = nil, homeOrder: Bool = false) async {
        if c.isStation {
            await playStation(c, request: request)
            return
        }
        let request = request ?? reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        var accepted = false
        defer { if request == playbackErrorRequest { finishPlaybackFeedback(accepted: accepted) } }
        if let spotify {
            guard let action = spotify.catalog.action(for: c), isCurrentPlaybackRequest(request) else { return }
            if shuffle { setPlayMode(2) }
            accepted = await runSpotify(action, owner: c, request: request)
            return
        }
        let songs = await playable(c, homeOrder: homeOrder)
        guard isCurrentPlaybackRequest(request),
              let first = shuffle ? songs.randomElement() : songs.first else { return }
        if shuffle { setPlayMode(2) }   // t744u: 随机播放 = the shuffle play mode (play() applies it to the new queue)
        accepted = await play(first, in: songs, fromCatalog: c.isCatalog, collection: c, request: request)
    }

    /// 下一首播放（.afterCurrentEntry）/ 加到播放队列末尾（.tail）；当前没有队列时直接开始播放
    func enqueue(_ c: MusicCollection, next: Bool) async {
        guard !usesSpotify, !c.isStation, !isStationQueue else { return }
        let request = reservePlaybackRequest()
        defer { releasePlaybackRequest(request) }
        let songs = await playable(c)
        guard isCurrentPlaybackRequest(request), !isStationQueue, !songs.isEmpty else { return }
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
        guard !usesSpotify, !isStationQueue else { return }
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
    func canAddToLibrary(_ s: Song, fromCatalog: Bool) -> Bool { !usesSpotify && fromCatalog && !s.id.rawValue.hasPrefix("i.") }
    func addToLibrary(_ s: Song) async {
        guard !usesSpotify else { return }
        do { try await MusicLibrary.shared.add(s); print("[t229u] added song to library: \(s.title)") }
        catch { report(error, action: L("加到资料库失败")) }
    }
    func addToPlaylist(_ s: Song, playlist: Playlist) async {
        guard !usesSpotify else { return }
        do { _ = try await MusicLibrary.shared.add(MusicKit.Track.song(s), to: playlist) }
        catch { report(error, action: L("加到歌单失败")) }
    }

    /// 资料库里的条目（ID 以 l. / p. 开头）不显示「加到资料库」
    func canAddToLibrary(_ c: MusicCollection) -> Bool {
        if usesSpotify { return false }
        switch c {
        case .album(_, let catalog): return catalog
        case .playlist: return c.isCatalog
        case .station, .librarySongs: return false
        }
    }
    func addToLibrary(_ c: MusicCollection) async {
        guard !usesSpotify else { return }
        do {
            switch c {
            case .album(let a, _): try await MusicLibrary.shared.add(a)
            case .playlist(let p): try await MusicLibrary.shared.add(p)
            case .station, .librarySongs: return
            }
            print("[t192u] added to library: \(c.title)")
        } catch { report(error, action: L("加到资料库失败")) }
    }

    func addToPlaylist(_ c: MusicCollection, playlist: Playlist) async {
        guard !usesSpotify else { return }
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
    func isLoved(_ c: MusicCollection) -> Bool {
        if usesSpotify { return lovedItems.contains { $0.id == c.id } }
        guard DemoLibrary.isDemo(c) else { return lovedCollections.contains(c.id) }
        if demoLovedIDs == nil { demoLovedIDs = Set(lovedItems.map(\.id)) }
        return demoLovedIDs?.contains(c.id) == true
    }

    /// 收藏 tab: stars saved before the item list existed (IDs only) → resolve the albums via MusicKit (catalog, then
    /// library), append them after the ordered ones (no star date for those) and cache.
    func resolveLovedItems() async {
        guard authorized, DemoLibrary.preferred != true else { return }
        let generation = accessGeneration
        guard canApply(generation) else { return }
        let existing = DemoLibrary.shouldShow ? HomeCache.loadLoved() : lovedItems
        var missing = lovedCollections.filter { $0.hasPrefix("album-") && !$0.hasPrefix("album-upc-") }
        missing.subtract(existing.lazy.map(\.id))
        guard !missing.isEmpty else { return }
        for item in existing {
            missing.subtract(item.identityKeys)
            if missing.isEmpty { return }
        }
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
        if usesSpotify {
            guard c.isSpotify else { return }
            let on = !isLoved(c)
            if on { lovedItems.insert(c, at: 0) }
            else { lovedItems.removeAll { $0.id == c.id } }
            actionFeedback.favoriteChanged(on)
            return
        }
        if DemoLibrary.isDemo(c) {
            guard DemoLibrary.shouldShow, lovedItems.allSatisfy(DemoLibrary.isDemo) else { return }
            let on = !isLoved(c)
            withAnimation(.spring(duration: 0.4, bounce: 0)) {
                if on { lovedItems.insert(c, at: 0) }
                else { lovedItems.removeAll { $0.id == c.id } }
            }
            DemoLibrary.favoriteCollections = lovedItems
            actionFeedback.favoriteChanged(on)
            return
        }
        guard authorized, MusicAuthorization.currentStatus == .authorized,
              !DemoLibrary.shouldShow else { return }
        var set = lovedCollections
        let on = !set.contains(c.id)
        if on { set.insert(c.id) } else { set.remove(c.id) }
        Self.lovedCache = set
        UserDefaults.standard.set(Array(set), forKey: Self.lovedKey)
        objectWillChange.send()
        // 收藏 tab list: newest star first; unstar drops it
        withAnimation(.spring(duration: 0.4, bounce: 0)) {
            lovedItems.removeAll { Self.sameItem($0, c) }
            if on { lovedItems.insert(c, at: 0) }
        }
        HomeCache.saveLoved(lovedItems)
        if on { scheduleEmptyAlbumVerification(extra: [c]) }
        actionFeedback.favoriteChanged(on)
        let path: String
        switch c {
        case .album(let a, let catalog): path = (catalog ? "albums/" : "library-albums/") + a.id.rawValue
        case .playlist(let p): path = (c.isCatalog ? "playlists/" : "library-playlists/") + p.id.rawValue
        case .station, .librarySongs: return  // Side.A favorites only.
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
        guard !isSpotify else { return nil }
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
                if ZoomLog.enabled { print("\(tag) ① relationship HTTP \(r.urlResponse.statusCode), \(items?.count ?? -1) items: \(String(decoding: r.data.prefix(300), as: UTF8.self))") }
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
                if ZoomLog.enabled { print("\(tag) ② song \(song.title) playParameters=\(obj)") }
                guard let cid, !cid.isEmpty else { continue }
                do {
                    var r = MusicCatalogResourceRequest<Song>(matching: \.id, equalTo: MusicItemID(cid))
                    r.properties = [.albums]
                    let cs = try await r.response().items.first
                    let albums = cs?.albums.map(Array.init) ?? []
                    if ZoomLog.enabled { print("\(tag) ② catalog song \(cid) -> albums: \(albums.map { "\($0.title) / \($0.artistName) (\($0.trackCount))" })") }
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
                    if ZoomLog.enabled { print("\(tag) ③ search '\(term)': \(list.map { "\($0.title) / \($0.artistName) (\($0.trackCount))" })") }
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
        if ZoomLog.enabled { print("\(tag) -> catalog \(found.id.rawValue) \(found.title) / \(found.artistName): \(songs.count) tracks") }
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
        #if DEBUG
        print("\(tag) [t308u] storefront \(cc) l=\(lang): \(songs.count) tracks, artists \(Set(songs.map(\.artistName)).sorted())")
        #endif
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
        // Group only on a catalog ID miss. Keep library order for duplicate titles.
        lazy var byTitle = Dictionary(grouping: librarySongs) { norm($0.title) }
        func matchingArtist(_ song: Song) -> String? {
            guard !librarySongs.isEmpty else { return nil }
            return byTitle[norm(song.title)]?.first {
                abs(($0.duration ?? 0) - (song.duration ?? 0)) < 2
            }?.artistName
        }
        for song in songs {
            let library = byCatalogID[song.id.rawValue] ?? matchingArtist(song)
            let name = ArtistNames.localized(catalog: song.artistName, catalogAlbumArtist: catalogAlbumArtist,
                                             header: header, library: library)
            ArtistNames.overrides[song.id.rawValue] = name != song.artistName ? name : nil
            if ZoomLog.enabled { print("\(tag) [t308u] row \(song.title): catalog '\(song.artistName)'\(library.map { ", library '\($0)'" } ?? "") → '\(name)'") }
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
        let matching = titled.filter(artistOK)
        let candidates = matching.isEmpty && titled.count == 1 ? titled : matching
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
        case .station(let station): return station.url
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
        guard case .album(let album, let catalog) = self else { return nil }
        // Library artist IDs are local to the account, and cannot be used for follows.
        if catalog, let artists = album.artists, artists.count == 1,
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


// MARK: - t193u：首页列表持久化（MusicKit 的 Album / Playlist / Station / Song 都是 Codable，含封面 URL 与 Apple 封面颜色）

/// Home is a global release-date timeline, newest first.
enum HomeOrder {
    static var today: String {
        Date().formatted(.verbatim("\(year: .padded(4))-\(month: .twoDigits)-\(day: .twoDigits)",
                                   locale: Locale(identifier: "en_US_POSIX"), timeZone: .current,
                                   calendar: Calendar(identifier: .gregorian)))
    }

    static func newestFirst(_ list: [MusicCollection]) -> [MusicCollection] {
        list.sorted { a, b in
            switch (a.releaseDate, b.releaseDate) {
            case let (x?, y?) where x != y: return x > y
            case (.some, nil): return true
            case (nil, .some): return false
            default:
                let artist = a.artist.localizedStandardCompare(b.artist)
                if artist != .orderedSame { return artist == .orderedAscending }
                return a.title.localizedStandardCompare(b.title) == .orderedAscending
            }
        }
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
        case station(Station)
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
        return ([url] + PersonalFile.allCases.map(\.url)).contains { file in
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
            case .station(let station): return .station(station)
            case .librarySongs(let s): return .librarySongs(s)
            }
        }
        // t211u：缓存首帧同样过滤「从首页隐藏」
        let hidden = Set(UserDefaults.standard.stringArray(forKey: "vinyl.hiddenHome") ?? [])
        // Keep recommendations in Apple's order ahead of pinned and dated releases.
        let pins = loadTopPins()
        let recommendations = HomeMixAvailability.displayed(decoded, hidden: hidden)
        // t77u: drop confirmed-empty IDs from the launch cache so they cannot flash on launch.
        let albums = decoded.filter { item in
            guard case .album = item else { return false }
            return !hidden.contains(item.id)
        }
        let visible = HomeFeed.merged(groups: [albums], identityKeys: { [$0.id] })
        let ordered = HomeOrder.newestFirst(ConfirmedEmptyAlbums.displayed(visible))
        let front = pins.compactMap { p in ordered.first { $0.id == p.id } }
        let list = HomeFeed.merged(groups: [recommendations, front, ordered], identityKeys: { [$0.id] })
        print("[t193u] home cache: \(list.count) items decoded in \(String(format: "%.0f", Date().timeIntervalSince(launch) * 1000))ms")
        // 预取前 6 行封面（磁盘 → 内存），首屏直接命中内存
        let side = max(1, (UIScreen.main.bounds.width - 2 * DS.contentInset - CGFloat(DS.gridColumns - 1) * DS.coverGap) / CGFloat(DS.gridColumns))
        let pixels = max(1, Int((side * UIScreen.main.scale).rounded(.up)))
        let urls = list.prefix(24).compactMap { $0.artwork?.url(width: pixels, height: pixels) }
        ArtworkCache.shared.prefetch(urls, pixelSize: pixels)
        return list
    }

    /// t600u: Favorites accept albums and personal recommendations. Home pins also support legacy items.
    private enum PersonalFile: String, CaseIterable {
        case loved = "loved-albums.json"
        case homePins = "home-pins.json"
        // Older installs can still have this file. Recognize it on migration and erase it on access revocation.
        case legacyFavoritePins = "favorite-pins.json"

        var url: URL {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent(rawValue)
        }
    }
    private static func loadPersonal(_ file: PersonalFile) -> [MusicCollection] {
        guard MusicAuthorization.currentStatus == .authorized,
              let data = try? Data(contentsOf: file.url),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items.compactMap {
            switch $0 {
            case .album(let a, let c): return .album(a, catalog: c)
            case .playlist(let p): return file == .homePins || MusicCollection.playlist(p).isPersonalMix ? .playlist(p) : nil
            case .station(let station): return file == .loved ? .station(station) : nil
            case .librarySongs(let s): return file == .homePins ? .librarySongs(s) : nil
            }
        }
    }
    private static func cacheItems(_ list: [MusicCollection], favoritesOnly: Bool) -> [Item] {
        list.compactMap {
            guard !DemoLibrary.isDemo($0) else { return nil }
            switch $0 {
            case .album(let a, let c): return .album(a, c)
            case .playlist(let p): return !favoritesOnly || $0.isPersonalMix ? .playlist(p) : nil
            case .station(let station): return .station(station)
            case .librarySongs(let s): return favoritesOnly ? nil : .librarySongs(Array(s.prefix(200)))
            }
        }
    }
    private static func savePersonal(_ list: [MusicCollection], to file: PersonalFile) {
        guard MusicAuthorization.currentStatus == .authorized, DemoLibrary.preferred != true else { return }
        let items = cacheItems(list, favoritesOnly: file != .homePins)
        if let data = try? JSONEncoder().encode(items) { try? data.write(to: file.url, options: .atomic) }
    }
    static func loadTopPins() -> [MusicCollection] { loadPersonal(.homePins) }
    static func loadLoved() -> [MusicCollection] { loadPersonal(.loved) }
    static func saveTopPins(_ list: [MusicCollection]) { savePersonal(list, to: .homePins) }
    static func saveLoved(_ list: [MusicCollection]) { savePersonal(list, to: .loved) }

    static func save(_ list: [MusicCollection]) {
        guard MusicAuthorization.currentStatus == .authorized, !DemoLibrary.shouldShow else { return }
        let saveGeneration = writeLock.withLock {
            generation &+= 1
            return generation
        }
        let items = cacheItems(list, favoritesOnly: false)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(items) else { return }
            writeLock.withLock {
                guard generation == saveGeneration, MusicAuthorization.currentStatus == .authorized else { return }
                try? data.write(to: url, options: .atomic)
            }
        }
    }
    static func clear() {
        UserDefaults.standard.removeObject(forKey: HomeMixAvailability.defaultsKey)
        HomeFollowOwnership.clear()
        writeLock.withLock {
            generation &+= 1
            for file in ([url] + PersonalFile.allCases.map(\.url)) {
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


// MARK: - Streamed demo albums

/// The bundled catalog holds cover art and timing metadata. Audio is streamed on demand.
enum DemoLibrary {
    struct Track: Decodable {
        let title: String
        let preview: String
        let seconds: Double
        let artist: String?
        let previewStart: Double?
        let fullSeconds: Double?
    }
    struct Spec: Decodable {
        let n: Int
        let title: String
        let artist: String
        let date: String
        let genre: String
        let tracks: [Track]
    }
    private struct CatalogFile: Decodable { let albums: [Spec] }

    static let folder = "DemoAlbums"

    private static func loadSpecs() -> [Spec] {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: folder),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(CatalogFile.self, from: data) else { return [] }
        return file.albums
    }
    static let specs: [Spec] = loadSpecs()
    private static let tracksByID: [String: Track] = {
        var result: [String: Track] = [:]
        for album in specs {
            for (index, track) in album.tracks.enumerated() {
                result["demo-\(album.n)-\(index + 1)"] = track
            }
        }
        return result
    }()

    private static let launchPolicyPrepared: Void = {
        DemoPresentationPolicy.prepareLaunch(
            isAuthorized: MusicAuthorization.currentStatus == .authorized,
            hasCachedLibrary: HomeCache.hasPersonalData)
    }()
    /// Nil = automatic. Real library stays in HomeCache when manual preview is on.
    static let prefKey = "vinyl.demoLibraryEnabled"
    static var preferred: Bool? {
        get {
#if DEBUG
            guard UserDefaults.standard.object(forKey: prefKey) != nil else { return nil }
            return UserDefaults.standard.bool(forKey: prefKey)
#else
            // Debug overrides must never suppress onboarding in Release.
            return nil
#endif
        }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: prefKey) }
            else { UserDefaults.standard.removeObject(forKey: prefKey) }
        }
    }
    /// nil = subscription unknown (ignore); false = no membership → keep preview.
    private static var knownCanPlayCatalog: Bool?

    static func updateCatalogPlayability(_ canPlay: Bool?) {
        knownCanPlayCatalog = canPlay
    }

    static var shouldShow: Bool {
        if GridScrollProfile.enabled { return false }
        _ = launchPolicyPrepared
        return DemoPresentationPolicy.shouldShow(
            isAuthorized: MusicAuthorization.currentStatus == .authorized,
            preferred: preferred,
            canPlayCatalog: knownCanPlayCatalog)
    }

    static var homeCollections: [MusicCollection] {
        let hidden = Set(UserDefaults.standard.stringArray(forKey: "vinyl.hiddenHome") ?? [])
        return collections.filter { !hidden.contains($0.id) }
    }

    /// Start with every preview album starred. An explicitly empty list must stay empty.
    private static let favoriteKey = "vinyl.previewFavoriteIDs"
    static var favoriteCollections: [MusicCollection] {
        get {
            guard let ids = UserDefaults.standard.stringArray(forKey: favoriteKey) else { return collections }
            var byID = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) })
            return ids.compactMap { byID.removeValue(forKey: $0) }
        }
        set {
            UserDefaults.standard.set(newValue.map(\.id), forKey: favoriteKey)
        }
    }

    static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") || id.hasPrefix("album-demo-") }
    static func isDemo(_ c: MusicCollection) -> Bool { isDemoID(c.id) }
    static func isDemo(_ s: Song) -> Bool { s.id.rawValue.hasPrefix("demo-") }

    /// Match and cache the complete recording. Only the lyric panel uses clip-relative times.
    static func lyricsDuration(for song: Song) -> Double? {
        isDemo(song) ? tracksByID[song.id.rawValue]?.fullSeconds : song.duration
    }

    static func playbackLyrics(_ fetch: LyricsFetch, for song: Song) -> LyricsFetch {
        guard isDemo(song) else { return fetch }
        let track = tracksByID[song.id.rawValue]
        return fetch.preview(start: track?.previewStart, duration: track?.seconds ?? 0)
    }

    private static func artwork(_ n: Int) -> [String: Any] {
        ["width": 800, "height": 800, "url": "vinyl-demo://cover/demo\(n)/{w}x{h}.jpg",
         "bgColor": "1c1c1e", "textColor1": "ffffff"]
    }
    static let albums: [Album] = specs.compactMap { sp in
        let json: [String: Any] = ["id": "demo-\(sp.n)", "type": "albums", "attributes": [
            "name": sp.title, "artistName": sp.artist, "artwork": artwork(sp.n), "trackCount": sp.tracks.count,
            "isSingle": false, "isComplete": true, "releaseDate": sp.date, "genreNames": [sp.genre],
            "recordLabel": "",
            "copyright": ""]]
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return try? JSONDecoder().decode(Album.self, from: data)
    }
    static let collections: [MusicCollection] = albums.map { .album($0, catalog: false) }

    private static let songsByAlbum: [String: [Song]] = {
        var out: [String: [Song]] = [:]
        for sp in specs {
            out["album-demo-\(sp.n)"] = sp.tracks.enumerated().compactMap { i, t in
                let json: [String: Any] = ["id": "demo-\(sp.n)-\(i + 1)", "type": "songs", "attributes": [
                    "name": t.title, "artistName": t.artist ?? sp.artist, "albumName": sp.title, "durationInMillis": Int(t.seconds * 1000),
                    "trackNumber": i + 1, "discNumber": 1, "artwork": artwork(sp.n), "genreNames": [sp.genre],
                    "releaseDate": sp.date, "playParams": ["id": "demo-\(sp.n)-\(i + 1)", "kind": "song"]]]
                guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
                return try? JSONDecoder().decode(Song.self, from: data)
            }
        }
        return out
    }()
    static func songs(for c: MusicCollection) -> [Song]? { isDemo(c) ? songsByAlbum[c.id] : nil }

    /// 演示曲目编号 `demo-<album>-<track>`：预埋目录里的试听地址。
    static func streamURL(for song: Song) -> URL? {
        guard let path = tracksByID[song.id.rawValue]?.preview else { return nil }
        if path.hasPrefix("http") { return URL(string: path) }
        return archiveURL(item: "preview", path: path)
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
    var isAdvancing: Bool {
        guard active, !unavailable, fallbackPreparation == nil,
              player.timeControlStatus == .playing, player.rate > 0,
              let item = player.currentItem else { return false }
        return item.status == .readyToPlay && !item.isPlaybackBufferEmpty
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
    // AVPlayer's rate can reach zero one poll before its end notification.
    var atNaturalEnd: Bool {
        finishedQueue || (wantsPlayback && !unavailable && !hasNext && duration > 0 && time >= duration - 0.05)
    }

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
            print("[Side.A] Demo audio session failed: \(error)")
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
                print("[Side.A] Demo fallback failed: \(error)")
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
    static func activate(alreadyPlaying: Bool = false) throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback || session.mode != .default || !session.categoryOptions.isEmpty {
            try session.setCategory(.playback, mode: .default)
        } else if alreadyPlaying {
            // Re-activating the current playback session can stall a live album change.
            return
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
