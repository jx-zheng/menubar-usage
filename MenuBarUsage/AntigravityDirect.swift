import Foundation

// MARK: - Antigravity OAuth token (read-only, from Antigravity's own store)

/// Antigravity persists its Google OAuth token in the login Keychain generic
/// password service "gemini", account "antigravity", written by the go-keyring
/// library through /usr/bin/security. The value is "go-keyring-base64:" plus the
/// base64 of a small JSON document. MenuBarUsage only ever *reads* it; it never
/// writes the Antigravity Keychain item back.
struct AntigravityToken: Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiry: Date?

    /// Expired (or close enough that it should refresh first).
    func isExpired(now: Date = Date(), margin: TimeInterval = 120) -> Bool {
        guard let expiry else { return false }
        return expiry.timeIntervalSince(now) <= margin
    }

    private struct Envelope: Decodable {
        struct Token: Decodable {
            var access_token: String?
            var refresh_token: String?
            var expiry: String?
        }
        var token: Token?
    }

    /// Go writes RFC 3339 with up to nanosecond fractions, for example
    /// "2026-12-13T00:11:54.003811-05:00". Falls back to dropping the fraction.
    static func parseExpiry(_ text: String?) -> Date? {
        guard let text else { return nil }
        if let date = DateParser.parse(text) { return date }
        guard let regex = try? NSRegularExpression(pattern: "\\.[0-9]+") else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return DateParser.parse(regex.stringByReplacingMatches(in: text, range: range, withTemplate: ""))
    }

    /// Parses the raw Keychain string. Handles the go-keyring base64 wrapper and
    /// a few variants, and never throws. Returns nil when there is no usable
    /// access token. Secret values are never logged.
    static func parse(keychainValue raw: String) -> AntigravityToken? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= 65_536 else { return nil }
        var candidates: [Data] = []
        for prefix in ["go-keyring-base64:", "go-keyring-encoded:"] where trimmed.hasPrefix(prefix) {
            if let data = Data(base64Encoded: String(trimmed.dropFirst(prefix.count)), options: .ignoreUnknownCharacters) {
                candidates.append(data)
            }
        }
        if let data = Data(base64Encoded: trimmed, options: .ignoreUnknownCharacters) {
            candidates.append(data)
        }
        candidates.append(Data(trimmed.utf8))
        for data in candidates {
            guard data.count <= 65_536,
                  let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                  let token = envelope.token,
                  let access = token.access_token, !access.isEmpty
            else { continue }
            return AntigravityToken(
                accessToken: access,
                refreshToken: token.refresh_token,
                expiry: parseExpiry(token.expiry)
            )
        }
        return nil
    }
}

// MARK: - Reading the Antigravity Keychain item (no prompts, read-only)

enum AntigravityKeychainResult: Equatable {
    case value(String)
    /// Item exists but the read was denied or unavailable this pass.
    case denied
    /// No such item.
    case missing
}

/// Reads the Antigravity OAuth token via /usr/bin/security, the same trusted
/// tool that go-keyring used to store it, so the read never raises a Keychain
/// password dialog. A failure is negatively cached with exponential backoff so
/// a denied or absent item never spins or re-prompts. Read-only by construction.
final class AntigravityKeychainReader: @unchecked Sendable {
    static let shared = AntigravityKeychainReader()

    private let lock = NSLock()
    private var nextAttempt: Date = .distantPast
    private var backoff: TimeInterval = 0
    private let maxBackoff: TimeInterval = 30 * 60
    /// A successful read is reused for a while so polling does not spawn a process every time.
    private var cachedValue: (value: String, at: Date)?
    static let valueTTL: TimeInterval = 10 * 60

    /// Read-only: find-generic-password only. Nothing here can add, update or delete an item.
    static let arguments = ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"]

    /// Drops the in-memory copy, for example after Google rejected the token.
    func invalidate() {
        lock.lock()
        cachedValue = nil
        lock.unlock()
    }

    /// Overridable for tests.
    var readRaw: () -> AntigravityKeychainResult = AntigravityKeychainReader.securityRead

    func read(now: Date = Date()) -> AntigravityKeychainResult {
        lock.lock()
        if let cached = cachedValue, now.timeIntervalSince(cached.at) < Self.valueTTL {
            lock.unlock()
            return .value(cached.value)
        }
        if now < nextAttempt {
            lock.unlock()
            return .denied
        }
        lock.unlock()

        let result = readRaw()

        lock.lock()
        switch result {
        case let .value(value):
            backoff = 0
            nextAttempt = .distantPast
            cachedValue = (value, now)
        case .denied, .missing:
            backoff = backoff == 0 ? 60 : min(backoff * 2, maxBackoff)
            nextAttempt = now.addingTimeInterval(backoff)
        }
        lock.unlock()
        return result
    }

    /// Spawns /usr/bin/security find-generic-password -w. Non-interactive; its
    /// output (the secret) is never logged.
    static func securityRead() -> AntigravityKeychainResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return .denied
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        _ = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            // 44 = SecKeychain item not found; anything else is a denied/other read.
            return process.terminationStatus == 44 ? .missing : .denied
        }
        guard let text = String(data: data, encoding: .utf8) else { return .denied }
        return .value(text)
    }
}

// MARK: - OAuth refresh (refreshed token kept in MenuBarUsage memory only)

/// Refreshes an expired Antigravity access token against Google's OAuth endpoint.
/// The Antigravity desktop client is a Google installed-app OAuth client; its
/// client id is an identifier and its client secret is embedded in Antigravity's
/// shipped language_server binary. We discover the secret from that binary at
/// runtime and keep it, and any refreshed token, only in this process's memory.
/// We never write anything back to Antigravity's Keychain item.
actor AntigravityOAuth {
    static let shared = AntigravityOAuth()

    /// Antigravity desktop OAuth client id (a public identifier, not a secret).
    static let clientID = "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com"

    static let languageServerPath =
        "/Applications/Antigravity.app/Contents/Resources/bin/language_server"

    private var cachedCredential: (secret: String, expiresAt: Date)?
    private var cachedClientSecret: String?

    /// Drops the refreshed access token after Google rejected it.
    func forget() {
        cachedCredential = nil
    }

    /// Returns a usable access token, refreshing when needed. Keeps the result
    /// in memory only. Returns nil if no refresh token or no refresh succeeds.
    func accessToken(for token: AntigravityToken, now: Date = Date()) async -> AntigravityToken? {
        if !token.isExpired(now: now) { return token }
        if let cached = cachedCredential, cached.expiresAt.timeIntervalSince(now) > 120 {
            return AntigravityToken(accessToken: cached.secret, refreshToken: token.refreshToken, expiry: cached.expiresAt)
        }
        guard let refreshToken = token.refreshToken else { return nil }

        var secrets: [String] = []
        if let known = cachedClientSecret { secrets.append(known) }
        secrets.append(contentsOf: Self.discoverClientSecrets().filter { $0 != cachedClientSecret })
        guard !secrets.isEmpty else { return nil }

        for secret in secrets {
            guard let refreshed = await Self.requestRefresh(clientSecret: secret, refreshToken: refreshToken, now: now) else {
                continue
            }
            cachedClientSecret = secret
            cachedCredential = (refreshed.accessToken, refreshed.expiry ?? now.addingTimeInterval(3000))
            return AntigravityToken(accessToken: refreshed.accessToken, refreshToken: refreshToken, expiry: refreshed.expiry)
        }
        return nil
    }

    private static func requestRefresh(clientSecret: String, refreshToken: String, now: Date) async -> AntigravityToken? {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        request.httpBody = form.percentEncodedQuery.map { Data($0.utf8) }

        struct Response: Decodable {
            var access_token: String?
            var expires_in: Double?
        }
        do {
            let (data, response) = try await AntigravityNet.shared.session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count <= 262_144,
                  let decoded = try? JSONDecoder().decode(Response.self, from: data),
                  let access = decoded.access_token, !access.isEmpty
            else { return nil }
            let expiry = decoded.expires_in.map { now.addingTimeInterval($0) }
            return AntigravityToken(accessToken: access, refreshToken: refreshToken, expiry: expiry)
        } catch {
            return nil
        }
    }

    /// Scans Antigravity's language_server binary for Google installed-app client
    /// secrets (the "GOCSPX-" form, always 28 characters after the prefix; Go packs
    /// strings back to back, so the match must not run on). Reads in bounded chunks so peak memory stays
    /// small, and stops after a handful of candidates. Secrets are never logged.
    static func discoverClientSecrets() -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: languageServerPath)) else {
            return []
        }
        defer { try? handle.close() }
        let chunkSize = 4 * 1024 * 1024
        let overlap = 64
        var carry = Data()
        var found: [String] = []
        let pattern = try? NSRegularExpression(pattern: "GOCSPX-[A-Za-z0-9_-]{28}")
        guard let regex = pattern else { return [] }
        while found.count < 6 {
            let chunk = handle.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            var window = carry
            window.append(chunk)
            if let text = String(data: window, encoding: .isoLatin1) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                regex.enumerateMatches(in: text, range: range) { match, _, stop in
                    guard let m = match, let r = Range(m.range, in: text) else { return }
                    let value = String(text[r])
                    if !found.contains(value) { found.append(value) }
                    if found.count >= 6 { stop.pointee = true }
                }
            }
            carry = window.suffix(overlap)
        }
        return found
    }
}

/// Shared ephemeral URLSession for Antigravity's offline direct API calls.
final class AntigravityNet: @unchecked Sendable {
    static let shared = AntigravityNet()
    lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 15
        configuration.waitsForConnectivity = false
        configuration.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: configuration)
    }()
}

// MARK: - Direct cloud API fallback

enum AntigravityDirectResult: Equatable {
    case pools([AntigravityPool])
    /// Reached the API but it did not return a usable quota summary.
    case unavailable
    /// Could not read or refresh the token (no prompt was raised).
    case noCredential
}

/// Queries cloudcode-pa.googleapis.com directly when Antigravity's local
/// language server is not running. Read-only against Antigravity's token.
enum AntigravityDirectClient {
    static let endpoint = "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"

    static func fetch(now: Date = Date()) async -> AntigravityDirectResult {
        let raw: String
        switch AntigravityKeychainReader.shared.read(now: now) {
        case let .value(value): raw = value
        case .denied, .missing: return .noCredential
        }
        guard let stored = AntigravityToken.parse(keychainValue: raw) else { return .noCredential }
        guard let token = await AntigravityOAuth.shared.accessToken(for: stored, now: now) else {
            AntigravityKeychainReader.shared.invalidate()
            return .noCredential
        }
        guard let url = URL(string: endpoint) else { return .unavailable }

        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("antigravity", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data("{}".utf8)

        do {
            let (data, response) = try await AntigravityNet.shared.session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            if http.statusCode == 401 {
                AntigravityKeychainReader.shared.invalidate()
                await AntigravityOAuth.shared.forget()
                return .noCredential
            }
            guard http.statusCode == 200, data.count <= 1_048_576,
                  let pools = AntigravityParser.pools(from: data)
            else { return .unavailable }
            return .pools(pools)
        } catch {
            return .unavailable
        }
    }
}

