import CryptoKit
import Foundation
import MusicKit
import UIKit
import WidgetKit

/// Publishes a Widget-ready snapshot of the old search pile. Does not change playback or navigation semantics.
@MainActor
enum ArtistPileWidgetBridge {
    private static var publishTask: Task<Void, Never>?
    private static var artworkTask: Task<Void, Never>?
    private static let coverPixelSize = 360
    private static let pendingKey = "vinyl.pendingWidgetAlbumID"
    private static let widgetKind = "SideAArtistPile"

    static func schedulePublish(from music: AppleMusicStore) {
        publishTask?.cancel()
        publishTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard await waitForIdleLid() else { return }
            publish(from: music)
        }
    }

    // Keep the collection scan and JPEG writes off the lid's animation frames.
    // A newer track or authorization loss cancels the wait immediately.
    private static func waitForIdleLid() async -> Bool {
        while !Task.isCancelled && FrameRamp.isRunning(.lid) {
            try? await Task.sleep(for: .milliseconds(80))
        }
        return !Task.isCancelled
    }

    static func clearOnAuthorizationLoss() {
        publishTask?.cancel()
        publishTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        if let id = UserDefaults.standard.string(forKey: pendingKey), !DemoLibrary.isDemoID(id) {
            UserDefaults.standard.removeObject(forKey: pendingKey)
        }
        if let snapshot = ArtistPileStore.load(),
           snapshot.albums.allSatisfy({ DemoLibrary.isDemoID($0.id) }) {
            ArtistPileStore.pruneCovers(keeping: Set(snapshot.albums.compactMap(\.artworkFileName)))
            return
        }
        if ArtistPileStore.clear() {
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
        }
    }

    static func publish(from music: AppleMusicStore) {
        var previous = ArtistPileStore.load()
        var picked = albumsForPile(music)
        if MusicAuthorization.currentStatus != .authorized {
            if previous?.albums.contains(where: { !DemoLibrary.isDemoID($0.id) }) == true {
                clearOnAuthorizationLoss()
                previous = nil
            }
            picked.albums.removeAll { !DemoLibrary.isDemo($0) }
            picked.artist = picked.albums.first?.artist ?? ""
        }
        // Keep usable covers while a refresh is temporarily between data sets.
        if picked.albums.isEmpty, music.isLoading || music.isConnecting { return }
        var snapshot = ArtistPileSnapshot(
            artist: picked.artist,
            albums: picked.albums.map { item in
                ArtistPileAlbum(id: item.id, title: item.title, artist: item.artist,
                                catalog: item.isCatalog, artworkFileName: coverFileName(for: item))
            },
            frontID: nil,
            layoutNonce: 1,
            updatedAt: Date()
        )
        if let kept = previous?.frontID, snapshot.albums.contains(where: { $0.id == kept }) {
            snapshot.frontID = kept
        } else if let playing = currentAlbumID(in: music), snapshot.albums.contains(where: { $0.id == playing }) {
            snapshot.frontID = playing
        } else {
            snapshot.frontID = snapshot.albums.first?.id
        }
        if let previous,
           snapshot.artist == previous.artist,
           snapshot.albums == previous.albums,
           snapshot.frontID == previous.frontID,
           snapshot.layoutNonce == previous.layoutNonce {
            snapshot.updatedAt = previous.updatedAt
        }
        let snapshotChanged = snapshot != previous
        if snapshotChanged {
            guard ArtistPileStore.save(snapshot) else { return }
            artworkTask?.cancel()
            artworkTask = nil
        }
        guard artworkTask == nil else { return }
        let missing = zip(picked.albums, snapshot.albums).compactMap { collection, album -> (MusicCollection, URL)? in
            guard let name = album.artworkFileName,
                  let destination = ArtistPileStore.coverURL(fileName: name),
                  !FileManager.default.fileExists(atPath: destination.path) else { return nil }
            return (collection, destination)
        }
        guard snapshotChanged || !missing.isEmpty else { return }
        artworkTask = Task(priority: .utility) { @MainActor in
            guard await waitForIdleLid() else { return }
            defer {
                if !Task.isCancelled { artworkTask = nil }
            }
            // Put cached covers in place before the first timeline reload.
            // Only covers that still miss the cache need to wait for artwork I/O.
            let cold = missing.filter { collection, destination in
                guard let image = cachedCover(for: collection) else { return true }
                return !exportCover(image, to: destination)
            }
            if snapshotChanged {
                ArtistPileStore.pruneCovers(keeping: Set(snapshot.albums.compactMap(\.artworkFileName)))
            }
            if snapshotChanged || cold.count < missing.count {
                WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
            }
            for start in stride(from: 0, to: cold.count, by: 4) {
                guard !Task.isCancelled else { return }
                let batch = cold[start..<min(cold.count, start + 4)]
                let filled = await withTaskGroup(of: Bool.self) { group in
                    for (item, destination) in batch {
                        group.addTask { @MainActor in await hydrateCover(for: item, to: destination) }
                    }
                    var filled = false
                    for await success in group { filled = success || filled }
                    return filled
                }
                guard !Task.isCancelled else { return }
                if filled { WidgetCenter.shared.reloadTimelines(ofKind: widgetKind) }
            }
        }
    }

    static func open(_ url: URL, music: AppleMusicStore, zoom: LibraryZoomModel? = nil) {
        guard let id = ArtistPileDeepLink.albumID(from: url), canOpenAlbum(id) else { return }
        UserDefaults.standard.set(id, forKey: pendingKey)
        consumePendingOpenIfPossible(music: music, zoom: zoom)
    }

    static func consumePendingOpen(music: AppleMusicStore, zoom: LibraryZoomModel) {
        consumePendingOpenIfPossible(music: music, zoom: zoom)
    }

    private static func consumePendingOpenIfPossible(music: AppleMusicStore, zoom: LibraryZoomModel?) {
        guard let id = UserDefaults.standard.string(forKey: pendingKey), !id.isEmpty else { return }
        guard canOpenAlbum(id) else {
            UserDefaults.standard.removeObject(forKey: pendingKey)
            return
        }
        // Detail presentation pauses the home crate. Let its first layout and
        // artwork settle before opening, otherwise the launch overlay never ends.
        guard let zoom, zoom.homeStartupReady else { return }
        if applyOpen(id, music: music, zoom: zoom) {
            UserDefaults.standard.removeObject(forKey: pendingKey)
        }
    }

    private static func canOpenAlbum(_ id: String) -> Bool {
        MusicAuthorization.currentStatus == .authorized || DemoLibrary.isDemoID(id)
    }

    @discardableResult
    private static func applyOpen(_ id: String, music: AppleMusicStore, zoom: LibraryZoomModel) -> Bool {
        guard let collection = lookup(id, in: music) else { return false }
        zoom.tab = .library
        zoom.inlineSearch = false
        zoom.homeRequest = HomeRequest(kind: .widgetOpen(collection))
        return true
    }

    static func lookup(_ id: String, in music: AppleMusicStore) -> MusicCollection? {
        let pools = music.collections + music.lovedItems + music.recommended + music.recentlyPlayed + music.topPins
        if let hit = pools.first(where: { $0.id == id }) { return hit }
        if let album = music.albums.first(where: { "album-\($0.id)" == id }) {
            return .album(album, catalog: false)
        }
        return nil
    }

    private static func currentAlbumID(in music: AppleMusicStore) -> String? {
        let pools = music.collections + music.lovedItems + music.recommended + music.recentlyPlayed + music.topPins
        if let song = music.currentSong {
            if let hit = pools.first(where: { collection in
                if case .album(let album, _) = collection {
                    return album.title.caseInsensitiveCompare(song.albumTitle ?? "") == .orderedSame
                        && (album.artistName.caseInsensitiveCompare(song.artistName) == .orderedSame
                            || collection.artist.caseInsensitiveCompare(music.currentArtist) == .orderedSame)
                }
                return false
            }) { return hit.id }
        }
        return nil
    }

    private struct Picked {
        var artist: String
        var albums: [MusicCollection]
    }

    private static func albumsForPile(_ music: AppleMusicStore) -> Picked {
        let pool = uniqueAlbums(music.collections + music.lovedItems + music.recentlyPlayed
                                + music.recommended + music.topPins)
        let artistHint = music.currentArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artistHint.isEmpty {
            let same = pool.filter { $0.artist.caseInsensitiveCompare(artistHint) == .orderedSame }
            if !same.isEmpty {
                return Picked(artist: same[0].artist, albums: Array(same.prefix(12)))
            }
        }
        let home = Array(uniqueAlbums(music.collections).prefix(12))
        if home.isEmpty { return Picked(artist: "", albums: Array(pool.prefix(12))) }
        let names = Set(home.map(\.artist))
        let title = names.count == 1 ? (home.first?.artist ?? "唱片堆") : "唱片堆"
        return Picked(artist: title, albums: home)
    }

    private static func uniqueAlbums(_ items: [MusicCollection]) -> [MusicCollection] {
        let albums = items.filter { if case .album = $0 { return true }; return false }
        return HomeFeed.merged(groups: [albums], identityKeys: { item in
            var keys = [item.id, HomeFeed.albumTitleArtistKey(title: item.title, artist: item.artist)]
            if let artwork = MusicCollection.artworkIdentityKey(item.artwork) {
                // MusicKit resolves the thumbnail size; the library token keeps only the original path.
                let coverIdentity = artwork.replacingOccurrences(
                    of: "/1x1[^/]*$", with: "", options: .regularExpression
                )
                keys.append(coverIdentity)
            }
            return keys
        })
    }

    private static func coverFileName(for collection: MusicCollection) -> String? {
        guard let source = collection.artwork?.url(width: 1, height: 1) else { return nil }
        let identity = Data("\(collection.id)\0\(source.absoluteString)".utf8)
        let digest = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        return digest + ".jpg"
    }

    private static func cachedCover(for collection: MusicCollection) -> UIImage? {
        guard let artwork = collection.artwork else { return nil }
        let cache = ArtworkCache.shared
        if let preview = cache.preview(for: artwork) { return preview }
        let pixels = ArtworkCache.homeCrateCoverPixelSize
        guard let url = artwork.url(width: pixels, height: pixels) else { return nil }
        return cache.cachedPreview(for: url) ?? cache.cached(for: url, pixelSize: pixels)
    }

    private static func hydrateCover(for collection: MusicCollection, to destination: URL) async -> Bool {
        guard !Task.isCancelled, let artwork = collection.artwork else { return false }
        let pixels = ArtworkCache.homeCrateCoverPixelSize
        guard let url = artwork.url(width: pixels, height: pixels),
              let image = await ArtworkCache.shared.homeCrateImage(for: url, pixelSize: coverPixelSize),
              await waitForIdleLid() else { return false }
        return exportCover(image, to: destination)
    }

    /// Widget extensions have a much smaller memory budget than the app.
    /// Never export a full-resolution preview for a small cover tile.
    private static func exportCover(_ image: UIImage, to dest: URL) -> Bool {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return false }
        let ratio = min(1, CGFloat(coverPixelSize) / max(size.width, size.height))
        let outputSize = CGSize(width: size.width * ratio, height: size.height * ratio)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: outputSize, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: outputSize))
        }
        guard let data = resized.jpegData(compressionQuality: 0.84) else { return false }
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: dest, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
