#!/usr/bin/env python3
"""Exercise production cover preparation and recovery without network timing."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
artwork = (root / "Side.A/Side.A/AppleMusicViews.swift").read_text()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
crate = (root / "Side.A/Side.A/Views/HomeCrateStackView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

warm = blocks.block(artwork, "func warmHomeAppleArtwork(")
initial_warm = blocks.block(artwork, "func warmInitialHomeAppleArtwork(")
retry = blocks.block(artwork, "func homeCrateImage(") if "func homeCrateImage(" in artwork else ""
visible = blocks.block(crate, "private var visibleArtwork: UIImage?").replace("private ", "")
if "private func loadMissingArtwork()" in crate:
    load = blocks.block(crate, "private func loadMissingArtwork()").replace("private ", "")
else:
    old_task = blocks.block(crate, ".task(id: source)")
    load = "func loadMissingArtwork() async " + old_task[old_task.index("{"):]
prepare = blocks.block(library, "private func prepareHomeCrateArtwork()").replace("private ", "")
prioritized = blocks.block(library, "private func prioritizedHomeArtwork(").replace("private ", "")
startup_ready = blocks.block(library, "private var homeStartupReady: Bool").replace("private ", "")
home_items = blocks.block(library, "private var homeItems: [MusicCollection]").replace("private ", "")
has_visible_snapshot = blocks.block(library, "private var homeCrateHasVisibleSnapshot: Bool").replace("private ", "")
initial_loading = blocks.block(library, "private var homeCrateInitialLoading: Bool").replace("private ", "")
shows_loading = blocks.block(library, "private var homeCrateShowsLoading: Bool").replace("private ", "")
can_show = blocks.block(library, "private func canShowHomeCrate(").replace("private ", "")
task_key = blocks.block(library, "private struct HomeCrateArtworkTaskKey").replace("private ", "") if "private struct HomeCrateArtworkTaskKey" in library else ""
task_id = blocks.block(library, "private var homeCrateArtworkTaskID").replace("private ", "") if "private var homeCrateArtworkTaskID" in library else "var homeCrateArtworkTaskID: Int { homeCratePreparationID }"
swift = r"""
import Foundation
typealias UIImage = Int
typealias HomeCratePreparationKey = Int
enum ScenePhase { case active, background }
func CACurrentMediaTime() -> Double { 0 }
struct Artwork: Sendable {
    let id: Int
    func url(width: Int, height: Int) -> URL? { URL(string: "https://example.invalid/\(id)/\(width)") }
}
struct MusicCollection: Sendable {
    let id: String
    let artwork: Artwork?
    var officialQuery: OfficialCoverQuery { OfficialCoverQuery(id: id) }
}
struct OfficialCoverQuery: Sendable { let id: String }
actor Requests {
    var counts = [URL: Int]()
    var failuresRemaining = [URL: Int]()
    var cached = [URL: Int]()
    var paused = false
    var requestWaiter: (minimum: Int, continuation: CheckedContinuation<Void, Never>)?
    var waiters = [CheckedContinuation<Void, Never>]()
    func load(_ url: URL) async -> Int? {
        if let image = cached[url] { return image }
        counts[url, default: 0] += 1
        if let waiter = requestWaiter, total >= waiter.minimum {
            requestWaiter = nil
            waiter.continuation.resume()
        }
        if paused { await withCheckedContinuation { waiters.append($0) } }
        if failuresRemaining[url, default: 0] > 0 {
            failuresRemaining[url, default: 0] -= 1
            return nil
        }
        cached[url] = 42
        return 42
    }
    func fail(_ url: URL, times: Int) { failuresRemaining[url] = times }
    func count(_ url: URL) -> Int { counts[url, default: 0] }
    var total: Int { counts.values.reduce(0, +) }
    var requested: Set<URL> { Set(counts.keys) }
    func pause() { paused = true }
    func waitForRequests(_ minimum: Int) async {
        if total < minimum { await withCheckedContinuation { requestWaiter = (minimum, $0) } }
    }
    func release() {
        paused = false
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
final class ArtworkCache: Sendable {
    static let shared = ArtworkCache()
    static let homeCrateCoverPixelSize = 448
    let requests = Requests()
    func cached(for url: URL, pixelSize: Int?) -> Int? { nil }
    func image(for url: URL, pixelSize: Int) async -> Int? { await requests.load(url) }
    func rememberPreview(_ url: URL, pixelSize: Int, source: String) {}
""" + retry + "\n" + warm + "\n" + initial_warm + r"""
}
@MainActor final class OfficialCoverStore {
    static let shared = OfficialCoverStore()
    static let initialHomePrefetchCount = 8
    var image: Int?
    var diskImage: Int?
    var hydrations = 0
    func cachedImage(for id: String, pixelSize: Int? = nil, allowFullSizeFallback: Bool = true) -> Int? { image }
    func warmCached(_ items: [OfficialCoverQuery], pixelSize: Int) async {
        hydrations += 1; image = diskImage
    }
}
enum ShownCover {
    static func image(artwork: Artwork?, official: OfficialCoverQuery?, pixels: [Int]) -> UIImage? {
        artwork?.id == 900 && official?.id == "official" && pixels == [448] ? 77 : nil
    }
}
enum HomeCrateCoverSource: Equatable { case official, apple(URL), local, placeholder }
@MainActor final class Face {
    let collection = MusicCollection(id: "official", artwork: Artwork(id: 900))
    var source = HomeCrateCoverSource.official
    var displayedArtwork: Int?
""" + visible + "\n" + load + r"""
}
""" + blocks.block(library, "private struct HomeCrateSnapshot").replace("private ", "").replace("HomeCratePreparationKey", "Int") + r"""
struct RefreshGate { mutating func postpone(at time: Double) {} }
struct FollowRefresh { var pending = false; var showsSpinner = false }
""" + task_key + r"""
@MainActor final class HomeCrateCoverSession {
    static let shared = HomeCrateCoverSession()
    var began = Set<UUID>()
    func begin(id: UUID, collections: [MusicCollection]) { began.insert(id) }
}
struct Selection {
    let id: String
    func index(in items: [MusicCollection]) -> Int? { items.firstIndex { $0.id == id } }
}
enum Authorization { case notDetermined, authorized, denied }
enum DemoMode { static let enabled = false }
enum DemoLibrary {
    static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") || id.hasPrefix("album-demo-") }
    static func isDemo(_ collection: MusicCollection) -> Bool { collection.id.hasPrefix("demo-") }
}
struct Music {
    var authorization = Authorization.authorized
    var authorized: Bool { authorization == .authorized }
    var isLoading = true
    var isConnecting = false
    var isRefreshingFollowedHome = false
    var followedArtists = [String]()
    var homeLoadedOnce = false
    var showingDemo = false
    var lastPlayedAlbum: Selection?
}
@MainActor final class Home {
    var scenePhase = ScenePhase.active
    var launchScreenCleared = true
    var homeCratePreparationID = 1
    var homeCrateCoverSessionID = UUID()
    var homeCrateSnapshotReady = false
    var homeCrateLoading = false
    var homeCrateFadingOut = false
    var homeCratePreparedSessionID: UUID?
    var homeCrateWarmedArtworkKeys: Set<String>?
    var homeCrateContentReady = false
    var caseRowReady = true
    var music = Music(lastPlayedAlbum: Selection(id: "first"))
    var cratePlaybackSelection: Selection?
    var homeCrateRefreshGate = RefreshGate()
    var homeSearchFollowRefresh = FollowRefresh()
    var homeCrateDisplayedSnapshot: HomeCrateSnapshot?
    var homeCratePendingSnapshot: HomeCrateSnapshot?
    var received: HomeCrateSnapshot?
    var items = [MusicCollection]()
    var preparedHomeItems: [MusicCollection] { homeCrateDisplayedSnapshot?.items ?? items }
    var homeIncomingItems: [MusicCollection] { items }
    func homeCrateArtworkItems() -> [MusicCollection] { items }
    func initialHomeCrateArtwork(_ items: [MusicCollection]) -> [MusicCollection] {
        Array(items.prefix(OfficialCoverStore.initialHomePrefetchCount))
    }
    func receivePreparedHomeCrateSnapshot(_ snapshot: HomeCrateSnapshot) {
        received = snapshot
        homeCrateDisplayedSnapshot = snapshot
        homeCrateSnapshotReady = true
    }
""" + "\n".join([
    task_id, prioritized, startup_ready, home_items, has_visible_snapshot, initial_loading, shows_loading, can_show, prepare,
]) + r"""
}
@MainActor func run() async {
    var failures = [String]()
    func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }
    let items = (0..<18).map { MusicCollection(id: "\($0)", artwork: Artwork(id: $0)) }
    if ProcessInfo.processInfo.arguments.contains("--no-connect") {
        let home = Home()
        home.music.authorization = .denied
        check(home.canShowHomeCrate(items), "developer preview must still work without authorization")
        if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
        print("PASS: developer preview can still show albums without a Music connection")
        return
    }
    let cache = ArtworkCache()
    let flaky = URL(string: "https://example.invalid/7/448")!
    await cache.requests.fail(flaky, times: 1)
    let warmed = await cache.warmHomeAppleArtwork(items)
    check(warmed, "one transient cover failure must recover without selecting a sort again")
    check(await cache.requests.count(flaky) == 2, "retry only the failed cover")
    check(await cache.requests.count(URL(string: "https://example.invalid/1/448")!) == 1,
          "successful covers must not be downloaded again")
    let unavailable = ArtworkCache()
    await unavailable.requests.fail(flaky, times: 100)
    check(await unavailable.warmHomeAppleArtwork([items[7]]) == false,
          "permanent cover failure must finish rather than hold Loading forever")
    check(await unavailable.requests.count(flaky) == 3,
          "retries must be bounded to three attempts")
    let cancelled = ArtworkCache()
    let cancelledJob = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await cancelled.warmHomeAppleArtwork(items)
    }
    check(await cancelledJob.value == false, "a cancelled preparation must not report success")
    check(await cancelled.requests.count(flaky) == 0, "cancelled preparation must not start new cover requests")
    let stalled = ArtworkCache()
    await stalled.requests.pause()
    let boundedJob = Task { await stalled.warmInitialHomeAppleArtwork([items[7]], timeout: .milliseconds(120)) }
    await stalled.requests.waitForRequests(1)
    await boundedJob.value
    check(await stalled.requests.total == 1,
          "the initial wait must end even when the active shared request is still blocked")
    await stalled.requests.release()
    let cached = Face()
    cached.displayedArtwork = 83
    let before = OfficialCoverStore.shared.hydrations
    await cached.loadMissingArtwork()
    check(cached.visibleArtwork == 83 && OfficialCoverStore.shared.hydrations == before,
          "a warm shelf must keep the full cover without another load")
    let face = Face()
    check(face.visibleArtwork == 77 && face.displayedArtwork == nil,
          "on a cache miss show the same wall image while the original is restored")
    OfficialCoverStore.shared.diskImage = 81
    await face.loadMissingArtwork()
    check(face.displayedArtwork == 81 && face.visibleArtwork == 81,
          "a selected official cover evicted from RAM must hydrate from disk and replace the preview")
    let local = Face()
    local.source = .local
    check(local.visibleArtwork == nil, "local artwork must retain its native renderer")
    OfficialCoverStore.shared.image = nil
    OfficialCoverStore.shared.diskImage = nil
    let fallback = Face()
    await fallback.loadMissingArtwork()
    check(fallback.displayedArtwork == 42, "an unavailable official bitmap must recover through real Apple artwork")
    let hydrated = OfficialCoverStore.shared.hydrations
    await fallback.loadMissingArtwork()
    check(OfficialCoverStore.shared.hydrations == hydrated,
          "a loaded face must not reload or replace its cover")
    let home = Home()
    let activeKey = home.homeCrateArtworkTaskID
    home.scenePhase = .background
    check(home.homeCrateArtworkTaskID != activeKey,
          "backgrounding must cancel the active preparation task")
    home.scenePhase = .active
    check(home.homeCrateArtworkTaskID == activeKey,
          "foregrounding must rearm the same preparation without another filter choice")
    check(!home.homeStartupReady, "an empty shelf must wait for initial metadata")
    check(home.homeCrateInitialLoading, "an empty shelf with pending metadata must keep launch pending")
    home.music.isLoading = false
    home.music.homeLoadedOnce = true
    check(home.homeStartupReady && !home.homeCrateInitialLoading,
          "a fully resolved empty shelf must stop loading so the empty state can appear")
    check(!home.homeCrateShowsLoading, "a resolved empty shelf must remain clear of all loading indicators")
    home.music.isRefreshingFollowedHome = true
    home.music.followedArtists = ["Artist"]
    check(home.homeCrateShowsLoading && !home.homeStartupReady,
          "loading followed albums with an empty shelf must keep the launch screen")
    home.music.isRefreshingFollowedHome = false
    check(home.homeStartupReady, "empty or failed discovery must release the launch screen")
    home.homeCrateLoading = true
    home.homeCrateFadingOut = true
    check(!home.homeCrateShowsLoading, "sorting must wait for old CDs to fade before showing the spinner")
    home.homeCrateFadingOut = false
    check(home.homeCrateShowsLoading, "sorting still shows loading while preparing the new shelf")
    home.homeCrateLoading = false
    home.items = items
    home.music.isLoading = true
    check(!home.homeStartupReady && home.homeCrateInitialLoading,
          "an unresolved shelf must keep launch pending and defer Widget navigation")
    home.homeCrateSnapshotReady = true
    check(!home.homeStartupReady, "preparing images alone cannot dismiss launch before layout")
    home.homeCrateContentReady = true
    check(home.homeStartupReady, "a ready cached shelf must not wait for metadata refresh")
    check(!home.homeCrateInitialLoading, "an already published shelf must stay visible during metadata refresh")
    home.music.authorization = .notDetermined
    check(!home.homeStartupReady, "a private cached shelf must wait for authorization")
    check(!home.canShowHomeCrate(items) && home.homeItems.isEmpty,
          "the early home shell must never reveal private cached albums before authorization")
    home.music.authorization = .denied
    check(!home.homeStartupReady, "revocation must not show live albums while the shelf is being cleared")
    check(!home.canShowHomeCrate(items), "revocation must remove the displayed private shelf before clearing its cache")
    home.items = [MusicCollection(id: "demo-1", artwork: nil)]
    check(home.homeStartupReady && home.canShowHomeCrate(home.items),
          "bundled demo albums must remain available after denial")
    home.items += items
    check(!home.homeStartupReady && !home.canShowHomeCrate(home.items),
          "a demo item does not make a mixed private shelf public")
    home.items = items
    home.music.authorization = .authorized
    home.music.isLoading = false
    home.homeCrateDisplayedSnapshot = HomeCrateSnapshot(key: 0, items: [])
    check(home.homeCrateSnapshotReady && home.homeCrateInitialLoading,
          "the first non-empty shelf must wait even after an empty snapshot was published")
    await ArtworkCache.shared.requests.fail(flaky, times: 100)
    await ArtworkCache.shared.requests.pause()
    let previousURLs = await ArtworkCache.shared.requests.requested
    let previousRequests = await ArtworkCache.shared.requests.total
    let artworkJob = Task { await home.prepareHomeCrateArtwork() }
    let firstWindowURLs = Set(items.prefix(8).compactMap { $0.artwork?.url(width: 448, height: 448) })
    await ArtworkCache.shared.requests.waitForRequests(previousRequests + firstWindowURLs.count)
    check(home.received == nil && home.homeCrateInitialLoading,
          "a blocked first-screen cover must keep the home loading indicator visible")
    check(!HomeCrateCoverSession.shared.began.contains(home.homeCrateCoverSessionID),
          "the cover session must not begin before the initial covers are prepared")
    check(await ArtworkCache.shared.requests.requested.subtracting(previousURLs) == firstWindowURLs,
          "only the first-screen window should request covers before the shelf appears")
    await ArtworkCache.shared.requests.release()
    await artworkJob.value
    check(home.received?.items.map(\.id) == items.map(\.id),
          "a failed cover must not discard an already fetched album")
    check(!home.homeCrateInitialLoading && HomeCrateCoverSession.shared.began.contains(home.homeCrateCoverSessionID),
          "the completed shelf must replace the loading indicator and establish a cover session")
    let refreshed = Home()
    refreshed.items = (20..<28).map { MusicCollection(id: "\($0)", artwork: Artwork(id: $0)) }
    await ArtworkCache.shared.requests.pause()
    let oldTotal = await ArtworkCache.shared.requests.total
    let obsolete = Task { await refreshed.prepareHomeCrateArtwork() }
    await ArtworkCache.shared.requests.waitForRequests(oldTotal + 1)
    refreshed.homeCratePreparationID += 1
    await ArtworkCache.shared.requests.release()
    await obsolete.value
    check(refreshed.received == nil, "a late first-screen result must not publish a superseded snapshot")
    let revoked = Home()
    revoked.items = (30..<38).map { MusicCollection(id: "\($0)", artwork: Artwork(id: $0)) }
    await ArtworkCache.shared.requests.pause()
    let revokeTotal = await ArtworkCache.shared.requests.total
    let revokedJob = Task { await revoked.prepareHomeCrateArtwork() }
    await ArtworkCache.shared.requests.waitForRequests(revokeTotal + 1)
    revoked.music.authorization = .denied
    await ArtworkCache.shared.requests.release()
    await revokedJob.value
    check(revoked.received == nil && revoked.homeItems.isEmpty,
          "revocation during preparation must suppress the late snapshot and private covers")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: home waits for first-screen artwork, bounded fallback releases loading, and cancellation and authorization fence publication")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="side-a-filter-recovery-") as temp:
    folder = Path(temp)
    script = folder / "main.swift"
    script.write_text(swift)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", str(script), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=20)
    subprocess.run([str(binary), "--no-connect"], check=True, timeout=20)
