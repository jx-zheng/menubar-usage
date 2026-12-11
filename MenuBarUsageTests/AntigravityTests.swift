import Foundation
import XCTest
@testable import MenuBarUsage

final class AntigravityParserTests: XCTestCase {
    private let liveShape = """
    {"response":{"groups":[
      {"displayName":"Gemini Models","description":"d","buckets":[
        {"bucketId":"gemini-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":0.9428,"resetTime":"2026-12-18T06:10:39Z"},
        {"bucketId":"gemini-5h","displayName":"5 Hour Limit Remaining","window":"5h","remainingFraction":0.878,"resetTime":"2026-12-11T11:10:39Z"}
      ]},
      {"displayName":"Claude and GPT models","buckets":[
        {"bucketId":"3p-weekly","window":"weekly","remainingFraction":1},
        {"bucketId":"3p-5h","window":"5h","remainingFraction":1}
      ]}
    ],"description":"x"}}
    """

    func testParsesLiveResponseShape() throws {
        let pools = try XCTUnwrap(AntigravityParser.pools(from: Data(liveShape.utf8)))
        XCTAssertEqual(pools.map(\.id), ["gemini", "third-party"])
        XCTAssertEqual(pools.map(\.name), ["Gemini models", "Claude & GPT models"])
        XCTAssertEqual(pools.map(\.shortName), ["Gemini", "Claude & GPT"])

        let gemini = pools[0]
        XCTAssertEqual(try XCTUnwrap(gemini.fiveHour?.percentUsed), 12.2, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(gemini.weekly?.percentUsed), 5.72, accuracy: 0.001)
        XCTAssertEqual(gemini.fiveHour?.resetsAt, DateParser.parse("2026-12-11T11:10:39Z"))
        XCTAssertEqual(gemini.weekly?.resetsAt, DateParser.parse("2026-12-18T06:10:39Z"))
    }

    func testMissingResetTimeIsNil() throws {
        let pools = try XCTUnwrap(AntigravityParser.pools(from: Data(liveShape.utf8)))
        let thirdParty = pools[1]
        XCTAssertEqual(thirdParty.fiveHour?.percentUsed, 0)
        XCTAssertEqual(thirdParty.weekly?.percentUsed, 0)
        XCTAssertNil(thirdParty.fiveHour?.resetsAt)
        XCTAssertNil(thirdParty.weekly?.resetsAt)
    }

    func testAcceptsUnwrappedGroupsAndBucketIdFallback() throws {
        let json = """
        {"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"gemini-5h","remainingFraction":0.5}]}]}
        """
        let pools = try XCTUnwrap(AntigravityParser.pools(from: Data(json.utf8)))
        XCTAssertEqual(pools.count, 1)
        XCTAssertEqual(pools[0].fiveHour?.percentUsed, 50)
        XCTAssertNil(pools[0].weekly)
    }

    func testOmittedFractionFollowsProtoDefaults() {
        XCTAssertEqual(AntigravityParser.percentUsed(remaining: nil, hasReset: true), 100)
        XCTAssertNil(AntigravityParser.percentUsed(remaining: nil, hasReset: false))
        XCTAssertEqual(AntigravityParser.percentUsed(remaining: 1.4, hasReset: false), 0)
        XCTAssertEqual(AntigravityParser.percentUsed(remaining: -0.2, hasReset: false), 100)
        XCTAssertNil(AntigravityParser.percentUsed(remaining: .nan, hasReset: true))
    }

    func testRejectsBodiesThatAreNotSummaries() {
        XCTAssertNil(AntigravityParser.pools(from: Data("not json".utf8)))
        XCTAssertNil(AntigravityParser.pools(from: Data("{\"code\":\"unauthenticated\"}".utf8)))
        XCTAssertEqual(AntigravityParser.pools(from: Data("{\"response\":{\"groups\":[]}}".utf8)), [])
    }

    func testUnknownWindowsAndEmptyGroupsAreDropped() throws {
        let json = """
        {"groups":[{"displayName":"Other Models","buckets":[{"bucketId":"x-daily","window":"daily","remainingFraction":0.1}]}]}
        """
        XCTAssertEqual(try XCTUnwrap(AntigravityParser.pools(from: Data(json.utf8))), [])
    }
}

final class AntigravityHubTests: XCTestCase {
    func testParsesValidHub() throws {
        let json = #"{"pid":71283,"httpsPort":63083,"httpPort":63084,"lsVersion":"2.39.0","csrfToken":"abc-123"}"#
        let hub = try XCTUnwrap(AntigravityHub.parse(Data(json.utf8)))
        XCTAssertEqual(hub.pid, 71283)
        XCTAssertEqual(hub.httpPort, 63084)
        XCTAssertEqual(
            hub.endpoint?.absoluteString,
            "http://127.0.0.1:63084/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary"
        )
    }

    func testRejectsBadPorts() {
        for port in ["0", "-1", "65536", "70000", "\"63084\""] {
            let json = #"{"pid":10,"httpPort":"# + port + #","csrfToken":"t"}"#
            XCTAssertNil(AntigravityHub.parse(Data(json.utf8)), "port \(port)")
        }
        XCTAssertNotNil(AntigravityHub.parse(Data(#"{"pid":10,"httpPort":1,"csrfToken":"t"}"#.utf8)))
        XCTAssertNotNil(AntigravityHub.parse(Data(#"{"pid":10,"httpPort":65535,"csrfToken":"t"}"#.utf8)))
    }

    func testRejectsMissingOrUnsafeFields() {
        XCTAssertNil(AntigravityHub.parse(Data(#"{"httpPort":5,"csrfToken":"t"}"#.utf8)))
        XCTAssertNil(AntigravityHub.parse(Data(#"{"pid":0,"httpPort":5,"csrfToken":"t"}"#.utf8)))
        XCTAssertNil(AntigravityHub.parse(Data(#"{"pid":5,"httpPort":5}"#.utf8)))
        XCTAssertNil(AntigravityHub.parse(Data(#"{"pid":5,"httpPort":5,"csrfToken":""}"#.utf8)))
        XCTAssertNil(AntigravityHub.parse(Data(#"{"pid":5,"httpPort":5,"csrfToken":"a\r\nX-Evil: 1"}"#.utf8)))
        XCTAssertNil(AntigravityHub.parse(Data(#"{"pid":5,"httpPort":5,"csrfToken":"a b"}"#.utf8)))
        XCTAssertNil(AntigravityHub.parse(Data("[]".utf8)))
    }

    func testChoosesNewestLiveHub() {
        let old = AntigravityHub(pid: 1, httpPort: 100, csrfToken: "a")
        let newerDead = AntigravityHub(pid: 2, httpPort: 200, csrfToken: "b")
        let newestLive = AntigravityHub(pid: 3, httpPort: 300, csrfToken: "c")
        let candidates = [
            AntigravityHubLocator.Candidate(hub: old, modified: Date(timeIntervalSince1970: 100)),
            AntigravityHubLocator.Candidate(hub: newerDead, modified: Date(timeIntervalSince1970: 300)),
            AntigravityHubLocator.Candidate(hub: newestLive, modified: Date(timeIntervalSince1970: 200))
        ]
        XCTAssertEqual(AntigravityHubLocator.choose(candidates, isAlive: { $0 != 2 }), newestLive)
        XCTAssertNil(AntigravityHubLocator.choose(candidates, isAlive: { _ in false }))
        XCTAssertNil(AntigravityHubLocator.choose([], isAlive: { _ in true }))
    }

    func testProcessLivenessCheck() {
        XCTAssertTrue(AntigravityHubLocator.processIsAlive(getpid()))
        XCTAssertFalse(AntigravityHubLocator.processIsAlive(0))
        XCTAssertFalse(AntigravityHubLocator.processIsAlive(-1))
    }
}

final class AntigravityPresenterTests: XCTestCase {
    private let now = DateParser.parse("2026-12-11T07:50:00Z")!

    private func pool(
        _ id: String,
        five: Double?,
        week: Double?,
        fiveReset: Date? = nil,
        weekReset: Date? = nil
    ) -> AntigravityPool {
        let names = AntigravityParser.displayNames(id == "gemini" ? "Gemini Models" : "Claude and GPT models", index: 0)
        return AntigravityPool(
            id: names.id,
            name: names.name,
            shortName: names.short,
            fiveHour: AntigravityBucket(window: .fiveHour, percentUsed: five, resetsAt: fiveReset),
            weekly: AntigravityBucket(window: .weekly, percentUsed: week, resetsAt: weekReset)
        )
    }

    func testHighestPressureAcrossPoolsAndWindows() throws {
        let pools = [pool("gemini", five: 78, week: 46), pool("3p", five: 22, week: 81)]
        let top = try XCTUnwrap(AntigravityPresenter.pressure(pools))
        XCTAssertEqual(top.pool.id, "third-party")
        XCTAssertEqual(top.bucket.window, .weekly)
        XCTAssertEqual(top.bucket.percentUsed, 81)
    }

    func testPressureTiePrefersFiveHourAndFirstPool() throws {
        let pools = [pool("gemini", five: 40, week: 40), pool("3p", five: 40, week: 40)]
        let top = try XCTUnwrap(AntigravityPresenter.pressure(pools))
        XCTAssertEqual(top.pool.id, "gemini")
        XCTAssertEqual(top.bucket.window, .fiveHour)
    }

    func testPressureIgnoresUnknownPercents() throws {
        XCTAssertNil(AntigravityPresenter.pressure([pool("gemini", five: nil, week: nil)]))
        let top = try XCTUnwrap(AntigravityPresenter.pressure([pool("gemini", five: nil, week: 3)]))
        XCTAssertEqual(top.bucket.window, .weekly)
    }

    func testCountdownFormatting() {
        XCTAssertEqual(AntigravityPresenter.countdown(to: now.addingTimeInterval(3 * 3600 + 20 * 60), now: now), "in 3 hr 20 min")
        XCTAssertEqual(AntigravityPresenter.countdown(to: now.addingTimeInterval(3600 + 5 * 60), now: now), "in 1 hr 05 min")
        XCTAssertEqual(AntigravityPresenter.countdown(to: now.addingTimeInterval(45 * 60), now: now), "in 45 min")
        XCTAssertEqual(AntigravityPresenter.countdown(to: now.addingTimeInterval(20), now: now), "in 1 min")
        XCTAssertEqual(AntigravityPresenter.countdown(to: now.addingTimeInterval(2 * 86_400 + 4 * 3600), now: now), "in 2 days 4 hr")
        XCTAssertEqual(AntigravityPresenter.countdown(to: now.addingTimeInterval(86_400), now: now), "in 1 day")
        XCTAssertEqual(AntigravityPresenter.countdown(to: now.addingTimeInterval(-5), now: now), "now")
    }

    func testDualTrackResetLine() {
        let fiveReset = now.addingTimeInterval(3 * 3600 + 20 * 60)
        let weekReset = DateParser.parse("2026-12-15T12:00:00Z")!
        let both = pool("gemini", five: 78, week: 46, fiveReset: fiveReset, weekReset: weekReset)
        XCTAssertEqual(AntigravityPresenter.resetLine(both, now: now), "5-hour resets in 3 hr 20 min · weekly Dec 15")

        let weeklyOnly = pool("gemini", five: 0, week: 46, weekReset: weekReset)
        XCTAssertEqual(AntigravityPresenter.resetLine(weeklyOnly, now: now), "Weekly resets Dec 15")

        let fiveOnly = pool("gemini", five: 10, week: 0, fiveReset: fiveReset)
        XCTAssertEqual(AntigravityPresenter.resetLine(fiveOnly, now: now), "5-hour resets in 3 hr 20 min")
    }

    func testResetLineWithoutResetTimes() {
        let unused = pool("3p", five: 0, week: 0)
        XCTAssertEqual(AntigravityPresenter.resetLine(unused, now: now), "Unused")
        let used = pool("3p", five: 12, week: nil)
        XCTAssertEqual(AntigravityPresenter.resetLine(used, now: now), "")
        XCTAssertFalse(AntigravityPresenter.resetLine(used, now: now).contains("·"))
    }

    func testWeeklyResetUnderADayUsesCountdown() {
        let soon = now.addingTimeInterval(5 * 3600)
        XCTAssertEqual(AntigravityPresenter.resetPhrase(soon, window: .weekly, now: now), "in 5 hr 00 min")
    }

    func testCollapsedLine() throws {
        let fiveReset = now.addingTimeInterval(3 * 3600 + 20 * 60)
        let pools = [pool("gemini", five: 78, week: 46, fiveReset: fiveReset), pool("3p", five: 22, week: 31)]
        let top = try XCTUnwrap(AntigravityPresenter.pressure(pools))
        XCTAssertEqual(AntigravityPresenter.collapsedLine(top, now: now), "Gemini 5-hour limit · resets in 3 hr 20 min")

        let noReset = try XCTUnwrap(AntigravityPresenter.pressure([pool("3p", five: 0, week: 0)]))
        XCTAssertEqual(AntigravityPresenter.collapsedLine(noReset, now: now), "Claude & GPT 5-hour limit")
    }

    func testPercentTextAndStatus() {
        XCTAssertEqual(AntigravityPresenter.percentText(78.4), "78%")
        XCTAssertEqual(AntigravityPresenter.percentText(nil), "—")
        XCTAssertEqual(AntigravityPresenter.statusText(.notRunning), "Antigravity not running")
        XCTAssertNotNil(AntigravityPresenter.statusText(.unavailable))
        XCTAssertNil(AntigravityPresenter.statusText(.notInstalled))
        XCTAssertNil(AntigravityPresenter.statusText(.pools([])))
    }
}

final class GrokGroupTests: XCTestCase {
    private let reset = DateParser.parse("2026-12-14T12:00:00Z")!

    func testHighestPressureRow() {
        let rows = [
            UsageRow(id: "grok", title: "Grok Bot", detail: "", percent: 12.7, resetsAt: reset),
            UsageRow(id: "cursor", title: "Grok Build models", detail: "", percent: 34.4, resetsAt: reset),
            UsageRow(id: "other", title: "Other models", detail: "", percent: 8.2, resetsAt: reset)
        ]
        XCTAssertEqual(GrokGroup.pressure(rows)?.id, "cursor")
    }

    func testPressureSkipsUnlimitedAndUnknown() {
        let rows = [
            UsageRow(id: "grok", title: "Grok Bot", detail: "", percent: nil, resetsAt: nil),
            UsageRow(id: "cursor", title: "Grok Build models", detail: "", percent: 99, resetsAt: nil, unlimited: true),
            UsageRow(id: "other", title: "Other models", detail: "", percent: 3, resetsAt: nil)
        ]
        XCTAssertEqual(GrokGroup.pressure(rows)?.id, "other")
        XCTAssertNil(GrokGroup.pressure([]))
    }

    func testPressureTieKeepsFirstRow() {
        let rows = [
            UsageRow(id: "cursor", title: "Grok Build models", detail: "", percent: 10, resetsAt: nil),
            UsageRow(id: "other", title: "Other models", detail: "", percent: 10, resetsAt: nil)
        ]
        XCTAssertEqual(GrokGroup.pressure(rows)?.id, "cursor")
    }

    func testChildOrder() {
        let rows = [
            UsageRow(id: "grok", title: "Grok Bot", detail: "", percent: 1, resetsAt: nil),
            UsageRow(id: "cursor", title: "Grok Build models", detail: "", percent: 2, resetsAt: nil),
            UsageRow(id: "other", title: "Other models", detail: "", percent: 3, resetsAt: nil)
        ]
        XCTAssertEqual(GrokGroup.ordered(rows).map(\.id), ["cursor", "other", "grok"])
    }

    func testCollapsedLineNamesThePool() {
        let row = UsageRow(id: "cursor", title: "Grok Build models", detail: "", percent: 34.4, resetsAt: reset)
        let now = reset.addingTimeInterval(-3 * 86_400)
        let line = GrokGroup.collapsedLine(row, now: now)
        XCTAssertTrue(line.hasPrefix("Grok Build models · resets "), line)
        XCTAssertTrue(line.contains("2026"), line)
        XCTAssertTrue(line.hasSuffix("in 3 days"), line)
        let noReset = UsageRow(id: "other", title: "Other models", detail: "", percent: 1, resetsAt: nil)
        XCTAssertEqual(GrokGroup.collapsedLine(noReset, now: now), "Other models")
    }

    func testHint() {
        XCTAssertEqual(GrokGroup.hint(count: 3), "3 pools")
        XCTAssertEqual(GrokGroup.hint(count: 1), "1 pool")
    }

    func testCursorDatabaseLabelIsGrokBuild() {
        XCTAssertEqual(SessionSource.cursorDatabase.label, "Grok Build")
        XCTAssertEqual(SessionSource.keychain.label, "Keychain")
    }
}
