import AppKit
import Foundation
import XCTest
@testable import MenuBarUsage

final class UsagePresenterTests: XCTestCase {
    private let grokReset = DateParser.parse("2026-10-31T10:39:44Z")!
    private let cycleEnd = DateParser.parse("2026-11-05T06:01:20Z")!
    private let weekEnd = DateParser.parse("2026-10-30T00:00:00Z")!

    func testLegacyPlanShowsGrokBotAndCursorModels() {
        let facts = UsageFacts(
            membershipType: "pro_plus",
            planLabel: "Pro+",
            billingCycleEnd: cycleEnd,
            autoPercent: 34.438333,
            apiPercent: 0,
            totalPercent: 32.223,
            grok: .percent(12.735864, resetsAt: grokReset),
            offeredUnifiedMigration: true
        )

        let presentation = UsagePresenter.present(facts)

        XCTAssertEqual(presentation.planName, "Pro+")
        XCTAssertEqual(presentation.rows.map(\.id), ["grok", "cursor", "other"])
        XCTAssertEqual(presentation.rows.map(\.percentText), ["12.7%", "34.4%", "0%"])
        XCTAssertEqual(presentation.rows.map(\.detail), ["", "", ""])
        XCTAssertEqual(presentation.rows[0].resetsAt, grokReset)
        XCTAssertEqual(presentation.rows[1].resetsAt, cycleEnd)
        XCTAssertEqual(presentation.rows[2].resetsAt, cycleEnd)
        XCTAssertFalse(UsagePresenter.sharesPool(facts))
        XCTAssertEqual(presentation.rows[0].title, "Grok Bot")
        XCTAssertEqual(presentation.rows[1].title, "Grok Build models")
        XCTAssertEqual(presentation.rows[2].title, "Other models")
        XCTAssertNil(presentation.note)
    }

    func testWeeklySharedPoolIsOneIncludedRow() {
        let facts = UsageFacts(
            membershipType: "premium",
            billingCycleEnd: cycleEnd,
            autoPercent: 0,
            apiPercent: 0,
            totalPercent: 0,
            includedPeriodWeekly: true,
            weeklyPercent: 35.5,
            weeklyReset: weekEnd,
            grok: .percent(35.5, resetsAt: weekEnd)
        )

        let presentation = UsagePresenter.present(facts)

        XCTAssertTrue(UsagePresenter.sharesPool(facts))
        XCTAssertEqual(presentation.rows.map(\.id), ["included"])
        XCTAssertEqual(presentation.rows[0].title, "Included AI usage")
        XCTAssertEqual(presentation.rows[0].percentText, "35.5%")
        XCTAssertEqual(presentation.rows[0].resetsAt, weekEnd)
        XCTAssertEqual(presentation.note, "One included pool, shared by Cursor and Grok Bot.")
    }

    func testWeeklyPlanShowsSeparateOtherModelsWithoutSubtitle() {
        let facts = UsageFacts(
            membershipType: "premium",
            billingCycleEnd: cycleEnd,
            autoPercent: 0,
            apiPercent: 8.2,
            totalPercent: 0,
            includedPeriodWeekly: true,
            weeklyPercent: 35.5,
            weeklyReset: weekEnd,
            grok: .percent(35.4, resetsAt: weekEnd)
        )

        let rows = UsagePresenter.present(facts).rows

        XCTAssertEqual(rows.map(\.id), ["included", "other"])
        XCTAssertEqual(rows[0].percentText, "35.5%")
        XCTAssertEqual(rows[1].title, "Other models")
        XCTAssertEqual(rows[1].percentText, "8.2%")
        XCTAssertEqual(rows[1].detail, "")
        XCTAssertEqual(rows[1].resetsAt, cycleEnd)
    }

    func testWeeklyStubZerosAreNotShownAsZeroPercent() {
        let facts = UsageFacts(
            membershipType: "plus",
            autoPercent: 0,
            apiPercent: 0,
            totalPercent: 0,
            includedPeriodWeekly: true,
            weeklyPercent: nil,
            grok: .unavailable
        )

        let rows = UsagePresenter.present(facts).rows

        XCTAssertEqual(rows.map(\.id), ["included"])
        XCTAssertNil(rows[0].percent)
        XCTAssertEqual(rows[0].percentText, "—")
    }

    func testAccountWithoutGrokAllowanceOmitsThatRow() {
        let facts = UsageFacts(
            membershipType: "pro",
            billingCycleEnd: cycleEnd,
            autoPercent: 10,
            apiPercent: 3,
            totalPercent: 9,
            grok: .noAllowance
        )

        let presentation = UsagePresenter.present(facts)

        XCTAssertEqual(presentation.rows.map(\.id), ["cursor", "other"])
        XCTAssertEqual(presentation.note, "No separate Grok Bot allowance on this account.")
    }

    func testMatchingMetersCollapseUnlessAMigrationIsOffered() {
        let shared = UsageFacts(
            membershipType: "pro",
            billingCycleEnd: cycleEnd,
            autoPercent: 20,
            apiPercent: 4,
            totalPercent: 20,
            grok: .percent(20, resetsAt: cycleEnd)
        )
        XCTAssertTrue(UsagePresenter.sharesPool(shared))
        XCTAssertEqual(UsagePresenter.present(shared).rows.map(\.id), ["included", "other"])

        var legacy = shared
        legacy.offeredUnifiedMigration = true
        XCTAssertFalse(UsagePresenter.sharesPool(legacy))
        XCTAssertEqual(UsagePresenter.present(legacy).rows.map(\.id), ["grok", "cursor", "other"])
        XCTAssertEqual(UsagePresenter.present(legacy).rows.map(\.detail), ["", "", ""])
    }

    func testUnlimitedPlanDoesNotDrawAZeroBar() {
        let facts = UsageFacts(
            membershipType: "enterprise",
            isUnlimited: true,
            billingCycleEnd: cycleEnd,
            autoPercent: 0,
            apiPercent: 0,
            totalPercent: 0
        )

        let rows = UsagePresenter.present(facts).rows

        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(rows[0].unlimited)
        XCTAssertEqual(rows[0].percentText, "Unlimited")
        XCTAssertNil(rows[0].percent)
    }

    func testPercentFormattingKeepsTenths() {
        XCTAssertEqual(UsageFormatting.percent(12.735864), "12.7%")
        XCTAssertEqual(UsageFormatting.percent(34.438333), "34.4%")
        XCTAssertEqual(UsageFormatting.percent(0), "0%")
        XCTAssertEqual(UsageFormatting.percent(100), "100%")
        XCTAssertEqual(UsageFormatting.menuPercent(12.7), "13%")
        let both = UsageFormatting.statusItem(cpu: 36.2, memory: 68.4)
        XCTAssertEqual(both.tokens().map(\.symbol), ["cpu", nil, "memorychip"])
        XCTAssertEqual(both.tokens().map(\.text), ["36%", "·", "68%"])
        let visible = both.tokens().map(\.text).joined(separator: " ")
        XCTAssertFalse(visible.contains("CPU"))
        XCTAssertFalse(visible.contains("Mem"))

        let cpuOnly = UsageFormatting.statusItem(cpu: 42, memory: nil)
        XCTAssertEqual(cpuOnly.tokens().map(\.symbol), ["cpu"])
        XCTAssertEqual(cpuOnly.tokens().map(\.text), ["42%"])

        let memoryOnly = UsageFormatting.statusItem(cpu: nil, memory: 68)
        XCTAssertEqual(memoryOnly.tokens().map(\.symbol), ["memorychip"])
        XCTAssertEqual(memoryOnly.tokens().map(\.text), ["68%"])

        XCTAssertTrue(UsageFormatting.statusItem(cpu: nil, memory: nil).tokens().isEmpty)

        let low = UsageFormatting.statusItem(cpu: 36.2, memory: 67.6)
        let high = UsageFormatting.statusItem(cpu: 36.4, memory: 68.4)
        XCTAssertEqual(low, high)
        XCTAssertNotEqual(low, UsageFormatting.statusItem(cpu: 37, memory: 68))
    }

    @MainActor
    func testStatusImageStaysPutWhenRoundedPercentsMatch() {
        let model = AppModel()
        model.noteCpuReading(36.2)
        model.noteMemoryReading(SystemSampler.Memory(usedBytes: 684, totalBytes: 1_000))
        let first = model.statusImage
        XCTAssertNotNil(first)
        XCTAssertTrue(first?.isTemplate ?? false)

        model.noteCpuReading(36.4)
        model.noteMemoryReading(SystemSampler.Memory(usedBytes: 676, totalBytes: 1_000))
        XCTAssertTrue(first === model.statusImage)

        model.noteCpuReading(37)
        XCTAssertFalse(first === model.statusImage)
        XCTAssertEqual(model.statusImage?.size, first?.size)
    }

    func testStatusItemImageDrawsBothSymbolsAndBothPercents() throws {
        let both = StatusItemArtwork.image(for: UsageFormatting.statusItem(cpu: 36, memory: 68))
        let cpuOnly = StatusItemArtwork.image(for: UsageFormatting.statusItem(cpu: 36, memory: nil))
        let image = try XCTUnwrap(both)
        let cpuImage = try XCTUnwrap(cpuOnly)
        XCTAssertTrue(image.isTemplate)
        XCTAssertGreaterThan(image.size.height, 16)
        XCTAssertGreaterThan(image.size.width, cpuImage.size.width + 24)
        let columns = opaqueColumns(image)
        let first = try XCTUnwrap(columns.first)
        let last = try XCTUnwrap(columns.last)
        XCTAssertLessThan(first, Int(image.size.width * 0.25))
        XCTAssertGreaterThan(last, Int(image.size.width * 0.7))
    }

    private func opaqueColumns(_ image: NSImage) -> [Int] {
        guard let data = image.tiffRepresentation, let rep = NSBitmapImageRep(data: data) else { return [] }
        var columns: [Int] = []
        for x in 0..<rep.pixelsWide {
            var marked = false
            for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
                if let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.15 {
                    marked = true
                    break
                }
            }
            if marked { columns.append(x) }
        }
        return columns
    }

    func testPlanName() {
        XCTAssertEqual(PlanName.format("pro_plus"), "Pro+")
        XCTAssertEqual(PlanName.format("premium"), "Premium")
        XCTAssertEqual(PlanName.format("Pro+"), "Pro+")
    }
}

final class UsageScheduleTests: XCTestCase {
    func testClosedPanelPollsMoreSlowlyAndBacksOffTransportErrors() {
        XCTAssertEqual(UsageSchedule.usageInterval(panelOpen: true, transportFailures: 0), 90)
        XCTAssertEqual(UsageSchedule.usageInterval(panelOpen: false, transportFailures: 0), 12 * 60)
        XCTAssertEqual(UsageSchedule.usageInterval(panelOpen: true, transportFailures: 1), 180)
        XCTAssertEqual(UsageSchedule.usageInterval(panelOpen: false, transportFailures: 1), 24 * 60)
        XCTAssertEqual(UsageSchedule.usageInterval(panelOpen: false, transportFailures: 4), 30 * 60)
        XCTAssertEqual(UsageSchedule.usageInterval(panelOpen: true, transportFailures: 8), 30 * 60)
    }

    func testOpeningRefreshesOnlyWhenTheSnapshotIsStale() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(UsageSchedule.shouldRefreshOnOpen(updatedAt: nil, now: now))
        XCTAssertFalse(UsageSchedule.shouldRefreshOnOpen(updatedAt: now.addingTimeInterval(-59), now: now))
        XCTAssertTrue(UsageSchedule.shouldRefreshOnOpen(updatedAt: now.addingTimeInterval(-60), now: now))
    }

    func testPlanInfoIsFetchedAtLaunchAndThenHourly() {
        let now = Date(timeIntervalSince1970: 50_000)
        XCTAssertTrue(UsageSchedule.shouldFetchPlan(fetchedAt: nil, now: now))
        XCTAssertFalse(UsageSchedule.shouldFetchPlan(fetchedAt: now.addingTimeInterval(-3_599), now: now))
        XCTAssertTrue(UsageSchedule.shouldFetchPlan(fetchedAt: now.addingTimeInterval(-3_600), now: now))
    }

    func testPanelToggleKeepsTheRemainderOfTheCurrentCadence() {
        let now = Date(timeIntervalSince1970: 20_000)
        let fresh = UsageSchedule.nextDeadline(
            now: now,
            lastAttempt: now.addingTimeInterval(-20),
            panelOpen: true,
            transportFailures: 0
        )
        XCTAssertEqual(fresh.timeIntervalSince(now), 70, accuracy: 0.001)

        let quiet = UsageSchedule.nextDeadline(
            now: now,
            lastAttempt: now.addingTimeInterval(-90),
            panelOpen: false,
            transportFailures: 0
        )
        XCTAssertEqual(quiet.timeIntervalSince(now), 12 * 60 - 90, accuracy: 0.001)

        let due = UsageSchedule.nextDeadline(
            now: now,
            lastAttempt: now.addingTimeInterval(-1_000),
            panelOpen: true,
            transportFailures: 0
        )
        XCTAssertEqual(due, now)
    }

    func testClosedPanelSamplesTheSystemALittleSlower() {
        XCTAssertEqual(UsageSchedule.systemInterval(panelOpen: false, firstSample: true), 1)
        XCTAssertEqual(UsageSchedule.systemInterval(panelOpen: true, firstSample: false), 3)
        XCTAssertEqual(UsageSchedule.systemInterval(panelOpen: false, firstSample: false), 5)
    }
}

final class SessionFreshnessTests: XCTestCase {
    func testNearExpiryForcesAnotherResolve() {
        let soon = Self.jwt(subject: "google-oauth2|user_TEST", expiresAt: Date().addingTimeInterval(4 * 60))
        let later = Self.jwt(subject: "google-oauth2|user_TEST", expiresAt: Date().addingTimeInterval(30 * 60))
        XCTAssertTrue(SessionCredentialFreshness.isNearExpiry("user_TEST%3A%3A\(soon)"))
        XCTAssertFalse(SessionCredentialFreshness.isNearExpiry("user_TEST%3A%3A\(later)"))
        XCTAssertFalse(SessionCredentialFreshness.isNearExpiry("not-a-token"))
        XCTAssertEqual(
            SessionCredentialFreshness.expiration(of: "user_TEST::\(later)")?.timeIntervalSince1970 ?? 0,
            Date().addingTimeInterval(30 * 60).timeIntervalSince1970,
            accuracy: 1
        )
    }

    func testPlanOwnerStaysPutWhenTheSameUserRotatesTokens() {
        let first = Self.jwt(subject: "google-oauth2|user_ONE", expiresAt: Date().addingTimeInterval(3_600))
        let rotated = Self.jwt(subject: "google-oauth2|user_ONE", expiresAt: Date().addingTimeInterval(7_200))
        let other = Self.jwt(subject: "google-oauth2|user_TWO", expiresAt: Date().addingTimeInterval(3_600))
        let original = SessionCredentialFreshness.userIdentity(of: "user_ONE%3A%3A\(first)")
        XCTAssertEqual(original, "user_ONE")
        XCTAssertEqual(original, SessionCredentialFreshness.userIdentity(of: "user_ONE%3A%3A\(rotated)"))
        XCTAssertNotEqual(original, SessionCredentialFreshness.userIdentity(of: "user_TWO%3A%3A\(other)"))
    }

    private static func jwt(subject: String, expiresAt: Date) -> String {
        func part(_ object: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: object)
            return data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = part(["alg": "none", "typ": "JWT"])
        let payload = part(["sub": subject, "exp": expiresAt.timeIntervalSince1970])
        return "\(header).\(payload).sig"
    }
}

final class UsageDecodingTests: XCTestCase {
    func testFixtureMapsLegacyPoolsAndDoesNotKeepMigrationURL() throws {
        let summary = """
        {"billingCycleEnd":"2026-11-05T06:01:20.000Z","membershipType":"pro_plus","isUnlimited":false,
         "individualUsage":{"plan":{"used":7000,"limit":7000,"autoPercentUsed":34.4,"apiPercentUsed":0,"totalPercentUsed":32.2}}}
        """.data(using: .utf8)!
        let plan = """
        {"planInfo":{"planName":"Pro+","includedUsagePeriod":"INCLUDED_USAGE_PERIOD_MONTHLY","billingCycleEnd":"1793858480000"}}
        """.data(using: .utf8)!
        let sand = """
        {"usagePercent":"12.7","hasNonZeroIncludedLimit":true,"nextResetTimestampUtc":"2026-10-31T10:39:44.226Z",
         "cursorPlanName":"Pro+","unifiedPlanMigration":{"href":"https://cursor.com/unify?user=user_SHOULD_NOT_APPEAR"}}
        """.data(using: .utf8)!

        let facts = try UsageDecoding.facts(summaryData: summary, planData: plan, sandData: sand, sandFailed: false)
        let presentation = UsagePresenter.present(facts)

        XCTAssertEqual(facts.autoPercent ?? -1, 34.4, accuracy: 0.001)
        XCTAssertEqual(facts.apiPercent ?? -1, 0, accuracy: 0.001)
        XCTAssertFalse(facts.includedPeriodWeekly)
        XCTAssertTrue(facts.offeredUnifiedMigration)
        XCTAssertFalse(String(describing: facts).contains("SHOULD_NOT_APPEAR"))
        XCTAssertEqual(presentation.rows.map(\.id), ["grok", "cursor", "other"])
        XCTAssertEqual(presentation.rows[0].percentText, "12.7%")
        XCTAssertEqual(calendarYear(facts.billingCycleEnd), 2026)
    }

    func testWeeklyPeriodNumberReplacesStubSummary() throws {
        let summary = """
        {"billingCycleEnd":"2026-11-05T06:01:20.000Z","membershipType":"premium","isUnlimited":false,
         "individualUsage":{"plan":{"autoPercentUsed":0,"apiPercentUsed":0,"totalPercentUsed":0}}}
        """.data(using: .utf8)!
        let plan = """
        {"planInfo":{"planName":"Premium","includedUsagePeriod":2,"includedUsageResetsAt":"1793318400000"}}
        """.data(using: .utf8)!
        let period = """
        {"billingCycleStart":"1792713600000","billingCycleEnd":"1793318400000","planUsage":{"totalPercentUsed":35.5,"autoPercentUsed":0,"apiPercentUsed":0}}
        """.data(using: .utf8)!
        let sand = """
        {"usagePercent":35.5,"hasNonZeroIncludedLimit":true,"nextResetTimestampUtc":"2026-10-30T00:00:00Z"}
        """.data(using: .utf8)!

        let facts = try UsageDecoding.facts(
            summaryData: summary,
            planData: plan,
            periodData: period,
            sandData: sand,
            sandFailed: false
        )
        let rows = UsagePresenter.present(facts).rows

        XCTAssertTrue(facts.includedPeriodWeekly)
        XCTAssertEqual(rows.map(\.id), ["included"])
        XCTAssertEqual(rows[0].percentText, "35.5%")
    }

    func testMissingGrokAllowanceFromSand() throws {
        let summary = """
        {"membershipType":"pro","individualUsage":{"plan":{"autoPercentUsed":4,"apiPercentUsed":1}}}
        """.data(using: .utf8)!
        let sand = """
        {"usagePercent":0,"hasNonZeroIncludedLimit":false}
        """.data(using: .utf8)!
        let facts = try UsageDecoding.facts(summaryData: summary, sandData: sand, sandFailed: false)
        XCTAssertEqual(facts.grok, .noAllowance)
        XCTAssertEqual(UsagePresenter.present(facts).rows.map(\.id), ["cursor", "other"])
    }

    func testMillisecondResetParses() {
        let parsed = DateParser.parse("1793858480000")
        XCTAssertEqual(parsed, Date(timeIntervalSince1970: 1_793_858_480))
    }

    private func calendarYear(_ date: Date?) -> Int? {
        guard let date else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.component(.year, from: date)
    }
}

final class SessionCookieTests: XCTestCase {
    private static let vectorPassword = "test-safe-storage-password"
    private static let vectorJWT = "eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJzdWIiOiJnb29nbGUtb2F1dGgyfHVzZXJfVEVTVCIsImV4cCI6MjAwMDAwMDAwMH0.sig"
    /// Independent of the Swift cipher. PBKDF2-HMAC-SHA1, salt `saltysalt`, 1003 rounds, AES-128-CBC, IV of 16 spaces.
    private static let sealedVector = "cursor-safe-storage:v1:djEwL3LaZvfgKgpnty8B/D+O86L9yG5CDQY0t/z7Jb1vppVNAU0tVvxo8XZBH+8FONF1AZH4ZYkvG+EJVg46dpMW2vOTSP2zi24C2Z8cRxvoAj5dpidXZjfV50kC4TUDMsLK9OWG/JOpOyDzpI2wzCpRlQ=="
    /// Same JWT, password bytes 00 ff 10 7f, so the Keychain secret must stay raw Data.
    private static let rawPassword = Data([0x00, 0xff, 0x10, 0x7f])
    private static let rawSealedVector = "cursor-safe-storage:v1:djEwXHWB5j+luQXvcJsmEfwRN4iB/ncCzNevQ1ipVV89NK+Jitu+SM8o7gR2LBtw4a0epo0P29Gwvr6Ryb7H0H06GPtW9OSfRE14SosTDK5uUQNr7ILXZFY8H8J5Y6M5X1ZO7Mm0CYCBsoI4uY5SILl36g=="

    func testBuildsCookieFromJWTSubject() {
        let jwt = Self.jwt(subject: "google-oauth2|user_TEST", expiresAt: Date().addingTimeInterval(3_600))
        let cookie = SessionCookie.value(fromJWT: jwt)
        XCTAssertEqual(cookie, "user_TEST%3A%3A\(jwt)")
    }

    func testExpiredJWTIsNotACookie() {
        let jwt = Self.jwt(subject: "auth0|user_TEST", expiresAt: Date().addingTimeInterval(-120))
        XCTAssertNil(SessionCookie.value(fromJWT: jwt))
    }

    func testPastedCookieAndBareJWTNormalize() {
        let jwt = Self.jwt(subject: "google-oauth2|user_TEST", expiresAt: Date().addingTimeInterval(3_600))
        XCTAssertEqual(
            SessionCookie.normalizePasted("WorkosCursorSessionToken=user_TEST%3A%3A\(jwt)"),
            "user_TEST%3A%3A\(jwt)"
        )
        XCTAssertEqual(SessionCookie.normalizePasted("  \(jwt)\n"), "user_TEST%3A%3A\(jwt)")
        XCTAssertNil(SessionCookie.normalizePasted("not a token"))
    }

    func testReadsTokenFromCursorDatabase() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let database = root.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let jwt = Self.jwt(subject: "google-oauth2|user_TEST", expiresAt: Date().addingTimeInterval(3_600))
        try Self.insert(token: jwt, at: database)
        var asked = false
        let loaded = CursorDatabase.load(home: root, secrets: { _, _ in
            asked = true
            return .missing
        })
        guard case let .token(value) = loaded else {
            return XCTFail("expected token, got \(loaded)")
        }
        XCTAssertEqual(value, jwt)
        XCTAssertFalse(asked)
        let credential = try XCTUnwrap(try? SessionResolver.resolve(allowKeychain: false, home: root).get())
        XCTAssertEqual(credential.source, .cursorDatabase)
        XCTAssertTrue(credential.cookie.hasPrefix("user_TEST%3A%3A"))
    }

    func testEncryptedDatabaseTokenIsReported() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let database = root.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.insert(token: "cursor-safe-storage:v1:sealed", at: database)
        XCTAssertEqual(CursorDatabase.load(home: root, secrets: { _, _ in .missing }), .encrypted)
        XCTAssertFalse(AuthFailure.encrypted.message.contains("does not unlock"))
        XCTAssertFalse(AuthFailure.keychain.message.contains("does not unlock"))
        XCTAssertTrue(AuthFailure.keychain.message.contains("Cursor Safe Storage"))
    }

    func testDecryptsElectronSafeStorageVector() {
        let password = Data(Self.vectorPassword.utf8)
        XCTAssertEqual(Self.unseal(Self.sealedVector, password: password), .opened(Self.vectorJWT))
        XCTAssertEqual(Self.unseal(Self.rawSealedVector, password: Self.rawPassword), .opened(Self.vectorJWT))
        XCTAssertEqual(Self.unseal(Self.sealedVector, password: Data("wrong-password".utf8)), .failed)
        XCTAssertEqual(Self.unseal("cursor-safe-storage:v2:aaaa", password: password), .failed)
    }

    func testV11PrefixUsesTheSameCipher() throws {
        let payload = String(Self.sealedVector.dropFirst(CursorSafeStorage.sealedPrefix.count))
        let blob = try XCTUnwrap(Data(base64Encoded: payload))
        var bytes = [UInt8](blob)
        bytes[1] = UInt8(ascii: "1")
        bytes[2] = UInt8(ascii: "1")
        let sealed = CursorSafeStorage.sealedPrefix + Data(bytes).base64EncodedString()
        XCTAssertEqual(Self.unseal(sealed, password: Data(Self.vectorPassword.utf8)), .opened(Self.vectorJWT))
    }

    func testSealedDatabaseUnlocksWithCursorKey() throws {
        let root = try Self.makeHome(token: Self.sealedVector)
        defer { try? FileManager.default.removeItem(at: root) }
        let credential = try XCTUnwrap(try? SessionResolver.resolve(allowKeychain: false, home: root, secrets: { service, account in
            guard service == "Cursor Safe Storage", account == "Cursor Key" else { return .missing }
            return .secret(Data(Self.vectorPassword.utf8))
        }).get())
        XCTAssertEqual(credential.source, .cursorDatabase)
        XCTAssertTrue(credential.cookie.hasPrefix("user_TEST%3A%3A"))
        XCTAssertTrue(credential.cookie.hasSuffix(Self.vectorJWT))
    }

    func testSealedDatabaseFallsBackToOlderAccountName() throws {
        let root = try Self.makeHome(token: Self.rawSealedVector)
        defer { try? FileManager.default.removeItem(at: root) }
        var asked: [String] = []
        let loaded = CursorDatabase.load(home: root, secrets: { service, account in
            asked.append("\(service) \(account)")
            guard service == "Cursor Safe Storage", account == "Cursor" else { return .missing }
            return .secret(Self.rawPassword)
        })
        XCTAssertEqual(loaded, .token(Self.vectorJWT))
        XCTAssertEqual(asked, ["Cursor Safe Storage Cursor Key", "Cursor Safe Storage Cursor"])
    }

    func testSealedDatabaseWithoutConsentStaysEmpty() throws {
        let root = try Self.makeHome(token: Self.sealedVector)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = SessionResolver.resolve(allowKeychain: false, home: root, secrets: { _, _ in .needsConsent })
        XCTAssertEqual(result, .failure(.keychain))
    }

    func testWrongSafeStoragePasswordDoesNotInventASession() throws {
        let root = try Self.makeHome(token: Self.sealedVector)
        defer { try? FileManager.default.removeItem(at: root) }
        let result = SessionResolver.resolve(allowKeychain: false, home: root, secrets: { _, _ in
            .secret(Data("wrong-password".utf8))
        })
        XCTAssertEqual(result, .failure(.encrypted))
    }

    func testSafeStorageIdentitiesAreTheStableCursorItem() {
        XCTAssertEqual(CursorSafeStorage.identities, [
            SafeStorageIdentity(service: "Cursor Safe Storage", account: "Cursor Key"),
            SafeStorageIdentity(service: "Cursor Safe Storage", account: "Cursor")
        ])
    }

    func testMissingDatabase() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        XCTAssertEqual(CursorDatabase.load(home: root), .missing)
    }

    private static func unseal(_ sealed: String, password: Data) -> SafeStorageUnseal {
        CursorSafeStorage.unseal(sealed, secrets: { _, account in
            guard account == "Cursor Key" else { return .missing }
            return .secret(password)
        }, cache: false)
    }

    private static func makeHome(token: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let database = root.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        try FileManager.default.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        try insert(token: token, at: database)
        return root
    }

    private static func jwt(subject: String, expiresAt: Date) -> String {
        func part(_ object: [String: Any]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: object)
            return data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        let header = part(["alg": "none", "typ": "JWT"])
        let payload = part(["sub": subject, "exp": expiresAt.timeIntervalSince1970])
        return "\(header).\(payload).sig"
    }

    private static func insert(token: String, at database: URL) throws {
        let sql = """
        CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO ItemTable (key, value) VALUES ('cursorAuth/accessToken', '\(token)');
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [database.path, sql]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}

final class MachineTelemetryTests: XCTestCase {
    func testPrimaryInterfaceIsNotAddedToThePhysicalLink() {
        let interfaces = [
            LinkReading(name: "en0", isUp: true, isLoopback: false, bytesIn: 100, bytesOut: 40),
            LinkReading(name: "utun0", isUp: true, isLoopback: false, bytesIn: 80, bytesOut: 20),
            LinkReading(name: "lo0", isUp: true, isLoopback: true, bytesIn: 9, bytesOut: 9)
        ]
        let totals = InterfaceSelection.totals(interfaces: interfaces, primary: "utun0")
        XCTAssertEqual(totals?.bytesIn, 80)
        XCTAssertEqual(totals?.bytesOut, 20)
    }

    func testMissingPrimaryFallsBackToUpEthernet() {
        let interfaces = [
            LinkReading(name: "en0", isUp: true, isLoopback: false, bytesIn: 10, bytesOut: 4),
            LinkReading(name: "en1", isUp: false, isLoopback: false, bytesIn: 50, bytesOut: 50),
            LinkReading(name: "awdl0", isUp: true, isLoopback: false, bytesIn: 7, bytesOut: 7)
        ]
        let totals = InterfaceSelection.totals(interfaces: interfaces, primary: nil)
        XCTAssertEqual(totals?.bytesIn, 10)
        XCTAssertEqual(totals?.bytesOut, 4)
    }

    func testRateIgnoresAResetCounter() {
        XCTAssertNil(Throughput.bytesPerSecond(previous: 500, current: 100, seconds: 1))
        XCTAssertEqual(Throughput.bytesPerSecond(previous: 1_000, current: 2_500, seconds: 1), 1_500)
        XCTAssertNil(Throughput.bytesPerSecond(previous: 0, current: 100, seconds: 0.05))
    }

    func testRateFormattingUsesDecimalUnits() {
        XCTAssertEqual(Throughput.rate(0), "0 B/s")
        XCTAssertEqual(Throughput.rate(1_500), "1.5 KB/s")
        XCTAssertEqual(Throughput.rate(12_500_000), "12.5 MB/s")
        XCTAssertEqual(Throughput.rate(250_000_000), "250 MB/s")
    }

    func testBatteryParser() {
        let charging: [String: Any] = [
            "Current Capacity": 86,
            "Max Capacity": 100,
            "Is Charging": true,
            "Power Source State": "AC Power",
            "Time to Full Charge": 75,
            "Transport Type": "Internal",
            "Is Present": true
        ]
        let status = BatteryStatusParser.parse(charging)
        XCTAssertEqual(status?.percent, 86)
        XCTAssertEqual(status?.source, .charging)
        XCTAssertEqual(status?.minutesRemaining, 75)
        XCTAssertNil(status?.chargeWatts)
        XCTAssertEqual(status?.sourceCaption, "Charging")
        XCTAssertEqual(status?.timeCaption, "1 hr 15 min to full")

        let draining = BatteryStatusParser.parse([
            "Current Capacity": 40,
            "Max Capacity": 100,
            "Is Charging": false,
            "Power Source State": "Battery Power",
            "Time to Empty": 45
        ])
        XCTAssertEqual(draining?.source, .battery)
        XCTAssertNil(draining?.chargeWatts)
        XCTAssertEqual(draining?.sourceCaption, "On battery")
        XCTAssertEqual(draining?.timeCaption, "45 min left")

        let calculating = BatteryStatusParser.parse([
            "Current Capacity": 40,
            "Max Capacity": 100,
            "Power Source State": "Battery Power",
            "Time to Empty": -1
        ])
        XCTAssertNil(calculating?.minutesRemaining)
        XCTAssertNil(BatteryStatusParser.parse(["Power Source State": "AC Power"]))
        XCTAssertNil(BatteryStatusParser.parse([
            "Current Capacity": 10,
            "Max Capacity": 100,
            "Is Present": false
        ]))
        let numericFlag = BatteryStatusParser.parse([
            "Current Capacity": 50,
            "Max Capacity": 100,
            "Is Charging": 0,
            "Power Source State": "Battery Power",
            "Time to Empty": 10
        ])
        XCTAssertEqual(numericFlag?.source, .battery)
    }

    func testPrefersTheInternalBattery() {
        let chosen = BatteryStatusParser.choose([
            [
                "Current Capacity": 10,
                "Max Capacity": 100,
                "Transport Type": "USB"
            ],
            [
                "Current Capacity": 90,
                "Max Capacity": 100,
                "Power Source State": "AC Power",
                "Is Charging": false,
                "Transport Type": "Internal"
            ]
        ])
        XCTAssertEqual(chosen?.percent, 90)
        XCTAssertEqual(chosen?.source, .powerAdapter)
        XCTAssertEqual(chosen?.sourceCaption, "AC power")
        XCTAssertNil(chosen?.timeCaption)
        XCTAssertNil(chosen?.chargeWatts)
    }

    func testDiskUsedPercentAndCaption() {
        let disk = DiskStatus(freeBytes: 148_000_000_000, totalBytes: 460_000_000_000)
        XCTAssertEqual(disk.usedBytes, 312_000_000_000)
        XCTAssertEqual(disk.usedPercent, 312.0 / 460.0 * 100, accuracy: 0.001)
        XCTAssertEqual(disk.freeCaption, "\(ByteText.fileString(disk.freeBytes)) free")
        XCTAssertEqual(
            disk.usedCaption,
            "\(ByteText.fileString(disk.usedBytes)) used of \(ByteText.fileString(disk.totalBytes))"
        )
        XCTAssertFalse(disk.freeCaption.contains("used"))
        XCTAssertFalse(disk.freeCaption.contains("free of"))
        XCTAssertEqual(UsageFormatting.menuPercent(disk.usedPercent), "68%")
    }

    func testDiskCaptionsUseFinderUnits() {
        let free = 99_320_000_000 as UInt64
        let total = 245_050_000_000 as UInt64
        let disk = DiskStatus(freeBytes: free, totalBytes: total)
        XCTAssertEqual(disk.usedBytes, 145_730_000_000)
        XCTAssertEqual(disk.freeCaption, "\(ByteText.fileString(free)) free")
        XCTAssertEqual(
            disk.usedCaption,
            "\(ByteText.fileString(disk.usedBytes)) used of \(ByteText.fileString(total))"
        )
        XCTAssertTrue(disk.freeCaption.hasSuffix(" free"))
        XCTAssertTrue(disk.usedCaption.contains(" used of "))
    }

    func testStartupVolumeCanBeRead() {
        let disk = DiskSampler.read()
        XCTAssertNotNil(disk)
        guard let disk else { return }
        XCTAssertGreaterThan(disk.totalBytes, 0)
        XCTAssertGreaterThanOrEqual(disk.usedPercent, 0)
        XCTAssertTrue(disk.freeCaption.hasSuffix(" free"))
        XCTAssertTrue(disk.usedCaption.contains(" used of "))
        XCTAssertFalse(disk.freeCaption.contains("free of"))
    }

    func testChargingCaptionUsesVoltageTimesCurrent() {
        // 5338 mA is an observed IOPS `Current` while charging. Voltage is mV.
        // 12_000 mV × 5_338 mA / 1e6 = 64.056 W → 64.1 W.
        let status = BatteryStatusParser.parse(charging(current: 5_338), power: ChargePowerReading(
            voltageMillivolts: 12_000,
            currentMilliamps: 100,
            adapterWatts: 45
        ))
        XCTAssertEqual(status?.chargeWatts ?? -1, 64.1, accuracy: 0.001)
        XCTAssertEqual(status?.sourceCaption, "Charging · 64.1 W")
        XCTAssertEqual(status?.timeCaption, "40 min to full")

        // A negative current is present, so the product is not a charge and the adapter tier stays unused.
        let negativeCurrent = BatteryStatusParser.parse(charging(current: -5_338), power: ChargePowerReading(
            voltageMillivolts: 12_000,
            adapterWatts: 45
        ))
        XCTAssertNil(negativeCurrent?.chargeWatts)
        XCTAssertEqual(negativeCurrent?.sourceCaption, "Charging")

        let fromIOPS = BatteryStatusParser.parse(
            charging(extra: ["Voltage": 11_000, "Current": 4_000]),
            power: ChargePowerReading(voltageMillivolts: 5_000, currentMilliamps: 9_000, adapterWatts: 96)
        )
        XCTAssertEqual(fromIOPS?.chargeWatts, 44)
        XCTAssertEqual(fromIOPS?.sourceCaption, "Charging · 44 W")

        let whole = BatteryStatus(percent: 56, source: .charging, chargeWatts: 45)
        XCTAssertEqual(whole.sourceCaption, "Charging · 45 W")
        let nearTen = BatteryStatus(percent: 90, source: .charging, chargeWatts: 9.96)
        XCTAssertEqual(nearTen.sourceCaption, "Charging · 10 W")
        let trickle = BatteryStatus(percent: 99, source: .charging, chargeWatts: 4.24)
        XCTAssertEqual(trickle.sourceCaption, "Charging · 4.2 W")
    }

    func testChargingWattsFallBackWithoutInventingANumber() {
        let adapterOnly = BatteryStatusParser.parse(charging(), power: ChargePowerReading(adapterWatts: 45))
        XCTAssertEqual(adapterOnly?.chargeWatts, 45)
        XCTAssertEqual(adapterOnly?.sourceCaption, "Charging · 45 W")
        XCTAssertEqual(adapterOnly?.timeCaption, "40 min to full")

        let missing = BatteryStatusParser.parse(charging())
        XCTAssertNil(missing?.chargeWatts)
        XCTAssertEqual(missing?.sourceCaption, "Charging")

        // 1 mA at 12 V is 0.012 W, which rounds away. The 45 W adapter tier stays unused.
        let trickle = BatteryStatusParser.parse(charging(), power: ChargePowerReading(
            voltageMillivolts: 12_000,
            currentMilliamps: 1,
            adapterWatts: 45
        ))
        XCTAssertNil(trickle?.chargeWatts)
        XCTAssertEqual(trickle?.sourceCaption, "Charging")

        let measuredZero = BatteryStatusParser.parse(charging(current: 0), power: ChargePowerReading(
            voltageMillivolts: 12_000,
            adapterWatts: 45
        ))
        XCTAssertNil(measuredZero?.chargeWatts)
        XCTAssertEqual(measuredZero?.sourceCaption, "Charging")

        // 5_000 V × 5 A forms a product above a laptop charge rate. The adapter tier stays unused.
        let implausible = BatteryStatusParser.parse(charging(), power: ChargePowerReading(
            voltageMillivolts: 5_000_000,
            currentMilliamps: 5_000,
            adapterWatts: 45
        ))
        XCTAssertNil(implausible?.chargeWatts)
        XCTAssertEqual(implausible?.sourceCaption, "Charging")

        let absurdAdapter = BatteryStatusParser.parse(charging(), power: ChargePowerReading(adapterWatts: 5_000))
        XCTAssertNil(absurdAdapter?.chargeWatts)
        XCTAssertEqual(absurdAdapter?.sourceCaption, "Charging")

        // IOPS voltage and current form the product, so the adapter tier stays unused.
        let usbMeasured = BatteryStatusParser.parse([
            "Current Capacity": 80,
            "Max Capacity": 100,
            "Is Charging": true,
            "Transport Type": "USB",
            "Voltage": 5_000,
            "Current": 2_000
        ], power: ChargePowerReading(adapterWatts: 96))
        XCTAssertEqual(usbMeasured?.sourceCaption, "Charging · 10 W")
    }

    func testOnBatteryAndACCaptionsOmitUnknownTime() {
        let draining = BatteryStatusParser.parse([
            "Current Capacity": 40,
            "Max Capacity": 100,
            "Is Charging": false,
            "Power Source State": "Battery Power",
            "Time to Empty": 45,
            "Transport Type": "Internal"
        ], power: ChargePowerReading(voltageMillivolts: 12_000, currentMilliamps: -2_000, adapterWatts: 45))
        XCTAssertEqual(draining?.sourceCaption, "On battery")
        XCTAssertEqual(draining?.timeCaption, "45 min left")
        XCTAssertNil(draining?.chargeWatts)

        let noEstimate = BatteryStatusParser.parse([
            "Current Capacity": 40,
            "Max Capacity": 100,
            "Power Source State": "Battery Power",
            "Time to Empty": -1,
            "Transport Type": "Internal"
        ])
        XCTAssertEqual(noEstimate?.sourceCaption, "On battery")
        XCTAssertNil(noEstimate?.timeCaption)

        let ac = BatteryStatusParser.parse([
            "Current Capacity": 100,
            "Max Capacity": 100,
            "Is Charging": false,
            "Power Source State": "AC Power",
            "Transport Type": "Internal"
        ], power: ChargePowerReading(voltageMillivolts: 12_600, currentMilliamps: 0, adapterWatts: 45))
        XCTAssertEqual(ac?.sourceCaption, "AC power")
        XCTAssertNil(ac?.minutesRemaining)
        XCTAssertNil(ac?.timeCaption)
        XCTAssertNil(ac?.chargeWatts)
    }

    func testSmartBatteryRegistryFeedsChargePower() {
        let preferred = BatteryStatusParser.powerReading(registryProperties: [
            "AppleRawBatteryVoltage": 11_000,
            "Voltage": 12_600,
            "Amperage": 1_500,
            "InstantAmperage": 2_500,
            "AdapterDetails": ["Watts": 96]
        ])
        XCTAssertEqual(preferred.voltageMillivolts, 12_600)
        XCTAssertEqual(preferred.currentMilliamps, 2_500)
        XCTAssertEqual(preferred.adapterWatts, 96)

        let ignoredFallbacks = BatteryStatusParser.powerReading(registryProperties: [
            "AppleRawBatteryVoltage": 11_500,
            "Amperage": 2_000,
            "AdapterDetails": NSDictionary(dictionary: ["Watts": 45])
        ])
        XCTAssertNil(ignoredFallbacks.voltageMillivolts)
        XCTAssertNil(ignoredFallbacks.currentMilliamps)
        XCTAssertEqual(ignoredFallbacks.adapterWatts, 45)

        let instantZero = BatteryStatusParser.powerReading(registryProperties: [
            "Voltage": 11_500,
            "InstantAmperage": 0,
            "Amperage": 2_000
        ])
        XCTAssertEqual(instantZero.voltageMillivolts, 11_500)
        XCTAssertEqual(instantZero.currentMilliamps, 0)

        // 12.6 V × 2.5 A = 31.5 W from InstantAmperage. Adapter watts stay unused.
        let instant = BatteryStatusParser.powerReading(registryProperties: [
            "Voltage": 12_600,
            "InstantAmperage": 2_500,
            "AdapterDetails": NSDictionary(dictionary: ["Watts": 45])
        ])
        let status = BatteryStatusParser.parse(charging(), power: instant)
        XCTAssertEqual(status?.chargeWatts ?? -1, 31.5, accuracy: 0.001)
        XCTAssertEqual(status?.sourceCaption, "Charging · 31.5 W")

        // Amperage is not used. Current is missing, so the adapter tier fills in.
        let amperageOnly = BatteryStatusParser.parse(charging(), power: BatteryStatusParser.powerReading(registryProperties: [
            "Voltage": 12_600,
            "Amperage": 2_500,
            "AdapterDetails": ["Watts": 45]
        ]))
        XCTAssertEqual(amperageOnly?.sourceCaption, "Charging · 45 W")

        let iopsCurrent = BatteryStatusParser.parse(charging(current: 2_000), power: preferred)
        // IOPS current wins over InstantAmperage. 12_600 mV × 2_000 mA = 25.2 W.
        XCTAssertEqual(iopsCurrent?.sourceCaption, "Charging · 25.2 W")

        let chosen = BatteryStatusParser.choose([
            [
                "Current Capacity": 10,
                "Max Capacity": 100,
                "Is Charging": true,
                "Transport Type": "USB",
                "Voltage": 5_000,
                "Current": 3_000
            ],
            charging()
        ], power: ChargePowerReading(voltageMillivolts: 12_000, currentMilliamps: 5_338, adapterWatts: 45))
        XCTAssertEqual(chosen?.percent ?? -1, 56, accuracy: 0.001)
        XCTAssertEqual(chosen?.sourceCaption, "Charging · 64.1 W")
        XCTAssertEqual(chosen?.timeCaption, "40 min to full")
    }

    private func charging(current: Any? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        var description: [String: Any] = [
            "Current Capacity": 56,
            "Max Capacity": 100,
            "Is Charging": true,
            "Power Source State": "AC Power",
            "Time to Full Charge": 40,
            "Transport Type": "Internal",
            "Is Present": true
        ]
        if let current {
            description["Current"] = current
        }
        for (key, value) in extra {
            description[key] = value
        }
        return description
    }

    func testIOPSChargeInputsArePositiveVoltageAndFiniteCurrent() {
        XCTAssertTrue(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(current: 4_000, extra: ["Voltage": 11_000])
        ))
        XCTAssertTrue(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(current: 0, extra: ["Voltage": 11_000])
        ))
        XCTAssertTrue(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(current: -50, extra: ["Voltage": 11_000])
        ))
        XCTAssertFalse(BatteryStatusParser.iopsCanSupplyChargeInputs(charging(current: 4_000)))
        XCTAssertFalse(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(current: 4_000, extra: ["Voltage": 0])
        ))
        XCTAssertFalse(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(current: 4_000, extra: ["Voltage": -1])
        ))
        XCTAssertFalse(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(extra: ["Voltage": 11_000])
        ))
        XCTAssertFalse(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(current: Double.nan, extra: ["Voltage": 11_000])
        ))
        XCTAssertFalse(BatteryStatusParser.iopsCanSupplyChargeInputs(
            charging(current: Double.infinity, extra: ["Voltage": 11_000])
        ))
    }

    func testCompleteIOPSChargeInputsIgnoreRegistry() {
        let cases: [[String: Any]] = [
            charging(current: 4_000, extra: ["Voltage": 11_000]),
            charging(current: 0, extra: ["Voltage": 12_000]),
            charging(current: -5_338, extra: ["Voltage": 12_000])
        ]
        let registry = ChargePowerReading(
            voltageMillivolts: 5_000,
            currentMilliamps: 9_000,
            adapterWatts: 96
        )
        for description in cases {
            XCTAssertTrue(BatteryStatusParser.iopsCanSupplyChargeInputs(description))
            XCTAssertEqual(
                BatteryStatusParser.parse(description, power: registry),
                BatteryStatusParser.parse(description, power: .empty)
            )
        }
    }

    func testSamplerSkipsRegistryWhenIOPSCanSupplyChargeInputs() {
        var reads = 0
        let status = BatterySampler.status(from: [
            charging(current: 4_000, extra: ["Voltage": 11_000])
        ], registry: {
            reads += 1
            return ChargePowerReading(voltageMillivolts: 5_000, currentMilliamps: 9_000, adapterWatts: 96)
        })
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(status?.chargeWatts, 44)
        XCTAssertEqual(status?.sourceCaption, "Charging · 44 W")
    }

    func testSamplerSkipsRegistryWhenCurrentIsNotPositive() {
        var reads = 0
        let status = BatterySampler.status(from: [
            charging(current: 0, extra: ["Voltage": 12_000])
        ], registry: {
            reads += 1
            return ChargePowerReading(voltageMillivolts: 12_000, currentMilliamps: 4_000, adapterWatts: 96)
        })
        XCTAssertEqual(reads, 0)
        XCTAssertNil(status?.chargeWatts)
        XCTAssertEqual(status?.sourceCaption, "Charging")

        let negative = BatterySampler.status(from: [
            charging(current: -5_338, extra: ["Voltage": 12_000])
        ], registry: {
            reads += 1
            return ChargePowerReading(adapterWatts: 96)
        })
        XCTAssertEqual(reads, 0)
        XCTAssertNil(negative?.chargeWatts)
    }

    func testSamplerReadsRegistryWhenIOPSCannotFormChargeInputs() {
        var missingVoltageReads = 0
        let fromRegistryVoltage = BatterySampler.status(from: [
            charging(current: 2_000)
        ], registry: {
            missingVoltageReads += 1
            return ChargePowerReading(voltageMillivolts: 12_600, adapterWatts: 45)
        })
        XCTAssertEqual(missingVoltageReads, 1)
        XCTAssertEqual(fromRegistryVoltage?.sourceCaption, "Charging · 25.2 W")

        var zeroVoltageReads = 0
        let zeroVoltage = BatterySampler.status(from: [
            charging(current: 2_000, extra: ["Voltage": 0])
        ], registry: {
            zeroVoltageReads += 1
            return ChargePowerReading(voltageMillivolts: 11_000, adapterWatts: 96)
        })
        XCTAssertEqual(zeroVoltageReads, 1)
        XCTAssertEqual(zeroVoltage?.chargeWatts, 22)

        var missingCurrentReads = 0
        let adapterOnly = BatterySampler.status(from: [
            charging(extra: ["Voltage": 12_000])
        ], registry: {
            missingCurrentReads += 1
            return ChargePowerReading(adapterWatts: 45)
        })
        XCTAssertEqual(missingCurrentReads, 1)
        XCTAssertEqual(adapterOnly?.chargeWatts, 45)

        var nonFiniteReads = 0
        let nonFiniteCurrent = BatterySampler.status(from: [
            charging(current: Double.nan, extra: ["Voltage": 12_000])
        ], registry: {
            nonFiniteReads += 1
            return ChargePowerReading(voltageMillivolts: 1, currentMilliamps: 2_000, adapterWatts: 96)
        })
        XCTAssertEqual(nonFiniteReads, 1)
        XCTAssertEqual(nonFiniteCurrent?.chargeWatts, 24)
    }

    func testSamplerSkipsRegistryUnlessTheChosenSourceNeedsIt() {
        var reads = 0
        let registry = {
            reads += 1
            return ChargePowerReading(voltageMillivolts: 12_000, currentMilliamps: 5_338, adapterWatts: 96)
        }
        let incompleteUSB: [String: Any] = [
            "Current Capacity": 10,
            "Max Capacity": 100,
            "Is Charging": true,
            "Transport Type": "USB"
        ]
        let completeInternal = BatterySampler.status(from: [
            incompleteUSB,
            charging(current: -100, extra: ["Voltage": 12_000])
        ], registry: registry)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(completeInternal?.percent ?? -1, 56, accuracy: 0.001)
        XCTAssertNil(completeInternal?.chargeWatts)

        let idleInternal: [String: Any] = [
            "Current Capacity": 100,
            "Max Capacity": 100,
            "Is Charging": false,
            "Power Source State": "AC Power",
            "Transport Type": "Internal"
        ]
        let notCharging = BatterySampler.status(from: [incompleteUSB, idleInternal], registry: registry)
        XCTAssertEqual(reads, 0)
        XCTAssertEqual(notCharging?.source, .powerAdapter)
        XCTAssertNil(notCharging?.chargeWatts)

        let incompleteInternal = BatterySampler.status(from: [
            charging(current: 2_000, extra: ["Voltage": 5_000, "Transport Type": "USB"]),
            charging()
        ], registry: registry)
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(incompleteInternal?.percent ?? -1, 56, accuracy: 0.001)
        XCTAssertEqual(incompleteInternal?.sourceCaption, "Charging · 64.1 W")
    }

    func testHistoryKeepsTheNewestSamples() {
        var history: [Double] = []
        for value in 0..<5 {
            SampleHistory.append(Double(value), to: &history, limit: 3)
        }
        XCTAssertEqual(history, [2, 3, 4])
    }

    func testPrimaryInterfaceCacheReusesAValueUntilItExpires() {
        var cache = TimedCache<String?>(ttl: 45)
        let start = Date(timeIntervalSince1970: 1_000)
        var reads = 0
        let first = cache.resolve(now: start) { reads += 1; return "en0" }
        let second = cache.resolve(now: start.addingTimeInterval(30)) { reads += 1; return "en1" }
        XCTAssertEqual(first, "en0")
        XCTAssertEqual(second, "en0")
        XCTAssertEqual(reads, 1)

        let expired = cache.resolve(now: start.addingTimeInterval(45)) { reads += 1; return nil as String? }
        XCTAssertNil(expired)
        let stillCached = cache.resolve(now: start.addingTimeInterval(50)) { reads += 1; return "en1" }
        XCTAssertNil(stillCached)
        XCTAssertEqual(reads, 2)

        let refreshed = cache.resolve(now: start.addingTimeInterval(90)) { reads += 1; return "en1" }
        XCTAssertEqual(refreshed, "en1")
        XCTAssertEqual(reads, 3)
    }
}

@MainActor
final class HostSampleHistoryTests: XCTestCase {
    func testReadingsFillCpuAndMemoryHistoryOnTheSharedWindow() {
        let model = AppModel()
        model.panelDidOpen()
        XCTAssertEqual(model.content.cpuHistory, [])
        XCTAssertEqual(model.content.memoryHistory, [])

        model.noteCpuReading(3)
        model.noteMemoryReading(SystemSampler.Memory(usedBytes: 25, totalBytes: 100))
        XCTAssertEqual(model.content.cpuPercent, 3)
        XCTAssertEqual(model.content.cpuHistory, [3])
        XCTAssertEqual(model.content.memoryUsed, 25)
        XCTAssertEqual(model.content.memoryTotal, 100)
        XCTAssertEqual(model.content.memoryHistory, [25])

        // A nil delta clears the live reading and does not insert a zero in the graph.
        model.noteCpuReading(nil)
        model.noteMemoryReading(nil)
        XCTAssertNil(model.content.cpuPercent)
        XCTAssertNil(model.content.memoryUsed)
        XCTAssertEqual(model.content.cpuHistory, [3])
        XCTAssertEqual(model.content.memoryHistory, [25])

        for value in 0..<35 {
            model.noteCpuReading(Double(value))
            model.noteMemoryReading(SystemSampler.Memory(usedBytes: UInt64(value), totalBytes: 100))
        }
        // The early sample plus 0...34 is 36 readings. The panel keeps the newest 30.
        let newest = Array(5...34).map { Double($0) }
        XCTAssertEqual(model.content.cpuHistory, newest)
        XCTAssertEqual(model.content.memoryHistory, newest.map { $0 / 100.0 * 100.0 })
        XCTAssertEqual(model.content.cpuPercent, 34)
        XCTAssertEqual(model.content.memoryUsed, 34)
    }

    func testDiskReadingReachesTheOpenPanel() {
        let model = AppModel()
        model.panelDidOpen()
        XCTAssertNil(model.content.disk)
        XCTAssertNil(model.content.battery)

        let disk = DiskStatus(freeBytes: 148_000_000_000, totalBytes: 460_000_000_000)
        model.noteDiskReading(disk)
        XCTAssertEqual(model.content.disk, disk)
        XCTAssertNil(model.content.battery)

        model.noteDiskReading(disk)
        XCTAssertEqual(model.content.disk, disk)
    }

    func testChargeWattsWaitForTheCadenceInsideTheSampleWindow() {
        let model = AppModel()
        model.panelDidOpen()
        let start = Date(timeIntervalSince1970: 10_000)
        let held = BatteryStatus(percent: 77, source: .charging, minutesRemaining: 69, chargeWatts: 19.7)
        let twitched = BatteryStatus(percent: 77, source: .charging, minutesRemaining: 69, chargeWatts: 45)
        XCTAssertNotEqual(held, twitched)
        XCTAssertTrue(held.hasSameChargeIdentity(as: twitched))

        var reads = 0
        model.recordBattery(force: true, now: start, read: {
            reads += 1
            return held
        })
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(model.content.battery, held)

        model.recordBattery(force: true, now: start.addingTimeInterval(10), read: {
            reads += 1
            return twitched
        })
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(model.content.battery, held)

        model.recordBattery(force: false, now: start.addingTimeInterval(20), read: {
            reads += 1
            return twitched
        })
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(model.content.battery?.chargeWatts, 19.7)

        model.recordBattery(force: false, now: start.addingTimeInterval(30), read: {
            reads += 1
            return twitched
        })
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(model.content.battery, twitched)
    }

    func testPowerNotificationStillAppliesPercentSourceAndMinutes() {
        let model = AppModel()
        model.panelDidOpen()
        let start = Date(timeIntervalSince1970: 20_000)
        let charging = BatteryStatus(percent: 77, source: .charging, minutesRemaining: 69, chargeWatts: 19.7)
        model.recordBattery(force: true, now: start, read: { charging })

        let sooner = BatteryStatus(percent: 77, source: .charging, minutesRemaining: 40, chargeWatts: 30)
        model.recordBattery(force: true, now: start.addingTimeInterval(5), read: { sooner })
        XCTAssertEqual(model.content.battery, sooner)

        let fuller = BatteryStatus(percent: 80, source: .charging, minutesRemaining: 40, chargeWatts: 12)
        model.recordBattery(force: true, now: start.addingTimeInterval(10), read: { fuller })
        XCTAssertEqual(model.content.battery, fuller)

        let unplugged = BatteryStatus(percent: 80, source: .battery, minutesRemaining: 100, chargeWatts: nil)
        model.recordBattery(force: true, now: start.addingTimeInterval(12), read: { unplugged })
        XCTAssertEqual(model.content.battery, unplugged)

        // The unplug moved the cadence clock, so a quiet tick before 30s does not apply.
        let later = BatteryStatus(percent: 79, source: .battery, minutesRemaining: 90, chargeWatts: nil)
        model.recordBattery(force: false, now: start.addingTimeInterval(30), read: { later })
        XCTAssertEqual(model.content.battery, unplugged)
        model.recordBattery(force: false, now: start.addingTimeInterval(12 + 30), read: { later })
        XCTAssertEqual(model.content.battery, later)

        model.recordBattery(force: true, now: start.addingTimeInterval(50), read: { nil })
        XCTAssertNil(model.content.battery)
    }
}
