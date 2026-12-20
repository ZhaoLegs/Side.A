import Foundation

struct SpotifyArtist: Decodable, Hashable {
    let name: String
}

private func validID(_ id: String) -> Bool {
    (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
        (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
    }
}

struct SpotifyAlbum: Decodable, Identifiable, Hashable {
    struct Artwork: Decodable, Hashable {
        let url: URL
        let width: Int?
    }
    let id: String
    let name: String
    let artists: [SpotifyArtist]
    let images: [Artwork]?
    var link: URL { URL(string: "https://open.spotify.com/album/" + id)! }
    var cover: URL? {
        images?.filter { $0.url.scheme == "https" }.max { ($0.width ?? 0) < ($1.width ?? 0) }?.url
    }
    var artist: String { artists.map(\.name).joined(separator: ", ") }
}

struct SpotifyTrack: Decodable, Identifiable {
    let id: String
    let name: String
    let artists: [SpotifyArtist]
    let album: SpotifyAlbum?
    let durationMs: Int?
    let isPlayable: Bool?
    var link: URL { URL(string: "https://open.spotify.com/track/" + id)! }
    var artist: String { artists.map(\.name).joined(separator: ", ") }
}

struct SpotifyPlayback: Decodable {
    struct Device: Decodable {
        let name: String?
        let isRestricted: Bool?
    }
    let device: Device?
    let isPlaying: Bool
    let progressMs: Int?
    let item: SpotifyTrack?
}

struct SpotifyPage<Item> {
    let items: [Item]
    let nextOffset: Int?
}

struct SpotifyResults {
    var albums: [SpotifyAlbum] = []
    var tracks: [SpotifyTrack] = []
}

enum SpotifyAction {
    case play(SpotifyTrack, album: SpotifyAlbum?), album(SpotifyAlbum)
    case resume, pause, next, previous, seek(Int)
}

@MainActor
struct SpotifyAPI {
    let session: SpotifySession

    // A deleted or local item may have a null ID. Keep paging in server offsets,
    // not the number of usable rows, and never forward credentials to a "next" URL.
    private struct Row<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }
    private struct Page<T: Decodable>: Decodable {
        let items: [Row<T>]
        let offset: Int?
        let limit: Int?
        let next: String?
        var nextOffset: Int? {
            guard next != nil, let offset, let limit, limit > 0, offset >= 0, offset <= Int.max - limit else { return nil }
            return offset + limit
        }
        var values: [T] { items.compactMap(\.value) }
    }
    private struct Saved: Decodable { let album: SpotifyAlbum }
    private struct Search: Decodable { let albums: Page<SpotifyAlbum>?; let tracks: Page<SpotifyTrack>? }
    private struct NowPlaying: Decodable {
        let isPlaying: Bool
        let progressMs: Int?
        let device: SpotifyPlayback.Device?
        let item: Row<SpotifyTrack>?
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }

    private func page(_ offset: Int) -> [URLQueryItem] {
        [.init(name: "limit", value: "50"), .init(name: "offset", value: String(offset))]
    }

    func saved(offset: Int) async throws -> SpotifyPage<SpotifyAlbum> {
        let response: Page<Saved> = try decode(await session.request("/me/albums", query: page(offset)))
        return SpotifyPage(items: response.values.map(\.album).filter { validID($0.id) }, nextOffset: response.nextOffset)
    }

    func tracks(album: SpotifyAlbum, offset: Int) async throws -> SpotifyPage<SpotifyTrack> {
        guard validID(album.id) else { throw SpotifySession.Failure.invalidResponse }
        let response: Page<SpotifyTrack> = try decode(await session.request("/albums/\(album.id)/tracks", query: page(offset)))
        return SpotifyPage(items: response.values.filter { validID($0.id) }, nextOffset: response.nextOffset)
    }

    func search(_ term: String) async throws -> SpotifyResults {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return .init() }
        let response: Search = try decode(await session.request("/search", query: [
            .init(name: "q", value: query), .init(name: "type", value: "album,track"), .init(name: "limit", value: "10")
        ]))
        return SpotifyResults(albums: response.albums?.values.filter { validID($0.id) } ?? [],
                              tracks: response.tracks?.values.filter { validID($0.id) } ?? [])
    }

    func playback() async throws -> SpotifyPlayback? {
        let data = try await session.request("/me/player")
        guard !data.isEmpty else { return nil }
        let state: NowPlaying = try decode(data)
        let track = state.item?.value.flatMap { validID($0.id) ? $0 : nil }
        return SpotifyPlayback(device: state.device, isPlaying: state.isPlaying, progressMs: state.progressMs, item: track)
    }

    func control(_ action: SpotifyAction) async throws {
        var endpoint = "play"
        var method = "PUT"
        var body: [String: Any]?
        var query: [URLQueryItem] = []
        switch action {
        case .album(let album):
            guard validID(album.id) else { throw SpotifySession.Failure.invalidResponse }
            body = ["context_uri": "spotify:album:" + album.id]
        case .play(let track, let album):
            guard validID(track.id), track.isPlayable != false else { throw SpotifySession.Failure.invalidResponse }
            let uri = "spotify:track:" + track.id
            if let album {
                guard validID(album.id) else { throw SpotifySession.Failure.invalidResponse }
                body = ["context_uri": "spotify:album:" + album.id, "offset": ["uri": uri]]
            } else {
                body = ["uris": [uri]]
            }
        case .resume: break
        case .pause: endpoint = "pause"
        case .previous: endpoint = "previous"; method = "POST"
        case .next: endpoint = "next"; method = "POST"
        case .seek(let ms):
            endpoint = "seek"
            query = [.init(name: "position_ms", value: String(max(0, ms)))]
        }
        _ = try await session.request("/me/player/" + endpoint, method: method, query: query,
                                      body: try body.map { try JSONSerialization.data(withJSONObject: $0) })
    }
}
