#if DEBUG || SIDEA_CANVAS_PREVIEW
import Foundation
import MusicKit

/// Trial for the single-cover wall only. Fetch the public indexes once, never send library metadata.
struct WallCanvasIndex: Sendable {
    enum Source: CaseIterable, Sendable {
        case vivi, echo

        // Keep each index and its files on the same reviewed revision, independent of expired CDN domains.
        var root: URL {
            switch self {
            case .vivi: URL(string: "https://raw.githubusercontent.com/ViviMusicGroup/vivimusicanvas/689320bee391dfaaa3cc0c30c76e9f31ef599666/")!
            case .echo: URL(string: "https://raw.githubusercontent.com/nikobitan1/Echo-Music-Canvas/64ce4601ca3f07514e5b09c2d8a6bd66d519cf8f/")!
            }
        }

        func file(_ address: String) -> URL? {
            guard let url = URLComponents(string: address), url.scheme == "https",
                  url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil,
                  url.percentEncodedPath.wholeMatch(of: #/\/(Song|Album)\/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\.(mp4|m3u8)/#) != nil
            else { return nil }
            switch (self, url.host) {
            case (.vivi, "vivimusicanvas.mkmdevilmi.workers.dev"), (.vivi, "vivimusicanvas-mtih.vercel.app"),
                 (.echo, "canvas.echomusic.app"), (.echo, "canvas.echomusic.fun"):
                return root.appendingPathComponent(String(url.path.dropFirst()))
            default: return nil
            }
        }
    }

    private struct Manifest: Decodable {
        struct Entry: Decodable {
            let song, artist, url: String
            let album: String?
        }
        let items: [Entry]
    }

    private struct Key: Hashable {
        let artist, title: String
        init(_ artist: String, _ title: String) {
            self.artist = artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.title = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    private var albums: [Key: Set<URL>] = [:]
    private var songs: [Key: Set<URL>] = [:]

    init(data: Data, source: Source) throws {
        for item in try JSONDecoder().decode(Manifest.self, from: data).items {
            guard let url = source.file(item.url) else { continue }
            if let title = item.album {
                albums[Key(item.artist, title), default: []].insert(url)
            } else {
                songs[Key(item.artist, item.song), default: []].insert(url)
            }
        }
    }

    func match(album: String, artist: String, tracks: [(title: String, artist: String)]) -> URL? {
        // Multiple different videos on a release do not identify a single album cover.
        if let matches = albums[Key(artist, album)], matches.count == 1 { return matches.first }
        for track in tracks {
            if let matches = songs[Key(track.artist, track.title)], matches.count == 1 { return matches.first }
        }
        return nil
    }
}

private actor WallCanvasCatalog {
    static let shared = WallCanvasCatalog()
    private var tasks: [WallCanvasIndex.Source: Task<WallCanvasIndex?, Never>] = [:]
    private var retryAfter: [WallCanvasIndex.Source: Date] = [:]

    func index(_ source: WallCanvasIndex.Source) async -> WallCanvasIndex? {
        if let date = retryAfter[source], date > Date() { return nil }
        if let task = tasks[source] { return await task.value }
        let task = Task<WallCanvasIndex?, Never> {
            let url = source.root.appendingPathComponent("canvas.json")
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpShouldHandleCookies = false
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
                  data.count <= 1_048_576 else { return nil }
            return try? WallCanvasIndex(data: data, source: source)
        }
        tasks[source] = task
        let result = await task.value
        if result == nil {
            tasks[source] = nil
            retryAfter[source] = Date().addingTimeInterval(60)
        }
        return result
    }
}

extension WallCanvasIndex {
    @MainActor static func artwork(for item: MusicCollection) async -> AlbumMotionPage.Artwork? {
        guard case .album(let album, _) = item else { return nil }
        let tracks = DemoLibrary.songs(for: item) ?? TrackPrefetch.shared.cached(item)
            ?? album.tracks?.compactMap { track -> Song? in
                if case .song(let song) = track { return song }
                return nil
            }
        var names = tracks?.map { ($0.title, $0.artistName) } ?? []
        if names.isEmpty, item.isSingleTrack {
            let suffix = " - Single"
            let name = album.title.hasSuffix(suffix) ? String(album.title.dropLast(suffix.count)) : album.title
            names = [(name, album.artistName)]
        }
        for source in Source.allCases {
            guard !Task.isCancelled else { return nil }
            if source == .echo, names.isEmpty { continue }
            guard let index = await WallCanvasCatalog.shared.index(source) else { continue }
            if let url = index.match(album: item.title, artist: item.artist, tracks: names) {
                // Canvas provides no contrast metadata. Reuse the wall’s adaptive title blend.
                return .init(url: url, lightBackground: true)
            }
        }
        return nil
    }
}
#endif
