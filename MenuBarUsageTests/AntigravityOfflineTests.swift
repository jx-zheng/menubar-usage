import Foundation
import XCTest
@testable import MenuBarUsage

final class AntigravityOfflineTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mbu-ag-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private var cache: AntigravityDiskCache {
        AntigravityDiskCache(fileURL: tempDir.appendingPathComponent("antigravity-quota.json"))
    }

    private func pool(_ id: String, five: Double?, fiveReset: Date?, weekly: Double?, weeklyReset: Date?) -> AntigravityPool {
        AntigravityPool(
            id: id, name: id, shortName: id,
            fiveHour: five.map { AntigravityBucket(window: .fiveHour, percentUsed: $0, resetsAt: fiveReset) },
            weekly: weekly.map { AntigravityBucket(window: .weekly, percentUsed: $0, resetsAt: weeklyReset) }
        )
    }

    // MARK: Token parsing

    func testParsesGoKeyringToken() throws {
        let json = #"{"token":{"access_token":"ya29.fake","token_type":"Bearer","refresh_token":"1//fake","expiry":"2026-12-13T00:11:54.003811-05:00","expires_in":3599},"auth_method":"x"}"#
        let raw = "go-keyring-base64:" + Data(json.utf8).base64EncodedString()
        let token = try XCTUnwrap(AntigravityToken.parse(keychainValue: raw + "\n"))
        XCTAssertEqual(token.accessToken, "ya29.fake")
        XCTAssertEqual(token.refreshToken, "1//fake")
        let expiry = try XCTUnwrap(token.expiry)
        XCTAssertEqual(expiry.timeIntervalSince1970, 1_797_138_714, accuracy: 1)
        XCTAssertTrue(token.isExpired(now: expiry.addingTimeInterval(-60)))
        XCTAssertFalse(token.isExpired(now: expiry.addingTimeInterval(-600)))
    }

    func testRejectsGarbageToken() {
        XCTAssertNil(AntigravityToken.parse(keychainValue: ""))
        XCTAssertNil(AntigravityToken.parse(keychainValue: "go-keyring-base64:!!!"))
        XCTAssertNil(AntigravityToken.parse(keychainValue: #"{"token":{"refresh_token":"x"}}"#))
    }

    // MARK: Orchestration

    func testLocalServerLiveIsUsedAndCached() async {
        let reset = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded())
        let pools = [pool("gemini", five: 12, fiveReset: reset, weekly: 5, weeklyReset: nil)]
        var directCalled = false
        let reading = await AntigravityClient.fetch(
            local: { .pools(pools) },
            direct: { directCalled = true; return .noCredential },
            cache: cache
        )
        XCTAssertEqual(reading, .pools(pools))
        XCTAssertFalse(directCalled)
        XCTAssertEqual(cache.load()?.pools, pools)
    }

    func testLocalServerUnavailableUsesDirectAPI() async {
        let pools = [pool("third-party", five: 0, fiveReset: nil, weekly: 0, weeklyReset: nil)]
        for local in [AntigravityReading.notRunning, .unavailable] {
            let reading = await AntigravityClient.fetch(local: { local }, direct: { .pools(pools) }, cache: cache)
            XCTAssertEqual(reading, .pools(pools))
        }
        XCTAssertEqual(cache.load()?.pools, pools, "direct API result is persisted")
    }

    func testNotInstalledNeverCallsDirect() async {
        var directCalled = false
        let reading = await AntigravityClient.fetch(local: { .notInstalled }, direct: { directCalled = true; return .unavailable }, cache: cache)
        XCTAssertEqual(reading, .notInstalled)
        XCTAssertFalse(directCalled)
    }

    func testFallsBackToDiskCacheAndExpiresPassedWindows() async {
        let now = Date()
        let saved = now.addingTimeInterval(-7_200)
        let stored = [
            pool("gemini", five: 40, fiveReset: now.addingTimeInterval(-60), weekly: 20, weeklyReset: now.addingTimeInterval(86_400)),
            pool("third-party", five: 90, fiveReset: now.addingTimeInterval(-10), weekly: nil, weeklyReset: nil)
        ]
        cache.save(stored, now: saved)
        for direct in [AntigravityDirectResult.noCredential, .unavailable] {
            let reading = await AntigravityClient.fetch(now: now, local: { .notRunning }, direct: { direct }, cache: cache)
            guard case let .cached(pools, asOf) = reading else { return XCTFail("expected cached, got \(reading)") }
            XCTAssertEqual(asOf.timeIntervalSince1970, saved.timeIntervalSince1970, accuracy: 1)
            XCTAssertEqual(pools.map(\.id), ["gemini"], "pool with only passed windows is dropped")
            XCTAssertNil(pools[0].fiveHour, "5-hour window past its reset is cleared")
            XCTAssertEqual(pools[0].weekly?.percentUsed, 20)
        }
    }

    func testNoCacheKeepsOriginalState() async {
        let reading = await AntigravityClient.fetch(local: { .notRunning }, direct: { .noCredential }, cache: cache)
        XCTAssertEqual(reading, .notRunning)
    }

    func testOldCacheIsIgnored() {
        let now = Date()
        cache.save([pool("gemini", five: 1, fiveReset: nil, weekly: 1, weeklyReset: nil)], now: now.addingTimeInterval(-9 * 86_400))
        XCTAssertNil(cache.load(now: now))
    }

    func testCacheFileIsPrivateAndHasNoToken() throws {
        let pools = [pool("gemini", five: 3, fiveReset: nil, weekly: nil, weeklyReset: nil)]
        cache.save(pools)
        let attributes = try FileManager.default.attributesOfItem(atPath: cache.fileURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let text = try String(contentsOf: cache.fileURL, encoding: .utf8)
        XCTAssertFalse(text.contains("token"))
        XCTAssertFalse(text.contains("ya29"))
    }

    // MARK: Keychain

    func testKeychainDeniedBacksOffWithoutRepeatedReads() {
        let reader = AntigravityKeychainReader()
        var calls = 0
        reader.readRaw = { calls += 1; return .denied }
        let start = Date()
        XCTAssertEqual(reader.read(now: start), .denied)
        XCTAssertEqual(reader.read(now: start.addingTimeInterval(30)), .denied)
        XCTAssertEqual(calls, 1, "a denied read is negatively cached")
        _ = reader.read(now: start.addingTimeInterval(61))
        XCTAssertEqual(calls, 2)
        _ = reader.read(now: start.addingTimeInterval(61 + 100))
        XCTAssertEqual(calls, 2, "backoff doubles")
    }

    func testKeychainValueIsReusedInMemory() {
        let reader = AntigravityKeychainReader()
        var calls = 0
        reader.readRaw = { calls += 1; return .value("v") }
        let start = Date()
        XCTAssertEqual(reader.read(now: start), .value("v"))
        XCTAssertEqual(reader.read(now: start.addingTimeInterval(60)), .value("v"))
        XCTAssertEqual(calls, 1)
        reader.invalidate()
        _ = reader.read(now: start.addingTimeInterval(61))
        XCTAssertEqual(calls, 2)
    }

    func testKeychainAccessIsReadOnly() {
        XCTAssertEqual(AntigravityKeychainReader.arguments.first, "find-generic-password")
        for forbidden in ["add-generic-password", "delete-generic-password", "set-generic-password-partition-list", "-U"] {
            XCTAssertFalse(AntigravityKeychainReader.arguments.contains(forbidden))
        }
    }

    func testUnexpiredTokenIsReturnedWithoutRefresh() async {
        let token = AntigravityToken(accessToken: "a", refreshToken: "r", expiry: Date().addingTimeInterval(3_000))
        let result = await AntigravityOAuth().accessToken(for: token)
        XCTAssertEqual(result, token)
    }

    func testExpiredTokenWithoutRefreshTokenGivesNil() async {
        let token = AntigravityToken(accessToken: "a", refreshToken: nil, expiry: Date().addingTimeInterval(-10))
        let result = await AntigravityOAuth().accessToken(for: token)
        XCTAssertNil(result)
    }

    func testDirectResponseShapeParses() throws {
        let body = #"{"groups":[{"displayName":"Claude and GPT models","description":"d","buckets":[{"bucketId":"3p-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":1},{"bucketId":"3p-5h","displayName":"Five Hour Limit Remaining","window":"5h","remainingFraction":1}]}],"description":"x"}"#
        let pools = try XCTUnwrap(AntigravityParser.pools(from: Data(body.utf8)))
        XCTAssertEqual(pools.map(\.id), ["third-party"])
        XCTAssertEqual(pools[0].fiveHour?.percentUsed, 0)
    }

    // MARK: Live (opt-in): MBU_LIVE_ANTIGRAVITY=1

    /// Forces the refresh path with the real Antigravity token and queries the
    /// real API. Prints only status, never token values. The refreshed token
    /// stays in this process; Antigravity's Keychain item is not written.
    func testLiveRefreshAndDirectAPI() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MBU_LIVE_ANTIGRAVITY"] == "1")
        guard case let .value(raw) = AntigravityKeychainReader.securityRead() else { return XCTFail("keychain read failed") }
        let stored = try XCTUnwrap(AntigravityToken.parse(keychainValue: raw))
        var expired = stored
        expired.expiry = Date().addingTimeInterval(-60)
        let maybeRefreshed = await AntigravityOAuth().accessToken(for: expired)
        let refreshed = try XCTUnwrap(maybeRefreshed, "refresh failed")
        XCTAssertNotEqual(refreshed.accessToken, stored.accessToken)
        XCTAssertFalse(refreshed.isExpired())
        let after = AntigravityKeychainReader.securityRead()
        XCTAssertEqual(after, .value(raw), "Antigravity's Keychain item is untouched")
        let result = await AntigravityDirectClient.fetch()
        guard case let .pools(pools) = result else { return XCTFail("direct fetch: \(result)") }
        print("LIVE direct pools:", pools.map { "\($0.id) 5h=\($0.fiveHour?.percentUsed ?? -1) wk=\($0.weekly?.percentUsed ?? -1)" })
    }
}

