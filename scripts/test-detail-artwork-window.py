#!/usr/bin/env python3
"""Exercise the real pager order, render keys and cold cover fallback without MusicKit."""
from pathlib import Path
import importlib.util
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1] / "Side.A/Side.A"
library = (root / "Views/LibraryView.swift").read_text()
views = (root / "AppleMusicViews.swift").read_text()
sleeve = (root / "Components/SleeveArtwork.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
block = blocks.block
for marker in ("private func openCollection(", "private func pageAlbum(", "private func jumpToAlbum("):
    assert "prefetchNeighbours()" in block(library, marker), marker
warmup = block(library, "private func prefetchNeighbours()")
assert "detailArtworkWarmup?.cancel()" in warmup
assert "ArtworkImage(cover" in library
local_assignment = warmup[warmup.index("localDetailCovers ="):warmup.index("guard !window.isEmpty")]
assert "Image(uiImage: CaseCDArt.silver)" in block(sleeve, "struct CaseCD: View")
assert "artwork != nil || official != nil" in block(sleeve, "struct SleeveCutout:")
assert "artwork != nil || official != nil" in block(sleeve, "struct CaseCDPrint:")

swift = r"""
import Foundation
typealias UIImage = String
struct Artwork: Hashable {
    let id: String
    func url(width: Int, height: Int) -> URL? {
        let scheme = id == "local" ? "musicKit" : "https"
        return URL(string: "\(scheme)://example.invalid/\(id)/\(width)")
    }
}
struct OfficialCoverQuery { let id: String }
struct MusicCollection {
    let id: String
    var artwork: Artwork? { Artwork(id: id) }
    var officialQuery: OfficialCoverQuery { .init(id: id) }
}
struct Library { var collections: [MusicCollection] }
struct Model { var extPageList: [MusicCollection]? }
struct Host {
    var music: Library
    var zm = Model()
    var currentPageKey = 1002
    var selectedCollection: MusicCollection?
""" + block(library, "func detailPageWindow(") + r"""
}
enum ArtworkFill {
""" + block(views, "static func pixels(side:") + r"""
}
enum ShownCover {
    static func image(artwork: Artwork?, official: OfficialCoverQuery?, pixels: [Int]) -> UIImage? {
        artwork?.id == "retained" && pixels.contains(448) ? "wall" : nil
    }
}
struct OfficialCoverStore {
    static let shared = Self()
    func warmCached(_ items: [OfficialCoverQuery], pixelSize: Int) async {}
}
final class ArtworkCache: @unchecked Sendable {
    static let homeCrateCoverPixelSize = 448
    let lock = NSLock()
    var images: [URL: UIImage] = [:]
    func cached(for url: URL, pixelSize: Int) -> UIImage? { lock.withLock { images[url] } }
    func cachedHomeCover(for url: URL) -> UIImage? { cached(for: url, pixelSize: 448) }
    func preview(for art: Artwork?) -> UIImage? { nil }
    func rememberPreview(_ url: URL, pixelSize: Int, source: String) {}
    func warmCachedImage(for url: URL, pixelSize: Int) async -> UIImage? { nil }
    func homeCrateImage(for url: URL, pixelSize: Int) async -> UIImage? {
        precondition(url.scheme == "https" && url.lastPathComponent == String(pixelSize))
        let id = url.pathComponents[1]
        lock.withLock { images[url] = id }
        return id
    }
""" + "\n".join(block(views, "func " + name + "(") for name in
               ("detailPreview", "warmHomeAppleArtwork", "warmDetailArtwork")) + r"""
}
func check() async {
    let all = ["a","b","c","d","e","f","g"].map(MusicCollection.init)
    var host = Host(music: Library(collections: all), selectedCollection: all[2])
    precondition(host.detailPageWindow().map(\.id) == ["c","b","d","a","e"])
    host.zm.extPageList = [all[6],all[4],all[2],all[0],all[3],all[1]]
    host.music.collections.removeAll()
    let pages = host.detailPageWindow()
    precondition(pages.map(\.id) == ["c","e","a","g","d"])
    host.selectedCollection = all[6]
    precondition(host.detailPageWindow().map(\.id) == ["g","e","c"])
    host.selectedCollection = all[1]
    precondition(host.detailPageWindow().map(\.id) == ["b","d","a"])
    host.zm.extPageList = []
    precondition(host.detailPageWindow().map(\.id) == ["b"])

    let cache = ArtworkCache()
    let px = ArtworkFill.pixels(side: 320, scale: 3)
    precondition(px == 960 && ArtworkFill.pixels(side: 320, scale: 2) == 640)
    cache.images[Artwork(id: "e").url(width: 448, height: 448)!] = "small"
    func preview(_ id: String) -> UIImage? {
        cache.detailPreview(for: Artwork(id: id), official: nil, pixels: px)
    }
    precondition(preview("e") == "small" && preview("a") == nil && preview("retained") == "wall")
    let window = pages + [MusicCollection(id: "local")]
    let """ + local_assignment + r"""
    precondition(localDetailCovers.map(\.id) == ["local"])
    await cache.warmDetailArtwork(window, pixelSize: px)
    for item in pages {
        let url = item.artwork!.url(width: px, height: px)!
        precondition(cache.cached(for: url, pixelSize: px) == item.id)
    }
    precondition(cache.images.count == 6 && preview("b") == nil)
    print("PASS: real pager order, both boundaries, same-album fallback and exact detail-size requests")
}
Task { await check(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="detail-artwork-") as folder:
    path = Path(folder) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True, timeout=45)
