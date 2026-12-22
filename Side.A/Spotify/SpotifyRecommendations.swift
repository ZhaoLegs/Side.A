import UIKit
@preconcurrency import SpotifyiOS

// App Remote has no Web API equivalent for the user's recommended playlists.
// Connect only long enough to read them and their covers. Never start playback on entry.
@MainActor
final class SpotifyRecommendations: NSObject, @preconcurrency SPTAppRemoteDelegate {
    private var result: [SpotifyPlaylist]?
    private var connection: SPTAppRemote?
    private var pending: CheckedContinuation<[SpotifyPlaylist], Error>?
    private var timeout: Task<Void, Never>?
    private var imagesRemaining = 0

    func load(session: SpotifySession) async throws -> [SpotifyPlaylist] {
        guard UIApplication.shared.canOpenURL(URL(string: "spotify:")!) else {
            throw SpotifyHome.RemoteError.inactive
        }
        let credentials = try await session.appRemoteCredentials()
        let config = SPTConfiguration(clientID: credentials.clientID, redirectURL: credentials.redirect)
        let remote = SPTAppRemote(configuration: config, logLevel: .none)
        stop()
        result = nil
        connection = remote
        remote.delegate = self
        remote.connectionParameters.accessToken = credentials.accessToken
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(10))
                    guard !Task.isCancelled else { return }
                    self?.finish()
                }
                remote.connect()
            }
        } onCancel: {
            Task { @MainActor [weak self, weak remote] in
                guard let remote, remote === self?.connection else { return }
                self?.stop()
            }
        }
    }

    private func finish() {
        if let result {
            pending?.resume(returning: result)
            pending = nil
        }
        stop(with: SpotifyHome.RemoteError.inactive)
    }

    func stop(with error: Error = CancellationError()) {
        result = nil
        timeout?.cancel()
        timeout = nil
        connection?.delegate = nil
        connection?.disconnect()
        connection = nil
        pending?.resume(throwing: error)
        pending = nil
    }

    func appRemoteDidEstablishConnection(_ remote: SPTAppRemote) {
        guard remote === connection, pending != nil else { return }
        guard let content = remote.contentAPI else { return stop(with: SpotifyHome.RemoteError.inactive) }
        content.fetchRecommendedContentItems(forType: SPTAppRemoteContentTypeDefault, flattenContainers: true) {
            [weak self, weak remote] result, error in
            guard let self, let remote, remote === self.connection, self.pending != nil else { return }
            guard let items = result as? [SPTAppRemoteContentItem], error == nil else {
                return self.stop(with: error ?? SpotifySession.Failure.invalidResponse)
            }
            var seen = Set<String>()
            var playlists = [SpotifyPlaylist]()
            var artwork = [(String, SPTAppRemoteContentItem)]()
            for item in items where item.isPlayable {
                guard let playlist = SpotifyPlaylist(uri: item.uri, name: item.title, imageID: item.imageIdentifier),
                      seen.insert(playlist.id).inserted else { continue }
                playlists.append(playlist)
                if !item.imageIdentifier.isEmpty { artwork.append((playlist.id, item)) }
                if playlists.count == 12 { break }
            }
            // The existing shelf snapshots its artwork on first display.
            self.result = playlists
            guard let images = remote.imageAPI, !artwork.isEmpty else { return self.finish() }
            self.imagesRemaining = artwork.count
            for (id, item) in artwork {
                images.fetchImage(forItem: item, with: CGSize(width: 480, height: 480)) {
                    [weak self, weak remote] image, _ in
                    guard let self, let remote, remote === self.connection else { return }
                    if let cover = image as? UIImage { SpotifyArtwork.store(cover, for: id) }
                    self.imagesRemaining -= 1
                    if self.imagesRemaining == 0 { self.finish() }
                }
            }
        }
    }

    func appRemote(_ remote: SPTAppRemote, didFailConnectionAttemptWithError error: Error?) {
        if remote === connection { finish() }
    }

    func appRemote(_ remote: SPTAppRemote, didDisconnectWithError error: Error?) {
        if remote === connection { finish() }
    }
}

// The original artwork views may look up an image from a background worker.
// Never write personalized playlist covers to the Apple Music artwork cache.
enum SpotifyArtwork {
    private static let covers = NSCache<NSString, UIImage>()

    static func store(_ image: UIImage, for id: String) {
        covers.setObject(image, forKey: id as NSString)
    }

    static func image(for url: URL) -> UIImage? {
        guard url.scheme == "sidea-spotify-art", url.host == "cover" else { return nil }
        return covers.object(forKey: url.lastPathComponent as NSString)
    }

    static func clear() { covers.removeAllObjects() }
}
