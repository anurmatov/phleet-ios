import SwiftUI

/// One run: where it stands, what happened in it, and the one thing to do about it.
///
/// Opened with the run as it was tapped. While the run is in progress its current state is read
/// from the fleet model instead, so a phase change shows without leaving the screen; once it is
/// no longer listed as running, the snapshot is all there is and is shown as it was.
struct RunDetailView: View {

    let fleet: ControlPlaneModel
    let runs: RunsModel
    let snapshot: WorkflowRun

    @State private var isConfirmingAutonomous = false
    @State private var isConfirmingCancel = false
    @State private var isConfirmingTerminate = false
    @State private var isConfirmingRestart = false
    @Environment(\.confirmOwner) private var confirmOwner

    /// The live run while it is running, the snapshot otherwise.
    private var run: WorkflowRun {
        fleet.runs.first { $0.identity == snapshot.identity } ?? snapshot
    }

    /// A run that was running when tapped and is no longer listed has closed since.
    private var hasLeftTheRunningList: Bool {
        snapshot.isRunning && !fleet.runs.contains { $0.identity == snapshot.identity }
    }

    private var gate: PendingGate? {
        fleet.gates.first { $0.run.identity == snapshot.identity }
    }

    var body: some View {
        List {
            summarySection

            if let gate {
                Section {
                    NavigationLink(value: gate) {
                        Label {
                            Text(verbatim: gate.heading)
                        } icon: {
                            Image(systemName: "hand.raised")
                        }
                    }
                    .accessibilityIdentifier(AccessibilityIdentifier.runGate.identifier)
                } header: {
                    Text("run.gate.title")
                }
            }

            if run.isRunning && !hasLeftTheRunningList {
                if fleet.canGoAutonomous(run) {
                    autonomousSection
                }
                cancelSection
                terminateSection
            } else if !run.isRunning {
                restartSection
            }

            historySection
        }
        .navigationTitle(Text(verbatim: RunSubject.text(for: snapshot)))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            await runs.loadHistory(for: snapshot)
        }
        .task {
            await runs.loadHistory(for: snapshot)
        }
    }

    // MARK: - Sections

    private var summarySection: some View {
        Section {
            if let title = run.trimmedTitle {
                Text(verbatim: title)
                    .font(.headline)
                    .lineLimit(3)
            }

            Label {
                Text(verbatim: statusLabel)
                    .font(.headline)
            } icon: {
                Image(systemName: hasLeftTheRunningList ? "questionmark.circle" : run.outcome.symbolName)
                    .foregroundStyle(run.outcome.tint)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier(AccessibilityIdentifier.runStatus.identifier)
            .accessibilityLabel(
                AccessibilityIdentifier.runStatus.localizedLabel + ". " + statusLabel
            )

            fact("run.type", run.workflowType)
            if run.isRunning, let phase = run.phase, !phase.isEmpty {
                fact("gate.phase", phase)
            }
            if let startTime = run.startTime {
                LabeledContent {
                    Text(startTime, format: Self.momentFormat)
                } label: {
                    Text("run.started")
                }
            }
            if let closeTime = run.closeTime {
                LabeledContent {
                    Text(closeTime, format: Self.momentFormat)
                } label: {
                    Text("run.closed")
                }
            }
            fact("run.workflowId", run.workflowId)

            RunWebLinkRow(run: run)
        }
    }

    /// A date and a time in one piece of text, in the reader's own format.
    private static var momentFormat: Date.FormatStyle {
        Date.FormatStyle(date: .abbreviated, time: .shortened)
    }

    private var statusLabel: String {
        hasLeftTheRunningList
            ? String(localized: "run.outcome.noLongerRunning")
            : run.outcome.localizedLabel
    }

    @ViewBuilder
    private var autonomousSection: some View {
        let state = fleet.autonomousState(for: run)

        Section {
            if state == .requested {
                Label {
                    Text("run.autonomous.requested").font(.footnote)
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runAutonomousState.identifier)
            } else if isConfirmingAutonomous {
                Button {
                    Task {
                        guard await confirmOwner(String(localized: "confirmOwner.reason.autonomous")) else {
                            return
                        }
                        await fleet.goAutonomous(run)
                        isConfirmingAutonomous = false
                    }
                } label: {
                    Text("run.autonomous.confirm")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runAutonomousConfirm.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runAutonomousConfirm.localizedLabel)

                Button(role: .cancel) {
                    isConfirmingAutonomous = false
                } label: {
                    Text("run.autonomous.keep")
                        .frame(maxWidth: .infinity)
                }
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runAutonomousKeep.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runAutonomousKeep.localizedLabel)
            } else {
                Button {
                    isConfirmingAutonomous = true
                } label: {
                    Label {
                        Text("run.autonomous")
                    } icon: {
                        Image(systemName: "bolt.circle")
                    }
                }
                .accessibilityIdentifier(AccessibilityIdentifier.runAutonomous.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runAutonomous.localizedLabel)
            }

            if case .failed(let failure)? = state {
                Label {
                    ActionFailureText(failure: failure)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runAutonomousState.identifier)
            }
        } footer: {
            Text("run.autonomous.help")
        }
    }

    @ViewBuilder
    private var cancelSection: some View {
        let state = runs.cancelState(for: snapshot)

        Section {
            if state == .requested {
                Label {
                    Text("run.cancel.requested").font(.footnote)
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runCancelState.identifier)
            } else if isConfirmingCancel {
                Button(role: .destructive) {
                    Task {
                        guard await confirmOwner(String(localized: "confirmOwner.reason.run")) else {
                            return
                        }
                        await runs.cancel(snapshot)
                        isConfirmingCancel = false
                        await fleet.refresh()
                    }
                } label: {
                    Text("run.cancel.confirm")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runCancelConfirm.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runCancelConfirm.localizedLabel)

                Button(role: .cancel) {
                    isConfirmingCancel = false
                } label: {
                    Text("run.cancel.keep")
                        .frame(maxWidth: .infinity)
                }
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runCancelKeep.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runCancelKeep.localizedLabel)
            } else {
                Button(role: .destructive) {
                    isConfirmingCancel = true
                } label: {
                    Label {
                        Text("run.cancel")
                    } icon: {
                        Image(systemName: "xmark.circle")
                    }
                }
                .accessibilityIdentifier(AccessibilityIdentifier.runCancel.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runCancel.localizedLabel)
            }

            if case .failed(let failure)? = state {
                Label {
                    ActionFailureText(failure: failure)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runCancelState.identifier)
            }
        } footer: {
            Text("run.cancel.help")
        }
    }

    /// Stops the run at once. Its own section, under the cancel it is the last resort for: a
    /// cancel asks the workflow to wind down, and this does not ask.
    @ViewBuilder
    private var terminateSection: some View {
        let state = runs.terminateState(for: snapshot)

        Section {
            if state == .requested {
                Label {
                    Text("run.terminate.requested").font(.footnote)
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runTerminateState.identifier)
            } else if isConfirmingTerminate {
                Button(role: .destructive) {
                    Task {
                        guard await confirmOwner(String(localized: "confirmOwner.reason.run")) else {
                            return
                        }
                        await runs.terminate(snapshot)
                        isConfirmingTerminate = false
                        await fleet.refresh()
                    }
                } label: {
                    Text("run.terminate.confirm")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runTerminateConfirm.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runTerminateConfirm.localizedLabel)

                Button(role: .cancel) {
                    isConfirmingTerminate = false
                } label: {
                    Text("run.cancel.keep")
                        .frame(maxWidth: .infinity)
                }
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runTerminateKeep.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runTerminateKeep.localizedLabel)
            } else {
                Button(role: .destructive) {
                    isConfirmingTerminate = true
                } label: {
                    Label {
                        Text("run.terminate")
                    } icon: {
                        Image(systemName: "stop.circle")
                    }
                }
                .accessibilityIdentifier(AccessibilityIdentifier.runTerminate.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runTerminate.localizedLabel)
            }

            if case .failed(let failure)? = state {
                Label {
                    ActionFailureText(failure: failure)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runTerminateState.identifier)
            }
        } footer: {
            Text("run.terminate.help")
        }
    }

    /// Starts a new run like this one, once this one has closed. Two taps: a run is work, and
    /// some of it reaches other people.
    @ViewBuilder
    private var restartSection: some View {
        let state = runs.restartState(for: snapshot)

        Section {
            if case .restarted(let workflowId)? = state {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("run.restart.started").font(.footnote)
                        Text(verbatim: workflowId)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runRestartState.identifier)
            } else if isConfirmingRestart {
                Button {
                    Task {
                        await runs.restart(snapshot)
                        isConfirmingRestart = false
                        await fleet.refresh()
                    }
                } label: {
                    Text("run.restart.confirm")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runRestartConfirm.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runRestartConfirm.localizedLabel)

                Button(role: .cancel) {
                    isConfirmingRestart = false
                } label: {
                    Text("run.restart.keep")
                        .frame(maxWidth: .infinity)
                }
                .disabled(state == .sending)
                .accessibilityIdentifier(AccessibilityIdentifier.runRestartKeep.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runRestartKeep.localizedLabel)
            } else {
                Button {
                    isConfirmingRestart = true
                } label: {
                    Label {
                        Text("run.restart")
                    } icon: {
                        Image(systemName: "arrow.clockwise.circle")
                    }
                }
                .accessibilityIdentifier(AccessibilityIdentifier.runRestart.identifier)
                .accessibilityLabel(AccessibilityIdentifier.runRestart.localizedLabel)
            }

            if case .failed(let failure)? = state {
                Label {
                    ActionFailureText(failure: failure)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(AccessibilityIdentifier.runRestartState.identifier)
            }
        } footer: {
            Text("run.restart.help")
        }
    }

    @ViewBuilder
    private var historySection: some View {
        Section {
            switch runs.history(for: snapshot) {
            case .loaded(let events)?:
                if events.isEmpty {
                    Text("run.history.empty")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(events) { event in
                        if EventValueRequest.fields(for: event).isEmpty {
                            RunEventRow(event: event)
                        } else {
                            // The row stays a preview. Its values are read in full on the event's
                            // own screen, from this run, once that screen is opened.
                            NavigationLink(value: RunEventRoute(run: snapshot, event: event)) {
                                RunEventRow(event: event)
                            }
                            .accessibilityHint(Text("run.event.readFull.hint"))
                        }
                    }
                }
            case .failed?:
                Label {
                    Text("run.history.failed").font(.footnote)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .accessibilityElement(children: .combine)
            case .loading?, nil:
                ProgressView()
            }
        } header: {
            Text("run.history.title")
        }
    }

    private func fact(_ titleKey: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent {
            Text(verbatim: value)
        } label: {
            Text(titleKey)
        }
    }
}

/// One entry in a run's history.
struct RunEventRow: View {

    let event: WorkflowEvent

    /// How much of a preview a row shows. Enough to tell one event from the next; the event's
    /// own screen has the value.
    static let previewLines = 3

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: event.isFailure ? "exclamationmark.triangle" : "circle.fill")
                .imageScale(.small)
                .foregroundStyle(event.isFailure ? Color.red : Color.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: event.title)
                    .font(.subheadline)

                if let subject = event.subject {
                    Text(verbatim: subject)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let detail = event.detail {
                    Text(verbatim: detail)
                        .font(.footnote)
                        .lineLimit(Self.previewLines)
                        .textSelection(.enabled)
                }
                if let timestamp = event.timestamp {
                    Text(timestamp, style: .time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(AccessibilityIdentifier.runEvent.identifier)
    }
}

/// Rows that open the run's pull request and its issue in the browser, each when the run has
/// one. Nothing when it has neither.
struct RunWebLinkRow: View {

    let run: WorkflowRun

    var body: some View {
        let targets = RunLinks.targets(for: run)
        ForEach(Array(targets.enumerated()), id: \.offset) { index, target in
            Link(destination: target.url) {
                Label {
                    Text(verbatim: Self.title(for: target))
                } icon: {
                    Image(systemName: Self.symbolName(for: target.kind))
                }
            }
            // The first is the page a run is most about, and keeps the name it always had.
            .accessibilityIdentifier(
                (index == 0 ? AccessibilityIdentifier.runWebLink : AccessibilityIdentifier.runSecondWebLink).identifier
            )
        }
    }

    static func symbolName(for kind: RunLinks.Target.Kind) -> String {
        switch kind {
        case .pullRequest: return "arrow.triangle.pull"
        case .issue: return "circle.circle"
        }
    }

    /// The number is an identifier, not a quantity: it is written as text, never grouped.
    static func title(for target: RunLinks.Target) -> String {
        switch target.kind {
        case .pullRequest: return String(localized: "run.open.pullRequest \(String(target.number))")
        case .issue: return String(localized: "run.open.issue \(String(target.number))")
        }
    }
}
