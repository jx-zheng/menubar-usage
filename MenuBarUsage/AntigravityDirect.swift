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

/// Queries aicode.googleapis.com for quota when Antigravity's local language
/// server is not running. The AI Code FetchQuotaStatus RPC returns both the
/// Gemini Models and Claude and GPT groups (5-hour and weekly). Read-only
/// against Antigravity's token; the call is a single unary gRPC over HTTPS.
enum AntigravityDirectClient {
    /// gRPC method that returns Gemini + Claude/GPT quota groups.
    static let quotaEndpoint =
        "https://aicode.googleapis.com/google.gca.aicode.v1alpha.PredictionService/FetchQuotaStatus"
    /// Confirms Google AI Pro / Ultra entitlement. FetchQuotaStatus alone is not
    /// enough for Pro: it returns unused "shadow" buckets (remainingFraction 1.0)
    /// while the real Pro numbers only come from Antigravity's language server.
    static let licensesEndpoint =
        "https://aicode.googleapis.com/google.gca.aicode.v1alpha.ManagementService/FetchLicenses"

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
        guard let quotaURL = URL(string: quotaEndpoint) else { return .unavailable }

        // Unary gRPC frame: 1-byte compressed flag + 4-byte big-endian length + protobuf.
        // FetchQuotaStatusRequest has no fields for personal Antigravity accounts.
        do {
            let (data, response) = try await grpc(url: quotaURL, accessToken: token.accessToken)
            guard let http = response as? HTTPURLResponse else { return .unavailable }
            let grpcStatus = http.value(forHTTPHeaderField: "grpc-status").flatMap(Int.init) ?? 0
            if http.statusCode == 401 || grpcStatus == 16 {
                AntigravityKeychainReader.shared.invalidate()
                await AntigravityOAuth.shared.forget()
                return .noCredential
            }
            guard http.statusCode == 200, grpcStatus == 0,
                  data.count <= 1_048_576,
                  let message = AntigravityGRPC.unframe(data),
                  let pools = AntigravityFetchQuotaStatus.pools(from: message), !pools.isEmpty
            else { return .unavailable }

            // Google AI Pro: FetchLicenses returns g1-pro-tier, but FetchQuotaStatus
            // still answers with unused template buckets (every remainingFraction
            // 1.0, so the UI shows 0%). Reject that shadow response so the disk
            // cache from the last language-server reading can be used instead.
            if AntigravityFetchQuotaStatus.looksLikeUnusedShadow(pools),
               await hasGoogleAIProLicense(accessToken: token.accessToken) {
                return .unavailable
            }
            return .pools(pools)
        } catch {
            return .unavailable
        }
    }

    private static func grpc(url: URL, accessToken: String) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/grpc", forHTTPHeaderField: "Content-Type")
        request.setValue("trailers", forHTTPHeaderField: "TE")
        request.setValue("identity", forHTTPHeaderField: "grpc-accept-encoding")
        request.setValue("antigravity", forHTTPHeaderField: "User-Agent")
        request.httpBody = AntigravityGRPC.frame(Data())
        return try await AntigravityNet.shared.session.data(for: request)
    }

    /// True when FetchLicenses lists a Google AI Pro / Ultra tier. Failures are
    /// treated as "not Pro" so a free-tier FetchQuotaStatus can still be used.
    static func hasGoogleAIProLicense(accessToken: String) async -> Bool {
        guard let url = URL(string: licensesEndpoint) else { return false }
        do {
            let (data, response) = try await grpc(url: url, accessToken: accessToken)
            guard let http = response as? HTTPURLResponse else { return false }
            let grpcStatus = http.value(forHTTPHeaderField: "grpc-status").flatMap(Int.init) ?? 0
            guard http.statusCode == 200, grpcStatus == 0,
                  data.count <= 262_144,
                  let message = AntigravityGRPC.unframe(data)
            else { return false }
            return AntigravityFetchLicenses.isGoogleAIPro(message)
        } catch {
            return false
        }
    }
}


// MARK: - FetchLicenses protobuf

/// Decodes google.gca.aicode.v1alpha.FetchLicensesResponse enough to spot a
/// Google AI Pro / Ultra entitlement (license id "g1-pro-tier" / display name).
enum AntigravityFetchLicenses {
    static func isGoogleAIPro(_ message: Data) -> Bool {
        for field in Proto.fields(in: message) where field.wire == .bytes {
            if licenseLooksPro(field.bytes) { return true }
        }
        return false
    }

    private static func licenseLooksPro(_ data: Data) -> Bool {
        for field in Proto.fields(in: data) where field.wire == .bytes {
            guard let text = String(data: field.bytes, encoding: .utf8)?.lowercased() else {
                if licenseLooksPro(field.bytes) { return true }
                continue
            }
            if text == "g1-pro-tier" || text.contains("google ai pro") || text.contains("google ai ultra") {
                return true
            }
        }
        return false
    }
}

// MARK: - Minimal gRPC framing

enum AntigravityGRPC {
    static func frame(_ message: Data) -> Data {
        var out = Data(capacity: 5 + message.count)
        out.append(0) // uncompressed
        var length = UInt32(message.count).bigEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(message)
        return out
    }

    /// First uncompressed data frame. Ignores trailers that may follow.
    static func unframe(_ data: Data) -> Data? {
        guard data.count >= 5, data[data.startIndex] == 0 else { return nil }
        let length = data.withUnsafeBytes { buf -> UInt32 in
            buf.loadUnaligned(fromByteOffset: 1, as: UInt32.self).bigEndian
        }
        guard length <= 1_048_576, data.count >= 5 + Int(length) else { return nil }
        let start = data.index(data.startIndex, offsetBy: 5)
        let end = data.index(start, offsetBy: Int(length))
        return data[start..<end]
    }
}

// MARK: - FetchQuotaStatus protobuf to pools

/// Decodes google.gca.aicode.v1alpha.FetchQuotaStatusResponse enough to read
/// the nested QuotaSummary groups. Field layout matches Antigravity's language
/// server (verified live): response field 2 = QuotaSummary, whose field 2
/// entries are groups with field 3 buckets.
enum AntigravityFetchQuotaStatus {
    static func pools(from message: Data) -> [AntigravityPool]? {
        guard let summary = Proto.fields(in: message).first(where: { $0.number == 2 && $0.wire == .bytes })?.bytes else {
            return nil
        }
        var pools: [AntigravityPool] = []
        let groupMessages = Proto.fields(in: summary).filter { $0.number == 2 && $0.wire == .bytes }.map(\.bytes)
        for (index, groupData) in groupMessages.enumerated() {
            let fields = Proto.fields(in: groupData)
            let rawName = fields.first(where: { $0.number == 1 && $0.wire == .bytes }).flatMap { String(data: $0.bytes, encoding: .utf8) } ?? ""
            let names = AntigravityParser.displayNames(rawName, index: index)
            var pool = AntigravityPool(id: names.id, name: names.name, shortName: names.short)
            for bucketData in fields.filter({ $0.number == 3 && $0.wire == .bytes }).map(\.bytes) {
                let bucketFields = Proto.fields(in: bucketData)
                let bucketId = bucketFields.first(where: { $0.number == 1 && $0.wire == .bytes }).flatMap { String(data: $0.bytes, encoding: .utf8) }
                let windowText = bucketFields.first(where: { $0.number == 4 && $0.wire == .bytes }).flatMap { String(data: $0.bytes, encoding: .utf8) }
                guard let window = window(bucketId: bucketId, window: windowText) else { continue }
                let remaining = bucketFields.first(where: { $0.number == 5 && $0.wire == .fixed32 }).map { Float(bitPattern: $0.fixed32) }.map(Double.init)
                let resetField = bucketFields.first(where: { $0.number == 7 && $0.wire == .bytes })
                let reading = AntigravityBucket(
                    window: window,
                    percentUsed: AntigravityParser.percentUsed(remaining: remaining, hasReset: resetField != nil),
                    resetsAt: resetField.flatMap { timestamp($0.bytes) }
                )
                switch window {
                case .fiveHour where pool.fiveHour == nil: pool.fiveHour = reading
                case .weekly where pool.weekly == nil: pool.weekly = reading
                default: break
                }
            }
            if pool.fiveHour != nil || pool.weekly != nil {
                pools.append(pool)
            }
        }
        return pools.isEmpty ? nil : pools
    }

    /// True when every reported window looks unused (0% used). That is the
    /// FetchQuotaStatus "shadow" template Google AI Pro accounts get offline;
    /// the language server's RetrieveUserQuotaSummary still has the real Pro
    /// remainingFraction (for example ~0.15 weekly).
    static func looksLikeUnusedShadow(_ pools: [AntigravityPool]) -> Bool {
        let buckets = pools.flatMap { [$0.fiveHour, $0.weekly].compactMap { $0 } }
        guard !buckets.isEmpty else { return false }
        return buckets.allSatisfy { bucket in
            guard let percent = bucket.percentUsed, percent.isFinite else { return false }
            return percent < 0.5
        }
    }

    private static func window(bucketId: String?, window: String?) -> AntigravityWindow? {
        let w = (window ?? "").lowercased()
        let id = (bucketId ?? "").lowercased()
        if w == "5h" || id.hasSuffix("-5h") { return .fiveHour }
        if w == "weekly" || id.hasSuffix("-weekly") { return .weekly }
        return nil
    }

    private static func timestamp(_ data: Data) -> Date? {
        var seconds: Int64?
        for field in Proto.fields(in: data) where field.number == 1 && field.wire == .varint {
            seconds = Int64(bitPattern: field.varint)
        }
        guard let seconds, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}

/// Tiny protobuf wire reader. Only the field types this call needs.
enum Proto {
    enum Wire {
        case varint
        case fixed64
        case bytes
        case fixed32
    }

    struct Field {
        var number: Int
        var wire: Wire
        var varint: UInt64 = 0
        var fixed32: UInt32 = 0
        var fixed64: UInt64 = 0
        var bytes: Data = Data()
    }

    static func fields(in data: Data) -> [Field] {
        var fields: [Field] = []
        var i = data.startIndex
        while i < data.endIndex {
            guard let (key, next) = varint(data, at: i) else { break }
            i = next
            let number = Int(key >> 3)
            let wire = Int(key & 0x7)
            guard number > 0 else { break }
            switch wire {
            case 0:
                guard let (value, after) = varint(data, at: i) else { return fields }
                fields.append(Field(number: number, wire: .varint, varint: value))
                i = after
            case 1:
                guard data.distance(from: i, to: data.endIndex) >= 8 else { return fields }
                let offset = data.distance(from: data.startIndex, to: i)
                let value = data.withUnsafeBytes { buf -> UInt64 in
                    buf.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
                }
                fields.append(Field(number: number, wire: .fixed64, fixed64: value))
                i = data.index(i, offsetBy: 8)
            case 2:
                guard let (length, after) = varint(data, at: i), length <= 1_048_576 else { return fields }
                i = after
                guard let end = data.index(i, offsetBy: Int(length), limitedBy: data.endIndex),
                      data.distance(from: i, to: end) == Int(length) else { return fields }
                fields.append(Field(number: number, wire: .bytes, bytes: Data(data[i..<end])))
                i = end
            case 5:
                guard data.distance(from: i, to: data.endIndex) >= 4 else { return fields }
                let offset = data.distance(from: data.startIndex, to: i)
                let value = data.withUnsafeBytes { buf -> UInt32 in
                    buf.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                }
                fields.append(Field(number: number, wire: .fixed32, fixed32: value))
                i = data.index(i, offsetBy: 4)
            default:
                return fields
            }
        }
        return fields
    }

    private static func varint(_ data: Data, at start: Data.Index) -> (UInt64, Data.Index)? {
        var value: UInt64 = 0
        var shift = 0
        var i = start
        while i < data.endIndex, shift <= 63 {
            let byte = data[i]
            i = data.index(after: i)
            value |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return (value, i) }
            shift += 7
        }
        return nil
    }
}

