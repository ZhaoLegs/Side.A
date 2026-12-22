import Foundation
import MusicKit

/// Local display records for the existing CD shelf. Only the Spotify API loads or plays content.
@MainActor
final class SpotifyCatalog {
    let api: SpotifyAPI
    private enum Source {
        case album(SpotifyAlbum)
        case playlist(SpotifyPlaylist)
    }
    private var sources: [MusicItemID: Source] = [:]
    private var tracks: [MusicItemID: SpotifyTrack] = [:]

    init(session: SpotifySession) { api = SpotifyAPI(session: session) }

    func collection(_ album: SpotifyAlbum) -> MusicCollection? {
        record(.album(album)).map { .album($0, catalog: false) }
    }

    func collection(_ playlist: SpotifyPlaylist) -> MusicCollection? {
        record(.playlist(playlist)).map { .album($0, catalog: false) }
    }

    func song(_ track: SpotifyTrack) -> Song? {
        record(track, source: nil, position: nil)
    }

    func collection(for song: Song) -> MusicCollection? {
        guard let album = tracks[song.id]?.album else { return nil }
        return collection(album)
    }

    func search(_ term: String) async throws -> (albums: [Album], songs: [Song]) {
        let results = try await api.search(term)
        try Task.checkCancellation()
        return (results.albums.compactMap { record(.album($0)) }, results.tracks.compactMap { song($0) })
    }

    func songs(for collection: MusicCollection) async throws -> [Song] {
        guard let source = source(for: collection) else { throw SpotifySession.Failure.invalidResponse }
        var songs = [Song]()
        var seen = Set<String>()
        var offset = 0
        while true {
            let page: SpotifyPage<SpotifyTrack>
            switch source {
            case .album(let album): page = try await api.tracks(album: album, offset: offset)
            case .playlist(let playlist): page = try await api.tracks(playlist: playlist, offset: offset)
            }
            try Task.checkCancellation()
            for track in page.items where seen.insert(track.id).inserted {
                if let song = record(track, source: source, position: songs.count + 1) { songs.append(song) }
            }
            guard let next = page.nextOffset else { return songs }
            guard next > offset else { throw SpotifySession.Failure.invalidResponse }
            offset = next
        }
    }

    func action(for song: Song, in collection: MusicCollection?) -> SpotifyAction? {
        guard let track = tracks[song.id], track.isPlayable != false else { return nil }
        guard let collection else { return .play(track, album: nil) }
        switch source(for: collection) {
        case .album(let album): return .play(track, album: album)
        case .playlist(let playlist): return .playlist(playlist, startingAt: track)
        case nil: return nil
        }
    }

    func action(for collection: MusicCollection) -> SpotifyAction? {
        switch source(for: collection) {
        case .album(let album): return .album(album)
        case .playlist(let playlist): return .playlist(playlist)
        case nil: return nil
        }
    }

    private func source(for collection: MusicCollection) -> Source? {
        guard case .album(let album, _) = collection else { return nil }
        return sources[album.id]
    }

    // MusicKit exposes no public memberwise initializer. Match DemoLibrary's local JSON bridge.
    private func record(_ source: Source) -> Album? {
        let id: String
        var attributes: [String: Any] = ["genreNames": [String](), "isComplete": true, "isSingle": false,
                                         "trackCount": 0, "recordLabel": "", "copyright": ""]
        switch source {
        case .album(let album):
            guard album.hasValidID else { return nil }
            id = "spotify-album-" + album.id
            attributes["name"] = album.name
            attributes["artistName"] = album.artist
            attributes["trackCount"] = max(0, album.totalTracks ?? 0)
            attributes["releaseDate"] = releaseDate(album)
            attributes["artwork"] = artwork(album)
            attributes["url"] = album.link.absoluteString
        case .playlist(let playlist):
            id = "spotify-playlist-" + playlist.id
            attributes["name"] = playlist.name
            attributes["artistName"] = "Spotify"
            attributes["artwork"] = playlistArtwork(playlist)
            attributes["url"] = playlist.link.absoluteString
        }
        guard let album: Album = decode(id: id, type: "albums", attributes: attributes) else { return nil }
        sources[album.id] = source
        return album
    }

    private func record(_ input: SpotifyTrack, source: Source?, position: Int?) -> Song? {
        guard input.isCatalogTrack else { return nil }
        let id = "spotify-track-" + input.id
        var track = input
        // Album track pages contain simplified tracks. Playback and search usually include the album.
        if case .album(let album) = source { track.album = album }
        if track.album?.hasValidID != true { track.album = tracks[MusicItemID(id)]?.album }
        var attributes: [String: Any] = ["name": track.name, "artistName": track.artist,
                                         "url": track.link.absoluteString, "genreNames": [String]()]
        if let album = track.album {
            attributes["albumName"] = album.name
            attributes["artwork"] = artwork(album)
            attributes["releaseDate"] = releaseDate(album)
        }
        if case .playlist(let playlist) = source {
            attributes["trackNumber"] = position
            attributes["discNumber"] = 1
            if attributes["artwork"] == nil { attributes["artwork"] = playlistArtwork(playlist) }
        } else {
            attributes["trackNumber"] = track.trackNumber ?? position
            attributes["discNumber"] = track.discNumber ?? 1
        }
        if let ms = track.durationMs, ms >= 0 { attributes["durationInMillis"] = ms }
        if track.isPlayable != false {
            attributes["playParams"] = ["id": id, "kind": "song"]
        }
        guard let song: Song = decode(id: id, type: "songs", attributes: attributes) else { return nil }
        tracks[song.id] = track
        return song
    }

    private func decode<Item: Decodable>(id: String, type: String, attributes: [String: Any]) -> Item? {
        let object: [String: Any] = ["id": id, "type": type, "attributes": attributes]
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(Item.self, from: data)
    }

    private func artwork(_ album: SpotifyAlbum) -> [String: Any]? {
        guard let cover = album.images?.filter({ SpotifyAlbum.isSpotifyCover($0.url) })
            .max(by: { ($0.width ?? 0) < ($1.width ?? 0) }) else { return nil }
        let size = cover.width.flatMap { $0 > 0 ? $0 : nil } ?? 640
        return ["url": cover.url.absoluteString, "width": size, "height": size]
    }

    private func playlistArtwork(_ playlist: SpotifyPlaylist) -> [String: Any] {
        ["url": "sidea-spotify-art://cover/" + playlist.id, "width": 480, "height": 480]
    }

    // Spotify permits year or month precision. MusicKit needs a complete date to show the shelf year.
    private func releaseDate(_ album: SpotifyAlbum) -> String? {
        guard let date = album.releaseDate else { return nil }
        switch date.count {
        case 4: return date + "-01-01"
        case 7: return date + "-01"
        default: return date
        }
    }
}
