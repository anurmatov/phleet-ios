import Foundation
import Observation

/// The fleet at a glance: who is up, what is waiting for a person, and the answer to give.
///
/// Two sources feed it. HTTPS reads are the source of truth and run on a timer; the live socket
/// only makes changes arrive sooner. That order is deliberate: the socket has to pass whatever
/// proxy sits in front of the orchestrator, and a control plane that goes blank when it does not
/// would be worse than one that is thirty seconds behind.
@MainActor
@Observable
final class ControlPlaneModel {

    /// How often the HTTPS reads repeat while the screen is in use.
    nonisolated static let refreshIntervalSeconds: Double = 30

    /// Why the fleet could not be read.
    enum Failure: Equatable, Sendable {
        /// The proxy in front of the orchestrator refused this device.
        case accessDenied
        /// Nothing answered.
        case unreachable
        /// Something answered, and it was not an orchestrator.
        case unexpectedAnswer
    }

    enum Status: Equatable, Sendable {
        /// Nothing has been read yet.
        case loading
        /// The last read succeeded. `isLive` says whether the socket is delivering as well.
        case current(isLive: Bool)
        /// The last read failed. Whatever was read before stays on screen.
        case failed(Failure)
    }

    /// Why a decision did not land.
    enum DecisionFailure: Equatable, Sendable {
        /// The orchestrator refused this phone's sign-in, even with a freshly minted token.
        case tokenRejected
        case accessDenied
        /// The gate is no longer the one that was on screen. Nothing was sent to the workflow.
        case gateChanged
        /// The button needs a comment.
        case commentRequired
        /// The request did not complete. It may or may not have reached the workflow, which is
        /// why this is not offered as a plain retry.
        case outcomeUnknown
        /// The orchestrator said no, in its own words when it gave any.
        case refused(String?)
    }

    enum DecisionState: Equatable, Sendable {
        case sending
        case failed(DecisionFailure)
    }

    /// State of a mid-flight `go-autonomous` signal sent for one running workflow.
    enum AutonomousState: Equatable, Sendable {
        case sending
        case requested
        case failed(ActionFailure)
    }

    /// Why something other than a gate decision did not land: an agent action, a cancelled run,
    /// a started workflow.
    enum ActionFailure: Equatable, Sendable {
        /// The orchestrator refused this phone's sign-in, even with a freshly minted token.
        case tokenRejected
        case accessDenied
        /// The request did not complete, so it may or may not have taken effect.
        case outcomeUnknown
        case refused(String?)

        static func from(_ error: Error) -> ActionFailure {
            switch error as? ControlAPIError {
            case .unauthorized?:
                return .tokenRejected
            case .accessDenied?:
                return .accessDenied
            case .gateChanged(let message)?:
                return .refused(message)
            case .refused(_, let message)?:
                return .refused(message)
            case .transport?, .decoding?, nil:
                return .outcomeUnknown
            }
        }
    }

    enum AgentActionState: Equatable, Sendable {
        case sending(AgentAction)
        /// The orchestrator accepted the request. The agent's state follows on a later read.
        case requested(AgentAction)
        case failed(AgentAction, ActionFailure)
    }

    enum HumanInputState: Equatable, Sendable {
        case loading
        case ready(HumanInputRequest)
        case unavailable
    }

    private(set) var humanInputStates: [String: HumanInputState] = [:]
    private var humanInputLoads: [String: UUID] = [:]

    func humanInput(for gate: PendingGate) -> HumanInputRequest? {
        guard isWaiting(gate), case .current = status,
              case .ready(let request)? = humanInputStates[gate.id] else { return nil }
        return request
    }

    /// The response belongs only to the snapshot that initiated this read, even if another
    /// screen loads the same workflow ID while it is in flight.
    func loadHumanInput(for gate: PendingGate) async {
        guard gate.isHumanInput, isWaiting(gate), case .current = status else { return }
        let load = UUID()
        humanInputLoads[gate.id] = load
        humanInputStates[gate.id] = .loading
        do {
            let events = try await api.exactRunHistory(connection, namespace: gate.run.namespace,
                                                       workflowId: gate.run.workflowId, runId: gate.run.runId)
            let request = try HumanInputRequest.from(history: events, gate: gate)
            guard !Task.isCancelled, humanInputLoads[gate.id] == load, isWaiting(gate) else { return }
            humanInputStates[gate.id] = .ready(request)
        } catch {
            guard !Task.isCancelled, humanInputLoads[gate.id] == load, isWaiting(gate) else { return }
            humanInputStates[gate.id] = .unavailable
        }
    }

    @discardableResult
    func answerHumanInput(gate: PendingGate, value: String, comment: String) async -> Bool {
        guard decisionStates[gate.id] != .sending,
              let request = humanInput(for: gate),
              let body = try? request.body(gate: gate, value: value, comment: comment) else { return false }
        return await send(body, gate: gate)
    }

    /// A push is an identity hint, never request content or permission to send.
    func gateForNotification(_ target: GateNotificationTarget) async -> PendingGate? {
        await refresh()
        guard case .current = status else { return nil }
        return gates.first { target.matches($0) }
    }

    /// The run a notification named, if it is still in progress. A closed run is not held here.
    func runningRunForNotification(_ target: RunNotificationTarget) async -> WorkflowRun? {
        await refresh()
        guard case .current = status else { return nil }
        return runs.first { target.matches($0) }
    }

    // MARK: - What led to a gate

    /// The last things that happened in a run that is waiting, for the gate screen.
    enum GateActivity: Equatable, Sendable {
        case loading
        case loaded([WorkflowEvent])
        /// The history could not be read. The decision is still offered: it never depended on it.
        case unavailable
    }

    private(set) var gateActivities: [String: GateActivity] = [:]

    func gateActivity(for gate: PendingGate) -> GateActivity? {
        gateActivities[gate.id]
    }

    /// Reads the exact run's history and keeps its newest entries worth reading.
    ///
    /// The run is named by its run identifier, never "the latest run of this workflow": what is
    /// shown beside a decision must be about the run the decision is sent to. A reload keeps what
    /// is on screen until the new read arrives.
    func loadGateActivity(for gate: PendingGate) async {
        guard !gate.run.runId.isEmpty else {
            gateActivities[gate.id] = .unavailable
            return
        }
        if gateActivities[gate.id] == nil {
            gateActivities[gate.id] = .loading
        }
        do {
            let events = try await api.exactRunHistory(
                connection,
                namespace: gate.run.namespace,
                workflowId: gate.run.workflowId,
                runId: gate.run.runId
            )
            guard !Task.isCancelled else { return }
            gateActivities[gate.id] = .loaded(GateActivityDigest.recent(from: events))
        } catch {
            guard !Task.isCancelled else { return }
            if case .loaded? = gateActivities[gate.id] { return }
            gateActivities[gate.id] = .unavailable
        }
    }

    // MARK: - Dependencies

    private let api: ControlAPIClient
    private let stream: ControlLiveStream
    private let connection: ControlConnection
    private let sleep: (Double) async -> Void
    private let now: () -> Date
    private let randomFraction: () -> Double

    // MARK: - Observable state

    private(set) var status: Status = .loading
    private(set) var lastUpdated: Date?

    private var agentsByName: [String: FleetAgent] = [:]
    private(set) var runs: [WorkflowRun] = []
    private(set) var registry: [String: [SignalDefinition]] = [:]
    private(set) var quotas: [ProviderQuota] = []

    /// Gates this device has answered and the orchestrator still lists.
    ///
    /// A workflow takes a moment to leave the phase it was waiting in. Without this the gate
    /// would sit on the list after its answer was accepted, inviting a second one.
    private(set) var answeredGateIds: Set<String> = []

    private(set) var decisionStates: [String: DecisionState] = [:]

    /// The last mid-flight `go-autonomous` request sent per run (`WorkflowRun.identity`).
    private(set) var autonomousStates: [String: AutonomousState] = [:]

    /// The last action sent to each agent, by agent name.
    private(set) var agentActionStates: [String: AgentActionState] = [:]

    private var refreshLoop: Task<Void, Never>?
    private var liveLoop: Task<Void, Never>?
    private var isLive = false

    init(
        api: ControlAPIClient,
        stream: ControlLiveStream,
        connection: ControlConnection,
        sleep: @escaping (Double) async -> Void = ControlPlaneModel.defaultSleep,
        now: @escaping () -> Date = Date.init,
        randomFraction: @escaping () -> Double = { Double.random(in: 0...1) }
    ) {
        self.api = api
        self.stream = stream
        self.connection = connection
        self.sleep = sleep
        self.now = now
        self.randomFraction = randomFraction
    }

    nonisolated static func defaultSleep(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    }

    // MARK: - Derived

    /// Runs that have reached execution, oldest first.
    var runningRuns: [WorkflowRun] {
        let date = now()
        return runs.filter { $0.isRunning && !$0.isScheduled(at: date) }.sorted {
            ($0.startTime ?? .distantFuture, $0.identity) < ($1.startTime ?? .distantFuture, $1.identity)
        }
    }

    /// Runs that have not reached execution, soonest first.
    var oneTimeRuns: [WorkflowRun] {
        scheduledRuns(at: now())
    }

    /// Redraw both lists at the fire times without waiting for the next fleet poll.
    var runScheduleDates: [Date] {
        let date = now()
        return [date] + scheduledRuns(at: date).compactMap(\.executionTime)
    }

    private func scheduledRuns(at date: Date) -> [WorkflowRun] {
        runs.filter { $0.isScheduled(at: date) }.sorted {
            ($0.executionTime ?? .distantFuture, $0.identity) < ($1.executionTime ?? .distantFuture, $1.identity)
        }
    }

    /// Every agent, the ones needing attention first.
    var agents: [FleetAgent] {
        agentsByName.values.sorted(by: FleetAgent.glanceOrder)
    }

    func agent(named name: String) -> FleetAgent? {
        agentsByName[name]
    }

    /// The runs waiting for a person that this device has not already answered.
    var gates: [PendingGate] {
        PendingGates.derive(runs: runs, registry: registry)
            .filter { !answeredGateIds.contains($0.id) }
    }

    /// Whether a gate that was on screen is still waiting.
    func isWaiting(_ gate: PendingGate) -> Bool {
        gates.contains { $0.id == gate.id && $0.run.workflowType == gate.run.workflowType }
    }

    func decisionState(for gate: PendingGate) -> DecisionState? {
        decisionStates[gate.id]
    }

    /// True when `run` is running and its workflow type registers the `go-autonomous` signal.
    func canGoAutonomous(_ run: WorkflowRun) -> Bool {
        PendingGates.goAutonomousSignal(for: run, in: registry) != nil
    }

    func autonomousState(for run: WorkflowRun) -> AutonomousState? {
        autonomousStates[run.identity]
    }

    // MARK: - Lifecycle

    /// Starts reading. Safe to call again while running.
    func start() {
        if refreshLoop == nil {
            refreshLoop = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    await self.refresh()
                    await self.sleep(Self.refreshIntervalSeconds)
                }
            }
        }
        if liveLoop == nil {
            liveLoop = Task { [weak self] in
                await self?.runLiveLoop()
            }
        }
    }

    /// Stops reading. What was read stays on screen.
    func stop() {
        refreshLoop?.cancel()
        refreshLoop = nil
        liveLoop?.cancel()
        liveLoop = nil
        setLive(false)
    }

    // MARK: - Reading

    /// Reads agents, runs and the signal registry once.
    ///
    /// Agents are **replaced**, not merged: an agent the orchestrator no longer lists is gone,
    /// and merging would keep it on screen forever.
    func refresh() async {
        do {
            let registry = try await api.signalRegistry(connection)
            let agents = try await api.agents(connection)
            let runs = try await api.workflows(connection)

            self.registry = registry
            self.agentsByName = Dictionary(
                agents.map { ($0.agentName, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            applyRuns(runs)
            lastUpdated = now()
            status = .current(isLive: isLive)
        } catch {
            // A read interrupted by `stop()` says nothing about the orchestrator, and must not
            // leave "unreachable" on screen for a fleet that was merely backgrounded.
            guard !Task.isCancelled else { return }
            status = .failed(Self.failure(for: error))
            return
        }

        // Best-effort read: run after fleet state is published so a slow or failing quota read
        // never blocks agents, runs, or gates, and never overwrites live frames arriving while
        // quotas are in flight.
        do {
            let quotas = try await api.providerQuotas(connection)
            guard !Task.isCancelled else { return }
            self.quotas = quotas
        } catch ControlAPIError.refused(status: 404, message: _) {
            guard !Task.isCancelled else { return }
            self.quotas = []
        } catch {
            // Keep prior snapshots on transient errors; status remains .current.
        }
    }

    /// Applies one live event.
    func apply(_ event: ControlLiveEvent) {
        switch event {
        case .frame(.agent(let agent)):
            agentsByName[agent.agentName] = agent
            setLive(true)
        case .frame(.workflows(let runs)):
            applyRuns(runs)
            setLive(true)
        case .undecodableFrame:
            break
        case .ended:
            setLive(false)
        }
    }

    private func applyRuns(_ runs: [WorkflowRun]) {
        self.runs = runs

        // An answered gate is forgotten once the orchestrator stops listing it — which also
        // bounds the set — and its failure state goes with it.
        let listed = Set(PendingGates.derive(runs: runs, registry: registry).map(\.id))
        answeredGateIds.formIntersection(listed)
        decisionStates = decisionStates.filter { listed.contains($0.key) }
        humanInputStates = humanInputStates.filter { listed.contains($0.key) }
        humanInputLoads = humanInputLoads.filter { listed.contains($0.key) }
        gateActivities = gateActivities.filter { listed.contains($0.key) }
    }

    private func setLive(_ live: Bool) {
        isLive = live
        if case .current = status {
            status = .current(isLive: live)
        }
    }

    private func runLiveLoop() async {
        var policy = ReconnectPolicy()
        while !Task.isCancelled {
            let openedAt = now()
            for await event in stream.frames(connection) {
                apply(event)
            }
            if Task.isCancelled { return }

            setLive(false)
            policy.recordConnectionEnded(connectedForSeconds: now().timeIntervalSince(openedAt))
            guard let delay = policy.nextDelay(randomFraction: randomFraction()) else { return }
            await sleep(delay)
        }
    }

    private static func failure(for error: Error) -> Failure {
        Failure.from(error)
    }

    // MARK: - Deciding

    /// Sends one answer to one gate.
    ///
    /// The request is built from the gate **as it was shown**. If the run has moved on, the
    /// orchestrator answers `409` and nothing reaches the workflow.
    @discardableResult
    func decide(gate: PendingGate, button: SignalButton, comment: String) async -> Bool {
        // Human input never uses registry button payloads (including on malformed new types).
        guard gate.signal.name != "request-input", !gate.isHumanInput,
              decisionStates[gate.id] != .sending else { return false }

        let body: SignalRequestBody
        do {
            body = try SignalRequest.body(gate: gate, button: button, comment: comment)
        } catch SignalRequestError.commentRequired {
            decisionStates[gate.id] = .failed(.commentRequired)
            return false
        } catch {
            decisionStates[gate.id] = .failed(.refused(nil))
            return false
        }

        return await send(body, gate: gate)
    }

    private func send(_ body: SignalRequestBody, gate: PendingGate) async -> Bool {
        decisionStates[gate.id] = .sending
        do {
            try await api.sendSignal(
                connection,
                namespace: gate.run.namespace,
                workflowId: gate.run.workflowId,
                body: body
            )
        } catch {
            let failure = Self.decisionFailure(for: error)
            decisionStates[gate.id] = .failed(failure)
            if failure == .gateChanged || failure == .outcomeUnknown {
                // Either the screen was stale or the outcome is unknown. Both are settled by
                // reading again, and reading drops the state above if the gate has gone.
                if gate.isHumanInput { humanInputStates[gate.id] = nil }
                await refresh()
                if gate.isHumanInput { await loadHumanInput(for: gate) }
            }
            return false
        }

        decisionStates[gate.id] = nil
        answeredGateIds.insert(gate.id)
        return true
    }

    func clearDecisionFailure(for gate: PendingGate) {
        if case .failed? = decisionStates[gate.id] {
            decisionStates[gate.id] = nil
        }
    }

    /// Sends the mid-flight `go-autonomous` signal to a running delivery workflow so its current
    /// and subsequent delivery approval gates resolve automatically without waiting on a human.
    @discardableResult
    func goAutonomous(_ run: WorkflowRun) async -> Bool {
        guard autonomousStates[run.identity] != .sending,
              let signal = PendingGates.goAutonomousSignal(for: run, in: registry) else {
            return false
        }

        let payload = signal.buttons.first?.payload ?? #"{"Autonomous":true}"#
        let body = SignalRequestBody(
            signalName: signal.name,
            workflowType: run.workflowType,
            payload: payload,
            runId: run.runId,
            expectedGateRef: nil
        )

        autonomousStates[run.identity] = .sending
        do {
            try await api.sendSignal(
                connection,
                namespace: run.namespace,
                workflowId: run.workflowId,
                body: body
            )
        } catch {
            let failure = ActionFailure.from(error)
            autonomousStates[run.identity] = .failed(failure)
            if failure == .outcomeUnknown {
                await refresh()
            }
            return false
        }

        autonomousStates[run.identity] = .requested
        for pending in PendingGates.derive(runs: [run], registry: registry)
            where !pending.isHumanInput {
            answeredGateIds.insert(pending.id)
        }
        await refresh()
        return true
    }

    // MARK: - Agent actions

    func agentActionState(for agentName: String) -> AgentActionState? {
        agentActionStates[agentName]
    }

    /// Sends one action to one agent.
    ///
    /// "Accepted" means the orchestrator took the request, not that the agent has changed: a
    /// restart takes a while to show. The fleet is read again straight away, and the agent's
    /// own state is what says whether it worked.
    ///
    /// `newSession` is the reprovision's own choice: start the agent without its earlier
    /// conversation. It is not sent with any other action.
    @discardableResult
    func perform(
        _ action: AgentAction,
        on agentName: String,
        newSession: Bool = false
    ) async -> Bool {
        if case .sending? = agentActionStates[agentName] { return false }

        agentActionStates[agentName] = .sending(action)
        do {
            try await api.performAgentAction(
                connection,
                agentName: agentName,
                action: action,
                newSession: action == .reprovision && newSession
            )
        } catch {
            let failure = ActionFailure.from(error)
            agentActionStates[agentName] = .failed(action, failure)
            if failure == .outcomeUnknown {
                await refresh()
            }
            return false
        }

        agentActionStates[agentName] = .requested(action)
        await refresh()
        return true
    }

    func clearAgentActionState(for agentName: String) {
        if case .sending? = agentActionStates[agentName] { return }
        agentActionStates[agentName] = nil
    }

    private static func decisionFailure(for error: Error) -> DecisionFailure {
        switch error as? ControlAPIError {
        case .unauthorized?:
            return .tokenRejected
        case .accessDenied?:
            return .accessDenied
        case .gateChanged?:
            return .gateChanged
        case .refused(_, let message)?:
            return .refused(message)
        case .transport?, .decoding?, nil:
            return .outcomeUnknown
        }
    }
}

extension ControlPlaneModel.Failure {

    /// Why a read failed, from what the client threw.
    static func from(_ error: Error) -> ControlPlaneModel.Failure {
        switch error as? ControlAPIError {
        case .accessDenied?:
            return .accessDenied
        case .transport?:
            return .unreachable
        case .decoding?, .unauthorized?, .gateChanged?, .refused?, nil:
            return .unexpectedAnswer
        }
    }
}

/// Which entries of a run's history are worth showing beside a decision.
enum GateActivityDigest {

    /// How many entries the gate screen shows.
    static let limit = 5

    /// The newest entries that say who did what, newest first.
    ///
    /// A run's history is mostly bookkeeping — timers, markers, tasks scheduled and started. What
    /// helps someone decide is what an agent produced, what failed and what was signalled, so
    /// those are kept when there are any. A history with none of them is shown as it is rather
    /// than as nothing.
    static func recent(from events: [WorkflowEvent], limit: Int = GateActivityDigest.limit) -> [WorkflowEvent] {
        let telling = events.filter(isTelling)
        let source = telling.isEmpty ? events : telling
        return Array(source.suffix(max(limit, 0)).reversed())
    }

    static func isTelling(_ event: WorkflowEvent) -> Bool {
        if event.isFailure { return true }
        if let signal = event.signalName, !signal.isEmpty { return true }
        if let agent = event.agent, !agent.isEmpty, event.detail != nil { return true }
        return false
    }
}
