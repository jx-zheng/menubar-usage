import Foundation
import SQLite3

enum AuthFailure: Error, Equatable {
    case missing
    case expired
    case encrypted
    case keychain
    case unreadable
    case rejected

    var message: String {
        switch self {
        case .missing:
            return "Cursor is not signed in on this Mac."
        case .expired:
            return "The Cursor session on this Mac has expired. Open Cursor and sign in again."
        case .encrypted:
            return "Cursor saved an encrypted session and the Keychain key did not open it. Open Cursor and sign in again."
        case .keychain:
            return "Cursor locked this session in the login Keychain. Click Refresh and allow access to Cursor Safe Storage."
        case .unreadable:
            return "Cursor's session database could not be read."
        case .rejected:
            return "Cursor rejected this session. Open Cursor and sign in again."
        }
    }

    var dumpLabel: String {
        switch self {
        case .missing: return "missing"
        case .expired: return "expired"
        case .encrypted: return "encrypted"
        case .keychain: return "safe-storage"
        case .unreadable: return "unreadable"
        case .rejected: return "rejected"
        }
    }
}

struct SessionCredential: Equatable {
    /// Footer label. The only session source is Cursor's local database.
    static let label = "Grok Build"

    var cookie: String
}

enum JWTClaims {
    struct Payload {
        var subject: String
        var expiresAt: Date?
        var userId: String?

        var isExpired: Bool {
            guard let expiresAt else { return false }
            return expiresAt.timeIntervalSinceNow < 60
        }
    }

    static func decode(_ jwt: String) -> Payload? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        guard let data = base64URLDecode(String(parts[1])) else { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        guard let subject = json["sub"] as? String, !subject.isEmpty else { return nil }
        let expires: Date?
        if let exp = json["exp"] as? TimeInterval {
            expires = Date(timeIntervalSince1970: exp)
        } else if let exp = json["exp"] as? Int {
            expires = Date(timeIntervalSince1970: TimeInterval(exp))
        } else if let exp = json["exp"] as? String, let number = TimeInterval(exp) {
            expires = Date(timeIntervalSince1970: number)
        } else {
            expires = nil
        }
        let tail = subject.split(separator: "|").last.map(String.init) ?? subject
        let userId = tail.contains("user_") ? tail : nil
        return Payload(subject: subject, expiresAt: expires, userId: userId)
    }

    private static func base64URLDecode(_ text: String) -> Data? {
        var encoded = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let remainder = encoded.count % 4
        if remainder > 0 {
            encoded.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: encoded)
    }
}

enum SessionCookie {
    /// Cookie value for `WorkosCursorSessionToken`, with the separator percent-encoded.
    static func value(fromJWT jwt: String) -> String? {
        let trimmed = jwt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let claims = JWTClaims.decode(trimmed), let userId = claims.userId, !claims.isExpired else {
            return nil
        }
        return "\(userId)%3A%3A\(trimmed)"
    }
}

enum SessionCredentialFreshness {
    /// Stable across token rotation. Prefers the `user_` id inside `sub`.
    static func userIdentity(of cookie: String) -> String? {
        guard let claims = JWTClaims.decode(jwt(in: cookie)) else { return nil }
        if let userId = claims.userId, !userId.isEmpty { return userId }
        return claims.subject
    }

    private static func jwt(in cookie: String) -> String {
        if let range = cookie.range(of: "%3A%3A", options: .caseInsensitive) {
            return String(cookie[range.upperBound...])
        }
        if let range = cookie.range(of: "::") {
            return String(cookie[range.upperBound...])
        }
        return cookie
    }
}

enum CursorDatabase {
    enum Outcome: Equatable {
        case token(String)
        case expired
        case encrypted
        /// The cell is sealed and macOS has not handed over the Safe Storage password.
        case keychain
        case missing
        case unreadable
    }

    static func load(fileManager: FileManager = .default, home: URL? = nil) -> Outcome {
        CursorSafeStorageKeychain.beginPass()
        return readDatabases(
            fileManager: fileManager,
            home: home,
            secrets: liveSecrets,
            cache: true
        )
    }

    /// `secrets` is called only for a sealed cell, and only before this returns.
    static func load(
        fileManager: FileManager = .default,
        home: URL? = nil,
        secrets: (String, String) -> SafeStorageSecret
    ) -> Outcome {
        readDatabases(fileManager: fileManager, home: home, secrets: secrets, cache: false)
    }

    private static func readDatabases(
        fileManager: FileManager,
        home: URL?,
        secrets: (String, String) -> SafeStorageSecret,
        cache: Bool
    ) -> Outcome {
        let base = home ?? fileManager.homeDirectoryForCurrentUser
        let names = ["Cursor", "Cursor - Insiders", "Cursor Nightly"]
        let candidates = names.map {
            base.appendingPathComponent("Library/Application Support/\($0)/User/globalStorage/state.vscdb")
        }
        var sawExpired = false
        var sawEncrypted = false
        var sawKeychain = false
        var sawUnreadable = false
        var sawFile = false
        for url in candidates {
            guard fileManager.fileExists(atPath: url.path) else { continue }
            sawFile = true
            switch readToken(at: url, secrets: secrets, cache: cache) {
            case let .token(value):
                if SessionCookie.value(fromJWT: value) != nil {
                    return .token(value)
                }
                sawExpired = true
            case .expired:
                sawExpired = true
            case .encrypted:
                sawEncrypted = true
            case .keychain:
                sawKeychain = true
            case .missing:
                continue
            case .unreadable:
                sawUnreadable = true
            }
        }
        // A sealed session that still needs the Keychain is a live login.
        // Prefer that over an expired plaintext token in another install.
        if sawKeychain { return .keychain }
        if sawExpired { return .expired }
        if sawEncrypted { return .encrypted }
        if sawUnreadable { return .unreadable }
        if sawFile { return .missing }
        return .missing
    }

    private static func liveSecrets(service: String, account: String) -> SafeStorageSecret {
        CursorSafeStorageKeychain.secret(service: service, account: account)
    }

    static func readToken(
        at url: URL,
        secrets: (String, String) -> SafeStorageSecret,
        cache: Bool
    ) -> Outcome {
        var database: OpaquePointer?
        guard let uri = uri(for: url) else { return .unreadable }
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI
        guard sqlite3_open_v2(uri, &database, flags, nil) == SQLITE_OK, let database else {
            sqlite3_close(database)
            return .unreadable
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 300)

        var statement: OpaquePointer?
        let sql = "SELECT value FROM ItemTable WHERE key = ? LIMIT 1"
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            return .unreadable
        }
        defer { sqlite3_finalize(statement) }

        let key = "cursorAuth/accessToken"
        let outcome: Outcome = key.withCString { pointer in
            guard sqlite3_bind_text(statement, 1, pointer, -1, nil) == SQLITE_OK else { return .unreadable }
            let step = sqlite3_step(statement)
            guard step == SQLITE_ROW else {
                return step == SQLITE_DONE ? .missing : .unreadable
            }
            guard let raw = sqlite3_column_text(statement, 0) else { return .missing }
            return tokenOutcome(String(cString: raw), secrets: secrets, cache: cache)
        }
        return outcome
    }

    private static func tokenOutcome(
        _ raw: String,
        secrets: (String, String) -> SafeStorageSecret,
        cache: Bool
    ) -> Outcome {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
            value = String(value.dropFirst().dropLast())
        }
        guard !value.isEmpty else { return .missing }
        if value.hasPrefix("cursor-safe-storage:") {
            switch CursorSafeStorage.unseal(value, secrets: secrets, cache: cache) {
            case let .opened(plain):
                value = plain
            case .needsConsent:
                return .keychain
            case .failed:
                return .encrypted
            }
        }
        if JWTClaims.decode(value) == nil { return .unreadable }
        if JWTClaims.decode(value)?.isExpired == true { return .expired }
        return .token(value)
    }

    private static func uri(for url: URL) -> String? {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        components.queryItems = [URLQueryItem(name: "mode", value: "ro")]
        return components.string
    }
}

enum SessionResolver {
    static func databaseCredential(
        home: URL? = nil,
        secrets: ((String, String) -> SafeStorageSecret)? = nil
    ) -> Result<SessionCredential, AuthFailure> {
        let outcome: CursorDatabase.Outcome
        if let secrets {
            outcome = CursorDatabase.load(home: home, secrets: secrets)
        } else {
            outcome = CursorDatabase.load(home: home)
        }
        switch outcome {
        case let .token(jwt):
            guard let cookie = SessionCookie.value(fromJWT: jwt) else { return .failure(.expired) }
            return .success(SessionCredential(cookie: cookie))
        case .expired:
            return .failure(.expired)
        case .encrypted:
            return .failure(.encrypted)
        case .keychain:
            return .failure(.keychain)
        case .unreadable:
            return .failure(.unreadable)
        case .missing:
            return .failure(.missing)
        }
    }
}
