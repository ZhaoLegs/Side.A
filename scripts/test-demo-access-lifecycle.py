#!/usr/bin/env python3
"""Run production preview policy, personal-cache cleanup and delayed favorite resolution."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
assert "enum DemoPresentationPolicy" in source, \
    "Missing preview policy for fresh authorized users and revoked access"
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)

policy = motion.block(source, "enum DemoPresentationPolicy")
ownership = motion.block(source, "enum HomeFollowOwnership").replace(
    "UserDefaults = .standard", "UserDefaults = preferenceDefaults"
)
preference = motion.block(source, "static var preferred: Bool?")
preference_harness = (
    'enum PreviewPreference { static let prefKey = "vinyl.demoLibraryEnabled"\n'
    + preference.replace("UserDefaults.standard", "preferenceDefaults") + "\n}\n"
)
availability = motion.block(source, "enum HomeMixAvailability").replace("UserDefaults.standard", "preferenceDefaults")
cache = availability + "\n" + motion.block(source, "enum HomeCache")
cache = cache.replace("UserDefaults.standard.removeObject", "preferenceDefaults.removeObject")
for marker in ("@MainActor static func load()", "static func save(_ list:"):
    cache = cache.replace(motion.block(cache, marker), "")
cache = cache.replace(
    "FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]", "testRoot"
).replace(
    "FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]", "testRoot"
)
resolver = motion.block(source, "func resolveLovedItems() async")
commit_guard = motion.block(source, "private func canApply(_ generation: Int)").replace("private ", "")
refresh = motion.block(source, "func refreshAccess() async")
assert "if currentAuthorization != previousAuthorization" in refresh, \
    "An unchanged foreground authorization must not invalidate the home view"
assert refresh.index("guard !clearedUnauthorizedLibrary") < refresh.index("HomeCache.clear()"), \
    "An unchanged denial must not clear and republish the demo shelf on each foreground visit"
assert "guard generation == accessGeneration, !authorized" in refresh, \
    "Revocation cleanup must stop if access was restored during cache reset"
assert refresh.index("HomeCache.clear()") < refresh.index("lovedItems = GridScrollProfile"), \
    "Revocation must erase personal storage before choosing an empty/preview display"
assert "demoDisplayStash = nil" in refresh and "Self.lovedCache = []" in refresh, \
    "Revocation must invalidate stashed favorites and their cached IDs"
home = motion.block(source, "func refreshHome(")
assert "DemoPresentationPolicy.recordLiveLibrary" in home and "HomeCache.loadLoved()" in home, \
    "Finish a successful connection before replacing preview favorites"

support = r"""
import Foundation
let testRoot = URL(fileURLWithPath: CommandLine.arguments[1])
let preferenceSuite = "vinyl.preview-preference.test.\(UUID().uuidString)"
let preferenceDefaults = UserDefaults(suiteName: preferenceSuite)!
enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
struct MusicItemID: Codable, Hashable {
    let rawValue: String
    init(_ value: String) { rawValue = value }
}
struct Album: Codable { let id: MusicItemID }
struct Playlist: Codable {
    enum Kind: String, Codable { case personalMix, editorial }
    var id = MusicItemID("ordinary")
    var kind: Kind?
}
struct Song: Codable {}
struct Station: Codable { let id: MusicItemID }
enum MusicCollection {
    case album(Album, catalog: Bool)
    case playlist(Playlist)
    case station(Station)
    case librarySongs([Song])
""" + motion.block(source, "var isPersonalMix: Bool") + r"""
    var id: String {
        if case .album(let a, _) = self { return "album-" + a.id.rawValue }
        if case .station(let station) = self { return "station-" + station.id.rawValue }
        return "other"
    }
    var mixLastModified: Date? { nil }
    var identityKeys: [String] { [id] }
}
enum DemoLibrary {
    static var preferred: Bool? = nil
    static var shouldShow = false
    static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") || id.hasPrefix("album-demo-") }
    static func isDemo(_ item: MusicCollection) -> Bool { item.id.hasPrefix("album-demo-") }
}
func check(_ ok: @autoclosure () -> Bool, _ message: String) {
    if !ok() { print("FAIL: \(message)"); exit(1) }
}
@MainActor enum Network {
    static var pause = false
    static var waiting: CheckedContinuation<Void, Never>?
    static func response() async {
        if pause { await withCheckedContinuation { waiting = $0 } }
    }
    static func release() { waiting?.resume(); waiting = nil }
}
struct ResourceResponse<T> { let items: [T] }
struct MusicCatalogResourceRequest<T> {
    let id: MusicItemID
    init(matching: KeyPath<T, MusicItemID>, equalTo id: MusicItemID) { self.id = id }
    @MainActor func response() async throws -> ResourceResponse<T> {
        await Network.response()
        return ResourceResponse(items: [Album(id: id) as! T])
    }
}
struct MusicLibraryRequest<T> {
    mutating func filter(matching: KeyPath<T, MusicItemID>, equalTo: MusicItemID) {}
    func response() async throws -> ResourceResponse<T> { ResourceResponse(items: []) }
}
"""
harness = r"""
@MainActor final class Store {
    var accessGeneration = 0
    var authorized = true
    var lovedItems: [MusicCollection] = []
    var lovedCollections: Set<String> = ["album-one"]
    struct Stash { var lovedItems: [MusicCollection] }
    var demoDisplayStash: Stash?
    static func sameItem(_ a: MusicCollection, _ b: MusicCollection) -> Bool { a.id == b.id }
    func scheduleEmptyAlbumVerification(extra: [MusicCollection]) {}
""" + commit_guard + "\n" + resolver + "\n}\n"
checks = r"""
@MainActor func run() async throws {
    let suite = "vinyl.preview-policy.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        preferenceDefaults.removePersistentDomain(forName: preferenceSuite)
    }
    func preview(_ authorized: Bool, _ preferred: Bool? = nil) -> Bool {
        DemoPresentationPolicy.shouldShow(isAuthorized: authorized, preferred: preferred, defaults: defaults)
    }
    DemoPresentationPolicy.prepareLaunch(isAuthorized: false, hasCachedLibrary: false, defaults: defaults)
    check(preview(false), "fresh/not-determined/first-denied users must see bundled preview")
    DemoPresentationPolicy.recordAuthorization(isAuthorized: true, defaults: defaults)
    check(preview(true), "authorization without subscription/library must retain preview")
    DemoPresentationPolicy.recordLiveLibrary(available: false, defaults: defaults)
    check(preview(true), "an empty or failed live refresh must not remove preview")
    check(preview(false) && preview(false, true),
          "unauthorized users must see bundled preview, including after revocation")
    check(!preview(true, false), "an explicit preview-off preference must win when authorized")
    DemoPresentationPolicy.recordLiveLibrary(available: true, defaults: defaults)
    check(!preview(true), "a successful live connection replaces automatic preview")
    check(preview(true, true), "manual preview still works after connecting")
    DemoPresentationPolicy.recordLiveLibrary(available: false, defaults: defaults)
    check(!preview(true), "empty later refreshes must not turn existing users into preview users")
    defaults.removePersistentDomain(forName: suite)
    DemoPresentationPolicy.prepareLaunch(isAuthorized: false, hasCachedLibrary: true, defaults: defaults)
    check(preview(false) && !preview(true),
          "existing users see preview while unauthorized and their real library while authorized")
    defaults.removePersistentDomain(forName: suite)
    DemoPresentationPolicy.prepareLaunch(isAuthorized: true, hasCachedLibrary: false, defaults: defaults)
    check(preview(true), "fresh launch with permission retained by iOS must still show preview")
    PreviewPreference.preferred = false
    check(PreviewPreference.preferred == nil,
          "Release must ignore a stored acceptance-test switch that was hidden from users")
    print("PASS: fresh launch, first denial, retained authorization, no subscription, revocation, migration and manual preference")

    try FileManager.default.createDirectory(at: testRoot, withIntermediateDirectories: true)
    let real = MusicCollection.album(Album(id: MusicItemID("one")), catalog: true)
    let demo = MusicCollection.album(Album(id: MusicItemID("demo-one")), catalog: false)
    let legacyPinsURL = testRoot.appendingPathComponent("favorite-pins.json")
    let legacyPins = Data("[{}]".utf8)
    try legacyPins.write(to: legacyPinsURL)
    check(HomeCache.hasPersonalData, "a legacy favorites pin file still identifies a returning user")
    HomeCache.saveLoved([real])
    HomeCache.saveTopPins([real])
    HomeFollowOwnership.save([real.id: ["artist-one"]])
    check(HomeFollowOwnership.load() == [real.id: ["artist-one"]],
          "authorized launch must restore cached catalog ownership")
    try Data("[{}]".utf8).write(to: testRoot.appendingPathComponent("home-feed.json"))
    check(HomeCache.hasPersonalData, "migration detects existing real caches")
    check(HomeCache.loadLoved().count == 1 && HomeCache.loadTopPins().count == 1, "authorized cache round trip")
    let mixed: [MusicCollection] = [real, .playlist(Playlist()), .librarySongs(Array(repeating: Song(), count: 207)), demo]
    HomeCache.saveTopPins(mixed)
    HomeCache.saveLoved(mixed)
    let restored = HomeCache.loadTopPins()
    guard restored.count == 3, case .playlist = restored[1], case .librarySongs(let tracks) = restored[2],
          tracks.count == 200, HomeCache.loadLoved().count == 1 else {
        fatalError("Only home pins keep ordinary playlists and at most 200 library tracks")
    }
    let rotation = MusicCollection.playlist(Playlist(id: MusicItemID("rotation"), kind: .personalMix))
    HomeCache.saveLoved(mixed + [rotation])
    let favorites = HomeCache.loadLoved()
    check(favorites.count == 2 && favorites.last?.isPersonalMix == true,
          "A starred personalized mix survives relaunch, ordinary playlists are still excluded")
    let station = MusicCollection.station(Station(id: MusicItemID("radio")))
    HomeCache.saveLoved(favorites + [station])
    check(HomeCache.loadLoved().map(\.id) == favorites.map(\.id) + [station.id],
          "A starred station retains its identity alongside albums and mixes")
    check((try? Data(contentsOf: legacyPinsURL)) == legacyPins, "normal use must preserve legacy favorites pin data")
    MusicAuthorization.currentStatus = .denied
    check(HomeCache.loadLoved().isEmpty && HomeCache.loadTopPins().isEmpty, "revoked launch cannot display any personal cache")
    preferenceDefaults.set(["mix": 0], forKey: HomeMixAvailability.defaultsKey)
    HomeCache.clear()
    check(preferenceDefaults.object(forKey: HomeMixAvailability.defaultsKey) == nil,
          "Revocation clears the previous listener's verified mixes")
    check(preferenceDefaults.data(forKey: HomeFollowOwnership.defaultsKey) == nil,
          "revocation must erase cached catalog ownership")
    for file in ["home-feed.json", "loved-albums.json", "home-pins.json", "favorite-pins.json"] {
        check(!FileManager.default.fileExists(atPath: testRoot.appendingPathComponent(file).path),
              "revocation must erase \(file)")
    }
    HomeCache.saveLoved([real])
    check(HomeCache.loadLoved().isEmpty && !HomeCache.hasPersonalData, "unauthorized writes must be rejected")
    MusicAuthorization.currentStatus = .authorized
    HomeCache.saveLoved([demo])
    HomeCache.saveTopPins([demo])
    check(HomeCache.loadLoved().isEmpty && HomeCache.loadTopPins().isEmpty
          && !FileManager.default.fileExists(atPath: legacyPinsURL.path), "bundled preview must never pollute personal storage")
    print("PASS: personal cache round trip, revoked cache reads/writes, complete cleanup and demo isolation")

    let store = Store()
    DemoLibrary.shouldShow = true
    store.lovedItems = [demo]
    await store.resolveLovedItems()
    check(store.lovedItems.map(\.id) == [demo.id], "real favorites must not appear inside preview")
    check(HomeCache.loadLoved().map(\.id) == [real.id], "resolved real favorites are staged until live connection")
    DemoLibrary.shouldShow = false
    store.lovedItems = []
    preferenceDefaults.set(["mix": 0], forKey: HomeMixAvailability.defaultsKey)
    HomeCache.clear()
    check(preferenceDefaults.object(forKey: HomeMixAvailability.defaultsKey) == nil,
          "Revocation clears the previous listener's verified mixes")
    await store.resolveLovedItems()
    check(store.lovedItems.map(\.id) == [real.id], "normal favorite resolution still publishes real albums")
    store.lovedItems = []
    preferenceDefaults.set(["mix": 0], forKey: HomeMixAvailability.defaultsKey)
    HomeCache.clear()
    check(preferenceDefaults.object(forKey: HomeMixAvailability.defaultsKey) == nil,
          "Revocation clears the previous listener's verified mixes")
    Network.pause = true
    let pending = Task { await store.resolveLovedItems() }
    for _ in 0..<1000 {
        if Network.waiting != nil { break }
        await Task.yield()
    }
    check(Network.waiting != nil, "favorite resolution must be suspended at its network boundary")
    store.accessGeneration += 1
    store.authorized = false
    MusicAuthorization.currentStatus = .denied
    store.lovedCollections = []
    DemoLibrary.shouldShow = true
    store.lovedItems = [demo]
    preferenceDefaults.set(["mix": 0], forKey: HomeMixAvailability.defaultsKey)
    HomeCache.clear()
    check(preferenceDefaults.object(forKey: HomeMixAvailability.defaultsKey) == nil,
          "Revocation clears the previous listener's verified mixes")
    Network.release()
    await pending.value
    check(store.lovedItems.map(\.id) == [demo.id] && !HomeCache.hasPersonalData,
          "a delayed favorite response after revocation must preserve preview without restoring personal data")
    print("PASS: preview favorite staging, normal resolution and delayed-response revocation race")
}
Task {
    do { try await run(); exit(0) }
    catch { print("FAIL: \(error)"); exit(1) }
}
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-demo-access-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text("\n".join([support, policy, preference_harness, ownership, cache, harness, checks]))
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary), str(folder / "cache")], check=True)
    debug_swift = folder / "debug-preference.swift"
    debug_swift.write_text(
        'import Foundation\nlet preferenceSuite = "vinyl.debug-preference.test.\\(UUID().uuidString)"\n'
        'let preferenceDefaults = UserDefaults(suiteName: preferenceSuite)!\n'
        + preference_harness
        + '\nPreviewPreference.preferred = false\n'
        + 'precondition(PreviewPreference.preferred == false, "Debug acceptance switch must remain usable")\n'
        + 'PreviewPreference.preferred = true\n'
        + 'precondition(PreviewPreference.preferred == true)\n'
        + 'preferenceDefaults.removePersistentDomain(forName: preferenceSuite)\n'
        + 'print("PASS: acceptance switch still works in Debug")\n'
    )
    subprocess.run(["xcrun", "swift", "-D", "DEBUG", str(debug_swift)], check=True)
