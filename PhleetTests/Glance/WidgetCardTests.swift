import XCTest
@testable import Phleet

/// Decoding, fallbacks, API requests, and timeline loading for `AgentCardWidget`.
final class WidgetCardTests: XCTestCase {

    private func actions(_ control: FakeControlAPI, signedIn: Bool = true) -> QuickActions {
        QuickActions(
            credentialStore: InMemoryCredentialStore(credential: signedIn ? .fixture : nil),
            controlAPI: control,
            makeChatAPI: { _ in FakeFleetAPI() },
            newIdentifier: { "id" }
        )
    }

    // MARK: - Decoding & fallbacks

    func testWidgetsFixtureDecodesAllLayoutsAndDropsMalformedEntries() throws {
        let cards = try ControlFixture.widgets()

        // 6 valid cards survive; the 7th entry (missing `id`) is dropped without failing the list.
        XCTAssertEqual(
            cards.map(\.id),
            ["provider-quotas", "release-velocity", "sprint-burn", "fallback-card", "queue", "jobs"]
        )

        let quotas = try XCTUnwrap(cards.first { $0.id == WidgetCard.providerQuotasID })
        XCTAssertEqual(quotas.title, "Provider Quotas")
        XCTAssertEqual(quotas.subtitle, "3 providers")
        XCTAssertEqual(quotas.accent, .blue)
        XCTAssertEqual(quotas.icon, "gauge.with.dots.needle.67percent")
        XCTAssertEqual(quotas.layout, .list)
        XCTAssertTrue(quotas.readOnly)
        XCTAssertEqual(quotas.createdByAgent, "system")
        XCTAssertNotNil(quotas.updatedAt)
        XCTAssertEqual(quotas.payload.rows.count, 3)
        XCTAssertEqual(quotas.payload.rows[0].label, "Claude 5h")
        XCTAssertEqual(quotas.payload.rows[0].value, "73% left · 1h")
        XCTAssertEqual(quotas.payload.rows[0].progress ?? -1, 0.73, accuracy: 0.001)
        XCTAssertEqual(quotas.payload.rows[0].tone, .good)
        XCTAssertEqual(quotas.payload.rows[1].tone, .warn)
        XCTAssertEqual(quotas.payload.rows[2].tone, .bad)

        let metric = try XCTUnwrap(cards.first { $0.id == "release-velocity" })
        XCTAssertEqual(metric.layout, .metric)
        XCTAssertEqual(metric.accent, .green)
        XCTAssertEqual(metric.payload.value, "14")
        XCTAssertEqual(metric.payload.delta, "+4 vs last week")
        XCTAssertEqual(metric.payload.rows.count, 2)
        XCTAssertNotNil(metric.updatedAt, "7-digit fractional .NET timestamp parses")

        let progress = try XCTUnwrap(cards.first { $0.id == "sprint-burn" })
        XCTAssertEqual(progress.layout, .progress)
        XCTAssertEqual(progress.accent, .purple)
        XCTAssertEqual(progress.payload.value, "65%")
        XCTAssertEqual(progress.payload.progress ?? -1, 0.65, accuracy: 0.001)
        XCTAssertEqual(progress.resolvedIconName, WidgetCard.fallbackIconName)
    }

    func testUnknownEnumValuesMissingOptionalsAndProgressClampingFallBackGracefully() throws {
        let cards = try ControlFixture.widgets()
        let fallback = try XCTUnwrap(cards.first { $0.id == "fallback-card" })

        XCTAssertEqual(fallback.accent, .blue)
        XCTAssertEqual(fallback.layout, .list)
        XCTAssertNil(fallback.subtitle)
        XCTAssertNil(fallback.icon)
        XCTAssertEqual(fallback.resolvedIconName, WidgetCard.fallbackIconName)
        XCTAssertFalse(fallback.readOnly)
        XCTAssertNil(fallback.createdByAgent)
        XCTAssertNil(fallback.updatedAt)
        XCTAssertEqual(fallback.payload.progress ?? -1, 1.0, accuracy: 0.0001)

        // Blank-label row is dropped; out-of-range progress values are clamped into 0...1.
        XCTAssertEqual(fallback.payload.rows.map(\.label), ["Clamped high", "Clamped low"])
        XCTAssertEqual(fallback.payload.rows[0].progress ?? -1, 1.0, accuracy: 0.0001)
        XCTAssertEqual(fallback.payload.rows[0].tone, .neutral)
        XCTAssertEqual(fallback.payload.rows[1].progress ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(fallback.payload.rows[1].tone, .neutral)
    }

    func testIconValidationAcceptsKnownSFSymbolsAndFallsBackForUnknownOrBlank() {
        XCTAssertEqual(
            WidgetCard.validatedIconName("gauge.with.dots.needle.67percent"),
            "gauge.with.dots.needle.67percent"
        )
        XCTAssertEqual(
            WidgetCard.validatedIconName("not.a.real.sf.symbol.xyz"),
            WidgetCard.fallbackIconName
        )
        XCTAssertEqual(WidgetCard.validatedIconName("   "), WidgetCard.fallbackIconName)
        XCTAssertEqual(WidgetCard.validatedIconName(nil), WidgetCard.fallbackIconName)
    }

    func testWidgetCardCodableRoundTripPreservesFields() throws {
        let original = try XCTUnwrap(ControlFixture.widgets().first)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WidgetCard.self, from: data)
        XCTAssertEqual(decoded, original)
    }

    func testRichCardsRoundTripAndSpeakChartAndTableData() throws {
        let cards = try ControlFixture.widgets()
        let grid = try XCTUnwrap(cards.first { $0.layout == .grid })
        XCTAssertEqual(grid.payload.sparkline, [3, 5, 4])
        XCTAssertEqual(grid.payload.sparklineTone, .good)
        XCTAssertEqual(grid.payload.rows.first?.progress, 0.8)
        let spoken = AgentCardContent(state: .card(grid)).spokenLabel
        XCTAssertTrue(spoken.contains("3 → 4"))
        XCTAssertTrue(spoken.contains("Build, 75%"))
        XCTAssertTrue(spoken.contains("Queue, 8"))
        XCTAssertTrue(spoken.contains(try XCTUnwrap(WidgetTone.good.accessibleLabel)))
        let card = try XCTUnwrap(cards.first { $0.layout == .table })
        let table = try XCTUnwrap(card.payload.table)
        XCTAssertEqual(table.columns.map(\.align), [.left, .center, .right])
        let summary = AgentCardContent(state: .card(card)).spokenLabel
        XCTAssertTrue(summary.contains("Job: Test, Count: 12, Time: 4m"))
        XCTAssertTrue(summary.contains(try XCTUnwrap(WidgetTone.warn.accessibleLabel)))
        XCTAssertFalse(summary.contains("Fallback"))
        for item in [grid, card] {
            XCTAssertEqual(try JSONDecoder().decode(WidgetCard.self, from: JSONEncoder().encode(item)), item)
        }
        let legacy = try JSONEncoder().encode(cards[0].payload)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["rows"])
    }

    func testBlankTableHeaderPreservesCellsWithoutSpeakingAnEmptyLabel() throws {
        let data = Data(#"""
        {"id":"rest","title":"Card","layout":"table","payload":{"value":"1 service","table":{
          "columns":[{"label":"","align":"left"},{"label":"p95","align":"right"}],
          "rows":[{"cells":["api","120 ms"],"tone":"warn"}]
        }}}
        """#.utf8)
        let card = try JSONDecoder().decode(WidgetCard.self, from: data)
        let table = try XCTUnwrap(card.payload.table)
        XCTAssertEqual(table.columns.first?.label, "")
        XCTAssertEqual(table.rows.first?.cells, ["api", "120 ms"])
        let warning = try XCTUnwrap(WidgetTone.warn.accessibleLabel)
        XCTAssertEqual(AgentCardContent(state: .card(card)).spokenLabel, "Card. 1 service. api, p95: 120 ms, \(warning)")
    }

    func testInvalidExtrasDoNotDiscardFallbackContent() throws {
        let data = Data(#"""
        {"id":"a","title":"Jobs","layout":"table","payload":{
          "value":"5","rows":[{"label":"Fallback"}],
          "sparkline":[1,null,"bad","NaN",2],
          "segments":[null,{"label":" ","value":3},{"label":"Zero","value":0},
                      {"label":"Negative","value":-1},{"label":"A","value":"Inf"},{"label":"B","value":1}],
          "table":{"columns":[{"label":"Job"}],"rows":[{"cells":[]}]}
        }}
        """#.utf8)
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Inf", negativeInfinity: "-Inf", nan: "NaN"
        )
        let card = try decoder.decode(WidgetCard.self, from: data)
        XCTAssertEqual(card.payload.sparkline, [1, 2])
        XCTAssertEqual(card.payload.segments?.map(\.label), ["B"])
        XCTAssertNil(card.payload.table)
        XCTAssertEqual(AgentCardContent(state: .card(card)).spokenLabel, "Jobs. 5. 1 → 2. B, 100%. Fallback")
        let invalid = WidgetCardPayload(sparkline: [.infinity, 1], segments: [.init(label: "A", value: .nan)])
        XCTAssertNil(invalid.sparkline)
        XCTAssertNil(invalid.segments)
        let capped = WidgetCardPayload(sparkline: Array(repeating: 1, count: 41),
                                       segments: Array(repeating: WidgetSegment(label: "A", value: 1), count: 9))
        XCTAssertEqual(capped.sparkline?.count, 40)
        XCTAssertEqual(capped.segments?.count, 8)
    }

    func testChartMathAndReservedAccents() {
        XCTAssertEqual(AgentCardContent.normalizedSparkline([5, 5]), [0.5, 0.5])
        XCTAssertEqual(AgentCardContent.normalizedSparkline([-3, 1, -2]), [0, 1, 0.25])
        let max = Double.greatestFiniteMagnitude
        XCTAssertEqual(AgentCardContent.normalizedSparkline([-max, 0, max]), [0, 0.5, 1])
        let slices = AgentCardContent.slices([
            WidgetSegment(label: "Big", value: 9999), WidgetSegment(label: "Tiny", value: 1, accent: .blue)
        ])
        XCTAssertEqual(slices.map(\.accent), [.purple, .blue])
        XCTAssertEqual(slices.map(\.percentage), ["100%", "<1%"])
        XCTAssertEqual(slices[1].share, 0.0001, accuracy: 1e-12)
        let cycle = AgentCardContent.slices(Array(repeating: WidgetSegment(label: "A", value: max), count: 7))
        XCTAssertEqual(cycle.map(\.accent), [.blue, .purple, .green, .amber, .neutral, .red, .blue])
        XCTAssertEqual(cycle[0].share, 1.0 / 7, accuracy: 1e-12)
    }

    func testRichLayoutBudgets() {
        for layout in [WidgetLayout.grid, .table] {
            let sizes: [AgentCardSize] = [.accessory, .small, .medium, .large]
            XCTAssertEqual(sizes.map { AgentCardContent.maxRows(for: layout, size: $0) }, [1, 2, 4, 6])
        }
    }

    // MARK: - Requests

    func testWidgetRoutesEscapeIdentifierAndNeverCarrySecretsInURL() throws {
        XCTAssertEqual(ControlRequest.widgetsPath, "/api/widgets")
        XCTAssertEqual(ControlRequest.widgetPath(id: "provider-quotas"), "/api/widgets/provider-quotas")
        XCTAssertEqual(ControlRequest.widgetPath(id: "team/a b"), "/api/widgets/team%2Fa%20b")

        for path in [ControlRequest.widgetsPath, ControlRequest.widgetPath(id: "provider-quotas")] {
            let request = try ControlRequest.make(
                connection: .fixture,
                method: "GET",
                percentEncodedPath: path
            )
            let url = try XCTUnwrap(request.url?.absoluteString)
            XCTAssertFalse(url.contains("access-token-1"))
            XCTAssertFalse(url.contains("client-secret-1"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-token-1")
        }
    }

    // MARK: - Timeline loading & states

    func testDefaultUnconfiguredLoadPrefersProviderQuotasEvenWhenNotFirst() async throws {
        let cards = try ControlFixture.widgets()
        let reordered = Array(cards.reversed())
        let control = FakeControlAPI()
        control.widgetsResult = .success(reordered)

        let content = await AgentCardContent.load(selectedId: nil, using: actions(control))

        guard case .card(let card) = content.state else {
            return XCTFail("expected a loaded card, got \(content)")
        }
        XCTAssertEqual(card.id, WidgetCard.providerQuotasID)
        XCTAssertTrue(control.calls.contains(.fetchWidgets))
    }

    func testDefaultUnconfiguredLoadFallsBackToFirstCardWhenProviderQuotasIsAbsent() async throws {
        let custom = try ControlFixture.widgets().filter { $0.id != WidgetCard.providerQuotasID }
        let control = FakeControlAPI()
        control.widgetsResult = .success(custom)

        let content = await AgentCardContent.load(selectedId: nil, using: actions(control))

        guard case .card(let card) = content.state else {
            return XCTFail("expected first custom card, got \(content)")
        }
        XCTAssertEqual(card.id, "release-velocity")
    }

    func testDefaultLoadShowsEmptyWhenServerReturnsNoCardsOrOlderServerReturns404() async {
        let emptyAPI = FakeControlAPI()
        emptyAPI.widgetsResult = .success([])
        let emptyContent = await AgentCardContent.load(selectedId: nil, using: actions(emptyAPI))
        XCTAssertEqual(emptyContent, .empty)

        let olderServer = FakeControlAPI()
        olderServer.widgetsResult = .failure(ControlAPIError.refused(status: 404, message: nil))
        let olderContent = await AgentCardContent.load(selectedId: nil, using: actions(olderServer))
        XCTAssertEqual(olderContent, .empty)
    }

    func testSelectedCardFetchesByIdAndShowsNotFoundOn404() async throws {
        let cards = try ControlFixture.widgets()
        let control = FakeControlAPI()
        control.widgetsResult = .success(cards)

        let loaded = await AgentCardContent.load(
            selectedId: "release-velocity",
            selectedTitle: "Merged PRs",
            using: actions(control)
        )
        guard case .card(let card) = loaded.state else {
            return XCTFail("expected selected card, got \(loaded)")
        }
        XCTAssertEqual(card.id, "release-velocity")
        XCTAssertTrue(control.calls.contains(.fetchWidget(id: "release-velocity")))

        // Deleted card returning 404 maps to explicit `.notFound` state.
        control.widgetResults["deleted-card"] = .failure(ControlAPIError.refused(status: 404, message: nil))
        let missing = await AgentCardContent.load(
            selectedId: "deleted-card",
            selectedTitle: "Old Card",
            using: actions(control)
        )
        XCTAssertEqual(missing, .notFound(cardTitle: "Old Card"))
        XCTAssertTrue(missing.spokenLabel.contains("Old Card"))
    }

    func testSignedOutAndUnreachableStatesNeverFabricateCardData() async {
        let noCredControl = FakeControlAPI()
        let signedOut = await AgentCardContent.load(
            selectedId: nil,
            using: actions(noCredControl, signedIn: false)
        )
        XCTAssertEqual(signedOut, .signedOut)
        XCTAssertTrue(noCredControl.calls.isEmpty)

        let rejected = FakeControlAPI()
        rejected.mintResults = [.failure(ControlAPIError.unauthorized)]
        let rejectedContent = await AgentCardContent.load(selectedId: nil, using: actions(rejected))
        XCTAssertEqual(rejectedContent, .signedOut)

        let offline = FakeControlAPI()
        offline.widgetsResult = .failure(ControlAPIError.transport("offline"))
        let unreachable = await AgentCardContent.load(selectedId: nil, using: actions(offline))
        XCTAssertEqual(unreachable, .unreachable)
    }

    func testGalleryExampleAndAllCatalogWordsResolveWithoutRawKeys() {
        guard case .card(let example) = AgentCardContent.example.state else {
            return XCTFail("example must be a card")
        }
        XCTAssertEqual(example.id, WidgetCard.providerQuotasID)
        XCTAssertFalse(example.payload.rows.isEmpty)

        let samples: [AgentCardContent] = [
            .example,
            .signedOut,
            .unreachable,
            .empty,
            .notFound(cardTitle: "Sprint")
        ]
        for content in samples {
            XCTAssertFalse(content.statusHeadline.isEmpty)
            XCTAssertFalse(content.statusHeadline.contains("widget."), "raw key: \(content.statusHeadline)")
            XCTAssertFalse(content.statusHeadline.contains("glance."), "raw key: \(content.statusHeadline)")
            XCTAssertFalse(content.spokenLabel.contains("widget."), "raw key: \(content.spokenLabel)")
            XCTAssertFalse(content.spokenLabel.contains("glance."), "raw key: \(content.spokenLabel)")
        }

        // Non-neutral tones carry spoken labels and symbols, never colour alone.
        for tone in [WidgetTone.good, .warn, .bad] {
            XCTAssertNotNil(tone.symbolName)
            let label = tone.accessibleLabel ?? ""
            XCTAssertFalse(label.isEmpty)
            XCTAssertFalse(label.contains("widget."))
        }
        XCTAssertNil(WidgetTone.neutral.symbolName)
        XCTAssertNil(WidgetTone.neutral.accessibleLabel)
    }

    func testSpokenLabelUsesRoundedProgressOnlyWhenTheRowHasNoValue() {
        let card = WidgetCard(
            id: "build",
            title: "Build",
            layout: .list,
            payload: WidgetCardPayload(rows: [
                WidgetCardRow(label: "Compile", progress: 0.654),
                WidgetCardRow(label: "Tests", value: "Almost done", progress: 0.8)
            ])
        )
        XCTAssertEqual(
            AgentCardContent(state: .card(card)).spokenLabel,
            "Build. Compile, 65%. Tests, Almost done"
        )
    }

    func testRefreshIntentReloadsOnlyAgentCardsWithoutOpeningTheApp() {
        var kinds: [String] = []
        _ = RefreshAgentCardIntent().perform { kinds.append($0) }

        XCTAssertEqual(kinds, [AgentCardContent.widgetKind])
        XCTAssertFalse(RefreshAgentCardIntent.openAppWhenRun)
        XCTAssertEqual(String(localized: "widget.card.refresh", bundle: .main), "Refresh widget")
    }

    func testRowLimitsRespectLayoutAndWidgetFamily() {
        XCTAssertEqual(AgentCardContent.maxRows(for: .list, size: .small), 3)
        XCTAssertEqual(AgentCardContent.maxRows(for: .list, size: .medium), 5)
        XCTAssertEqual(AgentCardContent.maxRows(for: .list, size: .large), 6)

        XCTAssertEqual(AgentCardContent.maxRows(for: .metric, size: .small), 2)
        XCTAssertEqual(AgentCardContent.maxRows(for: .metric, size: .medium), 3)
        XCTAssertEqual(AgentCardContent.maxRows(for: .metric, size: .large), 3)

        XCTAssertEqual(AgentCardContent.maxRows(for: .progress, size: .small), 1)
        XCTAssertEqual(AgentCardContent.maxRows(for: .progress, size: .medium), 2)
        XCTAssertEqual(AgentCardContent.maxRows(for: .progress, size: .large), 4)
    }
}
