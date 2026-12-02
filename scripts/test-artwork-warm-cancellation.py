#!/usr/bin/env python3
"""Exercise the actual warm loop with a deterministic in-flight batch barrier."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/AppleMusicViews.swift").read_text()
spec = importlib.util.spec_from_file_location("motion", Path(__file__).with_name("check-crate-motion.py"))
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
warm = motion.block(source, "func warmHomeAppleArtwork(")
retry = motion.block(source, "func homeCrateImage(")
support = r"""
import Foundation
typealias UIImage = Int
struct Artwork: Sendable {
    let id: Int
    func url(width: Int, height: Int) -> URL? { URL(string: "https://example.invalid/\(id)/\(width)") }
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
final class ArtworkCache: Sendable {
    static let homeCrateCoverPixelSize = 448
    let requests = Requests()
    func image(for url: URL, pixelSize: Int) async -> Int? { await requests.load(url) }
    func rememberPreview(_ url: URL, pixelSize: Int, source: String) {}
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
    let complete = ArtworkCache()
    await complete.requests.release()
    check(await complete.warmHomeAppleArtwork(albums), "successful warming must report prepared covers")
    check(await complete.requests.count == albums.count, "active view must be able to warm every cover")
    let failed = ArtworkCache()
    await failed.requests.release()
    await failed.requests.fail(URL(string: "https://example.invalid/7/448")!)
    check(await failed.warmHomeAppleArtwork(albums) == false,
          "a permanently failed cover must report incomplete artwork after bounded retries")
    check(await failed.requests.count == albums.count + 2,
          "only the failed cover may consume the two extra retry attempts")
    print("PASS: cancelled warming stops after its owned batch; active warming prepares all 40 covers")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-artwork-cancel-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text(support + retry + "\n" + warm + "\n}\n" + checks)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=20)
