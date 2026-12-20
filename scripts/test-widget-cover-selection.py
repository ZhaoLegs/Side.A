#!/usr/bin/env python3
"""Run the widget's actual pool selection with album and artwork aliases."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
model = (root / "Side.A/Side.A/Model.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
bridge = (root / "Side.A/Side.A/ArtistPileWidgetBridge.swift").read_text()
feed = model[model.index("enum HomeFeed"):model.index("\n\n/// 分页位置")]
start = bridge.index("    private struct Picked")
selection = bridge[start:bridge.index("    private static func coverFileName", start)]
selection = selection.replace("private ", "")
start = store.index("    static func artworkIdentityKey")
artwork_identity = store[start:store.index("    var libraryAddedDate", start)]

swift = "import Foundation\n" + feed + r'''

struct Artwork {
    let source: URL
    func url(width: Int, height: Int) -> URL? {
        URL(string: source.absoluteString
            .replacingOccurrences(of: "%7Bw%7D", with: String(width))
            .replacingOccurrences(of: "%7Bh%7D", with: String(height)))
    }
}

struct Record {
    var id: String
    var title: String
    var artist: String
    var artwork: Artwork?
}

enum MusicCollection {
    case album(Record), playlist(Record)
    var record: Record {
        switch self { case .album(let value), .playlist(let value): return value }
    }
    var id: String { record.id }
    var title: String { record.title }
    var artist: String { record.artist }
    var artwork: Artwork? { record.artwork }
''' + artwork_identity + r'''
}

struct AppleMusicStore {
    var collections: [MusicCollection] = []
    var lovedItems: [MusicCollection] = []
    var recentlyPlayed: [MusicCollection] = []
    var recommended: [MusicCollection] = []
    var topPins: [MusicCollection] = []
    var currentArtist = ""
}

enum Selection {
''' + selection + r'''
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
        exit(1)
    }
}

func album(_ id: String, title: String? = nil, artist: String = "Artist",
           artwork: String? = nil) -> MusicCollection {
    .album(Record(id: id, title: title ?? id, artist: artist,
                  artwork: artwork.map { Artwork(source: URL(string: $0)!) }))
}

let first = album("first", title: "Café")
let libraryAlias = album("library-first", title: " ＣＡＦＥ ", artist: " ARTIST ")
let distinct = (0..<11).map { album("other-\($0)") }
var music = AppleMusicStore(
    collections: Array(repeating: first, count: 14) + [libraryAlias] + distinct,
    lovedItems: [first]
)
let home = Selection.albumsForPile(music)
check(home.albums.count == 12, "deduplicate home albums before taking twelve covers")
check(home.albums.first?.id == "first", "keep preferred home record")
check(!home.albums.contains { $0.id == "library-first" }, "collapse library/catalog metadata aliases")
check(Set(home.albums.map(\.id)).count == 12, "unique home IDs")

let catalog = album("catalog", artwork: "https://music.example/image/thumb/Music/test/cover/{w}x{h}bb.jpg")
let sameCover = album("library-live", title: "A Different Live Release",
                      artwork: "https://music.example/image?aat=Music%2Ftest%2Fcover")
music = AppleMusicStore(
    collections: [catalog, sameCover] + distinct,
    lovedItems: [.playlist(Record(id: "playlist", title: "Playlist", artist: "Artist", artwork: nil))],
    currentArtist: "Artist"
)
let artist = Selection.albumsForPile(music)
check(artist.albums.count == 12, "shared covers do not consume the album limit")
check(!artist.albums.contains { $0.id == "library-live" }, "same artwork cannot appear twice")
check(!artist.albums.contains { $0.id == "playlist" }, "pool contains albums only")

music.collections = []
music.currentArtist = ""
music.recommended = [catalog, sameCover] + distinct
let fallback = Selection.albumsForPile(music)
check(fallback.albums.count == 12, "fallback pool also deduplicates before its limit")
check(!fallback.albums.contains { $0.id == "library-live" }, "fallback covers remain unique")
print("PASS: widget home/artist/fallback pools, library aliases, shared artwork, unique limit")
'''

with tempfile.TemporaryDirectory(prefix="vinyl-widget-selection-") as tmp:
    directory = Path(tmp)
    source = directory / "main.swift"
    source.write_text(swift)
    subprocess.run(["swiftc", "-O", str(source), "-o", str(directory / "test")], check=True)
    subprocess.run([str(directory / "test")], check=True)
