// Run with python3 scripts/test-spotify.py. Requests never leave this process.
import CryptoKit
import Foundation

@MainActor
private final class MemoryCredentials: SpotifyCredentialStore {
    var data: Data?
    func read() -> Data? { data }
    func save(_ data: Data?) throws { self.data = data }
}

@MainActor
private final class Fixture {
    let credentials = MemoryCredentials()
    var state = ""
    var challenge = ""
    var callback: ((String) -> String)?
    var tokenCalls = 0
    var apiCalls = 0
    var status = 204
    var rejectRefresh = false
    var rateLimitToken = false
    var pauseRefresh = false
    var resumeRefresh: CheckedContinuation<Void, Never>?
    var planned: ((URLRequest) throws -> (Int, String))?

    func authorize(_ url: URL) async throws -> URL {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        func field(_ name: String) -> String { query.first { $0.name == name }!.value! }
        precondition(url.host == "accounts.spotify.com" && url.path == "/authorize")
        precondition(field("redirect_uri") == "sidea-spotify://oauth/callback")
        precondition(field("code_challenge_method") == "S256")
        precondition(field("response_type") == "code")
        precondition(Set(field("scope").split(separator: " ")) ==
            ["user-library-read", "user-read-playback-state", "user-modify-playback-state"])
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
                return response(200, #"{"access_token":"old","refresh_token":"r+&","expires_in":3600}"#)
            }
            if pauseRefresh { await withCheckedContinuation { resumeRefresh = $0 } }
            if rejectRefresh { return response(400, #"{"error":"invalid_grant"}"#) }
            precondition(body.contains("refresh_token=r%2B%26"))
            return response(200, #"{"access_token":"fresh","expires_in":3600}"#)
        }
        apiCalls += 1
        precondition(url.host == "api.spotify.com")
        let auth = request.value(forHTTPHeaderField: "Authorization")
        if let planned {
            self.planned = nil
            precondition(auth == "Bearer old")
            let (code, json) = try planned(request)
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
        precondition(planned == nil, "previous request never sent")
        planned = { request in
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
        precondition(planned == nil && spotify.isConnected)
        print("PASS: Spotify library, paging, search, playback, all controls, path validation and errors")
    }
}

@main
struct SpotifySessionCheck {
    static func main() async throws {
        try await Fixture().run()
        try await Fixture().checkAPI()
    }
}
