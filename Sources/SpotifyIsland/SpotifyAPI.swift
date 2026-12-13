import AppKit
import CryptoKit
import Network

/// Optional Spotify Web API access, used only for browsing your playlists.
/// Playback control never needs it; that goes through AppleScript.
enum SpotifyConfig {
    static let redirectPort: UInt16 = 8974
    static let redirectURI = "http://127.0.0.1:8974/callback"
    static let playbackScope = "user-modify-playback-state"
    static let scopes = "playlist-read-private playlist-read-collaborative user-read-playback-state "
        + playbackScope
}

struct Playlist: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let uri: String
    let owner: String
    let total: Int?
    let imageURL: URL?

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let name = json["name"] as? String else { return nil }
        self.id = id
        self.name = name
        uri = json["uri"] as? String ?? "spotify:playlist:\(id)"
        owner = (json["owner"] as? [String: Any])?["display_name"] as? String ?? ""
        // Spotify renamed `tracks` to `items` in 2026; accept both.
        let counts = (json["items"] as? [String: Any]) ?? (json["tracks"] as? [String: Any])
        total = counts?["total"] as? Int
        imageURL = SpotifyJSON.thumbnail(json["images"])
    }
}

struct PlaylistTrack: Identifiable, Hashable, Sendable {
    let id: String
    let uri: String
    let name: String
    let artist: String
    let duration: TimeInterval
    let imageURL: URL?

    init?(json entry: [String: Any], index: Int) {
        // The track object lives under `item` (2026 API) or `track` (older API).
        let object = (entry["item"] as? [String: Any]) ?? (entry["track"] as? [String: Any])
        guard let t = object,
              let uri = t["uri"] as? String,
              let name = t["name"] as? String,
              (t["is_local"] as? Bool) != true else { return nil }
        id = "\(index):\(uri)"
        self.uri = uri
        self.name = name
        let artists = (t["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        artist = artists.isEmpty
            ? ((t["show"] as? [String: Any])?["name"] as? String ?? "")
            : artists.joined(separator: ", ")
        duration = Double(t["duration_ms"] as? Int ?? 0) / 1000
        imageURL = SpotifyJSON.thumbnail((t["album"] as? [String: Any])?["images"] ?? t["images"])
    }
}

enum SpotifyJSON {
    /// The smallest image that is still at least 60 px wide.
    static func thumbnail(_ any: Any?) -> URL? {
        guard let images = any as? [[String: Any]], !images.isEmpty else { return nil }
        let sorted = images.sorted { ($0["width"] as? Int ?? Int.max) < ($1["width"] as? Int ?? Int.max) }
        let pick = sorted.first { ($0["width"] as? Int ?? Int.max) >= 60 } ?? sorted.last
        return (pick?["url"] as? String).flatMap(URL.init(string:))
    }
}

enum APIError: LocalizedError {
    case notConnected
    case timedOut
    case message(String)
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConnected: return "Not connected to Spotify."
        case .timedOut: return "Login timed out. Try again."
        case .message(let text): return text
        case .http(let code, _): return "Spotify returned an error (\(code))."
        }
    }
}

struct TokenSet: Codable {
    var accessToken: String
    var refreshToken: String
    var expiry: Date
    /// Scopes Spotify granted. Missing in tokens saved by older versions of the app.
    var scope: String?
}

/// Tokens live in a user-only (0600) file in Application Support. They only grant read
/// access to your playlists. (The Keychain would re-prompt after every ad-hoc rebuild.)
enum TokenStore {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SpotifyIsland", isDirectory: true)
            .appendingPathComponent("token.json")
    }

    static func load() -> TokenSet? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TokenSet.self, from: data)
    }

    static func save(_ token: TokenSet?) {
        guard let token, let data = try? JSONEncoder().encode(token) else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }
}

enum PKCE {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func randomString(_ length: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in alphabet.randomElement(using: &generator)! })
    }

    static func challenge(for verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

@MainActor
final class SpotifyAPI: ObservableObject {
    @Published var clientID: String {
        didSet { UserDefaults.standard.set(clientID, forKey: "spotifyClientID") }
    }
    @Published private(set) var isAuthorized = false
    @Published private(set) var isConnecting = false
    @Published private(set) var lastError: String?
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var isLoadingPlaylists = false

    /// True when the login allows starting playback through the Web API. Playing that way never
    /// brings the Spotify window forward (AppleScript's `play track` does).
    @Published private(set) var canControlPlayback = false

    private var token: TokenSet? {
        didSet {
            isAuthorized = (token != nil)
            canControlPlayback = token?.scope?.contains(SpotifyConfig.playbackScope) ?? false
        }
    }
    private var playlistsLoadedAt: Date?
    private var trackCache: [String: [PlaylistTrack]] = [:]
    private var receiver: LoopbackReceiver?
    private var refreshTask: Task<TokenSet, Error>?

    init() {
        clientID = UserDefaults.standard.string(forKey: "spotifyClientID") ?? ""
        token = TokenStore.load()
        isAuthorized = (token != nil)
        canControlPlayback = token?.scope?.contains(SpotifyConfig.playbackScope) ?? false
    }

    // MARK: - Setup

    func promptForClientID() {
        let alert = NSAlert()
        alert.messageText = "Spotify Client ID"
        alert.informativeText = """
        1. Open developer.spotify.com/dashboard and create an app (any name).
        2. Add this Redirect URI: \(SpotifyConfig.redirectURI)
        3. Tick "Web API", save, and paste the app's Client ID below.
        """
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = clientID
        field.placeholderString = "Client ID"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            let newID = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if newID != clientID {
                clientID = newID
                signOut()
            }
        }
    }

    func connect() async {
        if clientID.isEmpty { promptForClientID() }
        guard !clientID.isEmpty else { return }

        receiver?.cancel()
        isConnecting = true
        lastError = nil
        defer { isConnecting = false }

        do {
            let verifier = PKCE.randomString(64)
            let expectedState = PKCE.randomString(24)
            var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
            components.queryItems = [
                URLQueryItem(name: "client_id", value: clientID),
                URLQueryItem(name: "response_type", value: "code"),
                URLQueryItem(name: "redirect_uri", value: SpotifyConfig.redirectURI),
                URLQueryItem(name: "code_challenge_method", value: "S256"),
                URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
                URLQueryItem(name: "scope", value: SpotifyConfig.scopes),
                URLQueryItem(name: "state", value: expectedState),
            ]
            let receiver = try LoopbackReceiver(port: SpotifyConfig.redirectPort)
            self.receiver = receiver
            NSWorkspace.shared.open(components.url!)

            let params = try await receiver.waitForCallback(timeout: 300)
            self.receiver = nil
            if let error = params["error"] { throw APIError.message("Spotify login failed: \(error)") }
            guard params["state"] == expectedState, let code = params["code"] else {
                throw APIError.message("The login response did not match. Try again.")
            }
            let newToken = try await requestToken([
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": SpotifyConfig.redirectURI,
                "client_id": clientID,
                "code_verifier": verifier,
            ])
            setToken(newToken)
            await loadPlaylists(force: true)
        } catch is CancellationError {
            // A newer connect() replaced this one.
        } catch {
            lastError = describe(error)
        }
    }

    func signOut() {
        setToken(nil)
        playlists = []
        playlistsLoadedAt = nil
        trackCache = [:]
    }

    // MARK: - Data

    func loadPlaylists(force: Bool = false) async {
        guard isAuthorized, !isLoadingPlaylists else { return }
        if !force, let loaded = playlistsLoadedAt, Date().timeIntervalSince(loaded) < 300 { return }
        isLoadingPlaylists = true
        defer { isLoadingPlaylists = false }
        do {
            var next = URL(string: "https://api.spotify.com/v1/me/playlists?limit=50")
            var all: [Playlist] = []
            while let url = next, all.count < 500 {
                let json = try await getJSON(url)
                all += ((json["items"] as? [[String: Any]]) ?? []).compactMap(Playlist.init(json:))
                next = (json["next"] as? String).flatMap(URL.init(string:))
            }
            playlists = all
            playlistsLoadedAt = Date()
            lastError = nil
        } catch {
            lastError = describe(error)
        }
    }

    func tracks(for playlist: Playlist) async throws -> [PlaylistTrack] {
        if let cached = trackCache[playlist.id] { return cached }
        var all: [PlaylistTrack] = []
        // `/items` is the current endpoint; `/tracks` is the pre-2026 name, tried as a fallback.
        var next = URL(string: "https://api.spotify.com/v1/playlists/\(playlist.id)/items?limit=50")
        var triedFallback = false
        while let url = next, all.count < 1000 {
            let json: [String: Any]
            do {
                json = try await getJSON(url)
            } catch APIError.http(let code, _) where code == 404 && all.isEmpty && !triedFallback {
                triedFallback = true
                next = URL(string: "https://api.spotify.com/v1/playlists/\(playlist.id)/tracks?limit=50")
                continue
            }
            for entry in (json["items"] as? [[String: Any]]) ?? [] {
                if let track = PlaylistTrack(json: entry, index: all.count) { all.append(track) }
            }
            next = (json["next"] as? String).flatMap(URL.init(string:))
        }
        trackCache[playlist.id] = all
        return all
    }

    func describe(_ error: Error) -> String {
        switch error {
        case APIError.http(403, _):
            return "Spotify only lets personal apps read playlists you own or collaborate on. You can still press Play."
        case APIError.http(429, _):
            return "Spotify is rate limiting requests. Try again in a minute."
        default:
            return error.localizedDescription
        }
    }

    // MARK: - Playback

    /// Starts `trackURI` inside `contextURI` (or the context alone) on this Mac's Spotify app,
    /// through the Web API. Unlike AppleScript, this never brings the Spotify window forward.
    func play(trackURI: String?, contextURI: String?) async throws {
        guard canControlPlayback else { throw APIError.notConnected }
        let deviceID = try await thisMacDeviceID()
        var body: [String: Any] = [:]
        if let contextURI {
            body["context_uri"] = contextURI
            if let trackURI { body["offset"] = ["uri": trackURI] }
        } else if let trackURI {
            body["uris"] = [trackURI]
        }
        var components = URLComponents(string: "https://api.spotify.com/v1/me/player/play")!
        if let deviceID { components.queryItems = [URLQueryItem(name: "device_id", value: deviceID)] }
        _ = try await send(components.url!, method: "PUT",
                           body: try JSONSerialization.data(withJSONObject: body))
    }

    /// The Spotify Connect id of the desktop app on this Mac: the active device if there is one,
    /// otherwise the computer whose name matches this Mac's.
    private func thisMacDeviceID() async throws -> String? {
        let json = try await getJSON(URL(string: "https://api.spotify.com/v1/me/player/devices")!)
        let devices = (json["devices"] as? [[String: Any]]) ?? []
        if let active = devices.first(where: { ($0["is_active"] as? Bool) == true }) {
            return active["id"] as? String
        }
        let computers = devices.filter { ($0["type"] as? String)?.lowercased() == "computer" }
        let macName = Host.current().localizedName ?? ""
        let match = computers.first { ($0["name"] as? String) == macName } ?? computers.first
        return match?["id"] as? String
    }

    // MARK: - HTTP

    private func getJSON(_ url: URL) async throws -> [String: Any] {
        let data = try await send(url, method: "GET", body: nil)
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    private func send(_ url: URL, method: String, body: Data?, retry: Bool = true) async throws -> Data {
        let access = try await accessToken()
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && retry {
            _ = try await refreshToken()
            return try await send(url, method: method, body: body, retry: false)
        }
        guard (200..<300).contains(status) else {
            throw APIError.http(status, String(decoding: data, as: UTF8.self))
        }
        return data
    }

    private func accessToken() async throws -> String {
        guard let token else { throw APIError.notConnected }
        if token.expiry > Date() { return token.accessToken }
        return try await refreshToken().accessToken
    }

    private func refreshToken() async throws -> TokenSet {
        if let refreshTask { return try await refreshTask.value }
        guard let refresh = token?.refreshToken, !refresh.isEmpty else {
            signOut()
            throw APIError.notConnected
        }
        let form = ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID]
        let task = Task { try await self.requestToken(form) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let newToken = try await task.value
            setToken(newToken)
            return newToken
        } catch APIError.http(let code, _) where code == 400 || code == 401 {
            signOut()
            throw APIError.notConnected
        }
    }

    private func requestToken(_ form: [String: String]) async throws -> TokenSet {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = form
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw APIError.http(status, String(decoding: data, as: UTF8.self)) }

        struct Response: Decodable {
            let access_token: String
            let expires_in: Double
            let refresh_token: String?
            let scope: String?
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return TokenSet(accessToken: decoded.access_token,
                        refreshToken: decoded.refresh_token ?? token?.refreshToken ?? "",
                        expiry: Date().addingTimeInterval(decoded.expires_in - 60),
                        scope: decoded.scope ?? token?.scope)
    }

    private func setToken(_ newToken: TokenSet?) {
        token = newToken
        TokenStore.save(newToken)
    }
}

/// A one-shot HTTP listener on 127.0.0.1 that catches Spotify's OAuth redirect.
final class LoopbackReceiver: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "spotify-island.oauth")
    private var continuation: CheckedContinuation<[String: String], Error>?
    private var result: Result<[String: String], Error>?

    init(port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.complete(.failure(error)) }
        }
        listener.start(queue: queue)
    }

    func waitForCallback(timeout: TimeInterval) async throws -> [String: String] {
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.complete(.failure(APIError.timedOut))
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                if let result = self.result {
                    continuation.resume(with: result)
                } else {
                    self.continuation = continuation
                }
            }
        }
    }

    func cancel() {
        queue.async { self.complete(.failure(CancellationError())) }
    }

    /// Always called on `queue`.
    private func complete(_ outcome: Result<[String: String], Error>) {
        if result != nil { return }
        result = outcome
        listener.cancel()
        continuation?.resume(with: outcome)
        continuation = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            guard let self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let requestLine = request.components(separatedBy: "\r\n").first ?? ""
            let parts = requestLine.split(separator: " ")
            guard parts.count >= 2,
                  let components = URLComponents(string: String(parts[1])),
                  components.path == "/callback" else {
                self.reply(connection, status: "404 Not Found", body: "Not found")
                return
            }
            var params: [String: String] = [:]
            for item in components.queryItems ?? [] { params[item.name] = item.value }
            let ok = params["code"] != nil
            self.reply(connection, status: "200 OK", body: """
            <!doctype html><meta charset="utf-8"><title>Spotify Island</title>
            <body style="font:16px -apple-system;background:#111;color:#eee;display:grid;place-items:center;height:90vh">
            <p>\(ok ? "Spotify Island is connected. You can close this tab." : "Login was cancelled.")</p></body>
            """)
            self.complete(.success(params))
        }
    }

    private func reply(_ connection: NWConnection, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
