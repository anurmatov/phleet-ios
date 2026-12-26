import XCTest
@testable import Phleet

/// Provider rate-limit quota decoding, formatting, tone/indicator semantics, search filtering,
/// and authenticated transport.
final class ProviderQuotaTests: XCTestCase {

    // MARK: - Forgiving decoding

    func testLossyListDropsMalformedEntriesAndWindowsWhileKeepingValidProviders() throws {
        let list = try JSONDecoder().decode(
            LossyList<ProviderQuota>.self,
            from: ControlFixture.data("provider-quotas")
        )

        XCTAssertEqual(list.droppedCount, 1)
        XCTAssertEqual(list.items.map(\.provider), ["claude", "codex", "gemini", "novel_provider"])

        let claude = try XCTUnwrap(list.items.first { $0.provider == "claude" })
        XCTAssertEqual(claude.status, .ok)
        XCTAssertNil(claude.trimmedPlan)
        XCTAssertEqual(claude.windows.count, 2)
        XCTAssertEqual(claude.windows[0].kind, "five_hour")
        XCTAssertEqual(claude.windows[0].remainingPercent, 71)
        XCTAssertNotNil(claude.windows[0].resetsAt)
        XCTAssertNotNil(claude.observedAt)

        // The second window in codex has no kind and is dropped; the first window survives.
        let codex = try XCTUnwrap(list.items.first { $0.provider == "codex" })
        XCTAssertEqual(codex.status, .warning)
        XCTAssertEqual(codex.trimmedPlan, "plus")
        XCTAssertEqual(codex.windows.map(\.kind), ["primary"])
        XCTAssertEqual(codex.windows[0].remainingPercent, 15)
        XCTAssertNotNil(codex.observedAt)

        // Null usedPercent and resetsAt decode cleanly as nil.
        let gemini = try XCTUnwrap(list.items.first { $0.provider == "gemini" })
        XCTAssertEqual(gemini.status, .limited)
        XCTAssertEqual(gemini.trimmedPlan, "standard")
        XCTAssertEqual(gemini.windows.count, 1)
        XCTAssertNil(gemini.windows[0].usedPercent)
        XCTAssertNil(gemini.windows[0].remainingPercent)
        XCTAssertNil(gemini.windows[0].resetsAt)

        // Unrecognised status is preserved rather than treated as healthy; bad observedAt becomes nil.
        let novel = try XCTUnwrap(list.items.first { $0.provider == "novel_provider" })
        XCTAssertEqual(novel.status, .unknown("throttled"))
        XCTAssertNotEqual(novel.status, .ok)
        XCTAssertNil(novel.trimmedPlan)
        XCTAssertTrue(novel.windows.isEmpty)
        XCTAssertNil(novel.observedAt)
    }

    func testDefaultAndNamedLoginsDecodeWithDistinctIdentities() throws {
        let json = """
        [
          {"provider":"codex","plan":"plus"},
          {"provider":"codex","profile":" work ","plan":"enterprise_cbp_usage_based"},
          {"provider":"gemini","profile":"  "}
        ]
        """
        let quotas = try JSONDecoder().decode([ProviderQuota].self, from: Data(json.utf8))

        XCTAssertEqual(quotas.map(\.profile), [nil, "work", nil])
        XCTAssertEqual(quotas.map(\.id), ["codex", "codex:work", "gemini"])
        XCTAssertEqual(quotas.map(\.headerTitle), ["Codex", "Codex · work", "Gemini"])
        XCTAssertEqual(quotas[1].trimmedPlan, "enterprise_cbp_usage_based")
        XCTAssertTrue(ListSearch.matches(quotas[1], query: "codex work"))
        XCTAssertFalse(ListSearch.matches(quotas[0], query: "work"))
    }

    func testBadOptionalFieldsCostOnlyThoseFields() throws {
        let json = """
        [
          {
            "provider": "claude",
            "status": 42,
            "plan": 123,
            "windows": "not-an-array",
            "observedAt": 999
          },
          {
            "provider": "   ",
            "status": "ok"
          }
        ]
        """
        let list = try JSONDecoder().decode(LossyList<ProviderQuota>.self, from: Data(json.utf8))
        XCTAssertEqual(list.droppedCount, 1)
        let item = try XCTUnwrap(list.items.first)
        XCTAssertEqual(item.provider, "claude")
        XCTAssertEqual(item.status, .unknown(""))
        XCTAssertEqual(item.tone, .unknown)
        XCTAssertNil(item.trimmedPlan)
        XCTAssertTrue(item.windows.isEmpty)
        XCTAssertNil(item.observedAt)
    }

    // MARK: - Remaining share and window labels

    func testRemainingPercentRoundsAndClampsWithoutOverflowing() {
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: 29).remainingPercent, 71)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: 85.4).remainingPercent, 15)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: 85.6).remainingPercent, 14)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: 0).remainingPercent, 100)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: 100).remainingPercent, 0)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: 120).remainingPercent, 0)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: -10).remainingPercent, 100)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: 1e30).remainingPercent, 0)
        XCTAssertEqual(ProviderQuotaWindow(kind: "five_hour", usedPercent: -1e30).remainingPercent, 100)
        XCTAssertNil(ProviderQuotaWindow(kind: "five_hour", usedPercent: nil).remainingPercent)
        XCTAssertNil(ProviderQuotaWindow(kind: "five_hour", usedPercent: .nan).remainingPercent)
        XCTAssertNil(ProviderQuotaWindow(kind: "five_hour", usedPercent: .infinity).remainingPercent)
    }

    func testWindowLabelsMatchDashboardAndFallbackReplacesUnderscores() {
        let cases: [(String, String)] = [
            ("five_hour", "5-hour"),
            ("seven_day", "Weekly"),
            ("seven_day_opus", "Weekly (Opus)"),
            ("seven_day_sonnet", "Weekly (Sonnet)"),
            ("primary", "Primary"),
            ("secondary", "Secondary"),
            ("limit", "Limit"),
            ("individual_limit", "Monthly"),
            ("daily_flash_tier", "daily flash tier")
        ]
        for (kind, expected) in cases {
            XCTAssertEqual(ProviderQuotaWindow(kind: kind).localizedLabel, expected, kind)
        }
    }

    // MARK: - Tone and non-color indicators

    func testToneAndSymbolsFollowStatusAndRemainingThresholds() {
        let healthy = ProviderQuota(
            provider: "claude",
            status: .ok,
            windows: [ProviderQuotaWindow(kind: "five_hour", usedPercent: 40)]
        )
        XCTAssertEqual(healthy.tone, .healthy)
        XCTAssertEqual(healthy.tone.symbolName, "checkmark.circle.fill")
        XCTAssertEqual(healthy.status.localizedLabel, "OK")

        // ok status with <= 25% remaining escalates to warning.
        let lowWarning = ProviderQuota(
            provider: "claude",
            status: .ok,
            windows: [ProviderQuotaWindow(kind: "five_hour", usedPercent: 75)]
        )
        XCTAssertEqual(lowWarning.tone, .warning)
        XCTAssertEqual(lowWarning.tone.symbolName, "exclamationmark.triangle.fill")

        // ok status with <= 10% remaining escalates to danger.
        let lowDanger = ProviderQuota(
            provider: "claude",
            status: .ok,
            windows: [ProviderQuotaWindow(kind: "five_hour", usedPercent: 90)]
        )
        XCTAssertEqual(lowDanger.tone, .danger)
        XCTAssertEqual(lowDanger.tone.symbolName, "xmark.octagon.fill")

        // Explicit warning / limited statuses carry their tone even with no numeric windows.
        let statusWarning = ProviderQuota(provider: "codex", status: .warning)
        XCTAssertEqual(statusWarning.tone, .warning)
        XCTAssertEqual(statusWarning.tone.symbolName, "exclamationmark.triangle.fill")
        XCTAssertEqual(statusWarning.status.localizedLabel, "Near limit")

        let statusLimited = ProviderQuota(provider: "gemini", status: .limited)
        XCTAssertEqual(statusLimited.tone, .danger)
        XCTAssertEqual(statusLimited.tone.symbolName, "xmark.octagon.fill")
        XCTAssertEqual(statusLimited.status.localizedLabel, "Rate limited")

        // Unrecognised status preserves raw spelling and uses questionmark.circle.
        let unknown = ProviderQuota(provider: "other", status: .unknown("throttled"))
        XCTAssertEqual(unknown.tone, .unknown)
        XCTAssertEqual(unknown.tone.symbolName, "questionmark.circle")
        XCTAssertEqual(unknown.status.localizedLabel, "throttled")

        let blankUnknown = ProviderQuota(provider: "other", status: .unknown(""))
        XCTAssertEqual(blankUnknown.tone, .unknown)
        XCTAssertEqual(blankUnknown.status.localizedLabel, "Unknown")
    }

    // MARK: - Spans, reset countdown, snapshot age

    func testShortSpanFormatsSecondsMinutesHoursAndDays() {
        XCTAssertEqual(ProviderQuotaFormat.shortSpan(seconds: -5), "0s")
        XCTAssertEqual(ProviderQuotaFormat.shortSpan(seconds: 0), "0s")
        XCTAssertEqual(ProviderQuotaFormat.shortSpan(seconds: 45), "45s")
        XCTAssertEqual(ProviderQuotaFormat.shortSpan(seconds: 12 * 60 + 20), "12m")
        XCTAssertEqual(ProviderQuotaFormat.shortSpan(seconds: 3 * 3_600 + 5 * 60), "3h 5m")
        XCTAssertEqual(ProviderQuotaFormat.shortSpan(seconds: 2 * 86_400 + 4 * 3_600), "2d 4h")
    }

    func testCompactRingCaptionIncludesTheWindowAndShortReset() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let rolling = ProviderQuotaWindow(
            kind: "five_hour",
            resetsAt: now.addingTimeInterval(4 * 3_600 + 51 * 60)
        )
        XCTAssertEqual(rolling.compactCaption(now: now), "5h · 4h51m")
        XCTAssertEqual(ProviderQuotaWindow(kind: "seven_day").compactCaption(now: now), "7d")
        XCTAssertEqual(ProviderQuotaWindow(kind: "primary", resetsAt: now).compactCaption(now: now),
                       "Primary · Reset time passed")
    }

    func testResetCountdownAndSnapshotAge() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let future = ProviderQuotaWindow(
            kind: "five_hour",
            usedPercent: 30,
            resetsAt: now.addingTimeInterval(2 * 3_600 + 15 * 60)
        )
        XCTAssertEqual(future.resetText(now: now), "Refreshes in 2h 15m")

        let equal = ProviderQuotaWindow(kind: "five_hour", resetsAt: now)
        XCTAssertEqual(equal.resetText(now: now), "Reset time passed")

        let past = ProviderQuotaWindow(kind: "five_hour", resetsAt: now.addingTimeInterval(-30))
        XCTAssertEqual(past.resetText(now: now), "Reset time passed")

        let absent = ProviderQuotaWindow(kind: "five_hour", resetsAt: nil)
        XCTAssertNil(absent.resetText(now: now))

        let observed = ProviderQuota(provider: "claude", observedAt: now.addingTimeInterval(-12 * 60))
        XCTAssertEqual(observed.asOfText(now: now), "as of 12m ago")

        let unobserved = ProviderQuota(provider: "claude", observedAt: nil)
        XCTAssertNil(unobserved.asOfText(now: now))
    }

    // MARK: - Search filtering

    func testSearchMatchesProviderAndPlanAndExcludesNonMatches() {
        let codex = ProviderQuota(provider: "codex", status: .ok, plan: "plus")
        XCTAssertTrue(ListSearch.matches(codex, query: ""))
        XCTAssertTrue(ListSearch.matches(codex, query: "   "))
        XCTAssertTrue(ListSearch.matches(codex, query: "codex"))
        XCTAssertTrue(ListSearch.matches(codex, query: "PLUS"))
        XCTAssertTrue(ListSearch.matches(codex, query: "codex plus"))
        XCTAssertFalse(ListSearch.matches(codex, query: "claude"))
        XCTAssertFalse(ListSearch.matches(codex, query: "codex enterprise"))
    }

    // MARK: - Request & signed-in retry

    func testProviderQuotasRequestUsesExpectedRouteAndBearerHeader() throws {
        let request = try ControlRequest.make(
            connection: .fixture,
            method: "GET",
            percentEncodedPath: ControlRequest.providerQuotasPath
        )
        let url = try XCTUnwrap(request.url?.absoluteString)
        XCTAssertEqual(url, "https://fleet.example.invalid/api/setup/providers/quota")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-token-1")
        XCTAssertFalse(url.contains("access-token-1"))
        XCTAssertFalse(url.contains("client-secret-1"))
    }

    @MainActor
    func testSignedInProviderQuotasRefreshesTokenOnceOn401() async throws {
        let base = FakeControlAPI()
        base.providerQuotasResult = .success(try ControlFixture.providerQuotas())
        base.mintResults = [
            .success(MintTokenResponse(accessToken: "access-token-1", expiresInSeconds: 900)),
            .success(MintTokenResponse(accessToken: "access-token-2", expiresInSeconds: 900))
        ]
        base.onSignedRequest = { token in
            token == "access-token-1" ? ControlAPIError.unauthorized : nil
        }
        let store = InMemoryCredentialStore(credential: .fixture)
        let tokens = AccessTokenHolder(credentialStore: store, clock: TestClock()) { credential in
            guard let connection = credential.connection else {
                throw ControlAPIError.transport("malformed stored origin")
            }
            return try await base.mintToken(
                connection,
                deviceId: credential.deviceId,
                deviceSecret: credential.deviceSecret
            )
        }
        let api = SignedInControlAPI(base: base, tokens: tokens)

        let quotas = try await api.providerQuotas(.unsignedFixture)

        XCTAssertEqual(quotas.count, 4)
        XCTAssertEqual(base.count(of: .providerQuotas), 2)
        XCTAssertEqual(base.mintCount(), 2)
    }
}
