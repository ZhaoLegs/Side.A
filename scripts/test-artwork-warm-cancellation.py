#!/usr/bin/env python3
"""Exercise the actual warm loop with a deterministic in-flight batch barrier."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicViews.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
warm = motion.block(source, "func warmHomeAppleArtwork(")
retry = motion.block(source, "func homeCrateImage(")
memory = "\n".join(motion.block(source, marker) for marker in [
    "static func key(for url:", "func cached(_ key:", "func cached(for url:",
    "func rememberPreview(", "func preview(for artwork:",
])
support = r"""
import Foundation
typealias UIImage = NSNumber
enum SpotifyArtwork {
    static func image(for url: URL) -> UIImage? {
        url.absoluteString == "sidea-spotify-art://cover/playlist" ? 17 : nil
    }
}
final class URLReads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func record() { lock.withLock { count += 1 } }
    var total: Int { lock.withLock { count } }
}
struct Artwork: Sendable {
    let id: Int
    static let reads = URLReads()
    func url(width: Int, height: Int) -> URL? {
        Self.reads.record()
        if id == -1 { return URL(string: "sidea-spotify-art://cover/playlist") }
        return URL(string: "https://example.invalid/\(id)/\(width)")
    }
}
struct MusicCollection: Sendable { let artwork: Artwork? }
actor Requests {
    var urls = [URL]()
    var blocked = true
    var waiters = [CheckedContinuation<Void, Never>]()
    var arrived: CheckedContinuation<Void, Never>?
    var failedURL: URL?
    func load(_ url: URL) async -> Int? {
        urls.append(url)
        if urls.count == 8 { arrived?.resume(); arrived = nil }
        if blocked { await withCheckedContinuation { waiters.append($0) } }
        return url == failedURL ? nil : 1
    }
    func firstBatch() async {
        if urls.count < 8 { await withCheckedContinuation { arrived = $0 } }
    }
    func release() { blocked = false; waiters.forEach { $0.resume() }; waiters = [] }
    var count: Int { urls.count }
    func fail(_ url: URL) { failedURL = url }
}
final class ArtworkCache: @unchecked Sendable {
    static let homeCrateCoverPixelSize = 448
    let requests = Requests()
    let memory = NSCache<NSString, UIImage>()
    let lock = NSLock()
    var previews = [String: String]()
    func seed(_ artwork: Artwork, urlSize: Int, pixels: Int) {
        let url = artwork.url(width: urlSize, height: urlSize)!
        memory.setObject(NSNumber(value: artwork.id), forKey: Self.key(for: url, pixelSize: pixels) as NSString)
    }
    func image(for url: URL, pixelSize: Int) async -> UIImage? {
        guard await requests.load(url) != nil else { return nil }
        let result = NSNumber(value: -1)
        memory.setObject(result, forKey: Self.key(for: url, pixelSize: pixelSize) as NSString)
        return result
    }
"""
checks = r"""
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); exit(1) }
}
func run() async {
    let albums = (0..<40).map { MusicCollection(artwork: Artwork(id: $0)) }
    let cancelled = ArtworkCache()
    let job = Task { await cancelled.warmHomeAppleArtwork(albums) }
    await cancelled.requests.firstBatch()
    job.cancel()
    await cancelled.requests.release()
    check(await job.value == false, "cancelled artwork warming must not report that covers are ready")
    check(await cancelled.requests.count == 8,
          "cancelled view must finish its shared in-flight batch without scheduling the remaining 32 covers")
    check(Artwork.reads.total == 16, "only prepare the first eight artwork and preview URLs before cancellation")
    let complete = ArtworkCache()
    await complete.requests.release()
    check(await complete.warmHomeAppleArtwork(albums), "successful warming must report prepared covers")
    check(await complete.requests.count == albums.count, "active view must be able to warm every cover")
    for mixed in [false, true] {
        let cache = ArtworkCache(), size = mixed ? 320 : 448
        await cache.requests.release()
        for album in albums {
            let art = album.artwork!
            switch mixed ? art.id % 4 : 0 {
            case 0: cache.seed(art, urlSize: size, pixels: size)
            case 1: cache.seed(art, urlSize: size, pixels: 96)
            case 2: cache.seed(art, urlSize: 96, pixels: size)
            default: break
            }
        }
        check(await cache.warmHomeAppleArtwork(albums, pixelSize: size), "warm batch must succeed")
        check(await cache.requests.count == (mixed ? 30 : 0), "only exact URL and size hits bypass loading")
        for album in albums {
            let id = album.artwork!.id
            check(cache.preview(for: album.artwork)?.intValue == (mixed && id % 4 != 0 ? -1 : id),
                  "preview must reference the requested size on hits and misses")
        }
    }
    let failed = ArtworkCache()
    await failed.requests.release()
    await failed.requests.fail(URL(string: "https://example.invalid/7/448")!)
    check(await failed.warmHomeAppleArtwork(albums) == false,
          "a permanently failed cover must report incomplete artwork after bounded retries")
    check(await failed.requests.count == albums.count + 2,
          "only the failed cover may consume the two extra retry attempts")
    let remote = ArtworkCache(), playlist = Artwork(id: -1)
    await remote.requests.release()
    check(await remote.warmHomeAppleArtwork([MusicCollection(artwork: playlist)]),
          "App Remote artwork should already be ready in memory")
    check(await remote.requests.count == 0, "App Remote identifiers must not reach the network")
    check(remote.preview(for: playlist) == 17, "App Remote artwork should be visible at every preview size")
    check(remote.cached(for: playlist.url(width: 448, height: 448)!, pixelSize: 960) == 17,
          "App Remote artwork should also be available to the CD at full size")
    print("PASS: artwork warm cancellation, retries, full and partial exact-size hits, preview registration")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-artwork-cancel-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + memory + "\n" + retry + "\n" + warm + "\n}\n" + checks)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=20)
