#!/usr/bin/env python3
"""Exercise actual publishing/export code with cold, delayed and cancelled artwork."""
from pathlib import Path
import argparse
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--source", type=Path, default=root / "Side.A/Side.A/ArtistPileWidgetBridge.swift")
args = parser.parse_args()
bridge = args.source.read_text()
shared = (root / "Side.A/WidgetShared/ArtistPileSnapshot.swift").read_text()
production = (
    bridge[:bridge.index("    static func open(")]
    + r'''
    struct Picked { var artist: String; var albums: [MusicCollection] }
    static func albumsForPile(_ music: AppleMusicStore) -> Picked {
        Picked(artist: "Artist", albums: music.collections)
    }
    static func currentAlbumID(in music: AppleMusicStore) -> String? { nil }
    static func consumePendingOpenIfPossible(music: AppleMusicStore, zoom: LibraryZoomModel?) {}
'''
    + bridge[bridge.index("    private static func coverFileName"): ]
).replace("import UIKit\n", "").replace("import WidgetKit\n", "").replace("import MusicKit\n", "") \
    .replace("UserDefaults.standard", "WidgetTestDefaults.shared").replace("private ", "")

swift = "import Foundation\n" + shared + r'''

// UIKit boundaries record the pixel dimensions written by the production renderer.
final class UIImage {
    static var jpegWrites = 0
    var size: CGSize
    var scale: CGFloat
    init(_ width: CGFloat, _ height: CGFloat, scale: CGFloat = 1) {
        self.size = CGSize(width: width, height: height)
        self.scale = scale
    }
    func draw(in rect: CGRect) {}
    func jpegData(compressionQuality: CGFloat) -> Data? {
        Self.jpegWrites += 1
        return Data("\(Int(size.width * scale)),\(Int(size.height * scale))".utf8)
    }
}
final class UIGraphicsImageRendererFormat {
    var scale: CGFloat = 3
    var opaque = false
}
final class UIGraphicsImageRenderer {
    let size: CGSize
    let format: UIGraphicsImageRendererFormat
    init(size: CGSize, format: UIGraphicsImageRendererFormat) {
        self.size = size
        self.format = format
    }
    func image(actions: (Int) -> Void) -> UIImage {
        actions(0)
        return UIImage(size.width, size.height, scale: format.scale)
    }
}
struct Artwork {
    var source: URL
    func url(width: Int, height: Int) -> URL? { source }
}
struct MusicCollection {
    var id: String
    var title: String
    var artist = "Artist"
    var isCatalog = true
    var artwork: Artwork?
}
enum MusicAuthorization {
    enum Status { case authorized, denied }
    static var currentStatus = Status.authorized
}
enum DemoLibrary {
    static func isDemoID(_ id: String) -> Bool { id.hasPrefix("demo-") }
    static func isDemo(_ collection: MusicCollection) -> Bool { isDemoID(collection.id) }
}
final class WidgetTestDefaults {
    static let shared = WidgetTestDefaults()
    var values: [String: String] = [:]
    func string(forKey key: String) -> String? { values[key] }
    func removeObject(forKey key: String) { values[key] = nil }
}
@MainActor final class AppleMusicStore {
    var collections: [MusicCollection] = []
    var isLoading = false
    var isConnecting = false
}
@MainActor final class LibraryZoomModel {}
@MainActor enum FrameRamp {
    enum Channel { case lid }
    static var running = false
    static var checks = 0
    static func isRunning(_ channel: Channel) -> Bool {
        checks += 1
        return running
    }
}
@MainActor final class WidgetCenter {
    static let shared = WidgetCenter()
    var reloads = 0
    var coversAtReload: [Set<String>] = []
    func reloadTimelines(ofKind: String) {
        reloads += 1
        let available = ArtistPileStore.load()?.albums.compactMap { album -> String? in
            guard let name = album.artworkFileName,
                  let url = ArtistPileStore.coverURL(fileName: name),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return name
        } ?? []
        coversAtReload.append(Set(available))
    }
}
@MainActor final class ArtworkCache {
    static let shared = ArtworkCache()
    static let homeCrateCoverPixelSize = 448
    var memory: [URL: UIImage] = [:]
    var disk: [URL: UIImage] = [:]
    var network: [URL: UIImage] = [:]
    var delayed: Set<URL> = []
    var waiting: [URL: CheckedContinuation<UIImage?, Never>] = [:]
    var requests: [URL] = []
    func preview(for artwork: Artwork?) -> UIImage? {
        artwork.flatMap { memory[$0.source] }
    }
    func cachedPreview(for url: URL) -> UIImage? { memory[url] }
    func cached(for url: URL, pixelSize: Int) -> UIImage? { memory[url] }
    func homeCrateImage(for url: URL, pixelSize: Int) async -> UIImage? {
        requests.append(url)
        if delayed.contains(url) {
            return await withCheckedContinuation { waiting[url] = $0 }
        }
        return disk[url] ?? network[url]
    }
}
''' + production + r'''

@MainActor func flush() async {
    for _ in 0..<200 { await Task.yield() }
}
@MainActor func run() async {
    var failures: [String] = []
    func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures.append(message) }
    }
    func album(_ id: String) -> MusicCollection {
        MusicCollection(id: id, title: id,
                        artwork: Artwork(source: URL(string: "https://music.example/\(id)")!))
    }
    func dimensions(_ collection: MusicCollection) -> String? {
        guard let name = ArtistPileWidgetBridge.coverFileName(for: collection),
              let url = ArtistPileStore.coverURL(fileName: name),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func waitForLidCheck() async {
        let initial = FrameRamp.checks
        for _ in 0..<100 {
            if FrameRamp.checks > initial { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        check(false, "widget work must check the lid before touching the snapshot or exporting artwork")
    }
    let temporary = FileManager.default.temporaryDirectory
        .appendingPathComponent("widget-publish-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    ArtistPileStore.containerOverride = temporary
    defer { try? FileManager.default.removeItem(at: temporary) }
    let cache = ArtworkCache.shared
    let music = AppleMusicStore()
    let memoryAlbum = album("memory")
    let diskAlbum = album("disk")
    let networkAlbum = album("network")
    cache.memory[memoryAlbum.artwork!.source] = UIImage(1536, 1536)
    cache.disk[diskAlbum.artwork!.source] = UIImage(768, 768)
    cache.network[networkAlbum.artwork!.source] = UIImage(900, 600, scale: 3)
    music.collections = [memoryAlbum, diskAlbum, networkAlbum]
    ArtistPileWidgetBridge.publish(from: music)
    let before = ArtistPileStore.load()!
    let firstReload = WidgetCenter.shared.reloads
    await flush()
    check(dimensions(memoryAlbum) == "360,360", "large in-memory artwork must export at most 360 pixels")
    check(dimensions(diskAlbum) == "360,360", "cold disk artwork must hydrate and export")
    check(dimensions(networkAlbum) == "360,240", "missing artwork must hydrate and remain bounded at screen scale 3")
    check(cache.requests.contains(diskAlbum.artwork!.source), "memory misses must request the shared disk/network cache")
    check(WidgetCenter.shared.reloads > firstReload, "newly filled covers must refresh the widget")
    check(WidgetCenter.shared.coversAtReload.first?.contains(ArtistPileWidgetBridge.coverFileName(for: memoryAlbum)!) == true,
          "the first timeline reload must include covers already cached in memory")
    check(ArtistPileStore.load()?.updatedAt == before.updatedAt, "artwork refresh must preserve the random-flip epoch")
    let writes = UIImage.jpegWrites
    let reloads = WidgetCenter.shared.reloads
    ArtistPileWidgetBridge.publish(from: music)
    await flush()
    check(ArtistPileStore.load()?.updatedAt == before.updatedAt, "unchanged content must preserve its epoch on later publishes")
    check(UIImage.jpegWrites == writes, "unchanged covers must not be encoded again")
    check(WidgetCenter.shared.reloads == reloads, "unchanged content must not reload the timeline")

    music.collections = []
    music.isLoading = true
    ArtistPileWidgetBridge.publish(from: music)
    check(ArtistPileStore.load()?.albums == before.albums, "transient empty home loading must preserve usable covers")
    music.isLoading = false
    music.isConnecting = true
    ArtistPileWidgetBridge.publish(from: music)
    check(ArtistPileStore.load()?.albums == before.albums, "connection loading must preserve usable covers")
    music.isConnecting = false
    ArtistPileWidgetBridge.publish(from: music)
    await flush()
    check(ArtistPileStore.load()?.albums.isEmpty == true, "final empty home must clear the widget")
    check(dimensions(memoryAlbum) == nil && dimensions(diskAlbum) == nil && dimensions(networkAlbum) == nil,
          "unreferenced artwork must be pruned")

    // A track change during the lid animation must supersede the old request.
    FrameRamp.running = true
    let idleReloads = WidgetCenter.shared.reloads
    music.collections = [diskAlbum]
    ArtistPileWidgetBridge.schedulePublish(from: music)
    await waitForLidCheck()
    check(ArtistPileStore.load()?.albums.isEmpty == true && WidgetCenter.shared.reloads == idleReloads,
          "the widget must leave the prior snapshot alone while the lid moves")
    let pending = ArtistPileWidgetBridge.publishTask
    music.collections = [memoryAlbum]
    ArtistPileWidgetBridge.schedulePublish(from: music)
    await pending?.value
    check(pending?.isCancelled == true, "a superseded publish must stop waiting for the lid")
    await waitForLidCheck()
    check(ArtistPileStore.load()?.albums.isEmpty == true, "the replacement must also wait for the lid")
    FrameRamp.running = false
    await ArtistPileWidgetBridge.publishTask?.value
    await ArtistPileWidgetBridge.artworkTask?.value
    check(ArtistPileStore.load()?.albums.map(\.id) == ["memory"] && dimensions(memoryAlbum) == "360,360",
          "the newest scheduled publish must run after the lid stops")
    check(WidgetCenter.shared.reloads == idleReloads + 1 && dimensions(diskAlbum) == nil,
          "only the newest scheduled snapshot may reload the widget")

    let old = album("cancelled")
    cache.delayed.insert(old.artwork!.source)
    music.collections = [old]
    ArtistPileWidgetBridge.publish(from: music)
    await flush()
    check(cache.waiting[old.artwork!.source] != nil, "missing artwork must run asynchronously")
    music.collections = [memoryAlbum]
    ArtistPileWidgetBridge.publish(from: music)
    await flush()
    let afterReplacement = WidgetCenter.shared.reloads
    cache.waiting.removeValue(forKey: old.artwork!.source)?.resume(returning: UIImage(1200, 1200))
    await flush()
    check(dimensions(old) == nil, "cancelled artwork must not write stale covers")
    check(WidgetCenter.shared.reloads == afterReplacement,
          "cancelled artwork must not reload a replaced snapshot")
    check(ArtistPileStore.load()?.albums.map(\.id) == ["memory"], "slow old artwork must not overwrite newer content")

    var changedCover = memoryAlbum
    changedCover.artwork = Artwork(source: URL(string: "https://music.example/memory-v2")!)
    cache.memory[changedCover.artwork!.source] = UIImage(180, 240)
    music.collections = [changedCover]
    let scheduledAt = ContinuousClock.now
    ArtistPileWidgetBridge.schedulePublish(from: music)
    await ArtistPileWidgetBridge.publishTask?.value
    check(ContinuousClock.now - scheduledAt >= .milliseconds(250), "idle publication must preserve the debounce")
    await ArtistPileWidgetBridge.artworkTask?.value
    check(dimensions(memoryAlbum) == nil && dimensions(changedCover) == "180,240",
          "a changed artwork URL must replace the cover for the same album")

    let revoking = album("revoking")
    cache.delayed.insert(revoking.artwork!.source)
    music.collections = [changedCover, revoking]
    ArtistPileWidgetBridge.publish(from: music)
    await flush()
    check(cache.waiting[revoking.artwork!.source] != nil, "revocation must exercise a pending artwork task")
    WidgetTestDefaults.shared.values[ArtistPileWidgetBridge.pendingKey] = changedCover.id
    FrameRamp.running = true
    ArtistPileWidgetBridge.schedulePublish(from: music)
    await waitForLidCheck()
    let deferred = ArtistPileWidgetBridge.publishTask
    cache.waiting.removeValue(forKey: revoking.artwork!.source)?.resume(returning: UIImage(1200, 1200))
    await flush()
    check(dimensions(revoking) == nil, "artwork arriving mid-animation must wait before JPEG export")
    MusicAuthorization.currentStatus = .denied
    ArtistPileWidgetBridge.clearOnAuthorizationLoss()
    check(ArtistPileStore.load() == nil, "revocation must clear the snapshot even while the lid is moving")
    FrameRamp.running = false
    await deferred?.value
    await flush()
    check(ArtistPileStore.load() == nil, "revocation must delete the personal snapshot")
    check(dimensions(changedCover) == nil && dimensions(revoking) == nil,
          "revocation must delete personal covers and fence in-flight writes")
    check(WidgetTestDefaults.shared.values[ArtistPileWidgetBridge.pendingKey] == nil,
          "revocation must discard pending personal deep links")

    let demo = album("demo-sample")
    cache.memory[demo.artwork!.source] = UIImage(240, 240)
    music.collections.append(demo)
    ArtistPileWidgetBridge.publish(from: music)
    await flush()
    check(ArtistPileStore.load()?.albums.map(\.id) == ["demo-sample"],
          "publication without Music authorization must limit results to bundled albums")
    ArtistPileWidgetBridge.clearOnAuthorizationLoss()
    check(ArtistPileStore.load()?.albums.map(\.id) == ["demo-sample"] && dimensions(demo) == "240,240",
          "refreshing an already unauthorized session must keep the Widget's bundled data")

    MusicAuthorization.currentStatus = .authorized
    music.collections = [changedCover]
    ArtistPileWidgetBridge.publish(from: music)
    await flush()
    MusicAuthorization.currentStatus = .denied
    music.isConnecting = true
    ArtistPileWidgetBridge.publish(from: music)
    check(ArtistPileStore.load() == nil && dimensions(changedCover) == nil,
          "cold launch must remove a prior personal snapshot before a pending connection completes")

    if !failures.isEmpty {
        failures.forEach { FileHandle.standardError.write(Data("FAIL: \($0)\n".utf8)) }
        exit(1)
    }
    print("PASS: widget artwork hydration, 360px export, reuse, pruning, lid deferral, cancellation and revocation")
}
@main struct TestMain {
    static func main() async { await run() }
}
'''

with tempfile.TemporaryDirectory(prefix="vinyl-widget-artwork-") as tmp:
    directory = Path(tmp)
    source = directory / "main.swift"
    source.write_text(swift)
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "5", str(source),
                    "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True, timeout=20)
