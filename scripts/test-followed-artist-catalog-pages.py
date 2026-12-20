#!/usr/bin/env python3
"""Verify followed catalog loading consumes every MusicKit relationship page."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
loader = blocks.block(source, "private func loadFollowedArtistAlbums").replace("private ", "")
swift = r"""
import Foundation
struct MusicItemID: Equatable { let rawValue: String; init(_ value: String) { rawValue = value } }
struct Album { let id: String }
enum Relationship { case albums }
enum Fixtures {
    static var pageCount = 16
    static var requested: [Int] = []
    static var failingPage: Int?
    static var returnedWrongArtist = false
}
enum Failure: Error { case network }
struct Page: Sequence {
    let index: Int
    var hasNextBatch: Bool { index + 1 < Fixtures.pageCount }
    func makeIterator() -> IndexingIterator<[Album]> {
        [Album(id: "page-\(index)-a"), Album(id: "page-\(index)-b")].makeIterator()
    }
    func nextBatch() async throws -> Page {
        let next = index + 1
        Fixtures.requested.append(next)
        if Fixtures.failingPage == next { throw Failure.network }
        return Page(index: next)
    }
}
struct Artist {
    let id: MusicItemID
    var albums: Page? { Page(index: 0) }
    func with(_ relationships: [Relationship]) async throws -> Artist { self }
}
struct Response<T> { let items: [T] }
struct MusicCatalogResourceRequest<T> {
    let artistID: MusicItemID
    init(matching: KeyPath<T, MusicItemID>, equalTo: MusicItemID) { artistID = equalTo }
    func response() async throws -> Response<T> {
        Fixtures.returnedWrongArtist = artistID.rawValue != "300117743"
        return Response(items: [Artist(id: artistID) as! T])
    }
}
@MainActor final class Store {
    struct FollowedArtist { let id: String; let name: String }
    var accessGeneration = 0
    func canApply(_ generation: Int) -> Bool { generation == accessGeneration }
""" + loader + r"""
}
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { print("FAIL: \(message)"); exit(1) }
}
@MainActor func run() async {
    let store = Store()
    let artist = Store.FollowedArtist(id: "300117743", name: "周杰伦")
    let albums = await store.loadFollowedArtistAlbums(artist, generation: 0)
    check(albums?.count == 32 && Fixtures.requested == Array(1..<16),
          "Catalog loading must keep all albums beyond the old ten-page cap")
    check(!Fixtures.returnedWrongArtist, "Catalog relationship must resolve by followed artist ID")
    Fixtures.failingPage = 3
    let failedAlbums = await store.loadFollowedArtistAlbums(artist, generation: 0)
    check(failedAlbums == nil,
          "A failed page must retain the prior complete snapshot rather than publish a partial catalog")
    Fixtures.failingPage = nil
    store.accessGeneration = 1
    let revokedAlbums = await store.loadFollowedArtistAlbums(artist, generation: 0)
    check(revokedAlbums == nil,
          "Revoked generation must not publish catalog data")
    print("PASS: complete artist relationship pagination, failed-page fallback and access generation")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-follow-pages-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True)
