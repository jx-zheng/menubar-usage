import Darwin
import Foundation

// MARK: - Model

enum AntigravityWindow: String, Equatable, Sendable, Codable {
    case fiveHour
    case weekly
}

/// One quota bucket from Antigravity's local language server.
struct AntigravityBucket: Equatable, Sendable, Codable {
    var window: AntigravityWindow
    /// Share of the limit already used, 0–100. Nil when the server did not report it.
    var percentUsed: Double?
    var resetsAt: Date?
}

/// A model group with its 5-hour and weekly limits.
struct AntigravityPool: Equatable, Identifiable, Sendable, Codable {
    var id: String
    /// Panel name, for example "Gemini models".
    var name: String
    /// Short name for the collapsed row, for example "Gemini".
    var shortName: String
    var fiveHour: AntigravityBucket?
    var weekly: AntigravityBucket?
}

enum AntigravityReading: Equatable, Sendable {
    /// No Antigravity data directory on this Mac. The row is hidden.
    case notInstalled
    /// Installed, but no live language server was found.
    case notRunning
    /// The language server was found but did not answer with usage.
    case unavailable
    case pools([AntigravityPool])
    /// Last good reading from disk, shown when the language server and the
    /// direct API both failed. Windows whose reset passed are already removed.
    case cached([AntigravityPool], asOf: Date)
}

/// The most used limit across every pool, shown on the collapsed row.
struct AntigravityPressure: Equatable {
    var pool: AntigravityPool
    var bucket: AntigravityBucket
}

// MARK: - Hub discovery

/// `~/.gemini/antigravity/daemon/hub_<port>.json`, written by the running language server.
struct AntigravityHub: Equatable, Sendable {
    var pid: Int32
    var httpPort: Int
    var csrfToken: String

    private struct DTO: Decodable {
        var pid: Int?
        var httpPort: Int?
        var csrfToken: String?
    }

    /// Nil when a field is missing, the port is out of range, or the token could
    /// not be sent safely as a header value.
    static func parse(_ data: Data) -> AntigravityHub? {
        guard let dto = try? JSONDecoder().decode(DTO.self, from: data),
              let pid = dto.pid, pid > 0, pid <= Int(Int32.max),
              let port = dto.httpPort, (1...65_535).contains(port),
              let token = dto.csrfToken, isHeaderSafe(token)
        else { return nil }
        return AntigravityHub(pid: Int32(pid), httpPort: port, csrfToken: token)
    }

    static func isHeaderSafe(_ token: String) -> Bool {
        guard !token.isEmpty, token.utf8.count <= 512 else { return false }
        return token.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F }
    }

    var endpoint: URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = httpPort
        components.path = "/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
        return components.url
    }
}

enum AntigravityHubLocator {
    static var daemonDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/daemon", isDirectory: true)
    }

    static var dataDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity", isDirectory: true)
    }

    struct Candidate {
        var hub: AntigravityHub
        var modified: Date
    }

    /// Picks the newest hub file whose process is alive.
    static func choose(_ candidates: [Candidate], isAlive: (Int32) -> Bool) -> AntigravityHub? {
        candidates
            .filter { isAlive($0.hub.pid) }
            .max { $0.modified < $1.modified }?
            .hub
    }

    static func processIsAlive(_ pid: Int32) -> Bool {
        pid > 0 && kill(pid, 0) == 0
    }

    /// Reads the hub files. Runs off the main thread.
    static func locate() -> AntigravityHub? {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: daemonDirectory.path) else { return nil }
        var candidates: [Candidate] = []
        for name in names where name.hasPrefix("hub_") && name.hasSuffix(".json") {
            let url = daemonDirectory.appendingPathComponent(name)
            guard let attributes = try? manager.attributesOfItem(atPath: url.path),
                  (attributes[.type] as? FileAttributeType) == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.intValue <= 16_384,
                  let data = try? Data(contentsOf: url),
                  let hub = AntigravityHub.parse(data)
            else { continue }
            let modified = attributes[.modificationDate] as? Date ?? .distantPast
            candidates.append(Candidate(hub: hub, modified: modified))
        }
        return choose(candidates, isAlive: processIsAlive)
    }
}

// MARK: - Response

enum AntigravityParser {
    private struct Envelope: Decodable {
        var response: Summary?
        var groups: [Group]?
    }

    private struct Summary: Decodable {
        var groups: [Group]?
    }

    private struct Group: Decodable {
        var displayName: String?
        var buckets: [Bucket]?
    }

    private struct Bucket: Decodable {
        var bucketId: String?
        var window: String?
        var remainingFraction: Double?
        var resetTime: String?
    }

    /// Nil when the body is not a quota summary.
    static func pools(from data: Data) -> [AntigravityPool]? {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              let groups = envelope.response?.groups ?? envelope.groups
        else { return nil }
        var pools: [AntigravityPool] = []
        for (index, group) in groups.enumerated() {
            let raw = group.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let names = displayNames(raw, index: index)
            var pool = AntigravityPool(id: names.id, name: names.name, shortName: names.short)
            for bucket in group.buckets ?? [] {
                guard let window = window(for: bucket) else { continue }
                let reading = AntigravityBucket(
                    window: window,
                    percentUsed: percentUsed(remaining: bucket.remainingFraction, hasReset: bucket.resetTime != nil),
                    resetsAt: DateParser.parse(bucket.resetTime)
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
        return pools
    }

    /// `remainingFraction` is a proto3 float. JSON omits it when it is 0, so a
    /// bucket with a reset time and no fraction is fully used. A bucket with
    /// neither is reported as unknown rather than guessed.
    static func percentUsed(remaining: Double?, hasReset: Bool) -> Double? {
        guard let remaining else { return hasReset ? 100 : nil }
        guard remaining.isFinite else { return nil }
        return min(max((1.0 - remaining) * 100.0, 0.0), 100.0)
    }

    private static func window(for bucket: Bucket) -> AntigravityWindow? {
        let window = (bucket.window ?? "").lowercased()
        let id = (bucket.bucketId ?? "").lowercased()
        if window == "5h" || id.hasSuffix("-5h") { return .fiveHour }
        if window == "weekly" || id.hasSuffix("-weekly") { return .weekly }
        return nil
    }

    static func displayNames(_ raw: String, index: Int) -> (id: String, name: String, short: String) {
        let lower = raw.lowercased()
        if lower.contains("gemini") {
            return ("gemini", "Gemini models", "Gemini")
        }
        if lower.contains("claude") || lower.contains("gpt") {
            return ("third-party", "Claude & GPT models", "Claude & GPT")
        }
        let name = raw.isEmpty ? "Models" : raw
        var short = name
        for suffix in [" models", " Models"] where short.hasSuffix(suffix) {
            short = String(short.dropLast(suffix.count))
        }
        return ("group-\(index)", name, short)
    }
}

// MARK: - Client

enum AntigravityClient {
    /// Reads the hub file and asks the local language server for quota. Never
    /// called on the main thread; the request is bound to 127.0.0.1 only.
    /// Local language server first (unchanged). When it is not running or does
    /// not answer, ask aicode FetchQuotaStatus with Antigravity's saved token
    /// (rejecting Google AI Pro unused shadow buckets), then fall back to the
    /// last good reading on disk.
    static func fetch(
        now: Date = Date(),
        local: () async -> AntigravityReading = { await fetchLocal() },
        direct: () async -> AntigravityDirectResult = { await AntigravityDirectClient.fetch() },
        cache: AntigravityDiskCache = .shared
    ) async -> AntigravityReading {
        let reading = await local()
        switch reading {
        case .notInstalled, .cached:
            return reading
        case let .pools(pools):
            cache.save(pools, now: now)
            return reading
        case .notRunning, .unavailable:
            if case let .pools(pools) = await direct() {
                cache.save(pools, now: now)
                return .pools(pools)
            }
            if let snapshot = cache.load(now: now) {
                return .cached(snapshot.pools, asOf: snapshot.savedAt)
            }
            return reading
        }
    }

    static func fetchLocal() async -> AntigravityReading {
        let located: (installed: Bool, hub: AntigravityHub?) = await Task.detached(priority: .utility) {
            var isDirectory: ObjCBool = false
            let installed = FileManager.default.fileExists(
                atPath: AntigravityHubLocator.dataDirectory.path,
                isDirectory: &isDirectory
            ) && isDirectory.boolValue
            return (installed, installed ? AntigravityHubLocator.locate() : nil)
        }.value
        guard located.installed else { return .notInstalled }
        guard let hub = located.hub, let url = hub.endpoint else { return .notRunning }

        var request = URLRequest(url: url, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue(hub.csrfToken, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.httpBody = Data("{}".utf8)

        do {
            let (data, response) = try await LocalSession.shared.session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  data.count <= 1_048_576,
                  let pools = AntigravityParser.pools(from: data)
            else { return .unavailable }
            return .pools(pools)
        } catch {
            if let urlError = error as? URLError, urlError.code == .cannotConnectToHost {
                return .notRunning
            }
            return .unavailable
        }
    }

    private final class LocalSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = LocalSession()

        lazy var session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.connectionProxyDictionary = [:]
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 6
            configuration.waitsForConnectivity = false
            return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        }()

        /// The CSRF header must not follow a redirect anywhere.
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }
}

// MARK: - Presentation

enum AntigravityPresenter {
    /// Most used limit across all pools. A tie prefers the 5-hour limit, then the first pool.
    static func pressure(_ pools: [AntigravityPool]) -> AntigravityPressure? {
        var best: AntigravityPressure?
        for pool in pools {
            for bucket in [pool.fiveHour, pool.weekly].compactMap({ $0 }) {
                guard let percent = bucket.percentUsed else { continue }
                if let current = best, let currentPercent = current.bucket.percentUsed, currentPercent >= percent {
                    continue
                }
                best = AntigravityPressure(pool: pool, bucket: bucket)
            }
        }
        return best
    }

    static func percentText(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return UsageFormatting.menuPercent(value)
    }

    /// "Gemini 5-hour limit · resets in 3 hr 20 min" or "Claude & GPT weekly limit · resets Dec 15".
    static func collapsedLine(_ pressure: AntigravityPressure, now: Date = Date()) -> String {
        let limit = pressure.bucket.window == .fiveHour ? "5-hour limit" : "weekly limit"
        var line = "\(pressure.pool.shortName) \(limit)"
        if let reset = pressure.bucket.resetsAt {
            line += " · resets " + resetPhrase(reset, window: pressure.bucket.window, now: now)
        }
        return line
    }

    /// "5-hour resets in 3 hr 20 min · weekly Dec 15". Missing resets are left out
    /// without a dangling separator; a pool with neither reads "Unused".
    static func resetLine(_ pool: AntigravityPool, now: Date = Date()) -> String {
        let fiveHour = pool.fiveHour?.resetsAt.map { "5-hour resets " + resetPhrase($0, window: .fiveHour, now: now) }
        let weekly: String? = pool.weekly?.resetsAt.map {
            let phrase = resetPhrase($0, window: .weekly, now: now)
            return fiveHour == nil ? "Weekly resets " + phrase : "weekly " + phrase
        }
        let parts = [fiveHour, weekly].compactMap { $0 }
        if parts.isEmpty {
            let used = [pool.fiveHour?.percentUsed, pool.weekly?.percentUsed].compactMap { $0 }
            return used.allSatisfy({ $0 < 0.5 }) ? "Unused" : ""
        }
        return parts.joined(separator: " · ")
    }

    static func resetPhrase(_ date: Date, window: AntigravityWindow, now: Date) -> String {
        switch window {
        case .fiveHour:
            return countdown(to: date, now: now)
        case .weekly:
            let remaining = date.timeIntervalSince(now)
            if remaining <= 0 { return "now" }
            if remaining < 86_400 { return countdown(to: date, now: now) }
            return weeklyFormatter.string(from: date)
        }
    }

    /// "in 3 hr 20 min", "in 1 hr 05 min", "in 45 min", "in 2 days 4 hr".
    static func countdown(to date: Date, now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        guard seconds > 0 else { return "now" }
        let totalMinutes = Int((seconds / 60).rounded(.up))
        let days = totalMinutes / 1_440
        let hours = (totalMinutes % 1_440) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            let dayText = days == 1 ? "1 day" : "\(days) days"
            return hours > 0 ? "in \(dayText) \(hours) hr" : "in \(dayText)"
        }
        if hours > 0 {
            return "in \(hours) hr " + String(format: "%02d", minutes) + " min"
        }
        return "in \(max(1, minutes)) min"
    }

    private static let weeklyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()

    /// "Offline · as of 11:42 PM", shown under a cached reading.
    static func staleLine(_ asOf: Date, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let calendar = Calendar.current
        formatter.setLocalizedDateFormatFromTemplate(calendar.isDate(asOf, inSameDayAs: now) ? "h:mm a" : "MMM d h:mm a")
        return "Antigravity offline · as of " + formatter.string(from: asOf)
    }

    /// Collapsed caption when there are no pools to show.
    static func statusText(_ reading: AntigravityReading) -> String? {
        switch reading {
        case .notInstalled, .pools, .cached: return nil
        case .notRunning: return "Antigravity not running"
        case .unavailable: return "Antigravity usage didn't load."
        }
    }
}

// MARK: - Grok group

enum GrokGroup {
    /// Grok Build models, Other models, then Grok Bot. Unknown ids keep their place.
    static func ordered(_ rows: [UsageRow]) -> [UsageRow] {
        let rank = ["cursor": 0, "included": 0, "other": 1, "grok": 2]
        return rows.enumerated()
            .sorted { lhs, rhs in
                let left = rank[lhs.element.id] ?? 1
                let right = rank[rhs.element.id] ?? 1
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
    }

    /// The most used Grok pool, shown on the collapsed row. A tie keeps the first row.
    static func pressure(_ rows: [UsageRow]) -> UsageRow? {
        var best: UsageRow?
        for row in rows where !row.unlimited {
            guard let percent = row.percent, percent.isFinite else { continue }
            if let current = best?.percent, current >= percent { continue }
            best = row
        }
        return best ?? rows.first
    }

    /// "Grok Build models · resets Dec 14, 2026 · in 3 days".
    static func collapsedLine(_ row: UsageRow, now: Date = Date()) -> String {
        guard let reset = row.resetsAt else { return row.title }
        let text = ResetText.line(for: reset, now: now)
        guard let first = text.first else { return row.title }
        return row.title + " · " + first.lowercased() + text.dropFirst()
    }

    static func hint(count: Int) -> String {
        count == 1 ? "1 pool" : "\(count) pools"
    }
}
