import Foundation
import XCTest
@testable import Vitals

final class AntigravityOfflineTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("vitals-ag-\(UUID().uuidString)", isDirectory: true)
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

    func testLegacyCacheMovesToVitalsFolderOnce() throws {
        let legacy = AntigravityDiskCache(fileURL: tempDir.appendingPathComponent("MenuBarUsage/antigravity-quota.json"))
        let target = tempDir.appendingPathComponent("Vitals/antigravity-quota.json")
        let pools = [pool("gemini", five: 42, fiveReset: Date().addingTimeInterval(3_600), weekly: 7, weeklyReset: Date().addingTimeInterval(86_400))]
        legacy.save(pools)

        XCTAssertTrue(AntigravityDiskCache.migrateLegacy(from: legacy.fileURL, to: target))
        let manager = FileManager.default
        XCTAssertFalse(manager.fileExists(atPath: legacy.fileURL.path))
        XCTAssertFalse(manager.fileExists(atPath: legacy.fileURL.deletingLastPathComponent().path))
        let attributes = try manager.attributesOfItem(atPath: target.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(AntigravityDiskCache(fileURL: target).load()?.pools.first?.fiveHour?.percentUsed, 42)
        XCTAssertFalse(AntigravityDiskCache.migrateLegacy(from: legacy.fileURL, to: target))
    }

    func testLegacyCacheDoesNotOverwriteNewerVitalsCache() throws {
        let legacy = AntigravityDiskCache(fileURL: tempDir.appendingPathComponent("MenuBarUsage/antigravity-quota.json"))
        let current = AntigravityDiskCache(fileURL: tempDir.appendingPathComponent("Vitals/antigravity-quota.json"))
        legacy.save([pool("gemini", five: 1, fiveReset: nil, weekly: 1, weeklyReset: nil)])
        current.save([pool("gemini", five: 55, fiveReset: nil, weekly: 9, weeklyReset: nil)])

        XCTAssertFalse(AntigravityDiskCache.migrateLegacy(from: legacy.fileURL, to: current.fileURL))
        XCTAssertEqual(current.load()?.pools.first?.fiveHour?.percentUsed, 55)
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

    func testGRPCFrameRoundTrip() {
        let payload = Data("hello".utf8)
        let framed = AntigravityGRPC.frame(payload)
        XCTAssertEqual(framed.count, 10)
        XCTAssertEqual(AntigravityGRPC.unframe(framed), payload)
        XCTAssertNil(AntigravityGRPC.unframe(Data([1, 0, 0, 0, 1, 0])))
    }

    func testFetchQuotaStatusProtobufIncludesGeminiAndThirdParty() throws {
        let message = try XCTUnwrap(Data(base64Encoded: """
CkINAACAPxIGCO7k+dgGIjMKD2NsYXVkZS1vcHVzLTUtNRIPQ2xhdWRlIE9wdXMgNS41Gg9DbGF1ZGUgT3B1cyA1LjUKSA0AAIA/EgYI7uT52AYiOQoRY2xhdWRlLXNvbm5ldC01LTUSEUNsYXVkZSBTb25uZXQgNS41GhFDbGF1ZGUgU29ubmV0IDUuNQpfDQAAgD8SBgju5PnYBiJQChZnZW1pbmktMy4xLWZsYXNoLWltYWdlEhZHZW1pbmkgMy4xIEZsYXNoIEltYWdlGh5HZW1pbmkgMy4xIEZsYXNoIEltYWdlIFByZXZpZXcKVA0AAIA/EgYI7uT52AYiRQoVZ2VtaW5pLTMuNS1mbGFzaC1saXRlEhVHZW1pbmkgMy41IEZsYXNoIExpdGUaFUdlbWluaSAzLjUgRmxhc2ggTGl0ZQpFDQAAgD8SBgju5PnYBiI2ChBnZW1pbmktMy44LWZsYXNoEhBHZW1pbmkgMy44IEZsYXNoGhBHZW1pbmkgMy44IEZsYXNoCkMNAACAPxIGCO7k+dgGIjQKFGdlbWluaS1uYW5vLWJhbmFuYS0zEg1OYW5vIEJhbmFuYSAzGg1OYW5vIEJhbmFuYSAzEvMFCvsCV2l0aGluIGVhY2ggZ3JvdXAsIG1vZGVscyBzaGFyZSBhIHdlZWtseSBsaW1pdCBhbmQgYSA1LWhvdXIgbGltaXQuIFF1b3RhIGlzIGNvbnN1bWVkIHByb3BvcnRpb25hbGx5IHRvIHRoZSBjb3N0IG9mIHRoZSB0b2tlbnMuIFRodXMsIGxpbWl0cyB3aWxsIGxhc3QgbG9uZ2VyIHdpdGggc2hvcnRlciB0YXNrcyBvciB1c2luZyBtb3JlIGNvc3QtZWZmZWN0aXZlIG1vZGVscy4gVGhlIDUtaG91ciBsaW1pdCBzbW9vdGhzIG91dCBhZ2dyZWdhdGUgZGVtYW5kIHRvIGZhaXJseSBkaXN0cmlidXRlIGdsb2JhbCBjYXBhY2l0eSBhY3Jvc3MgYWxsIHVzZXJzLCB3aGlsZSB5b3VyIHdlZWtseSBsaW1pdCBpcyB0aWVkIGRpcmVjdGx5IHRvIHlvdXIgaW5kaXZpZHVhbCB0aWVyLhK6AQoNR2VtaW5pIE1vZGVscxIyTW9kZWxzIHdpdGhpbiB0aGlzIGdyb3VwOiBHZW1pbmkgRmxhc2gsIEdlbWluaSBQcm8aPAoNZ2VtaW5pLXdlZWtseRIWV2Vla2x5IExpbWl0IFJlbWFpbmluZyIGd2Vla2x5LQAAgD86BgiezZ3ZBho3CglnZW1pbmktNWgSGUZpdmUgSG91ciBMaW1pdCBSZW1haW5pbmciAjVoLQAAgD86Bgju5PnYBhK1AQoVQ2xhdWRlIGFuZCBHUFQgbW9kZWxzEj1Nb2RlbHMgd2l0aGluIHRoaXMgZ3JvdXA6IENsYXVkZSBPcHVzLCBDbGF1ZGUgU29ubmV0LCBHUFQtT1NTGjAKCTNwLXdlZWtseRIWV2Vla2x5IExpbWl0IFJlbWFpbmluZyIGd2Vla2x5LQAAgD8aKwoFM3AtNWgSGUZpdmUgSG91ciBMaW1pdCBSZW1haW5pbmciAjVoLQAAgD8=
"""))
        let pools = try XCTUnwrap(AntigravityFetchQuotaStatus.pools(from: message))
        XCTAssertEqual(pools.map(\.id), ["gemini", "third-party"])
        XCTAssertEqual(pools.map(\.shortName), ["Gemini", "Claude & GPT"])
        XCTAssertEqual(pools[0].fiveHour?.percentUsed, 0)
        XCTAssertEqual(pools[0].weekly?.percentUsed, 0)
        XCTAssertEqual(pools[1].fiveHour?.percentUsed, 0)
        XCTAssertEqual(pools[1].weekly?.percentUsed, 0)
        XCTAssertNotNil(pools[0].fiveHour?.resetsAt)
        XCTAssertNotNil(pools[0].weekly?.resetsAt)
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
        switch result {
        case let .pools(pools):
            // Free-tier / non-shadow response: must include Gemini + 3P windows.
            print("LIVE direct pools:", pools.map { "\($0.id) 5h=\($0.fiveHour?.percentUsed ?? -1) wk=\($0.weekly?.percentUsed ?? -1)" })
            XCTAssertTrue(pools.contains(where: { $0.id == "gemini" }), "Gemini models pool required")
            XCTAssertTrue(pools.contains(where: { $0.id == "third-party" }), "Claude and GPT pool required")
            let gemini = try XCTUnwrap(pools.first(where: { $0.id == "gemini" }))
            XCTAssertNotNil(gemini.fiveHour)
            XCTAssertNotNil(gemini.weekly)
            // If Google AI Pro ever starts returning real fractions here, they must not look unused.
            if await AntigravityDirectClient.hasGoogleAIProLicense(accessToken: refreshed.accessToken) {
                XCTAssertFalse(AntigravityFetchQuotaStatus.looksLikeUnusedShadow(pools), "Pro shadow buckets must be rejected")
            }
        case .unavailable:
            // Expected for Google AI Pro: FetchQuotaStatus returns unused shadow
            // buckets which we reject so the disk cache can win.
            let isPro = await AntigravityDirectClient.hasGoogleAIProLicense(accessToken: refreshed.accessToken)
            print("LIVE direct unavailable (Pro shadow rejected=\(isPro))")
            XCTAssertTrue(isPro, "unavailable without Pro license means a real API failure")
        case .noCredential:
            return XCTFail("direct fetch: noCredential")
        }
    }

    // MARK: FetchQuotaStatus / Pro shadow

    func testLooksLikeUnusedShadowDetectsZeroPercentPools() {
        let unused = [
            AntigravityPool(
                id: "gemini", name: "Gemini models", shortName: "Gemini",
                fiveHour: AntigravityBucket(window: .fiveHour, percentUsed: 0, resetsAt: Date().addingTimeInterval(3600)),
                weekly: AntigravityBucket(window: .weekly, percentUsed: 0, resetsAt: Date().addingTimeInterval(86_400))
            )
        ]
        XCTAssertTrue(AntigravityFetchQuotaStatus.looksLikeUnusedShadow(unused))

        let used = [
            AntigravityPool(
                id: "gemini", name: "Gemini models", shortName: "Gemini",
                fiveHour: AntigravityBucket(window: .fiveHour, percentUsed: 7.7, resetsAt: Date().addingTimeInterval(3600)),
                weekly: AntigravityBucket(window: .weekly, percentUsed: 85.5, resetsAt: Date().addingTimeInterval(86_400))
            )
        ]
        XCTAssertFalse(AntigravityFetchQuotaStatus.looksLikeUnusedShadow(used))
    }

    func testFetchQuotaStatusParsesNonZeroRemainingFractionAndReset() throws {
        // Response field 2 = QuotaSummary; field 2 = group; field 3 = bucket.
        // Bucket: id=gemini-weekly, window=weekly, remainingFraction=0.14531729, reset=2026-12-18T06:10:39Z
        func estr(_ n: Int, _ s: String) -> Data {
            var d = Data(); var key = UInt64((n << 3) | 2); var len = UInt64(s.utf8.count)
            while true { let b = UInt8(key & 0x7F); key >>= 7; d.append(key == 0 ? b : b | 0x80); if key == 0 { break } }
            while true { let b = UInt8(len & 0x7F); len >>= 7; d.append(len == 0 ? b : b | 0x80); if len == 0 { break } }
            d.append(contentsOf: s.utf8); return d
        }
        func efloat(_ n: Int, _ v: Float) -> Data {
            var d = Data(); var key = UInt64((n << 3) | 5)
            while true { let b = UInt8(key & 0x7F); key >>= 7; d.append(key == 0 ? b : b | 0x80); if key == 0 { break } }
            var bits = v.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { d.append(contentsOf: $0) }
            return d
        }
        func ebytes(_ n: Int, _ inner: Data) -> Data {
            var d = Data(); var key = UInt64((n << 3) | 2); var len = UInt64(inner.count)
            while true { let b = UInt8(key & 0x7F); key >>= 7; d.append(key == 0 ? b : b | 0x80); if key == 0 { break } }
            while true { let b = UInt8(len & 0x7F); len >>= 7; d.append(len == 0 ? b : b | 0x80); if len == 0 { break } }
            d.append(inner); return d
        }
        func evar(_ n: Int, _ v: UInt64) -> Data {
            var d = Data(); var key = UInt64((n << 3) | 0); var val = v
            while true { let b = UInt8(key & 0x7F); key >>= 7; d.append(key == 0 ? b : b | 0x80); if key == 0 { break } }
            while true { let b = UInt8(val & 0x7F); val >>= 7; d.append(val == 0 ? b : b | 0x80); if val == 0 { break } }
            return d
        }
        let resetSeconds: UInt64 = 1_797_741_039 // 2026-12-18T06:10:39Z
        let bucket =
            estr(1, "gemini-weekly") +
            estr(2, "Weekly Limit Remaining") +
            estr(4, "weekly") +
            efloat(5, 0.14531729) +
            ebytes(7, evar(1, resetSeconds))
        let group = estr(1, "Gemini Models") + ebytes(3, bucket)
        let summary = ebytes(2, group)
        let message = ebytes(2, summary)
        let pools = try XCTUnwrap(AntigravityFetchQuotaStatus.pools(from: message))
        XCTAssertEqual(pools.count, 1)
        XCTAssertEqual(pools[0].id, "gemini")
        let weekly = try XCTUnwrap(pools[0].weekly)
        XCTAssertEqual(weekly.percentUsed ?? -1, (1.0 - 0.14531729) * 100.0, accuracy: 0.05)
        XCTAssertEqual(weekly.resetsAt?.timeIntervalSince1970 ?? -1, Double(resetSeconds), accuracy: 1)
        XCTAssertFalse(AntigravityFetchQuotaStatus.looksLikeUnusedShadow(pools))
    }

    func testFetchLicensesDetectsGoogleAIPro() {
        // License entry: f1 id, f2 display name
        func estr(_ n: Int, _ s: String) -> Data {
            var d = Data(); var key = UInt64((n << 3) | 2); var len = UInt64(s.utf8.count)
            while true { let b = UInt8(key & 0x7F); key >>= 7; d.append(key == 0 ? b : b | 0x80); if key == 0 { break } }
            while true { let b = UInt8(len & 0x7F); len >>= 7; d.append(len == 0 ? b : b | 0x80); if len == 0 { break } }
            d.append(contentsOf: s.utf8); return d
        }
        func ebytes(_ n: Int, _ inner: Data) -> Data {
            var d = Data(); var key = UInt64((n << 3) | 2); var len = UInt64(inner.count)
            while true { let b = UInt8(key & 0x7F); key >>= 7; d.append(key == 0 ? b : b | 0x80); if key == 0 { break } }
            while true { let b = UInt8(len & 0x7F); len >>= 7; d.append(len == 0 ? b : b | 0x80); if len == 0 { break } }
            d.append(inner); return d
        }
        let license = estr(1, "g1-pro-tier") + estr(2, "Google AI Pro")
        let message = ebytes(1, license)
        XCTAssertTrue(AntigravityFetchLicenses.isGoogleAIPro(message))
        XCTAssertFalse(AntigravityFetchLicenses.isGoogleAIPro(Data()))
        XCTAssertFalse(AntigravityFetchLicenses.isGoogleAIPro(ebytes(1, estr(1, "free-tier") + estr(2, "Free"))))
    }

    func testDirectShadowRejectedFallsBackToCache() async {
        let now = Date()
        let real = [
            AntigravityPool(
                id: "gemini", name: "Gemini models", shortName: "Gemini",
                fiveHour: AntigravityBucket(window: .fiveHour, percentUsed: 7.7, resetsAt: now.addingTimeInterval(3600)),
                weekly: AntigravityBucket(window: .weekly, percentUsed: 85.5, resetsAt: now.addingTimeInterval(5 * 86_400))
            )
        ]
        cache.save(real, now: now.addingTimeInterval(-60))
        let reading = await AntigravityClient.fetch(
            now: now,
            local: { .notRunning },
            direct: { .unavailable }, // Pro shadow rejected upstream
            cache: cache
        )
        guard case let .cached(pools, _) = reading else { return XCTFail("expected cached, got \(reading)") }
        XCTAssertEqual(pools[0].weekly?.percentUsed, 85.5)
    }

}
