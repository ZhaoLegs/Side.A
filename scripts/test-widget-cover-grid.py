#!/usr/bin/env python3
"""Exercise flush widget geometry and deterministic, single-cover timeline updates."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
snapshot = (root / "Vinyl/WidgetShared/ArtistPileSnapshot.swift").read_text()
swift = snapshot + r'''

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

func fixture(_ count: Int) -> ArtistPileSnapshot {
    ArtistPileSnapshot(
        artist: "Artist",
        albums: (0..<count).map {
            ArtistPileAlbum(id: "album-\($0)", title: "Album \($0)", artist: "Artist",
                            catalog: true, artworkFileName: nil)
        },
        frontID: count > 2 ? "album-2" : nil,
        layoutNonce: 7,
        updatedAt: Date(timeIntervalSince1970: 1_790_000_000)
    )
}

check(ArtistPileGridFormat.medium.capacity == 3, "medium must contain three covers")
check(ArtistPileGridFormat.large.capacity == 9, "large must contain nine covers")
let medium = ArtistPileGridLayout(size: CGSize(width: 364, height: 170), format: .medium)
check(medium.side > 364 / 4, "three covers larger than previous four")
check(medium.side == 364 / 3, "medium width equals one third")
check(medium.frame(for: 2).maxX == 364, "medium fills full width")
check(medium.frame(for: 1).maxY == 170, "equal columns fill full height")
check(ArtistPileFlipTimeline.interval >= 300, "respect WidgetKit timeline budget")

for format in [ArtistPileGridFormat.medium, .large] {
    for size in [CGSize(width: 360, height: 170), CGSize(width: 360, height: 380)] {
        let layout = ArtistPileGridLayout(size: size, format: format)
        check(layout.frame(for: 0).origin == .zero, "covers start at the top left")
        for slot in 0..<format.capacity {
            let frame = layout.frame(for: slot)
            if format == .large {
                check(frame.width == frame.height, "large square cover unchanged")
            } else {
                check(frame.width == size.width / 3, "equal third width")
                check(frame.height == size.height && frame.minY == 0, "full height without stagger")
                check(frame.minX == CGFloat(slot) * size.width / 3, "equal column origins")
            }
            check(frame.minX >= 0 && frame.minY >= 0, "inside bounds")
            check(frame.maxX <= size.width && frame.maxY <= size.height, "inside bounds")
            if slot % format.columns > 0 {
                check(layout.frame(for: slot - 1).maxX == frame.minX, "no horizontal gap")
            }
            if format == .large && slot >= format.columns {
                check(layout.frame(for: slot - format.columns).maxY == frame.minY, "no vertical gap")
            }
        }
    }

    for albumCount in [0, 1, 3, 4, 9, 12] {
        let snapshot = fixture(albumCount)
        let start = snapshot.updatedAt
        let frames = ArtistPileFlipTimeline.frames(snapshot: snapshot, format: format,
                                                   from: start, count: 40)
        check(frames.count == (albumCount == 0 ? 1 : 40), "timeline count")
        if albumCount == 0 {
            check(frames[0].tiles.isEmpty, "empty snapshot")
            continue
        }
        check(frames[0].tiles.first?.albumIndex == snapshot.frontIndex, "front cover remains first")
        let visibleCount = min(albumCount, format.capacity)
        var changedSlots = Set<Int>()
        for (step, frame) in frames.enumerated() {
            check(frame.tiles.count == visibleCount, "show available covers without repeating to fill slots")
            check(frame.tiles.map(\.id) == Array(0..<visibleCount), "stable slot identity")
            check(frame.tiles.allSatisfy { snapshot.albums.indices.contains($0.albumIndex) },
                  "album indices remain valid")
            check(Set(frame.tiles.map(\.albumIndex)).count == visibleCount,
                  "no repeated covers in any frame")
            if step == 0 { continue }
            let previous = frames[step - 1]
            check(frame.date.timeIntervalSince(previous.date) == ArtistPileFlipTimeline.interval,
                  "one system update interval")
            let changes = zip(previous.tiles, frame.tiles).filter { $0 != $1 }
            check(changes.count == 1, "only one tile changes per entry")
            let change = changes[0]
            changedSlots.insert(change.1.id)
            check(change.1.flipRevision > change.0.flipRevision, "flip identity changes")
            if albumCount > format.capacity {
                check(change.0.albumIndex != change.1.albumIndex, "replace with another album")
                check(!previous.tiles.contains { $0.albumIndex == change.1.albumIndex },
                      "prefer an album not already displayed")
            }
            let reload = ArtistPileFlipTimeline.frames(snapshot: snapshot, format: format,
                                                       from: frame.date, count: 2)
            check(reload[0].tiles == frame.tiles, "reload must not reshuffle the wall")
        }
        check(!changedSlots.isEmpty, "random updates reach an existing slot")
        if visibleCount > 1 {
            check(changedSlots.count > 1, "random updates reach multiple slots")
        }
        let between = start.addingTimeInterval(ArtistPileFlipTimeline.interval * 7 + 17)
        let partial = ArtistPileFlipTimeline.frames(snapshot: snapshot, format: format,
                                                    from: between, count: 3)
        check(partial[0].date == between, "first entry is usable immediately")
        check(partial[0].tiles == frames[7].tiles, "same interval has the same covers")
        check(partial[1].date == frames[8].date, "next entry stays anchored")
        check(ArtistPileFlipTimeline.frames(snapshot: snapshot, format: format,
                                            from: start.addingTimeInterval(-60), count: 2)[0].tiles
              == frames[0].tiles, "future snapshot cannot underflow")
    }
}

func checkUniqueTimeline(_ snapshot: ArtistPileSnapshot, expectedCount: Int) {
    for format in [ArtistPileGridFormat.medium, .large] {
        let frames = ArtistPileFlipTimeline.frames(snapshot: snapshot, format: format,
                                                   from: snapshot.updatedAt, count: 40)
        check(frames[0].tiles.first?.albumIndex == snapshot.frontIndex, "preferred alias remains first")
        for frame in frames {
            let albums = frame.tiles.map { snapshot.albums[$0.albumIndex] }
            check(albums.count == min(expectedCount, format.capacity), "duplicate records use one tile")
            check(Set(albums.map(\.id)).count == albums.count, "duplicate IDs never reappear")
            check(Set(albums.compactMap(\.artworkFileName)).count
                  == albums.compactMap(\.artworkFileName).count, "same cover file never reappears")
        }
        for (previous, next) in zip(frames, frames.dropFirst()) {
            check(zip(previous.tiles, next.tiles).filter { $0 != $1 }.count == 1,
                  "deduplicated timeline still flips one cover")
            let reload = ArtistPileFlipTimeline.frames(snapshot: snapshot, format: format,
                                                       from: next.date, count: 1)
            check(reload[0].tiles == next.tiles, "deduplicated timeline survives reloads")
        }
    }
}

var duplicateIDs = fixture(3)
duplicateIDs.albums = (0..<12).map { duplicateIDs.albums[$0 % 3] }
checkUniqueTimeline(duplicateIDs, expectedCount: 3)

var duplicateMetadata = fixture(3)
duplicateMetadata.albums.append(ArtistPileAlbum(
    id: "library-alias", title: " ＡＬＢＵＭ ２ ", artist: " ARTIST ",
    catalog: false, artworkFileName: nil
))
duplicateMetadata.frontID = "library-alias"
checkUniqueTimeline(duplicateMetadata, expectedCount: 3)

var duplicateFiles = fixture(12)
duplicateFiles.albums = duplicateFiles.albums.enumerated().map { index, source in
    var album = source
    album.artworkFileName = "shared-\(index % 5).jpg"
    return album
}
checkUniqueTimeline(duplicateFiles, expectedCount: 5)

let oldSnapshot = fixture(12)
let late = oldSnapshot.updatedAt.addingTimeInterval(300 * 100_000)
let timer = Date()
let oldFrames = ArtistPileFlipTimeline.frames(snapshot: oldSnapshot, format: .large,
                                              from: late, count: 24)
check(oldFrames.count == 24, "older snapshots still generate a full timeline")
check(Date().timeIntervalSince(timer) < 3, "bounded work for an old snapshot")
print("PASS: unique 3/9 cover grids, sparse data, duplicate records/files, single random flips, stable reloads")
'''

with tempfile.TemporaryDirectory(prefix="vinyl-cover-grid-") as tmp:
    directory = Path(tmp)
    source = directory / "main.swift"
    source.write_text(swift)
    subprocess.run(["swiftc", "-O", str(source), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True)

view = (root / "Vinyl/SideAWidget/ArtistPileWidgetView.swift").read_text()
bridge = (root / "Vinyl/Vinyl/ArtistPileWidgetBridge.swift").read_text()
assert "ArtistPileGridLayout(" in view
assert "ArtistPileFlipTimeline.frames(" in view and "policy: .after(" in view
assert "SearchArtistPileLayout" not in view and "WidgetJewelCase(" not in view
assert "widgetAccentedRenderingMode(.fullColor)" in view
assert "rotation3DEffect" in view and "flipRevision" in view
assert "accessibilityReduceMotion" in view and "isLuminanceReduced" in view
assert "snapshot.updatedAt = previous.updatedAt" in bridge
for unsupported in ["Timer", "repeatForever", "TimelineView", ".transaction("]:
    assert unsupported not in view, unsupported
print("PASS: timeline provider, grid/flip rendering, reduced motion, stable snapshot publishing")

assert '.containerBackground(for: .widget) {\n            Color(uiColor: .systemBackground)\n        }' in view
assert 'ArtistPileDeepLink.url(forAlbumID: album.id)' in view
assert 'entry.snapshot.albums[tile.albumIndex]' in view
print("PASS: medium-only neutral background and album-specific links preserved")

assert 'coverLink(album, tile: tile, size: frame.size)' in view
assert '.frame(width: size.width, height: size.height)' in view
assert '.scaledToFill()' in view and '.clipped()' in view
print("PASS: rectangular full-height artwork and link hit regions use exact slot sizes")
