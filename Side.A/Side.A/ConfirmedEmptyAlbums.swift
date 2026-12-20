import Foundation
import MusicKit

/// Pure key store for t77u: confirmed-empty album IDs, scoped so demo / signed-out / library stay isolated.
/// Mutable methods return whether the set changed. No MusicKit types — kept testable without the store.
struct EmptyAlbumKeyStore: Equatable {
    var keysByScope: [String: Set<String>] = [:]

    func keys(in scope: String) -> Set<String> { keysByScope[scope] ?? [] }

    func contains(scope: String, keys: some Sequence<String>) -> Bool {
        let have = keysByScope[scope] ?? []
        guard !have.isEmpty else { return false }
        for k in keys where have.contains(k) { return true }
        return false
    }

    @discardableResult
    mutating func confirm(scope: String, keys: some Sequence<String>) -> Bool {
        let add = Set(keys)
        guard !add.isEmpty else { return false }
        var have = keysByScope[scope] ?? []
        let before = have.count
        have.formUnion(add)
        keysByScope[scope] = have
        return have.count != before
    }

    @discardableResult
    mutating func evict(scope: String, keys: some Sequence<String>) -> Bool {
        guard var have = keysByScope[scope], !have.isEmpty else { return false }
        let before = have.count
        have.subtract(Set(keys))
        keysByScope[scope] = have
        return have.count != before
    }

    func persistedKeys(in scope: String) -> [String] { (keysByScope[scope] ?? []).sorted() }

    mutating func loadPersisted(scope: String, keys: [String]) {
        var have = keysByScope[scope] ?? []
        have.formUnion(keys)
        keysByScope[scope] = have
    }
}

/// t83u / 393: whether an album still needs a successful tracks load before it can be hidden
/// from the home feed. MusicKit `trackCount >= 1` is not enough — some albums (e.g. a
/// concert with a listed count) load zero playable songs. Those must still be checked.
/// Failures, timeouts, and no-authorization never hide an album.
enum EmptyAlbumProbe {
    static func needsVerification(trackCount: Int, keys: [String], confirmed: Set<String>, knownNonEmpty: Set<String>) -> Bool {
        _ = trackCount
        if keys.contains(where: { confirmed.contains($0) }) { return false }
        if keys.contains(where: { knownNonEmpty.contains($0) }) { return false }
        return true
    }

    static func uniqueCandidates(_ lists: [[(id: String, keys: [String], trackCount: Int)]], confirmed: Set<String>, knownNonEmpty: Set<String>) -> [String] {
        var used = Set<String>()
        var out: [String] = []
        for item in lists.flatMap({ $0 }) {
            guard needsVerification(trackCount: item.trackCount, keys: item.keys, confirmed: confirmed, knownNonEmpty: knownNonEmpty) else { continue }
            if used.insert(item.id).inserted { out.append(item.id) }
        }
        return out
    }
}

/// t77u / 393: display-only hide of albums whose tracks loaded successfully with zero *playable* songs.
/// Unknown (not loaded), failures, timeouts, and no-authorization never enter the set.
/// Does not delete the Apple Music library, 收藏, or pins. Home display is filtered; 收藏 is not.
@MainActor
enum ConfirmedEmptyAlbums {
    static let libraryScope = "library"
    static let demoScope = "demo"
    static let signedOutScope = "signed-out"
    static let defaultsKey = "vinyl.confirmedEmptyAlbums.library"

    private static var store = EmptyAlbumKeyStore()
    private static var didLoadPersist = false
    /// Session-only: albums whose tracks loaded successfully with at least one playable song.
    private static var knownNonEmpty: Set<String> = []
    /// Fired on the main actor after the confirmed-empty set changes (hide or restore).
    static var onDisplayChange: (() -> Void)?

    static var scope: String {
        if DemoLibrary.shouldShow { return demoScope }
        if MusicAuthorization.currentStatus == .authorized { return libraryScope }
        return signedOutScope
    }

    private static func loadIfNeeded() {
        guard !didLoadPersist else { return }
        didLoadPersist = true
        store.loadPersisted(scope: libraryScope, keys: UserDefaults.standard.stringArray(forKey: defaultsKey) ?? [])
    }

    private static func persistLibrary() {
        UserDefaults.standard.set(store.persistedKeys(in: libraryScope), forKey: defaultsKey)
    }

    static func contains(_ c: MusicCollection) -> Bool {
        guard case .album = c else { return false }
        loadIfNeeded()
        return store.contains(scope: scope, keys: [c.id])
    }

    static func contains(albumID raw: String) -> Bool {
        loadIfNeeded()
        return store.contains(scope: scope, keys: ["album-\(raw)"])
    }

    /// Filter a *home* display list. A successful zero-playable load stays hidden even if
    /// MusicKit metadata later reports `trackCount >= 1` (that used to put concert/empty
    /// albums like 「Eason Chan Duo Concert 2010」 back on 首页). Playlists and library-songs pass through.
    /// Do not use this on 收藏 lists.
    static func displayed(_ list: [MusicCollection]) -> [MusicCollection] {
        loadIfNeeded()
        let s = scope
        return list.filter { c in
            guard case .album = c else { return true }
            return !store.contains(scope: s, keys: [c.id])
        }
    }

    /// Call only after a successful tracks-relationship load. `songCount` is the number of
    /// *playable* songs (those with playParameters). Zero confirms empty; otherwise restore.
    static func recordLoadedTracks(_ c: MusicCollection, songCount: Int) {
        guard case .album = c else { return }
        loadIfNeeded()
        let s = scope
        // Editions can share cover art and metadata but have different playable tracks.
        // Only the checked ID can be hidden or restored; legacy broad keys are ignored.
        let keys = [c.id]
        let changed: Bool
        if songCount == 0 {
            knownNonEmpty.subtract(keys)
            changed = store.confirm(scope: s, keys: keys)
        } else {
            knownNonEmpty.formUnion(keys)
            changed = store.evict(scope: s, keys: keys)
        }
        if changed, s == libraryScope { persistLibrary() }
        if changed { onDisplayChange?() }
    }

    /// Still unknown: not confirmed empty, not already loaded as playable this session.
    static func needsVerification(_ c: MusicCollection) -> Bool {
        guard case .album(let album, _) = c else { return false }
        loadIfNeeded()
        return EmptyAlbumProbe.needsVerification(
            trackCount: album.trackCount,
            keys: [c.id],
            confirmed: store.keys(in: scope),
            knownNonEmpty: knownNonEmpty)
    }

#if DEBUG
    static func resetForTests() {
        store = EmptyAlbumKeyStore()
        didLoadPersist = true
        knownNonEmpty = []
        onDisplayChange = nil
    }

    static func testStore() -> EmptyAlbumKeyStore { store }
#endif
}
