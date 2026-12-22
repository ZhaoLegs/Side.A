import AuthenticationServices
import Combine
import CryptoKit
import Foundation
import Security
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class SpotifySession: ObservableObject {
    enum Failure: Error, Equatable {
        case notConfigured, signedOut, invalidCallback, keychain, invalidResponse
        case http(Int)
    }

    typealias Authorization = @MainActor (URL) async throws -> URL
    typealias Transport = @MainActor (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let shared = makeShared()

    private static func makeShared() -> SpotifySession {
        let id = (Bundle.main.object(forInfoDictionaryKey: "SpotifyClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let network = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        return SpotifySession(clientID: id, credentials: SpotifyKeychain(clientID: id), authorize: { url in
            try await SpotifyBrowser().open(url)
        }, send: { request in
            let (data, response) = try await network.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
            return (data, http)
        })
    }

    @Published private(set) var isConnected: Bool
    var isConfigured: Bool { !clientID.isEmpty && !clientID.contains("$(") }

    private let clientID: String
    private let credentials: SpotifyCredentialStore
    private let authorize: Authorization
    private let transport: Transport
    private var tokens: Tokens?
    private var login: Task<Void, Error>?
    private var refresh: Task<String, Error>?
    private var generation = UUID()
    private var retryAt = Date.distantPast
    private static let callback = "sidea-spotify://oauth/callback"
    private static let requestedScope = "user-library-read user-read-playback-state user-modify-playback-state user-read-recently-played app-remote-control"

    private struct Tokens: Codable {
        let access: String
        let refresh: String
        let expires: Date
        // Older releases stored only the three original permissions.
        let scope: String?
    }

    func hasPermission(_ scope: String) -> Bool {
        tokens?.scope?.split(separator: " ").contains(Substring(scope)) == true
    }

    func appRemoteCredentials() async throws -> (clientID: String, redirect: URL, accessToken: String) {
        let account = generation
        let access = try await accessToken(replacing: nil)
        try Task.checkCancellation()
        guard account == generation else { throw CancellationError() }
        return (clientID, URL(string: Self.callback)!, access)
    }

    init(clientID: String, credentials: SpotifyCredentialStore, authorize: @escaping Authorization,
         send: @escaping Transport) {
        self.clientID = clientID
        self.credentials = credentials
        self.authorize = authorize
        transport = send
        isConnected = false
        if isConfigured, let data = credentials.read(), let saved = try? JSONDecoder().decode(Tokens.self, from: data) {
            tokens = saved
            isConnected = true
        }
    }

    func connect(renewingAccess: Bool = false) async throws {
        try Task.checkCancellation()
        guard isConfigured else { throw Failure.notConfigured }
        if isConnected && !renewingAccess { return }
        if let login { return try await login.value }
        guard Date() >= retryAt else { throw Failure.http(429) }
        let account = generation
        let task = Task {
            defer { if account == generation { login = nil } }
            try Task.checkCancellation()
            let verifier = Self.base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
            let state = UUID().uuidString
            let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
            var url = URLComponents(string: "https://accounts.spotify.com/authorize")!
            url.queryItems = [
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "redirect_uri", value: Self.callback),
                URLQueryItem(name: "scope", value: Self.requestedScope),
                URLQueryItem(name: "state", value: state),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "code_challenge", value: challenge)
            ]
            let result = try await authorize(url.url!)
            try Task.checkCancellation()
            let code = try Self.code(from: result, state: state)
            let candidate = try await exchange(["grant_type": "authorization_code", "code": code,
                                                "redirect_uri": Self.callback, "code_verifier": verifier])
            try await verifyLibraryAccess(candidate.access)
            try store(candidate, for: account)
            if renewingAccess {
                // In-flight requests from the previous grant must not overwrite the new one.
                generation = UUID()
                refresh?.cancel()
                refresh = nil
                login = nil
            }
        }
        login = task
        try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    func disconnect() {
        generation = UUID()
        login?.cancel()
        login = nil
        refresh?.cancel()
        refresh = nil
        tokens = nil
        try? credentials.save(nil)
        isConnected = false
    }

    // Spotify checks the app's user allowlist on Web API requests, after OAuth.
    // Keep the new tokens local until a real library response arrives, even for an empty library.
    private func verifyLibraryAccess(_ access: String) async throws {
        let url = URL(string: "https://api.spotify.com/v1/me/albums?limit=1")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let (data, response) = try await send(request)
        if response.statusCode == 401 { throw Failure.signedOut }
        guard response.statusCode == 200 else { throw Failure.http(response.statusCode) }
        guard let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              page["items"] is [Any] else { throw Failure.invalidResponse }
    }

    func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.split(separator: "/").contains("..") else {
            throw URLError(.badURL)
        }
        var url = URLComponents(string: "https://api.spotify.com")!
        url.path = "/v1" + path
        url.queryItems = query.isEmpty ? nil : query
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let target = url.url else { throw URLError(.badURL) }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let account = generation
        var rejected: String?
        while true {
            try Task.checkCancellation()
            let access = try await accessToken(replacing: rejected)
            guard account == generation else { throw CancellationError() }
            request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            let (data, response) = try await send(request)
            guard account == generation else { throw CancellationError() }
            switch response.statusCode {
            case 200..<300: return data
            case 401 where rejected == nil: rejected = access
            case 401:
                if tokens?.access == access { disconnect() }
                throw Failure.signedOut
            default: throw Failure.http(response.statusCode)
            }
        }
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try Task.checkCancellation()
        guard Date() >= retryAt else { throw Failure.http(429) }
        let (data, response) = try await transport(request)
        try Task.checkCancellation()
        if response.statusCode == 429 {
            let seconds = Int(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
            retryAt = max(retryAt, Date().addingTimeInterval(TimeInterval(seconds)))
            throw Failure.http(429)
        }
        return (data, response)
    }

    private func accessToken(replacing rejected: String?) async throws -> String {
        guard let tokens else { throw Failure.signedOut }
        if let refresh { return try await refresh.value }
        if tokens.access != rejected, tokens.expires.timeIntervalSinceNow > 30 { return tokens.access }
        // A late 401 for a previous token must reuse the refreshed token, even after rotation.
        let account = generation
        let task = Task {
            defer { if account == generation { refresh = nil } }
            do {
                let updated = try await exchange(["grant_type": "refresh_token", "refresh_token": tokens.refresh],
                                                 previousRefresh: tokens.refresh)
                try store(updated, for: account)
                return updated.access
            } catch Failure.signedOut {
                if account == generation { disconnect() }
                throw Failure.signedOut
            }
        }
        refresh = task
        return try await task.value
    }

    private func exchange(_ fields: [String: String], previousRefresh: String? = nil) async throws -> Tokens {
        struct Response: Decodable {
            let accessToken: String
            let refreshToken: String?
            let expiresIn: TimeInterval
            let scope: String?
        }
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "client_id", value: clientID)]
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await send(request)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        if response.statusCode != 200 {
            let error = try? decoder.decode([String: String].self, from: data)["error"]
            if error == "invalid_grant" { throw Failure.signedOut }
            if error == "invalid_client" { throw Failure.notConfigured }
            throw Failure.http(response.statusCode)
        }
        let result = try decoder.decode(Response.self, from: data)
        guard let refresh = result.refreshToken ?? previousRefresh, !refresh.isEmpty,
              !result.accessToken.isEmpty, result.expiresIn > 0 else { throw Failure.invalidResponse }
        let scope = result.scope ?? (previousRefresh == nil ? Self.requestedScope : tokens?.scope)
        return Tokens(access: result.accessToken, refresh: refresh,
                      expires: Date().addingTimeInterval(result.expiresIn), scope: scope)
    }

    private func store(_ saved: Tokens, for account: UUID) throws {
        try Task.checkCancellation()
        guard account == generation else { throw CancellationError() }
        try credentials.save(JSONEncoder().encode(saved))
        tokens = saved
        if !isConnected { isConnected = true }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func code(from result: URL, state: String) throws -> String {
        guard var parts = URLComponents(url: result, resolvingAgainstBaseURL: false),
              let items = parts.queryItems else { throw Failure.invalidCallback }
        parts.query = nil
        guard parts.string == callback, items.filter({ $0.name == "state" }).map(\.value) == [state] else {
            throw Failure.invalidCallback
        }
        if let error = items.first(where: { $0.name == "error" }) {
            if error.value == "access_denied" { throw CancellationError() }
            throw Failure.invalidCallback
        }
        let codes = items.filter { $0.name == "code" }
        guard codes.count == 1, let code = codes[0].value, !code.isEmpty else { throw Failure.invalidCallback }
        return code
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

@MainActor
private final class SpotifyBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var pending: CheckedContinuation<URL, Error>?

    func open(_ url: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pending = continuation
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "sidea-spotify") { [weak self] url, error in
                    Task { @MainActor in
                        if let url { self?.finish(.success(url)) }
                        else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                            self?.finish(.failure(CancellationError()))
                        } else { self?.finish(.failure(error ?? SpotifySession.Failure.invalidCallback)) }
                    }
                }
                self.session = session
                session.presentationContextProvider = self
                if !session.start() { finish(.failure(SpotifySession.Failure.invalidCallback)) }
            }
        } onCancel: {
            Task { @MainActor in
                self.session?.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        pending?.resume(with: result)
        pending = nil
        session = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.keyWindow ?? ASPresentationAnchor()
        #else
        NSApplication.shared.keyWindow ?? ASPresentationAnchor()
        #endif
    }
}

@MainActor
protocol SpotifyCredentialStore {
    func read() -> Data?
    func save(_ data: Data?) throws
}

private struct SpotifyKeychain: SpotifyCredentialStore {
    let clientID: String

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.zhaolegs.Vinyl.spotify",
         kSecAttrAccount as String: clientID]
    }

    func read() -> Data? {
        var match = query
        match[kSecReturnData as String] = true
        var data: CFTypeRef?
        guard SecItemCopyMatching(match as CFDictionary, &data) == errSecSuccess else { return nil }
        return data as? Data
    }

    func save(_ data: Data?) throws {
        guard let data else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let update = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecValueData as String] = data
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SpotifySession.Failure.keychain }
    }
}
