import Foundation
import MusicKit

private func S(_ key: String.LocalizationValue) -> String { String(localized: key, table: "Spotify") }

func spotifyErrorMessage(_ error: Error, connecting: Bool = false) -> String {
    if connecting, case .http(403) = error as? SpotifySession.Failure {
        return S("Check the app owner’s Spotify Premium subscription and the list of allowed accounts.")
    }
    switch error as? SpotifySession.Failure {
    case .http(403): return S("Check Spotify Premium, app access and device permissions.")
    case .http(404): return S("Start playback on a Spotify device and try again.")
    case .http(429): return S("Spotify is limiting requests. Try again later.")
    case .notConfigured: return S("Spotify Client ID missing.")
    case .signedOut, .invalidCallback: return S("Please reconnect to Spotify.")
    case .keychain: return S("Unlock your device and try again.")
    default:
        return error is URLError ? S("Check your internet connection.") : S("Spotify could not complete the request.")
    }
}

extension MusicCollection {
    var isSpotify: Bool { id.hasPrefix("album-spotify-") }
    var spotifyURL: URL? {
        guard isSpotify, case .album(let album, _) = self else { return nil }
        return album.url
    }
}

extension Song {
    var isSpotify: Bool { id.rawValue.hasPrefix("spotify-track-") }
    var spotifyURL: URL? { isSpotify ? url : nil }
}

// One source per connected shelf. No second navigation stack or player view.
@MainActor
final class SpotifySource {
    // MusicCollection.songs() is also called outside SwiftUI by the track loader.
    static weak var current: SpotifySource?
    let catalog: SpotifyCatalog
    let recommendations = SpotifyRecommendations()
    var items: [MusicCollection] = []
    var nextOffset: Int?
    var lastLoad = Date.distantPast
    var revision = 0
    var sampledAt = Date.distantPast
    var progress: TimeInterval = 0
    var nextPoll = Date.distantPast
    var hidden = Set<String>()
    var session: SpotifySession { catalog.api.session }

    init(session: SpotifySession) {
        catalog = SpotifyCatalog(session: session)
        Self.current = self
    }

    static func tracks(for item: MusicCollection) async throws -> [Song] {
        guard let source = current, source.session.isConnected else { throw CancellationError() }
        let songs = try await source.catalog.songs(for: item)
        guard source === current, source.session.isConnected else { throw CancellationError() }
        return songs
    }

    func home() async throws -> SpotifyHome {
        try await SpotifyHome.load(api: catalog.api) {
            try await self.recommendations.load(session: self.session)
        }
    }
}
