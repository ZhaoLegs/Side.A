#!/usr/bin/env python3
"""Exercise production search with paged responses, aliases and delayed requests."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
view = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
model = (root / "Side.A/Side.A/Model.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)

def extract(source, marker):
    return blocks.block(source, marker).replace("private ", "")

methods = extract(view, "private func runSearch()")
if "private func appendSearchPages(" in view:
    methods += "\n" + extract(view, "private func appendSearchPages(")
if "private func appendSongAlbums(" in view:
    methods += "\n" + extract(view, "private func appendSongAlbums(")
song_helpers = extract(view, "private enum SearchSongAlbums") if "private enum SearchSongAlbums" in view else ""
# Count the production normalizer in the isolated harness, without adding app instrumentation.
search_helpers = extract(view, "enum SearchSoloAlbums").replace(
    "static func normalize(_ raw: String) -> String {",
    "static func normalize(_ raw: String) -> String {\n        normalizationCalls += 1",
)
identity = extract(store, "var searchIdentityKeys:") if "var searchIdentityKeys:" in store else \
    "var searchIdentityKeys: [String] { [id] }"
if "var searchReleaseIdentityKeys:" in store:
    identity += "\n" + extract(store, "var searchReleaseIdentityKeys:")
for marker in ["var searchHasCatalogIdentity:", "var searchHasMultipleArtists:"]:
    if marker in store:
        identity += "\n" + extract(store, marker)

swift = r"""
import Foundation
var normalizationCalls = 0
func L(_ value: String) -> String { value }
struct MusicItemID: Hashable, Sendable { let rawValue: String }
struct PlayParameters: Codable, Sendable { let catalogId: String }
struct Album: Sendable {
    let id: MusicItemID
    let title: String
    var artistName = "Artist"
    var upc: String?
    var playParameters: PlayParameters?
    var artists: MusicItemCollection<Artist>?
}
struct Artist: Sendable {
    let id: MusicItemID
    let name: String
}
enum MusicCatalogSearchResponse {
    enum TopResult: Sendable { case artist(Artist), album(Album), song(Song) }
}
struct Song: Sendable {
    let id: MusicItemID
    let title: String
    let artistName: String
    let albumTitle: String?
    var albums: MusicItemCollection<Album>?
    enum Relationship { case albums }
    func with(_ properties: [Relationship]) async throws -> Song {
        var result = self
        result.albums = try await Server.songAlbum(id.rawValue)
        return result
    }
}
enum MusicCollection {
    case album(Album, catalog: Bool)
    case playlist
    var id: String {
        if case .album(let a, _) = self { return "album-\(a.id.rawValue)" }
        return "playlist"
    }
    var title: String { if case .album(let a, _) = self { return a.title }; return "" }
    var artist: String { if case .album(let a, _) = self { return a.artistName }; return "" }
""" + identity + "\n}\n" + extract(model, "enum HomeFeed") + "\n" \
    + search_helpers + "\n" + song_helpers + r"""
@MainActor enum AppLanguage { static var resolved = "zh-Hans" }
@MainActor enum ConfirmedEmptyAlbums {
    static var ids: Set<String> = []
    static func displayed(_ list: [MusicCollection]) -> [MusicCollection] { list.filter { !ids.contains($0.id) } }
}
struct MusicItemCollection<Item>: Sequence, @unchecked Sendable {
    let items: [Item]
    var loadNext: (() async throws -> MusicItemCollection<Item>?)?
    var hasNextBatch: Bool { loadNext != nil }
    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }
    var first: Item? { items.first }
    func makeIterator() -> IndexingIterator<[Item]> { items.makeIterator() }
    func nextBatch(limit: Int? = nil) async throws -> MusicItemCollection<Item>? {
        try await loadNext?()
    }
}
struct SearchResponse {
    let albums: MusicItemCollection<Album>
    let songs: MusicItemCollection<Song>
    var topResults = MusicItemCollection<MusicCatalogSearchResponse.TopResult>(items: [])
}
@MainActor enum Server {
    static var responses: [String: [[Album]]] = [:]
    static var songResponses: [String: [Song]] = [:]
    static var owningAlbums: [String: [Album]] = [:]
    static var topResults: [String: [MusicCatalogSearchResponse.TopResult]] = [:]
    static var requests: [String] = []
    static var suspended: Set<String> = []
    static var waiters: [String: CheckedContinuation<Void, Never>] = [:]
    static var failures: Set<String> = []
    static func response(source: String, term: String, page: Int = 0) async throws -> MusicItemCollection<Album> {
        let key = "\(source):\(term):\(page)"
        requests.append(key)
        if suspended.contains(key) { await withCheckedContinuation { waiters[key] = $0 } }
        // Intentionally cancellation-unaware: a superseded network reply can still arrive.
        if failures.contains(key) { throw URLError(.timedOut) }
        let pages = responses["\(source):\(term)"] ?? [[]]
        guard pages.indices.contains(page) else { return MusicItemCollection(items: []) }
        return MusicItemCollection(items: pages[page], loadNext: page + 1 < pages.count ? {
            try await response(source: source, term: term, page: page + 1)
        } : nil)
    }
    static func waitFor(_ key: String) async {
        for _ in 0..<10000 {
            if waiters[key] != nil { return }
            await Task.yield()
        }
        fatalError("Expected request was not started: \(key)")
    }
    static func release(_ key: String) {
        suspended.remove(key)
        waiters.removeValue(forKey: key)?.resume()
    }
    static func songAlbum(_ id: String) async throws -> MusicItemCollection<Album> {
        let key = "song:\(id)"
        requests.append(key)
        if suspended.contains(key) { await withCheckedContinuation { waiters[key] = $0 } }
        if failures.contains(key) { throw URLError(.timedOut) }
        return MusicItemCollection(items: owningAlbums[id] ?? [])
    }
    static func reset() {
        responses = [:]; requests = []; failures = []; suspended = []; waiters = [:]
        songResponses = [:]; owningAlbums = [:]
        topResults = [:]
        AppLanguage.resolved = "zh-Hans"
        ConfirmedEmptyAlbums.ids = []
    }
}
struct MusicLibrarySearchRequest {
    let term: String
    let types: [Any.Type]
    var limit = 25
    @MainActor func response() async throws -> SearchResponse {
        SearchResponse(albums: try await Server.response(source: "library", term: term),
                       songs: MusicItemCollection(items: types.contains { $0 == Song.self }
                          ? Server.songResponses["library:\(term)"] ?? [] : []))
    }
}
struct MusicCatalogSearchRequest {
    let term: String
    let types: [Any.Type]
    var limit = 25
    var includeTopResults = false
    @MainActor func response() async throws -> SearchResponse {
        SearchResponse(albums: try await Server.response(source: "catalog", term: term),
                       songs: MusicItemCollection(items: types.contains { $0 == Song.self }
                          ? Server.songResponses["catalog:\(term)"] ?? [] : []),
                       topResults: MusicItemCollection(items: includeTopResults && types.contains { $0 == Artist.self }
                          ? Server.topResults[term] ?? [] : []))
    }
}
@MainActor final class SpotifyCatalog {
    func search(_ term: String) async throws -> (albums: [Album], songs: [Song]) {
        let page = try await Server.response(source: "spotify", term: term)
        return (page.items, Server.songResponses["spotify:\(term)"] ?? [])
    }
    func collection(for song: Song) -> MusicCollection? {
        Server.owningAlbums[song.id.rawValue]?.first.map { .album($0, catalog: false) }
    }
}
@MainActor final class Music {
    var spotifyCatalog: SpotifyCatalog?
    var usesSpotify: Bool { spotifyCatalog != nil }
    struct FollowedArtist { let id: String; let name: String }
    var collections: [MusicCollection] = []
    var followedArtists: [FollowedArtist] = []
    var homeArtistOwnership: [String: Set<String>] = [:]
    var demoLibraryEnabled = false
    var emptyAlbumRevision = 0
    var verified: [[String]] = []
    func scheduleEmptyAlbumVerification(extra: [MusicCollection]) { verified.append(extra.map(\.id)) }
}
@MainActor final class Search {
    let music = Music()
    var submitted = "Artist"
    var searching = false
    var searchFailed = false
    var albums: [MusicCollection] = []
    var searchArtistAliases: [String: String] = [:]
    var searchTopArtistName: String?
    var searchTopArtistID: String?
    var searchReleaseRanks: [String: Int] = [:]
    var searchCatalogArtistIDs: [String: Set<String>] = [:]
    var songs: [(Song, Bool)] = []
    var searchRequestID = UUID()
    enum Scope { case albums, songs }
    var scope = Scope.albums
""" + methods + "\n" + extract(view, "private var shownAlbums:") \
    + "\n" + extract(view, "private var artistPiles:") \
    + "\n" + extract(view, "private func catalogArtistID(for") + r"""
}
@MainActor var failures: [String] = []
@MainActor func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { failures.append(message) }
}
func album(_ id: String, _ title: String? = nil, artist: String = "Artist",
           upc: String? = nil, catalogID: String? = nil, artistCount: Int = 1) -> Album {
    Album(id: MusicItemID(rawValue: id), title: title ?? "Album \(id)", artistName: artist, upc: upc,
          playParameters: catalogID.map { PlayParameters(catalogId: $0) },
          artists: MusicItemCollection(items: (0..<artistCount).map {
              Artist(id: MusicItemID(rawValue: "artist-\($0)"), name: artist)
          }))
}
func song(_ id: String, _ title: String, artist: String = "Artist", albumTitle: String? = nil) -> Song {
    Song(id: MusicItemID(rawValue: id), title: title, artistName: artist, albumTitle: albumTitle)
}
@MainActor func run() async {
    let aliases = Dictionary(uniqueKeysWithValues: (0..<200).map { ("artist \($0)", "音樂家 \($0)") })
    let candidates = (0..<50).map { song("\($0)", "歌 \($0)", artist: "Artist \($0)") }
    normalizationCalls = 0
    let matcher = SearchSongAlbums.Matcher(normalizedQuery: "未知曲目", aliases: aliases)
    check(normalizationCalls == 0, "No candidate songs should require no alias indexing")
    check(!candidates.contains(where: matcher.matches) && candidates.filter(matcher.matches).isEmpty,
          "Neither the alternate query check nor the final filter should match unrelated titles")
    check(normalizationCalls > 0 && normalizationCalls <= aliases.count + 6 * candidates.count,
          "Both passes must share one alias index and normalized query")
    let query = SearchSoloAlbums.normalize("別名的夜曲")
    let linked = SearchSongAlbums.Matcher(normalizedQuery: query, aliases: ["别名": "音樂家", "artist": "音乐家"])
    let unlinked = SearchSongAlbums.Matcher(normalizedQuery: query, aliases: ["别名": "其他", "artist": "音乐家"])
    let track = song("song", "夜曲")
    check(linked.matches(track) && !unlinked.matches(track),
          "Equivalent localized credits should match only within their own search request")

    Server.reset()
    let search = Search()
    let releases = (0..<63).map { album("\($0)") }
    Server.responses["catalog:Artist"] = [Array(releases[0..<25]), Array(releases[25..<50]), Array(releases[50..<63])]
    Server.responses["library:Artist"] = [[album("local-0", "Album 0")], [album("local-62", "Album 62")]]
    search.music.collections = [.album(album("0", "Album 0"), catalog: true), .playlist]
    await search.runSearch()
    check(search.albums.count == 63, "All pages must yield 63 releases, not the first 25 plus library aliases")
    check(search.artistPiles.map { $0.albums.count } == [63], "Artist caption must count the same unique albums as its stack")
    check(Server.requests.contains("library:Artist:1") && Server.requests.contains("catalog:Artist:2"),
          "Both library and catalog pagination must reach their last page")
    check(!search.searching, "Completed searches must finish Loading")

    Server.reset()
    let parallel = Search()
    Server.suspended = ["library:Artist:0", "catalog:Artist:0"]
    let simultaneous = Task { await parallel.runSearch() }
    await Server.waitFor("library:Artist:0")
    for _ in 0..<1000 {
        if Server.waiters["catalog:Artist:0"] != nil { break }
        await Task.yield()
    }
    check(Server.waiters["catalog:Artist:0"] != nil,
          "Catalog search must start while the independent library request is still suspended")
    Server.release("library:Artist:0")
    Server.release("catalog:Artist:0")
    await simultaneous.value

    // The library can rank an unrelated artist before an English catalog credit.
    Server.reset()
    let jam = Search()
    jam.submitted = "萧敬腾"
    Server.responses["library:萧敬腾"] = [[album("mayday", artist: "五月天")]]
    Server.responses["catalog:萧敬腾"] = [[album("jam-1", artist: "Jam Hsiao")],
                                            [album("jam-2", artist: "Jam Hsiao"),
                                             album("tribute", artist: "萧敬腾 Tribute Band")]]
    Server.topResults["萧敬腾"] = [.artist(Artist(id: MusicItemID(rawValue: "jam"), name: "Jam Hsiao"))]
    await jam.runSearch()
    check(jam.artistPiles.map(\.name) == ["Jam Hsiao", "萧敬腾 Tribute Band", "五月天"],
          "萧敬腾 must show the catalog's matched artist before partial names and unrelated library results")
    check(jam.artistPiles.first?.albums.count == 2 && jam.shownAlbums.count == 4,
          "Relevance must retain full album pages and separate unrelated artists")
    check(Set(Server.requests) == Set(["library:萧敬腾:0", "catalog:萧敬腾:0", "catalog:萧敬腾:1"])
          && Server.requests.count == 3,
          "Artist relevance must use the existing catalog request without extra network lookups")
    check(jam.music.followedArtists.isEmpty && jam.music.homeArtistOwnership.isEmpty,
          "Searching an artist must not alter home follow state")

    Server.reset()
    let exact = Search()
    exact.submitted = "Artist"
    Server.responses["library:Artist"] = [[album("tribute", artist: "Artist Tribute Band")]]
    Server.responses["catalog:Artist"] = [[album("exact", artist: "Artist"),
                                          album("other", artist: "Other Artist")]]
    Server.topResults["Artist"] = [.artist(Artist(id: MusicItemID(rawValue: "tribute"), name: "Artist Tribute Band"))]
    await exact.runSearch()
    check(exact.artistPiles.map(\.name) == ["Artist", "Artist Tribute Band", "Other Artist"],
          "An exact artist name must outrank a partial name even when catalog suggestions prefer the latter")

    Server.reset()
    let localizedTop = Search()
    localizedTop.submitted = "萧敬腾"
    localizedTop.music.collections = [.album(album("jam", artist: "蕭敬騰"), catalog: true)]
    Server.responses["library:萧敬腾"] = [[album("mayday", artist: "五月天")]]
    Server.responses["catalog:萧敬腾"] = [[album("jam", artist: "Jam Hsiao"),
                                            album("jam-next", artist: "Jam Hsiao")]]
    Server.topResults["萧敬腾"] = [.artist(Artist(id: MusicItemID(rawValue: "jam-artist"), name: "Jam Hsiao"))]
    await localizedTop.runSearch()
    check(localizedTop.artistPiles.first?.name == "萧敬腾" && localizedTop.artistPiles.first?.albums.count == 2,
          "Catalog artist relevance must follow proven localized aliases and keep their complete group")

    // A new query must not inherit the previous matched artist or use song/album titles as artist names.
    for top in [MusicCatalogSearchResponse.TopResult.song(song("jam-night", "夜曲", artist: "Jam Hsiao")),
                .album(album("night", "夜曲", artist: "Jam Hsiao"))] {
        Server.reset()
        jam.submitted = "夜曲"
        Server.responses["library:夜曲"] = [[album("jay-night", "夜曲", artist: "Jay Chou")]]
        Server.responses["catalog:夜曲"] = [[album("jam-night", "夜曲", artist: "Jam Hsiao")]]
        Server.topResults["夜曲"] = [top, .artist(Artist(id: MusicItemID(rawValue: "jam"), name: "Jam Hsiao"))]
        await jam.runSearch()
        check(jam.artistPiles.map(\.name) == ["Jay Chou", "Jam Hsiao"],
              "Song and album top results must keep artist credits intact and clear previous artist relevance")
    }

    Server.reset()
    let editions = Search()
    let standard = album("std", "Record", upc: "release-1")
    Server.responses["library:Artist"] = [[album("local", "Record")]]
    Server.responses["catalog:Artist"] = [[standard, album("alias", "Localized title", upc: "release-1"),
                                          album("deluxe", "Record (Deluxe)"), album("live", "Record (Live)")]]
    await editions.runSearch()
    check(editions.albums.count == 3, "Library/catalog aliases share a count while Deluxe and Live remain separate")

    // 两张简体资料库专辑 + 目录里的繁体/英文名，必须汇总完整目录而非只显示两张。
    Server.reset()
    let jay = Search()
    jay.submitted = "周杰伦"
    Server.responses["library:周杰伦"] = [[
        album("local-sun", "太阳之子", artist: "周杰伦", catalogID: "sun"),
        album("local-greatest", "最伟大的作品", artist: "周杰伦", catalogID: "greatest")
    ]]
    let catalogJay = [
        album("sun", "太陽之子", artist: "周杰倫"),
        album("greatest", "Greatest Works of Art", artist: "Jay Chou")
    ] + (0..<10).map { album("jay-\($0)", artist: $0.isMultiple(of: 2) ? "周杰倫" : "Jay Chou") }
      + [album("deluxe", "Album 0 (Deluxe)", artist: "Jay Chou"),
         album("live", "Album 0 (Live)", artist: "周杰倫")]
    Server.responses["catalog:周杰伦"] = [Array(catalogJay.prefix(8)), Array(catalogJay.dropFirst(8)) + [
        album("another-artist", "Album 0", artist: "Other Artist"),
        album("collab", artist: "周杰伦 & Other Artist", artistCount: 2)
    ]]
    await jay.runSearch()
    let jayGroup = jay.artistPiles.first { $0.name == "周杰伦" }
    check(jayGroup?.albums.count == 14, "Two saved albums must not hide the 14 mixed-script catalog releases")
    check(jay.artistPiles.count == 2 && jay.shownAlbums.count == 15,
          "Alias grouping must retain other solo artists as separate groups and omit collaborations")
    check(jay.artistPiles.reduce(0) { $0 + $1.albums.count } == jay.shownAlbums.count,
          "Group counts and visible covers must describe exactly the same result set")

    Server.reset()
    let scripts = Search()
    scripts.submitted = "周杰伦"
    Server.responses["library:周杰伦"] = [[album("local", "七里香", artist: "周杰伦")]]
    Server.responses["catalog:周杰伦"] = [[
        album("fragrance", "七里香", artist: "周杰倫"),
        album("fantasy", "范特西", artist: "周杰倫"),
        album("unknown-alias", "Record", artist: "Jay Chou")
    ]]
    await scripts.runSearch()
    check(scripts.artistPiles.first?.albums.count == 2 && scripts.shownAlbums.count == 3,
          "Script variants must group without an ID bridge; unrelated names must remain visible without guessing aliases")
    check(scripts.artistPiles.count == 2, "An English alias without release identity evidence must not be guessed")

    Server.reset()
    let identities = Search()
    identities.submitted = "Alias"
    Server.responses["library:Alias"] = [[album("saved", "本地标题", artist: "Local Name", catalogID: "canonical")]]
    Server.responses["catalog:Alias"] = [[album("canonical", "Catalog title", artist: "Catalog Name", upc: "12345"),
                                         album("regional", "Regional title", artist: "Regional Name", upc: "12345"),
                                         album("next", "Next album", artist: "Regional Name"),
                                         album("unnamed", "Untitled", artist: "")]]
    await identities.runSearch()
    check(identities.shownAlbums.count == 3, "Catalog ID and UPC bridges must collapse localized copies once")
    check(identities.artistPiles.first?.albums.count == 2,
          "Artist aliases must be collected before duplicate release records are removed")
    check(identities.artistPiles.last?.name == "未知艺人",
          "Missing artist names must keep their albums in the unknown-artist group")

    Server.reset()
    let collaboration = Search()
    collaboration.submitted = "Alpha & Beta"
    Server.responses["catalog:Alpha & Beta"] = [[album("joint", artist: "Alpha & Beta"),
                                                album("solo", artist: "Alpha")]]
    await collaboration.runSearch()
    check(collaboration.shownAlbums.map(\.id) == ["album-joint"],
          "Searching an explicit collaboration credit must still show that collaboration")

    Server.reset()
    let partial = Search()
    Server.responses["catalog:Artist"] = [[album("one")], [album("two")], [album("three")]]
    Server.failures.insert("catalog:Artist:2")
    await partial.runSearch()
    check(partial.albums.count == 2 && !partial.searching, "A later page failure must retain all successful earlier pages")
    check(partial.searchFailed, "A later page failure must mark the results as incomplete")

    Server.reset()
    let duplicatePage = Search()
    Server.responses["catalog:Artist"] = [[album("one")], [album("one")], [album("two")]]
    await duplicatePage.runSearch()
    check(duplicatePage.albums.count == 2, "A duplicate-only page must not hide unique releases on a later page")

    Server.reset()
    let race = Search()
    race.submitted = "old"
    Server.responses["library:old"] = [[album("old", artist: "old")]]
    Server.responses["catalog:old"] = [[album("old-first")], [album("old-later")]]
    Server.responses["catalog:new"] = [[album("new", artist: "new")]]
    Server.suspended = ["library:old:0", "catalog:new:0"]
    let old = Task { await race.runSearch() }
    await Server.waitFor("library:old:0")
    race.submitted = "new"
    let new = Task { await race.runSearch() }
    await Server.waitFor("catalog:new:0")
    old.cancel()
    Server.release("library:old:0")
    await old.value
    check(race.searching, "An old cancelled request must not clear the new request's Loading state")
    check(race.albums.isEmpty, "An old cancelled reply must not publish under a new query")
    check(!Server.requests.contains("catalog:old:1"), "Cancelled searches must not issue their next page request")
    Server.release("catalog:new:0")
    await new.value
    check(race.albums.map(\.id) == ["album-new"], "Only the newest query may publish results")
    check(race.music.verified == [["album-new"]], "Superseded results must not trigger album verification")

    Server.reset()
    let cleared = Search()
    Server.responses["catalog:Artist"] = [[album("late")]]
    Server.suspended = ["catalog:Artist:0"]
    let pending = Task { await cleared.runSearch() }
    await Server.waitFor("catalog:Artist:0")
    pending.cancel()
    cleared.submitted = ""
    await cleared.runSearch()
    Server.release("catalog:Artist:0")
    await pending.value
    check(cleared.albums.isEmpty && !cleared.searching, "Clearing the field must not be undone by an in-flight reply")

    Server.reset()
    let artistRace = Search()
    artistRace.submitted = "萧敬腾"
    Server.responses["catalog:萧敬腾"] = [[album("jam", artist: "Jam Hsiao")]]
    Server.topResults["萧敬腾"] = [.artist(Artist(id: MusicItemID(rawValue: "jam"), name: "Jam Hsiao"))]
    Server.suspended = ["catalog:萧敬腾:0"]
    let oldArtist = Task { await artistRace.runSearch() }
    await Server.waitFor("catalog:萧敬腾:0")
    artistRace.submitted = "夜曲"
    Server.responses["catalog:夜曲"] = [[album("jay", artist: "Jay Chou"), album("jam", artist: "Jam Hsiao")]]
    await artistRace.runSearch()
    oldArtist.cancel()
    Server.release("catalog:萧敬腾:0")
    await oldArtist.value
    check(artistRace.artistPiles.map(\.name) == ["Jay Chou", "Jam Hsiao"],
          "A late artist response must not change the latest query's artist relevance")

    Server.reset()
    let demo = Search()
    demo.music.demoLibraryEnabled = true
    demo.music.collections = [.album(album("demo"), catalog: false)]
    await demo.runSearch()
    check(demo.albums.count == 1 && Server.requests.isEmpty, "Demo search must stay local")

    // A song title resolves through its album relationship and uses the existing artist gallery.
    Server.reset()
    let nocturne = Search()
    nocturne.submitted = "夜曲"
    Server.songResponses["catalog:夜曲"] = [
        song("nocturne", "夜曲", artist: "Jay Chou", albumTitle: "十一月的蕭邦"),
        song("nocturne", "夜曲", artist: "Jay Chou", albumTitle: "十一月的蕭邦")
    ]
    Server.owningAlbums["nocturne"] = [album("chopin", "十一月的蕭邦", artist: "Jay Chou")]
    nocturne.music.collections = [.album(album("chopin", "十一月的肖邦", artist: "周杰伦"), catalog: true)]
    await nocturne.runSearch()
    check(nocturne.shownAlbums.map(\.id) == ["album-chopin"], "Song search must show the owning album")
    check(nocturne.artistPiles.first?.name == "周杰伦", "Song results must use proven Chinese artist aliases")
    check(Server.requests.filter { $0.hasPrefix("song:") }.count == 1,
          "Several songs from the same release must share one album relationship lookup")
    check(nocturne.songs.isEmpty, "Song matches must appear as album covers, not a song-list scope")

    // A fresh library has no saved Chinese/English alias bridge.
    Server.reset()
    let newListener = Search()
    newListener.submitted = "周杰伦 晴天"
    let sunny = song("sunny", "晴天", artist: "Jay Chou", albumTitle: "葉惠美")
    Server.songResponses["catalog:周杰伦 晴天"] = [sunny]
    Server.topResults["周杰伦 晴天"] = [.song(sunny)]
    Server.owningAlbums["sunny"] = [album("ye", "葉惠美", artist: "Jay Chou")]
    await newListener.runSearch()
    check(newListener.shownAlbums.map(\.id) == ["album-ye"],
          "Artist plus song must work with English catalog credits even without saved aliases")

    Server.reset()
    let albumTitle = Search()
    albumTitle.submitted = "范特西"
    let fantasy = album("fantasy", "范特西", artist: "Jay Chou")
    Server.responses["library:范特西"] = [[album("piano", "范特西演奏集", artist: "Piano Artist"),
                                            album("tribute", "范特西精选", artist: "Jay Chou")]]
    Server.responses["catalog:范特西"] = [[fantasy]]
    Server.topResults["范特西"] = [.album(fantasy)]
    await albumTitle.runSearch()
    check(albumTitle.artistPiles.first?.name == "Jay Chou"
          && albumTitle.artistPiles.first?.albums.first?.id == "album-fantasy",
          "An exact album hit must precede incidental saved title matches across and within artist groups")

    Server.reset()
    let songRank = Search()
    songRank.submitted = "夜曲"
    let nightSong = song("night-exact", "夜曲", artist: "Jay Chou", albumTitle: "十一月的蕭邦")
    Server.responses["library:夜曲"] = [[album("piano-night", "钢琴夜曲", artist: "Piano Artist"),
                                        album("jay-piano", "夜曲演奏集", artist: "Jay Chou")]]
    Server.songResponses["catalog:夜曲"] = [nightSong]
    Server.topResults["夜曲"] = [.song(nightSong)]
    Server.owningAlbums["night-exact"] = [album("chopin", "十一月的蕭邦", artist: "Jay Chou")]
    await songRank.runSearch()
    check(songRank.artistPiles.first?.name == "Jay Chou"
          && songRank.artistPiles.first?.albums.first?.id == "album-chopin",
          "An exact song's owning album must precede incidental albums with the search term in their title")

    Server.reset()
    let weakEvidence = Search()
    weakEvidence.submitted = "Hit"
    Server.responses["library:Hit"] = [[album("library-record", "Record")]]
    Server.responses["catalog:Hit"] = [[album("incidental", "Hit compilation", artist: "Other")]]
    let exactHit = song("top-song", "Hit", albumTitle: "Record")
    Server.topResults["Hit"] = [.song(exactHit)]
    Server.owningAlbums["top-song"] = [album("catalog-record", "Record")]
    await weakEvidence.runSearch()
    check(weakEvidence.artistPiles.first?.name == "Artist"
          && weakEvidence.artistPiles.first?.albums.first?.id == "album-library-record",
          "Weak library/catalog merging must retain exact top-song relevance and library opening precedence")
    check(weakEvidence.catalogArtistID(for: "Artist",
          albums: weakEvidence.artistPiles.first(where: { $0.name == "Artist" })?.albums ?? []) == "artist-0",
          "Verified catalog artist relationships must survive retaining the library representative")

    Server.reset()
    let artistSongRank = Search()
    artistSongRank.submitted = "Jay Chou Night"
    Server.responses["library:Jay Chou Night"] = [[album("other-jay", "Other Record", artist: "Jay Chou")]]
    Server.songResponses["catalog:Jay Chou Night"] = [song("jay-night", "Night", artist: "Jay Chou")]
    Server.topResults["Jay Chou Night"] = [.artist(Artist(id: MusicItemID(rawValue: "jay"), name: "Jay Chou"))]
    Server.owningAlbums["jay-night"] = [album("chopin", "十一月的蕭邦", artist: "Jay Chou")]
    await artistSongRank.runSearch()
    check(artistSongRank.artistPiles.first?.albums.first?.id == "album-chopin",
          "An artist top hit must not neutralize song relevance inside that artist's album group")

    Server.reset()
    let freshLinker = Search()
    freshLinker.submitted = "周杰伦的晴天"
    let linkerSong = song("sunny-linker", "晴天", artist: "Jay Chou")
    Server.topResults["周杰伦 晴天"] = [.song(linkerSong)]
    Server.owningAlbums["sunny-linker"] = [album("ye", "葉惠美", artist: "Jay Chou")]
    await freshLinker.runSearch()
    check(freshLinker.shownAlbums.map(\.id) == ["album-ye"],
          "A top-only song in an alternate localized phrase must resolve without saved aliases")

    Server.reset()
    let reverseAlias = Search()
    reverseAlias.submitted = "Jay Chou 夜曲"
    reverseAlias.music.collections = [
        .album(album("saved-fantasy", "范特西", artist: "周杰伦", catalogID: "fantasy"), catalog: false),
        .album(album("fantasy", "范特西", artist: "Jay Chou"), catalog: true)
    ]
    Server.songResponses["catalog:Jay Chou 夜曲"] = [song("night", "夜曲", artist: "周杰倫")]
    Server.owningAlbums["night"] = [album("chopin", "十一月的蕭邦", artist: "周杰倫")]
    await reverseAlias.runSearch()
    check(reverseAlias.shownAlbums.map(\.id) == ["album-chopin"],
          "All proven aliases must match an English artist prefix with Chinese song credits")

    Server.reset()
    let distinctReleases = Search()
    distinctReleases.submitted = "Peter Gabriel"
    Server.responses["catalog:Peter Gabriel"] = [
        [album("pg-1977", "Peter Gabriel", artist: "Peter Gabriel", upc: "upc-1977")],
        [album("pg-1978", "Peter Gabriel", artist: "Peter Gabriel", upc: "upc-1978")]
    ]
    await distinctReleases.runSearch()
    check(distinctReleases.shownAlbums.count == 2,
          "Different catalog IDs and UPCs must preserve same-title releases across pages")

    Server.reset()
    let sameAlbumTitle = Search()
    sameAlbumTitle.submitted = "On the Air"
    Server.songResponses["catalog:On the Air"] = [
        song("s1", "On the Air", artist: "Peter Gabriel", albumTitle: "Peter Gabriel"),
        song("s2", "On the Air", artist: "Peter Gabriel", albumTitle: "Peter Gabriel")
    ]
    Server.owningAlbums["s1"] = [album("pg-1977", "Peter Gabriel", artist: "Peter Gabriel", upc: "upc-1977")]
    Server.owningAlbums["s2"] = [album("pg-1978", "Peter Gabriel", artist: "Peter Gabriel", upc: "upc-1978")]
    await sameAlbumTitle.runSearch()
    check(sameAlbumTitle.shownAlbums.count == 2
          && Server.requests.contains("song:s1") && Server.requests.contains("song:s2"),
          "Song candidates sharing albumTitle must resolve their actual release identities")

    for term in ["September", "The Best", "Earth"] {
        Server.reset()
        let band = Search()
        band.submitted = term
        var best = album("best", "The Best of Earth, Wind & Fire", artist: "Earth, Wind & Fire")
        if term == "Earth" { best.artists = nil }
        if term == "September" {
            Server.songResponses["catalog:September"] = [song("september", "September", artist: "Earth, Wind & Fire")]
            Server.owningAlbums["september"] = [best]
        } else {
            Server.responses["catalog:\(term)"] = [[best]]
        }
        await band.runSearch()
        check(band.shownAlbums.map(\.id) == ["album-best"],
              "Formal band names with & must survive song, album and partial artist searches")
    }

    Server.reset()
    let compound = Search()
    compound.submitted = "周杰伦的夜曲"
    compound.music.collections = [.album(album("chopin", artist: "Jay Chou"), catalog: true)]
    compound.music.followedArtists = [.init(id: "jay", name: "周杰伦")]
    compound.music.homeArtistOwnership = ["album-chopin": ["jay"]]
    Server.songResponses["catalog:周杰伦 夜曲"] = [
        song("jay-night", "夜曲", artist: "Jay Chou", albumTitle: "十一月的肖邦"),
        song("other-night", "夜曲", artist: "Other Artist", albumTitle: "Other Record"),
        song("other-title", "晴天", artist: "Jay Chou", albumTitle: "叶惠美")
    ]
    Server.owningAlbums["jay-night"] = [album("chopin", "十一月的肖邦", artist: "Jay Chou")]
    await compound.runSearch()
    check(compound.artistPiles.map(\.name) == ["周杰伦"] && compound.shownAlbums.map(\.id) == ["album-chopin"],
          "Artist 的 song must search without the linker and retain only that artist's matching song")
    check(!Server.requests.contains("song:other-night") && !Server.requests.contains("song:other-title"),
          "Unrelated search suggestions must not resolve to albums")

    Server.reset()
    let spaced = Search()
    spaced.submitted = "周杰伦 夜曲"
    Server.songResponses["catalog:周杰伦 夜曲"] = [song("spaced", "夜曲", artist: "周杰倫")]
    Server.owningAlbums["spaced"] = [album("chopin", "十一月的肖邦", artist: "周杰倫")]
    await spaced.runSearch()
    check(spaced.shownAlbums.count == 1, "Artist and song separated by whitespace must also resolve")

    Server.reset()
    let titleWithLinker = Search()
    titleWithLinker.submitted = "可爱的女人"
    Server.songResponses["catalog:可爱的女人"] = [song("cute", "可愛的女人", artist: "周杰倫")]
    Server.owningAlbums["cute"] = [album("jay", "Jay", artist: "周杰倫")]
    await titleWithLinker.runSearch()
    check(titleWithLinker.shownAlbums.count == 1 && !Server.requests.contains("catalog:可爱 女人:0"),
          "The linker must be retained when it is part of a matching song title")

    Server.reset()
    let artistOnly = Search()
    Server.responses["catalog:Artist"] = [[album("artist")]]
    Server.songResponses["catalog:Artist"] = (0..<25).map { song("artist-song-\($0)", "Track \($0)") }
    await artistOnly.runSearch()
    check(artistOnly.shownAlbums.count == 1 && !Server.requests.contains { $0.hasPrefix("song:") },
          "Artist-only search must retain album pagination without resolving every song")

    Server.reset()
    let songPartial = Search()
    songPartial.submitted = "Night"
    Server.songResponses["catalog:Night"] = [song("failed", "Night", albumTitle: "A"),
                                            song("ok", "Night", albumTitle: "B")]
    Server.failures = ["song:failed"]
    Server.owningAlbums["ok"] = [album("ok")]
    await songPartial.runSearch()
    check(songPartial.shownAlbums.map(\.id) == ["album-ok"] && !songPartial.searching,
          "An album relationship failure must preserve other matched songs' albums")
    check(songPartial.searchFailed, "A song album failure must mark the results as incomplete")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }

    Server.reset()
    let songRace = Search()
    songRace.submitted = "old song"
    Server.songResponses["catalog:old song"] = [song("late-song", "old song")]
    Server.owningAlbums["late-song"] = [album("old")]
    Server.suspended = ["song:late-song"]
    let lateSong = Task { await songRace.runSearch() }
    await Server.waitFor("song:late-song")
    songRace.submitted = "new"
    Server.responses["catalog:new"] = [[album("new")]]
    await songRace.runSearch()
    lateSong.cancel()
    Server.release("song:late-song")
    await lateSong.value
    check(songRace.shownAlbums.map(\.id) == ["album-new"] && !songRace.searching,
          "A superseded song relationship must not overwrite the newest query")
    check(songRace.music.verified == [["album-new"]], "Superseded song albums must not trigger album verification")

    Server.reset()
    let demoSong = Search()
    demoSong.submitted = "夜曲"
    demoSong.music.demoLibraryEnabled = true
    Server.songResponses["catalog:夜曲"] = [song("real-song", "夜曲")]
    await demoSong.runSearch()
    check(demoSong.shownAlbums.isEmpty && Server.requests.isEmpty, "Demo mode must not leak catalog song matches")

    Server.reset()
    let spotify = Search()
    spotify.music.spotifyCatalog = SpotifyCatalog()
    spotify.submitted = "夜曲"
    Server.responses["spotify:夜曲"] = [[album("first")]]
    Server.songResponses["spotify:夜曲"] = [song("one", "夜曲"), song("two", "夜曲")]
    Server.owningAlbums["one"] = [album("first")]
    Server.owningAlbums["two"] = [album("second")]
    await spotify.runSearch()
    check(spotify.shownAlbums.map(\.id) == ["album-first", "album-second"] && spotify.songs.count == 2,
          "Spotify search must deduplicate albums but preserve both song results")
    check(Server.requests == ["spotify:夜曲:0"] && spotify.music.verified.isEmpty,
          "Spotify search must not request Apple catalog, library, album relationships or verification")
    spotify.submitted = "Failure"
    Server.failures = ["spotify:Failure:0"]
    await spotify.runSearch()
    check(spotify.searchFailed && spotify.shownAlbums.isEmpty && spotify.songs.isEmpty
          && Server.requests == ["spotify:夜曲:0", "spotify:Failure:0"],
          "A Spotify failure must end search without revealing Apple results")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: artist relevance, complete album pages, song-to-album search, artist/title queries, localized aliases, shared relationship loads, partial failures, cancellation and demo isolation")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-search-count-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=15)
