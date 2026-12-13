import Foundation

/// Persists the last good Antigravity quota reading so the row can still show
/// something when both the local language server and the direct API fail.
/// Stored at ~/Library/Application Support/MenuBarUsage/antigravity-quota.json,
/// mode 0600, size-bounded. Only quota numbers and reset times are stored,
/// never a token.
struct AntigravityDiskCache {
    struct Snapshot: Codable, Equatable {
        var savedAt: Date
        var pools: [AntigravityPool]
    }

    static let maxBytes = 65_536
    /// A snapshot older than this is not shown at all.
    static let maxAge: TimeInterval = 8 * 86_400

    var fileURL: URL

    static let shared = AntigravityDiskCache(fileURL: defaultURL)

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("MenuBarUsage", isDirectory: true)
            .appendingPathComponent("antigravity-quota.json")
    }

    private static let lock = NSLock()
    private static var lastWritten: [String: [AntigravityPool]] = [:]

    /// Writes only when the pools changed since the last write from this process.
    func save(_ pools: [AntigravityPool], now: Date = Date()) {
        guard !pools.isEmpty else { return }
        let key = fileURL.path
        Self.lock.lock()
        let unchanged = Self.lastWritten[key] == pools
        Self.lock.unlock()
        if unchanged { return }

        let snapshot = Snapshot(savedAt: now, pools: Array(pools.prefix(16)))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(snapshot), data.count <= Self.maxBytes else { return }
        let manager = FileManager.default
        let directory = fileURL.deletingLastPathComponent()
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try data.write(to: fileURL, options: [.atomic])
            try? manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            Self.lock.lock()
            Self.lastWritten[key] = pools
            Self.lock.unlock()
        } catch {
            return
        }
    }

    /// The cached snapshot with any window whose reset already passed removed.
    /// Nil when there is no cache, it is unreadable or too old, or nothing is left.
    func load(now: Date = Date()) -> Snapshot? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let size = attributes[.size] as? NSNumber, size.intValue <= Self.maxBytes,
              let data = try? Data(contentsOf: fileURL)
        else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot = try? decoder.decode(Snapshot.self, from: data) else { return nil }
        return Self.expire(snapshot, now: now)
    }

    /// Drops buckets whose resetsAt is in the past (their numbers no longer apply),
    /// then pools with nothing left. Nil when the snapshot is too old or empty.
    static func expire(_ snapshot: Snapshot, now: Date) -> Snapshot? {
        guard now.timeIntervalSince(snapshot.savedAt) <= maxAge else { return nil }
        var pools: [AntigravityPool] = []
        for var pool in snapshot.pools {
            if let reset = pool.fiveHour?.resetsAt, reset <= now { pool.fiveHour = nil }
            if let reset = pool.weekly?.resetsAt, reset <= now { pool.weekly = nil }
            if pool.fiveHour != nil || pool.weekly != nil { pools.append(pool) }
        }
        return pools.isEmpty ? nil : Snapshot(savedAt: snapshot.savedAt, pools: pools)
    }
}

