import Foundation

enum SpotifyHome {
    case saved(SpotifyPage<SpotifyAlbum>)
    case recent([SpotifyAlbum])
    case recommended([SpotifyPlaylist])
    case needsPermission
    case needsSpotify

    enum RemoteError: Error { case inactive }

    // Only fetch a lower-priority source after a successful, empty response.
    // In particular, a blocked Web API application must never look like an empty account.
    @MainActor
    static func load(api: SpotifyAPI,
                     recommendations: () async throws -> [SpotifyPlaylist]) async throws -> SpotifyHome {
        var offset = 0
        while true {
            let page = try await api.saved(offset: offset)
            try Task.checkCancellation()
            if !page.items.isEmpty { return .saved(page) }
            guard let next = page.nextOffset else { break }
            guard next > offset else { throw SpotifySession.Failure.invalidResponse }
            offset = next
        }

        guard api.session.hasPermission("user-read-recently-played") else { return .needsPermission }
        let albums = try await api.recentAlbums()
        try Task.checkCancellation()
        if !albums.isEmpty { return .recent(albums) }

        guard api.session.hasPermission("app-remote-control") else { return .needsPermission }
        do {
            let playlists = try await recommendations()
            try Task.checkCancellation()
            return .recommended(playlists)
        } catch RemoteError.inactive {
            return .needsSpotify
        }
    }
}
