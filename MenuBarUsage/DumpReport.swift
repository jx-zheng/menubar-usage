import Foundation

enum DumpReport {
    struct Row: Encodable {
        var id: String
        var title: String
        var percent: Double?
        var resetsAt: String?
    }

    struct Payload: Encodable {
        var cpuPercent: Double?
        var memoryUsedBytes: UInt64?
        var memoryTotalBytes: UInt64?
        var memoryPercent: Double?
        var auth: String
        var plan: String?
        var note: String?
        var rows: [Row]
        var status: String?
        var antigravity: Antigravity?
    }

    struct Antigravity: Encodable {
        var state: String
        var asOf: String?
        var pools: [AntigravityPoolRow]
    }

    struct AntigravityPoolRow: Encodable {
        var id: String
        var title: String
        var fiveHourPercent: Double?
        var fiveHourResetsAt: String?
        var weeklyPercent: Double?
        var weeklyResetsAt: String?
    }

    static func runAndExit() -> Never {
        let box = DumpBox()
        Task {
            let payload = await make()
            box.payload = payload
            CFRunLoopStop(CFRunLoopGetMain())
        }
        CFRunLoopRun()
        if let payload = box.payload {
            print(payload)
        }
        exit(0)
    }

    static func make() async -> String {
        async let antigravity = AntigravityClient.fetch()
        var payload = await makePayload()
        payload.antigravity = antigravityDump(await antigravity)
        return encode(payload)
    }

    static func antigravityDump(_ reading: AntigravityReading) -> Antigravity? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        switch reading {
        case .notInstalled:
            return nil
        case .notRunning:
            return Antigravity(state: "not-running", asOf: nil, pools: [])
        case .unavailable:
            return Antigravity(state: "unavailable", asOf: nil, pools: [])
        case let .pools(pools):
            return Antigravity(state: "ok", asOf: nil, pools: rows(pools, formatter))
        case let .cached(pools, asOf):
            return Antigravity(state: "cached", asOf: formatter.string(from: asOf), pools: rows(pools, formatter))
        }
    }

    private static func rows(_ pools: [AntigravityPool], _ formatter: ISO8601DateFormatter) -> [AntigravityPoolRow] {
        pools.map { pool in
            AntigravityPoolRow(
                id: pool.id,
                title: pool.name,
                fiveHourPercent: pool.fiveHour?.percentUsed,
                fiveHourResetsAt: pool.fiveHour?.resetsAt.map { formatter.string(from: $0) },
                weeklyPercent: pool.weekly?.percentUsed,
                weeklyResetsAt: pool.weekly?.resetsAt.map { formatter.string(from: $0) }
            )
        }
    }

    private static func makePayload() async -> Payload {
        let previous = SystemSampler.cpuTicks()
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let current = SystemSampler.cpuTicks()
        let cpu = previous.flatMap { earlier in
            current.flatMap { SystemSampler.cpuPercent(from: earlier, to: $0) }
        }
        let memory = SystemSampler.memory()

        let credential: SessionCredential
        switch SessionResolver.databaseCredential() {
        case let .success(value):
            credential = value
        case let .failure(failure):
            return Payload(
                cpuPercent: cpu,
                memoryUsedBytes: memory?.usedBytes,
                memoryTotalBytes: memory?.totalBytes,
                memoryPercent: memory?.percent,
                auth: failure.dumpLabel,
                plan: nil,
                note: nil,
                rows: [],
                status: failure.message
            )
        }

        do {
            let fetch = try await UsageClient.shared.fetch(cookie: credential.cookie)
            let facts = UsageFacts(
                summary: fetch.summary,
                plan: fetch.plan,
                period: fetch.period,
                sand: fetch.sand,
                sandFailed: fetch.sandFailed
            )
            let presentation = UsagePresenter.present(facts)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return Payload(
                cpuPercent: cpu,
                memoryUsedBytes: memory?.usedBytes,
                memoryTotalBytes: memory?.totalBytes,
                memoryPercent: memory?.percent,
                auth: "cursor-database",
                plan: presentation.planName,
                note: presentation.note,
                rows: presentation.rows.map { row in
                    Row(
                        id: row.id,
                        title: row.title,
                        percent: row.percent,
                        resetsAt: row.resetsAt.map { formatter.string(from: $0) }
                    )
                },
                status: fetch.sandFailed ? "sand-unavailable" : nil
            )
        } catch let error as UsageClientError {
            let auth = error.isUnauthorized ? "rejected" : "cursor-database"
            return Payload(
                cpuPercent: cpu,
                memoryUsedBytes: memory?.usedBytes,
                memoryTotalBytes: memory?.totalBytes,
                memoryPercent: memory?.percent,
                auth: auth,
                plan: nil,
                note: nil,
                rows: [],
                status: error.localizedDescription
            )
        } catch {
            return Payload(
                cpuPercent: cpu,
                memoryUsedBytes: memory?.usedBytes,
                memoryTotalBytes: memory?.totalBytes,
                memoryPercent: memory?.percent,
                auth: "cursor-database",
                plan: nil,
                note: nil,
                rows: [],
                status: "The usage service could not be reached."
            )
        }
    }

    private static func encode(_ payload: Payload) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload), let text = String(data: data, encoding: .utf8) else {
            return "{\"auth\":\"unreadable\"}"
        }
        return text
    }
}

private final class DumpBox: @unchecked Sendable {
    var payload: String?
}

private extension UsageClientError {
    var isUnauthorized: Bool {
        if case .unauthorized = self { return true }
        return false
    }
}
