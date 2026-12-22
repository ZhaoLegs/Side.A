// Run with python3 scripts/test-spotify.py. Requests never leave this process.
import CryptoKit
import Foundation
import MusicKit

// Mirror the app's collection cases without importing its iOS player. Album and Song are real MusicKit records.
enum MusicCollection {
    case album(Album, catalog: Bool)
    case playlist(Playlist)
    case librarySongs([Song])
}

@MainActor
private final class MemoryCredentials: SpotifyCredentialStore {
    var data: Data?
    var rejectWrites = false
    func read() -> Data? { data }
    func save(_ data: Data?) throws {
        if rejectWrites, data != nil { throw SpotifySession.Failure.keychain }
        self.data = data
    }
}

@MainActor
private final class Fixture {
    let credentials = MemoryCredentials()
    var state = ""
    var challenge = ""
    var callback: ((String) -> String)?
    var authorizationResponse = #"{"access_token":"old","refresh_token":"r+&","expires_in":3600}"#
    var previousGrant: Data?
    var tokenCalls = 0
    var apiCalls = 0
    var verificationCalls = 0
    var verification = (200, #"{"items":[]}"#)
    var pauseVerification = false
    var resumeVerification: CheckedContinuation<Void, Never>?
    var status = 204
    var rejectRefresh = false
    var rateLimitToken = false
    var pauseRefresh = false
    var resumeRefresh: CheckedContinuation<Void, Never>?
    var planned: [(URLRequest) throws -> (Int, String)] = []

    func authorize(_ url: URL) async throws -> URL {
        previousGrant = credentials.read()
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func field(_ name: String) -> String { query.first { $0.name == name }!.value! }
        precondition(url.host == "accounts.spotify.com" && url.path == "/authorize")
        precondition(field("redirect_uri") == "sidea-spotify://oauth/callback")
        precondition(field("code_challenge_method") == "S256")
        precondition(field("response_type") == "code")
        precondition(Set(field("scope").split(separator: " ")) ==
            ["user-library-read", "user-read-playback-state", "user-modify-playback-state",
             "user-read-recently-played", "app-remote-control"])
        precondition(field("state") != state)
        state = field("state")
        challenge = field("code_challenge")
        return URL(string: callback?(state) ?? "sidea-spotify://oauth/callback?state=\(state)&code=a%2Bb%26c")!
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        precondition(url.scheme == "https" && url.user == nil && url.port == nil)
        func response(_ status: Int, _ json: String = "") -> (Data, HTTPURLResponse) {
            let headers = status == 429 ? ["Retry-After": "60"] : nil
            return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        if url.host == "accounts.spotify.com" {
            tokenCalls += 1
            if rateLimitToken { return response(429) }
            let body = String(decoding: request.httpBody!, as: UTF8.self)
            precondition(!body.contains("client_secret"))
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
            precondition(url.path == "/api/token" && request.httpMethod == "POST")
            if body.contains("grant_type=authorization_code") {
                precondition(body.contains("code=a%2Bb%26c"))
                let params = URLComponents(string: "https://x/?" + body)!.queryItems!
                let verifier = params.first { $0.name == "code_verifier" }!.value!
                let hash = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
                precondition(hash.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "") == challenge)
                return response(200, authorizationResponse)
            }
            if pauseRefresh { await withCheckedContinuation { resumeRefresh = $0 } }
            if rejectRefresh { return response(400, #"{"error":"invalid_grant"}"#) }
            precondition(body.contains("refresh_token=r%2B%26"))
            return response(200, #"{"access_token":"fresh","expires_in":3600}"#)
        }
        precondition(url.host == "api.spotify.com")
        let auth = request.value(forHTTPHeaderField: "Authorization")
        if url.path == "/v1/me/albums", url.query == "limit=1" {
            verificationCalls += 1
            precondition(request.httpMethod == "GET" && auth == "Bearer old" && request.httpBody == nil)
            precondition(credentials.data == previousGrant, "unverified credentials were persisted")
            if pauseVerification { await withCheckedContinuation { resumeVerification = $0 } }
            return response(verification.0, verification.1)
        }
        apiCalls += 1
        if !planned.isEmpty {
            precondition(auth == "Bearer old")
            let (code, json) = try planned.removeFirst()(request)
            return response(code, json)
        }
        precondition(url.path == "/v1/me/albums")
        if auth == "Bearer old" { return response(401) }
        precondition(auth == "Bearer fresh")
        return response(status)
    }
    func session(clientID: String = "0123456789abcdef0123456789abcdef") -> SpotifySession {
        SpotifySession(clientID: clientID, credentials: credentials, authorize: authorize, send: send)
    }

    func checkAccess() async throws {
        let spotify = session()
        let failures: [(Int, String, SpotifySession.Failure)] = [
            (403, "User not registered", .http(403)),
            (401, "", .signedOut),
            (200, #"{"error":"Access denied"}"#, .invalidResponse),
            (200, "Unexpected response", .invalidResponse)
        ]
        for (status, payload, expected) in failures {
            verification = (status, payload)
            do { try await spotify.connect(); fatalError("connected without Web API access") }
            catch let error as SpotifySession.Failure { precondition(error == expected) }
            precondition(!spotify.isConnected && credentials.data == nil)
        }
        verification = (200, #"{"items":[]}"#)
        credentials.rejectWrites = true
        do { try await spotify.connect(); fatalError("connected without saving credentials") }
        catch SpotifySession.Failure.keychain {}
        precondition(!spotify.isConnected && credentials.data == nil)
        credentials.rejectWrites = false

        pauseVerification = true
        for disconnect in [false, true] {
            let login = Task { try await spotify.connect() }
            while resumeVerification == nil { await Task.yield() }
            precondition(!spotify.isConnected && credentials.data == nil)
            if disconnect { spotify.disconnect() } else { login.cancel() }
            resumeVerification?.resume()
            resumeVerification = nil
            do { try await login.value; fatalError("late response restored a cancelled account") }
            catch is CancellationError {}
            precondition(!spotify.isConnected && credentials.data == nil)
        }
        pauseVerification = false
        let before = verificationCalls
        async let first: Void = spotify.connect()
        async let second: Void = spotify.connect()
        _ = try await (first, second)
        precondition(verificationCalls == before + 1 && tokenCalls == verificationCalls)
        precondition(spotify.isConnected && session().isConnected, "an empty library still proves access")
        print("PASS: Spotify access verification, denial, cancellation, disconnect and retry")
    }

    func run() async throws {
        for clientID in ["", "$(SPOTIFY_CLIENT_ID)"] {
            let missing = session(clientID: clientID)
            precondition(!missing.isConfigured)
            do { try await missing.connect(); fatalError("attempted login without a client ID") }
            catch SpotifySession.Failure.notConfigured {}
        }
        precondition(state.isEmpty)
        let spotify = session()
        let invalid: [(String) -> String] = [
            { "sidea-spotify://wrong/callback?state=\($0)&code=x" },
            { _ in "sidea-spotify://oauth/callback?state=wrong&code=x" },
            { "sidea-spotify://oauth/callback?state=\($0)&state=\($0)&code=x" },
            { "sidea-spotify://oauth/callback?state=\($0)&code=x&code=y" }
        ]
        for badCallback in invalid {
            callback = badCallback
            do { try await spotify.connect(); fatalError("accepted a mismatched callback") }
            catch SpotifySession.Failure.invalidCallback {}
        }
        callback = { "sidea-spotify://oauth/callback?state=\($0)&error=access_denied" }
        do { try await spotify.connect(); fatalError("continued after the user declined") }
        catch is CancellationError {}
        precondition(!spotify.isConnected && tokenCalls == 0)
        callback = nil
        try await spotify.connect()
        precondition(spotify.isConnected && session().isConnected)
        async let first = spotify.request("/me/albums")
        async let second = spotify.request("/me/albums")
        _ = try await (first, second)
        precondition(tokenCalls == 2, "concurrent 401 responses must share a refresh")
        for errorStatus in [403, 404, 429] {
            status = errorStatus
            let copy = session()
            let before = apiCalls
            for _ in 0..<2 {
                do { _ = try await copy.request("/me/albums"); fatalError("unexpected success") }
                catch SpotifySession.Failure.http(let code) { precondition(code == errorStatus) }
            }
            precondition(apiCalls == before + (errorStatus == 429 ? 1 : 2))
        }
        status = 401
        let callsBeforeRetry = apiCalls
        do { _ = try await spotify.request("/me/albums"); fatalError("unexpected success") }
        catch SpotifySession.Failure.signedOut {}
        precondition(apiCalls == callsBeforeRetry + 2 && !spotify.isConnected && credentials.data == nil)
        try await spotify.connect()
        rejectRefresh = true
        do { _ = try await spotify.request("/me/albums"); fatalError("refresh should have failed") }
        catch SpotifySession.Failure.signedOut {}
        precondition(!spotify.isConnected && credentials.data == nil)
        try await spotify.connect()
        rejectRefresh = false
        pauseRefresh = true
        let lateRequest = Task { try await spotify.request("/me/albums") }
        while resumeRefresh == nil { await Task.yield() }
        spotify.disconnect()
        resumeRefresh?.resume()
        do { _ = try await lateRequest.value; fatalError("request survived disconnect") }
        catch is CancellationError {}
        precondition(!spotify.isConnected && credentials.data == nil)
        rateLimitToken = true
        let before = tokenCalls
        for _ in 0..<2 {
            do { try await spotify.connect(); fatalError("expected token endpoint cooldown") }
            catch SpotifySession.Failure.http(429) {}
        }
        precondition(tokenCalls == before + 1, "token requests must also respect Retry-After")
        print("PASS: Spotify OAuth, PKCE, token refresh, errors and sign-out")
    }
}

@MainActor
private extension Fixture {
    func expect(_ path: String, method: String = "GET", query: [String: String] = [:],
                body: [String: Any]? = nil, code: Int = 200, json: String = "") {
        planned.append { request in
            let url = request.url!
            precondition(url.path == "/v1" + path && request.httpMethod == method, "wrong route for \(path)")
            let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let actual = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value!) })
            precondition(actual == query && parts.fragment == nil && parts.percentEncodedQuery?.contains("+") != true)
            if let body {
                precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                let sent = try JSONSerialization.jsonObject(with: request.httpBody!) as? NSDictionary
                precondition(sent == body as NSDictionary, "wrong payload for \(path)")
            } else {
                precondition(request.httpBody == nil)
            }
            return (code, json)
        }
    }

    func expectSaved(_ json: String = #"{"items":[]}"#, offset: Int = 0, code: Int = 200) {
        expect("/me/albums", query: ["limit": "50", "offset": String(offset)], code: code, json: json)
    }

    func expectHistory(_ json: String = #"{"items":[]}"#, code: Int = 200) {
        expect("/me/player/recently-played", query: ["limit": "50"], code: code, json: json)
    }

    func home(_ api: SpotifyAPI, recommendations: () async throws -> [SpotifyPlaylist] = {
        fatalError("App Remote called before exhausting saved albums and history")
    }) async throws -> SpotifyHome {
        let expectedCalls = apiCalls + planned.count
        defer { precondition(planned.isEmpty && apiCalls == expectedCalls, "unexpected home requests") }
        return try await SpotifyHome.load(api: api) {
            precondition(self.planned.isEmpty, "App Remote called before Web API requests finished")
            return try await recommendations()
        }
    }

    func checkHome() async throws {
        let spotify = session()
        try await spotify.connect()
        let api = SpotifyAPI(session: spotify)
        expectSaved(#"{"items":[null],"offset":0,"limit":50,"next":"more"}"#)
        expectSaved("""
        {"items":[{"album":{"id":"a","name":"Saved","artists":[]}}],"offset":50,"limit":50,"next":"more"}
        """, offset: 50)
        guard case .saved(let page) = try await home(api) else { fatalError("lost saved albums") }
        precondition(page.items.map(\.id) == ["a"] && page.nextOffset == 100)

        expectSaved()
        expectHistory(#"{"items":[{"track":{"id":"t","name":"Song","artists":[],"album":{"id":"b","name":"B","artists":[]}}}]}"#)
        guard case .recent(let recent) = try await home(api) else { fatalError("lost recent albums") }
        precondition(recent.map(\.id) == ["b"])

        let mix = SpotifyPlaylist(uri: "spotify:playlist:mix", name: "Mix", imageID: nil)!
        expectSaved()
        expectHistory()
        let recommended = try await home(api) { [mix] }
        guard case .recommended(let lists) = recommended else { fatalError("lost playlists") }
        precondition(lists.map(\.id) == ["mix"])
        expectSaved()
        expectHistory()
        let empty = try await home(api) { [] }
        guard case .recommended(let none) = empty, none.isEmpty else { fatalError("lost empty result") }
        expectSaved()
        expectHistory()
        let inactive = try await home(api) { throw SpotifyHome.RemoteError.inactive }
        guard case .needsSpotify = inactive else { fatalError("inactive Spotify treated as empty") }

        expectSaved()
        expectHistory()
        let cancelled = Task {
            _ = try await home(api) {
                withUnsafeCurrentTask { $0?.cancel() }
                return [mix]
            }
        }
        do { try await cancelled.value; fatalError("cancelled playlists were published") }
        catch is CancellationError {}
        expectSaved(code: 403)
        do { _ = try await home(api); fatalError("denied saved albums treated as empty") }
        catch SpotifySession.Failure.http(403) {}
        expectSaved()
        expectHistory(code: 429)
        do { _ = try await home(api); fatalError("rate-limited history treated as empty") }
        catch SpotifySession.Failure.http(429) {}
        print("PASS: Spotify home priority, pagination, App Remote availability, cancellation and errors")
    }

    func checkPermissionUpgrade() async throws {
        // Older builds persisted no scope field. Their existing libraries should open without another login.
        let legacy = Data(#"{"access":"old","refresh":"r+&","expires":4000000000}"#.utf8)
        credentials.data = legacy
        let spotify = session()
        let api = SpotifyAPI(session: spotify)
        try await spotify.connect()
        expectSaved(#"{"items":[{"album":{"id":"a","name":"Saved","artists":[]}}]}"#)
        guard case .saved = try await home(api) else { fatalError("legacy library forced reauthorization") }
        expectSaved()
        guard case .needsPermission = try await home(api) else { fatalError("missing history permission") }
        precondition(state.isEmpty && tokenCalls == 0)

        callback = { "sidea-spotify://oauth/callback?state=\($0)&error=access_denied" }
        do { try await spotify.connect(renewingAccess: true); fatalError("ignored cancelled grant") }
        catch is CancellationError {}
        precondition(credentials.data == legacy && spotify.isConnected && tokenCalls == 0)
        callback = nil
        verification = (403, "")
        do { try await spotify.connect(renewingAccess: true); fatalError("accepted unverified renewal") }
        catch SpotifySession.Failure.http(403) {}
        precondition(credentials.data == legacy && spotify.isConnected && !spotify.hasPermission("user-read-recently-played"))

        verification = (200, #"{"items":[]}"#)
        let fullGrant = authorizationResponse
        authorizationResponse = """
        {"access_token":"old","refresh_token":"r+&","expires_in":3600,"scope":"user-library-read user-read-recently-played"}
        """
        try await spotify.connect(renewingAccess: true)
        expectSaved()
        expectHistory()
        guard case .needsPermission = try await home(api) else { fatalError("missing App Remote permission") }
        precondition(session().hasPermission("user-read-recently-played") && !session().hasPermission("app-remote-control"))

        authorizationResponse = fullGrant
        try await spotify.connect(renewingAccess: true)
        let restored = session()
        precondition(restored.hasPermission("app-remote-control"))
        _ = try await restored.request("/me/albums") // 401 followed by a refresh without a scope field
        let refreshed = session()
        let remote = try await refreshed.appRemoteCredentials()
        precondition(remote.clientID == "0123456789abcdef0123456789abcdef")
        precondition(remote.redirect.absoluteString == "sidea-spotify://oauth/callback" && remote.accessToken == "fresh")
        precondition(refreshed.hasPermission("user-read-recently-played") && refreshed.hasPermission("app-remote-control"))
        print("PASS: legacy and partial grants, cancelled and failed renewal, scope persistence and refreshed App Remote credentials")
    }

    func checkPersonalization() async throws {
        let spotify = session()
        try await spotify.connect()
        let api = SpotifyAPI(session: spotify)
        let path = "/me/player/recently-played"
        let query = ["limit": "50"]
        expect(path, query: query, json: """
        {"items":[
          {"track":{"id":"t1","name":"One","artists":[],"album":{"id":"z","name":"First","artists":[]}}},
          null,{"track":null},{"track":{"id":null}},{"track":{"id":"t2","name":"No album","artists":[]}},
          {"track":{"id":"t3","name":"Local","artists":[],"is_local":true,"album":{"id":"l","name":"L","artists":[]}}},
          {"track":{"id":"t4","name":"Blocked","artists":[],"is_playable":false,"album":{"id":"b","name":"B","artists":[]}}},
          {"track":{"id":"t5","name":"Bad album","artists":[],"album":{"id":"../","name":"C","artists":[]}}},
          {"track":{"id":"?","name":"Bad track","artists":[],"album":{"id":"d","name":"D","artists":[]}}},
          {"track":{"id":"t6","name":"Two","artists":[],"album":{"id":"a","name":"Next","artists":[]}}},
          {"track":{"id":"t7","name":"Three","artists":[],"album":{"id":"z","name":"Older","artists":[]}}}
        ],"next":"https://example.invalid/cursor"}
        """)
        let albums = try await api.recentAlbums()
        precondition(albums.map(\.name) == ["First", "Next"])
        expect(path, query: query, json: #"{"items":[]}"#)
        let empty = try await api.recentAlbums()
        precondition(empty.isEmpty)
        expect(path, query: query, code: 403)
        do { _ = try await api.recentAlbums(); fatalError("denied history treated as empty") }
        catch SpotifySession.Failure.http(403) {}
        expect(path, query: query, json: #"{"error":"Bad response"}"#)
        do { _ = try await api.recentAlbums(); fatalError("invalid history treated as empty") }
        catch is DecodingError {}

        let id = "37i9dQZF1DXcBWIGoYBM5M"
        let uri = "spotify:playlist:" + id
        for invalid in ["", "spotify:track:" + id, "spotify:album:" + id, "spotify:playlist:",
                        "spotify:user::playlist:" + id, uri + ":extra", uri + "?q=1", uri + "/../", uri + "爱"] {
            precondition(SpotifyPlaylist(uri: invalid, name: "Mix", imageID: nil) == nil)
        }
        for name in [nil, "", "  \n"] {
            precondition(SpotifyPlaylist(uri: uri, name: name, imageID: nil) == nil)
        }
        for source in [uri, "spotify:user:spotify:playlist:" + id] {
            let playlist = SpotifyPlaylist(uri: source, name: " Mix  ", imageID: "spotify:image:abc")!
            precondition(playlist.id == id && playlist.name == "Mix" && playlist.imageID == "spotify:image:abc")
            precondition(playlist.link.absoluteString == "https://open.spotify.com/playlist/" + id)
            expect("/me/player/play", method: "PUT", body: ["context_uri": uri], code: 204)
            try await api.control(.playlist(playlist))
        }
        precondition(planned.isEmpty && spotify.isConnected)
        print("PASS: recently played albums, empty and denied history, recommended playlist URIs and playback")
    }

    func checkCatalog() async throws {
        let spotify = session()
        try await spotify.connect()
        let catalog = SpotifyCatalog(session: spotify)
        let album = """
        {"id":"a","name":"Discovery","artists":[{"name":"Daft Punk"}],"total_tracks":3,"release_date":"2001",
         "images":[{"url":"https://i.scdn.co.bad.example/abc","width":960},{"url":"https://i.scdn.co/image/ab"}]}
        """
        let track = """
        {"id":"s1","name":"One","artists":[{"name":"Дмитрий"}],"disc_number":2,"track_number":7,"duration_ms":177300}
        """
        let full = #"{"id":"s2","name":"黑胶","artists":[],"album":\#(album)}"#
        let blocked = #"{"id":"s3","name":"Restricted","artists":[],"is_playable":false}"#
        expectSaved(#"{"items":[{"album":\#(album)},{"album":{"id":"a4","name":"Minimal","artists":[]}}]}"#)
        let page = try await catalog.api.saved(offset: 0)
        let shelf = page.items.compactMap { catalog.collection($0) }
        precondition(shelf.count == 2 && apiCalls == 1, "CD shelf must not fetch tracks on entry")
        guard case .album(let cd, _) = shelf[0] else { fatalError("missing album") }
        precondition(cd.id.rawValue == "spotify-album-a" && cd.trackCount == 3 && cd.releaseDate != nil)
        precondition(cd.artwork?.url(width: 88, height: 88)?.absoluteString == "https://i.scdn.co/image/ab")
        precondition(cd.artwork?.maximumWidth == 640 && cd.url?.absoluteString == "https://open.spotify.com/album/a")
        expect("/albums/a/tracks", query: ["limit":"50", "offset":"0"], json: """
        {"items":[null,\(track),\(track)],"offset":0,"limit":3,"next":"more"}
        """)
        expect("/albums/a/tracks", query: ["limit":"50", "offset":"3"], json: #"{"items":[\#(blocked),\#(full)]}"#)
        let songs = try await catalog.songs(for: shelf[0])
        precondition(songs.map(\.id.rawValue) == ["spotify-track-s1", "spotify-track-s3", "spotify-track-s2"])
        precondition(songs[0].artistName == "Дмитрий" && songs[0].albumTitle == "Discovery" && songs[0].duration == 177.3)
        precondition(songs[0].discNumber == 2 && songs[0].trackNumber == 7 && songs[0].playParameters != nil)
        precondition(songs[1].playParameters == nil && catalog.action(for: songs[1], in: shelf[0]) == nil)
        expect("/me/player/play", method: "PUT", body: ["context_uri":"spotify:album:a","offset":["uri":"spotify:track:s1"]], code: 204)
        try await catalog.api.control(catalog.action(for: songs[0], in: shelf[0])!)

        let playlist = SpotifyPlaylist(uri: "spotify:playlist:P123", name: "Creative", imageID: "abc")!
        let mix = catalog.collection(playlist)!
        guard case .album(let cover, _) = mix else { fatalError("missing playlist CD") }
        precondition(cover.id.rawValue == "spotify-playlist-P123")
        precondition(cover.artwork?.url(width: 100, height: 100)?.absoluteString == "sidea-spotify-art://cover/P123")
        let path = "/playlists/P123/items"
        expect(path, query: ["limit":"50", "offset":"0"], json: """
        {"items":[null,{"item":null},{"track":\(track),"is_local":true},{"item":\(full)},{"track":\(full)},
                  {"item":{"type":"episode","id":"x","name":"Episode","artists":[]}}],
         "offset":0,"limit":6,"next":"more"}
        """)
        expect(path, query: ["limit":"50", "offset":"6"], json: #"{"items":[{"track":\#(track)}]}"#)
        let mixed = try await catalog.songs(for: mix)
        precondition(mixed.map(\.id.rawValue) == ["spotify-track-s2", "spotify-track-s1"])
        precondition(mixed[1].albumTitle == "Discovery")
        let context = "spotify:playlist:P123"
        expect("/me/player/play", method: "PUT", body: ["context_uri": context, "offset":["uri":"spotify:track:s1"]], code: 204)
        try await catalog.api.control(catalog.action(for: mixed[1], in: mix)!)
        for status in [403, 404] {
            expect(path, query: ["limit":"50", "offset":"0"], code: status)
            do { _ = try await catalog.songs(for: mix); fatalError("playlist failure treated as empty") }
            catch SpotifySession.Failure.http(let code) { precondition(code == status) }
            expect("/me/player/play", method: "PUT", body: ["context_uri": context], code: 204)
            try await catalog.api.control(catalog.action(for: mix)!)
        }

        let search = SpotifyCatalog(session: spotify)
        expect("/search", query: ["q":"测试", "type":"album,track", "limit":"10"], json: """
        {"albums":{"items":[\(album)]},"tracks":{"items":[\(full)]}}
        """)
        let results = try await search.search(" 测试 ")
        precondition(results.albums[0].id == cd.id && results.songs[0].title == "黑胶")
        guard case .album(let found, _) = search.collection(for: results.songs[0]) else { fatalError("lost search album") }
        let player = SpotifyCatalog(session: spotify)
        expect("/me/player", json: #"{"item":\#(full),"is_playing":true}"#)
        let playback = try await player.api.playback()!
        let current = player.song(playback.item!)!
        guard case .album(let playing, _) = player.collection(for: current) else { fatalError("lost playback album") }
        precondition(current.id == results.songs[0].id && playing.id == found.id && found.id == cd.id && planned.isEmpty)
        print("PASS: Spotify CD shelf, artwork, paged album and playlist tracks, context playback, search and current song")
    }

    func checkPlayModes() async throws {
        let spotify = session()
        try await spotify.connect()
        let api = SpotifyAPI(session: spotify)
        for (mode, shuffle, repeatState) in [(0, false, "context"), (1, false, "track"), (2, true, "context")] {
            expect("/me/player/shuffle", method: "PUT", query: ["state": String(shuffle)], code: 204)
            expect("/me/player/repeat", method: "PUT", query: ["state": repeatState], code: 204)
            try await api.setPlayMode(mode)
            expect("/me/player", json: """
            {"is_playing":true,"context":{"uri":"spotify:playlist:mix"},"shuffle_state":\(shuffle),"repeat_state":"\(repeatState)"}
            """)
            let state = try await api.playback()
            precondition(state?.mode == mode && state?.contextURI == "spotify:playlist:mix")
        }
        expect("/me/player", json: #"{"is_playing":false,"context":null}"#)
        let unknown = try await api.playback()
        precondition(unknown?.mode == nil && unknown?.contextURI == nil)
        let count = apiCalls
        do { try await api.setPlayMode(3); fatalError("invalid mode accepted") }
        catch SpotifySession.Failure.invalidResponse {}
        expect("/me/player/shuffle", method: "PUT", query: ["state":"true"], code: 403)
        do { try await api.setPlayMode(2); fatalError("ignored shuffle failure") }
        catch SpotifySession.Failure.http(403) {}
        precondition(apiCalls == count + 1 && planned.isEmpty)
        print("PASS: Spotify repeat, shuffle, playback context and command errors")
    }

    func checkAPI() async throws {
        let spotify = session()
        let api = SpotifyAPI(session: spotify)
        try await spotify.connect()
        let empty = try await api.search(" \n")
        precondition(empty.albums.isEmpty && empty.tracks.isEmpty)
        for path in ["me/albums", "//example.invalid", "https://example.invalid", "/me/../albums"] {
            do { _ = try await spotify.request(path); fatalError("unsafe path accepted") }
            catch let error as URLError { precondition(error.code == .badURL) }
        }
        precondition(apiCalls == 0)

        // Spotify Web API response shapes with public catalog IDs and temporary stand-in image URLs.
        let albumID = "2noRn2Aes5aoNVsU6iWThc"
        let trackID = "0DiWol3AO6WpXZgp0goxAV"
        let artists = #"[{"id":"4tZwfgrHOc3mvqYlEYSvVi","name":"Daft Punk","type":"artist"}]"#
        let albumJSON = """
        {"id":"\(albumID)","name":"Discovery","album_type":"album","artists":\(artists),
         "uri":"spotify:album:\(albumID)","release_date":"2001-03-12","total_tracks":14,
         "images":[{"url":"http://example.invalid/ignored","width":1000},
                   {"url":"https://example.invalid/small","width":64},
                   {"url":"https://example.invalid/large","width":640}]}
        """
        let trackFields = """
        "id":"\(trackID)","name":"One More Time","artists":\(artists),"uri":"spotify:track:\(trackID)",
        "type":"track","track_number":1,"disc_number":1,"duration_ms":320357,"is_playable":true
        """
        let fullTrack = "{\(trackFields),\"album\":\(albumJSON)}"
        let badAlbum = #"{"id":"../me","name":"Bad album","artists":[]}"#
        let badTrack = #"{"id":"非ASCII","name":"Bad track","artists":[]}"#
        let unavailable = #"{"id":"x2","name":"Restricted","artists":[],"is_playable":false}"#
        let page = ["offset": "0", "limit": "50"]

        expect("/me/albums", query: page, json: """
        {"offset":0,"limit":5,"total":6,"next":"https://example.invalid/page?offset=900",
         "items":[null,{"album":null},{"album":\(badAlbum)},{"album":{"id":null}},
                  {"added_at":"2025-01-01T00:00:00Z","album":\(albumJSON)}]}
        """)
        let saved = try await api.saved(offset: 0)
        precondition(saved.items.map(\.id) == [albumID] && saved.nextOffset == 5)
        let album = saved.items[0]
        precondition(album.name == "Discovery" && album.artist == "Daft Punk")
        precondition(album.cover?.absoluteString == "https://example.invalid/large")
        precondition(album.link.absoluteString == "https://open.spotify.com/album/" + albumID)
        expect("/me/albums", query: ["offset": "5", "limit": "50"],
               json: #"{"offset":5,"limit":5,"next":null,"items":[{"album":null}]}"#)
        let end = try await api.saved(offset: saved.nextOffset!)
        precondition(end.items.isEmpty && end.nextOffset == nil)

        let path = "/albums/\(albumID)/tracks"
        expect(path, query: page, json: """
        {"offset":0,"limit":4,"next":"https://api.spotify.com/v1\(path)?offset=4",
         "items":[{\(trackFields)},null,\(badTrack),\(unavailable)]}
        """)
        let tracks = try await api.tracks(album: album, offset: 0)
        precondition(tracks.items.map(\.id) == [trackID, "x2"] && tracks.nextOffset == 4)
        let track = tracks.items[0]
        precondition(track.name == "One More Time" && track.artist == "Daft Punk")
        precondition(track.album == nil && track.durationMs == 320357 && track.isPlayable == true)
        precondition(track.link.absoluteString == "https://open.spotify.com/track/" + trackID)
        expect(path, query: ["offset": "4", "limit": "50"],
               json: #"{"offset":4,"limit":0,"next":"invalid","items":[]}"#)
        let noProgress = try await api.tracks(album: album, offset: 4)
        precondition(noProgress.nextOffset == nil, "zero-sized page must not loop")
        expect(path, query: page, json: """
        {"offset":\(Int.max),"limit":50,"next":"invalid","items":[]}
        """)
        let overflow = try await api.tracks(album: album, offset: 0)
        precondition(overflow.nextOffset == nil, "malformed paging must not overflow")

        let term = "电子 + funk & disco/#?"
        expect("/search", query: ["q": term, "type": "album,track", "limit": "10"], json: """
        {"albums":{"items":[null,\(badAlbum),\(albumJSON)]},
         "tracks":{"items":[\(fullTrack),null,\(badTrack)]}}
        """)
        let results = try await api.search("  " + term + "\n")
        precondition(results.albums == [album] && results.tracks.map(\.id) == [trackID])
        precondition(results.tracks.first?.album == album)

        expect("/me/player", json: """
        {"device":{"name":"Living Room","is_restricted":false},"progress_ms":12345,
         "currently_playing_type":"track","is_playing":true,"item":\(fullTrack)}
        """)
        let playing = try await api.playback()
        precondition(playing?.item?.id == trackID && playing?.isPlaying == true && playing?.progressMs == 12345)
        precondition(playing?.device?.name == "Living Room" && playing?.device?.isRestricted == false)
        for item in ["null", badTrack, #"{"type":"episode","id":"E1","name":"Podcast"}"#] {
            expect("/me/player", json: "{\"is_playing\":false,\"progress_ms\":null,\"item\":\(item)}")
            let paused = try await api.playback()
            precondition(paused?.isPlaying == false && paused?.item == nil)
        }
        expect("/me/player", code: 204)
        let idle = try await api.playback()
        precondition(idle == nil)
        expect("/me/player", json: #"{"item":null}"#)
        do { _ = try await api.playback(); fatalError("malformed playback state treated as idle") }
        catch is DecodingError {}

        let context = "spotify:album:" + albumID
        let uri = "spotify:track:" + trackID
        expect("/me/player/play", method: "PUT", body: ["context_uri": context], code: 204)
        try await api.control(.album(album))
        expect("/me/player/play", method: "PUT", body: ["context_uri": context, "offset": ["uri": uri]], code: 204)
        try await api.control(.play(track, album: album))
        expect("/me/player/play", method: "PUT", body: ["uris": [uri]], code: 204)
        try await api.control(.play(track, album: nil))
        for (action, name, method) in [(SpotifyAction.resume, "play", "PUT"), (.pause, "pause", "PUT"),
                                       (.next, "next", "POST"), (.previous, "previous", "POST")] {
            expect("/me/player/" + name, method: method, code: 204)
            try await api.control(action)
        }
        for position in [25000, -1] {
            expect("/me/player/seek", method: "PUT", query: ["position_ms": String(max(0, position))], code: 204)
            try await api.control(.seek(position))
        }

        let invalidAlbum = try JSONDecoder().decode(SpotifyAlbum.self, from: Data(badAlbum.utf8))
        let invalidTrack = try JSONDecoder().decode(SpotifyTrack.self, from: Data(badTrack.utf8))
        let calls = apiCalls
        do { _ = try await api.tracks(album: invalidAlbum, offset: 0); fatalError("unsafe album request") }
        catch SpotifySession.Failure.invalidResponse {}
        for action in [SpotifyAction.album(invalidAlbum), .play(track, album: invalidAlbum),
                       .play(invalidTrack, album: nil), .play(tracks.items[1], album: album)] {
            do { try await api.control(action); fatalError("invalid playback request") }
            catch SpotifySession.Failure.invalidResponse {}
        }
        precondition(apiCalls == calls, "invalid content sent to Spotify")
        for status in [403, 404, 429] {
            expect("/me/player/play", method: "PUT", code: status,
                   json: "{\"error\":{\"status\":\(status),\"message\":\"Playback unavailable\"}}")
            do { try await api.control(.resume); fatalError("player error discarded") }
            catch SpotifySession.Failure.http(let code) { precondition(code == status) }
        }
        precondition(planned.isEmpty && spotify.isConnected)
        print("PASS: Spotify library, paging, search, playback, all controls, path validation and errors")
    }
}

@main
struct SpotifySessionCheck {
    static func main() async throws {
        try await Fixture().checkAccess()
        try await Fixture().run()
        try await Fixture().checkAPI()
        try await Fixture().checkPersonalization()
        try await Fixture().checkHome()
        try await Fixture().checkPermissionUpgrade()
        try await Fixture().checkCatalog()
        try await Fixture().checkPlayModes()
    }
}
