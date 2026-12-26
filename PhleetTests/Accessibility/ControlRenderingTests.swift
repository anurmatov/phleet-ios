import SwiftUI
import XCTest
@testable import Phleet

/// The control-plane rows, rendered across the Dynamic Type range.
///
/// Same rule as `DynamicTypeRenderingTests`: a zero-height render is the signal that a row
/// collapsed or failed to lay out at all, and the accessibility sizes are where that happens.
@MainActor
final class ControlRenderingTests: XCTestCase {

    private let sizes: [DynamicTypeSize] = [
        .xSmall, .medium, .xxxLarge,
        .accessibility1, .accessibility3, .accessibility5
    ]

    private func assertRenders(
        _ view: some View,
        _ label: String,
        compactWidth: CGFloat = 390,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for size in sizes {
            let renderer = ImageRenderer(
                content: view
                    .environment(\.dynamicTypeSize, size)
                    .frame(width: size.isAccessibilitySize ? 390 : compactWidth)
            )
            renderer.scale = 1

            guard let image = renderer.uiImage else {
                XCTFail("\(label) produced no render at \(size)", file: file, line: line)
                continue
            }
            XCTAssertGreaterThan(
                image.size.height,
                0,
                "\(label) collapsed to zero height at \(size)",
                file: file,
                line: line
            )
        }
    }

    private let gate = PendingGate(
        run: WorkflowRun(
            workflowId: "pr-synthetic-42",
            runId: "run-1",
            workflowType: "UwePrImplementationWorkflow",
            namespace: "fleet",
            startTime: Date(timeIntervalSince1970: 1_700_000_000),
            prNumber: 42,
            repo: "example/a-repository-with-a-name-long-enough-to-wrap",
            phase: "merge-approval",
            gateRef: "gate-a"
        ),
        signal: SignalDefinition(
            name: "merge-approval",
            label: "merge approval",
            buttons: [SignalButton(label: "Approve Merge", payload: "{}")],
            validPhases: ["merge-approval"]
        )
    )

    func testAGateRowRendersAtEverySize() {
        assertRenders(GateRow(gate: gate), "a gate row")
        let titledGate = PendingGate(
            run: WorkflowRun(
                workflowId: gate.run.workflowId,
                runId: gate.run.runId,
                workflowType: gate.run.workflowType,
                namespace: gate.run.namespace,
                startTime: gate.run.startTime,
                prNumber: gate.run.prNumber,
                repo: gate.run.repo,
                phase: gate.run.phase,
                gateRef: gate.run.gateRef,
                title: "A workflow initiative title long enough to wrap cleanly onto two lines"
            ),
            signal: gate.signal
        )
        assertRenders(GateRow(gate: titledGate), "a titled gate row")
    }

    func testChatActionIsAlwaysAvailableForTheExistingThreadButRequiresEligibilityForFleetHandoff() {
        let back = AgentDetailView.ChatAction.returnToConversation
        let handoff = AgentDetailView.ChatAction.openConversation {}
        XCTAssertTrue(back.isAvailable(chatEnabled: false))
        XCTAssertTrue(handoff.isAvailable(chatEnabled: true))
        XCTAssertFalse(handoff.isAvailable(chatEnabled: false))
    }

    func testAnAgentRowRendersInEveryState() {
        let statuses = ["busy", "idle", "stale", "dead", "offline", "not_provisioned", "novel"]
        for status in statuses {
            let agent = FleetAgent(
                agentName: "builder",
                displayName: "An agent with a display name long enough to wrap",
                currentTask: "A task description long enough to wrap onto a second line at "
                    + "ordinary sizes and well beyond it at accessibility sizes.",
                effectiveStatus: status,
                queuedCount: 3
            )
            assertRenders(AgentRow(agent: agent), "an agent row (\(status))")
        }
    }

    func testAProviderQuotaRowRendersInEveryState() {
        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshots: [(String, ProviderQuota)] = [
            (
                "ok",
                ProviderQuota(
                    provider: "claude",
                    status: .ok,
                    plan: "pro",
                    windows: [
                        ProviderQuotaWindow(
                            kind: "five_hour",
                            usedPercent: 29,
                            resetsAt: reference.addingTimeInterval(2 * 3_600 + 10 * 60)
                        ),
                        ProviderQuotaWindow(
                            kind: "seven_day_sonnet",
                            usedPercent: 12,
                            resetsAt: reference.addingTimeInterval(3 * 86_400)
                        )
                    ],
                    observedAt: reference.addingTimeInterval(-45)
                )
            ),
            (
                "warning",
                ProviderQuota(
                    provider: "codex",
                    status: .warning,
                    plan: "plus",
                    windows: [
                        ProviderQuotaWindow(
                            kind: "primary",
                            usedPercent: 80,
                            resetsAt: reference.addingTimeInterval(-60)
                        )
                    ],
                    observedAt: reference.addingTimeInterval(-12 * 60)
                )
            ),
            (
                "limited-null-fields",
                ProviderQuota(
                    provider: "gemini",
                    status: .limited,
                    plan: nil,
                    windows: [
                        ProviderQuotaWindow(kind: "limit", usedPercent: nil, resetsAt: nil)
                    ],
                    observedAt: nil
                )
            ),
            (
                "unknown-empty",
                ProviderQuota(
                    provider: "custom_provider",
                    status: .unknown("throttled"),
                    plan: nil,
                    windows: [],
                    observedAt: reference.addingTimeInterval(-3 * 3_600)
                )
            )
        ]

        for (label, quota) in snapshots {
            assertRenders(
                ProviderQuotaRow(quota: quota, now: reference),
                "a provider quota tile (\(label))",
                compactWidth: 132
            )
        }
    }

    func testProviderQuotaGridFillsBothCardsToTheSameBottomEdge() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let taller = ProviderQuota(provider: "claude", plan: "pro", observedAt: now)
        let shorter = ProviderQuota(provider: "codex", observedAt: now)

        // With 8 points of spacing, a 272-point grid gives each column 132 points.
        // Near the bottom center of each card its background must still be visible.
        let pair = try renderQuotaGrid([taller, shorter], now: now, size: .large)
        XCTAssertTrue(try isQuotaCardDrawn(in: pair, atX: 66))
        XCTAssertTrue(try isQuotaCardDrawn(in: pair, atX: 206))

        let odd = try renderQuotaGrid([taller, shorter, ProviderQuota(provider: "gemini")], now: now, size: .large)
        XCTAssertTrue(try isQuotaCardDrawn(in: odd, atX: 66))
        XCTAssertFalse(try isQuotaCardDrawn(in: odd, atX: 206))

        let accessible = try renderQuotaGrid([taller, shorter], now: now, size: .accessibility5)
        XCTAssertTrue(try isQuotaCardDrawn(in: accessible, atX: 136), "the card must span the grid")
        XCTAssertTrue(try isQuotaCardDrawn(in: accessible, atX: 206))
    }

    private func renderQuotaGrid(
        _ quotas: [ProviderQuota], now: Date, size: DynamicTypeSize
    ) throws -> CGImage {
        let renderer = ImageRenderer(
            content: ProviderQuotaGrid(quotas: quotas, now: now)
                .environment(\.dynamicTypeSize, size)
                .frame(width: 272)
        )
        renderer.scale = 1
        return try XCTUnwrap(renderer.cgImage)
    }

    private func isQuotaCardDrawn(in image: CGImage, atX x: Int) throws -> Bool {
        let sample = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: image.height - 3, width: 1, height: 1)))
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        return pixels[3] > 0
    }

    func testTheStatusAndUpdatedLinesRender() {
        assertRenders(
            FleetStatusRow(symbolName: "wifi.slash", messageKey: "fleet.status.unreachable"),
            "the status row"
        )
        for isLive in [true, false] {
            assertRenders(
                FleetUpdatedLine(lastUpdated: Date(timeIntervalSince1970: 1_700_000_000), isLive: isLive),
                "the updated line"
            )
        }
    }

    func testEveryDecisionFailureRenders() {
        let failures: [ControlPlaneModel.DecisionFailure] = [
            .tokenRejected, .accessDenied, .gateChanged, .commentRequired,
            .outcomeUnknown, .refused(nil), .refused("run_required")
        ]
        for failure in failures {
            assertRenders(GateFailureRow(failure: failure), "a decision failure (\(failure))")
        }
    }

    func testARunRowRendersForEveryOutcome() {
        for status in ["Running", "Completed", "Failed", "Canceled", "TimedOut", "ContinuedAsNew"] {
            let run = WorkflowRun(
                workflowId: "pr-synthetic-42",
                runId: "run-1",
                workflowType: "AWorkflowTypeWithANameLongEnoughToWrapAtLargeSizes",
                namespace: "fleet",
                status: status,
                prNumber: 42,
                repo: "example/a-repository-with-a-name-long-enough-to-wrap",
                phase: "implementation"
            )
            assertRenders(RunRow(run: run), "a run row (\(status))")
            let titled = WorkflowRun(
                workflowId: run.workflowId,
                runId: run.runId,
                workflowType: run.workflowType,
                namespace: run.namespace,
                status: status,
                prNumber: run.prNumber,
                repo: run.repo,
                phase: run.phase,
                title: "A workflow initiative title long enough to wrap cleanly onto two lines"
            )
            assertRenders(RunRow(run: titled), "a titled run row (\(status))")
        }
    }

    func testARunEventRowRenders() {
        let events = [
            WorkflowEvent(eventId: 1, eventType: "WorkflowStarted"),
            WorkflowEvent(
                eventId: 2,
                eventType: "ActivityFailed",
                timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                activityType: "DelegateToAgentActivity",
                agent: "builder",
                failureMessage: "A failure message long enough to wrap onto several lines at "
                    + "accessibility sizes, which is where a row is most likely to collapse."
            )
        ]
        for event in events {
            assertRenders(RunEventRow(event: event), "a run event (\(event.eventType))")
        }
    }

    func testEveryAgentActionStateRenders() {
        let states: [ControlPlaneModel.AgentActionState] = [
            .sending(.restart),
            .requested(.stop),
            .failed(.start, .tokenRejected),
            .failed(.cancelTask, .refused("the orchestrator's own words"))
        ]
        for state in states {
            assertRenders(AgentActionStateRow(state: state), "an agent action state")
        }
    }

    func testEveryLogStateRenders() {
        for state in [AgentLogModel.State.connecting, .following, .ended] {
            for isEmpty in [true, false] {
                assertRenders(AgentLogStateLine(state: state, isEmpty: isEmpty), "a log state")
            }
        }
    }

    func testEveryActionAndOutcomeHasItsOwnWords() {
        let titles = AgentAction.allCases.map(\.localizedTitle)
        XCTAssertEqual(Set(titles).count, AgentAction.allCases.count)
        for action in AgentAction.allCases {
            XCTAssertNotEqual(action.localizedTitle, action.titleKey)
        }

        let outcomes: [WorkflowRun.Outcome] = [.running, .completed, .failed, .canceled, .other("")]
        XCTAssertEqual(Set(outcomes.map(\.localizedLabel)).count, outcomes.count)
        XCTAssertEqual(Set(outcomes.map(\.symbolName)).count, outcomes.count)
        for outcome in outcomes {
            XCTAssertNotEqual(outcome.localizedLabel, outcome.labelKey)
        }
        XCTAssertEqual(WorkflowRun.Outcome.other("ContinuedAsNew").localizedLabel, "ContinuedAsNew")
    }

    func testARunRowRendersNestedAndWithAnOwnerElsewhere() throws {
        let driver = WorkflowRun(workflowId: "driver-1", runId: "r1", workflowType: "UweCarteBlancheWorkflow", namespace: "fleet")
        let started = WorkflowRun(
            workflowId: "pr-7", runId: "r2", workflowType: "UwePrImplementationWorkflow", namespace: "fleet",
            waiterWorkflowId: "driver-1"
        )
        let review = WorkflowRun(
            workflowId: "review-9", runId: "r3", workflowType: "ConsensusReviewWorkflow", namespace: "fleet",
            parentWorkflowId: "pr-7", parentRunId: "r2"
        )
        let placed = RunTree.arrange([review, driver, started])
        XCTAssertEqual(placed.map(\.depth), [0, 1, 2])
        for entry in placed {
            assertRenders(RunRow(run: entry.run, placement: entry), "a run row at depth \(entry.depth)")
        }
        XCTAssertNotNil(UIImage(systemName: RunRow.nestedSymbolName), "the elbow has no symbol")

        // The indent is for the eye; VoiceOver is told in words.
        XCTAssertTrue(RunRow.spokenLabel(for: started, placement: placed[1]).hasSuffix(". Started by the run above"))
        XCTAssertTrue(RunRow.spokenLabel(for: review, placement: placed[2]).hasSuffix(". Child of the run above"))
        XCTAssertEqual(RunRow.spokenLabel(for: driver, placement: placed[0]), RunRow.spokenLabel(for: driver))

        // The owner is not in this list: said in a line of its own, by its identifier.
        let alone = RunTree.arrange([started])
        XCTAssertEqual(alone[0].elsewhere?.workflowId, "driver-1")
        XCTAssertEqual(RunRow.ownerLine(for: try XCTUnwrap(alone[0].elsewhere)), "Started by driver-1")
        assertRenders(RunRow(run: started, placement: alone[0]), "a run row whose owner is elsewhere")
        XCTAssertTrue(RunRow.spokenLabel(for: started, placement: alone[0]).hasSuffix(". Started by driver-1"))

        let orphan = RunTree.arrange([review])
        XCTAssertEqual(RunRow.ownerLine(for: try XCTUnwrap(orphan[0].elsewhere)), "Child of pr-7")
    }

    func testARunRowSaysThePhaseWhileRunningAndTheOutcomeOnceClosed() {
        let running = WorkflowRun(
            workflowId: "w1",
            runId: "r1",
            workflowType: "T",
            namespace: "fleet",
            phase: "implementation"
        )
        XCTAssertEqual(RunRow.caption(for: running), "T · implementation")

        let failed = WorkflowRun(
            workflowId: "w1",
            runId: "r1",
            workflowType: "T",
            namespace: "fleet",
            status: "Failed",
            phase: "implementation"
        )
        XCTAssertEqual(RunRow.caption(for: failed), "T · Failed")
    }

    // MARK: - Wording

    func testEveryHealthStateHasItsOwnWordsAndSymbol() {
        let states: [AgentHealth] = [
            .down, .stale, .working, .idle, .stopped, .notProvisioned, .unknown("")
        ]
        for state in states {
            XCTAssertNotEqual(
                state.localizedLabel,
                state.labelKey,
                "\(state.labelKey) is missing from Localizable.xcstrings"
            )
        }
        // State is never carried by colour alone: the three that share a tint differ in shape.
        XCTAssertEqual(Set(states.map(\.symbolName)).count, states.count)
        XCTAssertEqual(Set(states.map(\.localizedLabel)).count, states.count)
    }

    func testAnUnrecognisedStatusIsShownAsTheOrchestratorSpelledIt() {
        XCTAssertEqual(AgentHealth.unknown("quarantined").localizedLabel, "quarantined")
    }

    func testARunIsDescribedByItsRepositoryAndReference() {
        XCTAssertEqual(
            RunSubject.text(for: gate.run),
            "example/a-repository-with-a-name-long-enough-to-wrap · PR #42"
        )

        let issueOnly = WorkflowRun(
            workflowId: "w1",
            runId: "r1",
            workflowType: "T",
            namespace: "fleet",
            issueNumber: 12345,
            repo: "example/project"
        )
        // An identifier, not a quantity: no grouping separator.
        XCTAssertEqual(RunSubject.text(for: issueOnly), "example/project · Issue #12345")

        let bare = WorkflowRun(workflowId: "w1", runId: "r1", workflowType: "T", namespace: "fleet")
        XCTAssertEqual(RunSubject.text(for: bare), "w1")
    }

    func testAGateIsHeadedByItsSignalWithACapital() {
        XCTAssertEqual(gate.heading, "Merge approval")
    }

    func testARowSpeaksAsOneSentence() {
        XCTAssertEqual(
            GateRow.spokenLabel(for: gate),
            "Merge approval. example/a-repository-with-a-name-long-enough-to-wrap · PR #42"
        )
        let titledGate = PendingGate(
            run: WorkflowRun(
                workflowId: "pr-synthetic-42",
                runId: "run-1",
                workflowType: "UwePrImplementationWorkflow",
                namespace: "fleet",
                prNumber: 42,
                repo: "example/project",
                phase: "merge-approval",
                gateRef: "gate-a",
                title: "Ship workflow titles"
            ),
            signal: gate.signal
        )
        XCTAssertEqual(
            GateRow.spokenLabel(for: titledGate),
            "Merge approval. Ship workflow titles. example/project · PR #42"
        )
        XCTAssertEqual(
            RunRow.spokenLabel(for: titledGate.run),
            "Ship workflow titles. example/project · PR #42. UwePrImplementationWorkflow · merge-approval"
        )
        let agent = FleetAgent(
            agentName: "builder",
            displayName: "Builder",
            currentTask: "Implement the change",
            effectiveStatus: "busy"
        )
        XCTAssertEqual(AgentRow.spokenLabel(for: agent), "Builder. Working. Implement the change")

        let reference = Date(timeIntervalSince1970: 1_700_000_000)
        let quota = ProviderQuota(
            provider: "claude",
            status: .ok,
            plan: "pro",
            windows: [
                ProviderQuotaWindow(
                    kind: "five_hour",
                    usedPercent: 29,
                    resetsAt: reference.addingTimeInterval(2 * 3_600 + 5 * 60)
                )
            ],
            observedAt: reference.addingTimeInterval(-12 * 60)
        )
        XCTAssertEqual(
            ProviderQuotaRow.spokenLabel(for: quota, now: reference),
            "Claude (pro). OK. 5-hour, 71% left, Refreshes in 2h 5m. as of 12m ago"
        )
    }
}
