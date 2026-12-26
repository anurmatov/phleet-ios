import Foundation

/// How one agent is doing, reduced to what a glance needs.
///
/// Derived from the orchestrator's `effectiveStatus`, which already folds heartbeat age into the
/// reported status. An unrecognised value is kept rather than guessed at: a status this build
/// has never heard of is shown as itself, never coloured as healthy.
enum AgentHealth: Equatable, Sendable {
    /// No heartbeat for long enough that the orchestrator calls it dead.
    case down
    /// Heartbeats are late.
    case stale
    /// Up, with a task in hand.
    case working
    /// Up, with nothing in hand.
    case idle
    /// Deliberately not running.
    case stopped
    /// Configured, never provisioned.
    case notProvisioned
    case unknown(String)

    /// Lower sorts first: what needs a person comes before what does not.
    var sortRank: Int {
        switch self {
        case .down: return 0
        case .stale: return 1
        case .working: return 2
        case .idle: return 3
        case .unknown: return 4
        case .stopped: return 5
        case .notProvisioned: return 6
        }
    }

    /// Whether this state is one a person should be drawn to.
    var needsAttention: Bool {
        switch self {
        case .down, .stale: return true
        case .working, .idle, .stopped, .notProvisioned, .unknown: return false
        }
    }

    static func derive(effectiveStatus: String?, currentTask: String?) -> AgentHealth {
        let status = (effectiveStatus ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch status.lowercased() {
        case "dead":
            return .down
        case "stale":
            return .stale
        case "active", "busy", "idle", "healthy":
            let task = (currentTask ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return task.isEmpty ? .idle : .working
        case "offline", "stopped":
            return .stopped
        case "not_provisioned":
            return .notProvisioned
        default:
            return .unknown(status)
        }
    }
}

/// One agent, as the orchestrator reports it.
///
/// Decoding is deliberately forgiving. Only the name is required; every other field is read if
/// it is there and well-formed and left empty otherwise, so a field this build does not
/// understand — or one a newer orchestrator reshaped — costs that one field, not the agent.
struct FleetAgent: Equatable, Sendable, Identifiable {
    let agentName: String
    let displayName: String?
    let model: String?
    let role: String?
    let currentTask: String?
    let effectiveStatus: String?
    let lastSeen: Date?
    let version: String?
    let queuedCount: Int
    let priorityQueuedCount: Int
    let backgroundTaskCount: Int
    let avatarVersion: String?

    var id: String { agentName }

    var health: AgentHealth {
        AgentHealth.derive(effectiveStatus: effectiveStatus, currentTask: currentTask)
    }

    /// The display name when there is one, the agent name otherwise.
    var title: String {
        guard let displayName,
              !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return agentName }
        return displayName
    }

    /// The task in hand, or `nil` when there is none worth showing.
    var taskSummary: String? {
        guard let task = currentTask?.trimmingCharacters(in: .whitespacesAndNewlines),
              !task.isEmpty
        else { return nil }
        return task
    }

    init(
        agentName: String,
        displayName: String? = nil,
        model: String? = nil,
        role: String? = nil,
        currentTask: String? = nil,
        effectiveStatus: String? = nil,
        lastSeen: Date? = nil,
        version: String? = nil,
        queuedCount: Int = 0,
        priorityQueuedCount: Int = 0,
        backgroundTaskCount: Int = 0,
        avatarVersion: String? = nil
    ) {
        self.agentName = agentName
        self.displayName = displayName
        self.model = model
        self.role = role
        self.currentTask = currentTask
        self.effectiveStatus = effectiveStatus
        self.lastSeen = lastSeen
        self.version = version
        self.queuedCount = queuedCount
        self.priorityQueuedCount = priorityQueuedCount
        self.backgroundTaskCount = backgroundTaskCount
        self.avatarVersion = avatarVersion
    }

    /// Attention first, then by name. Stable for equal names because the name is the identity.
    static func glanceOrder(_ lhs: FleetAgent, _ rhs: FleetAgent) -> Bool {
        let left = lhs.health.sortRank
        let right = rhs.health.sortRank
        if left != right { return left < right }
        let byTitle = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
        if byTitle != .orderedSame { return byTitle == .orderedAscending }
        return lhs.agentName < rhs.agentName
    }
}

extension FleetAgent: Decodable {

    private enum CodingKeys: String, CodingKey {
        case agentName, displayName, model, role, currentTask, effectiveStatus, lastSeen
        case version, queuedCount, priorityQueuedCount, backgroundTasks, avatarVersion
    }

    /// Present only to be counted; nothing inside a background task is read.
    private struct Ignored: Decodable {
        init(from decoder: Decoder) throws {}
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .agentName)
        guard !name.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .agentName,
                in: container,
                debugDescription: "an agent needs a name"
            )
        }

        self.init(
            agentName: name,
            displayName: container.lenient(String.self, .displayName),
            model: container.lenient(String.self, .model),
            role: container.lenient(String.self, .role),
            currentTask: container.lenient(String.self, .currentTask),
            effectiveStatus: container.lenient(String.self, .effectiveStatus),
            lastSeen: container.lenient(String.self, .lastSeen).flatMap(ControlTimestamp.parse),
            version: container.lenient(String.self, .version),
            queuedCount: container.lenient(Int.self, .queuedCount) ?? 0,
            priorityQueuedCount: container.lenient(Int.self, .priorityQueuedCount) ?? 0,
            backgroundTaskCount: container.lenient([Ignored].self, .backgroundTasks)?.count ?? 0,
            avatarVersion: container.lenient(String.self, .avatarVersion)
        )
    }
}

/// One workflow run, as the orchestrator lists it.
///
/// The five identity fields are required, because a decision is addressed to exactly one run and
/// a run this build cannot address is not one it should offer a decision on. Everything else is
/// read leniently.
struct WorkflowRun: Hashable, Sendable {
    let workflowId: String
    let runId: String
    let workflowType: String
    let namespace: String
    let status: String
    let startTime: Date?
    let executionTime: Date?
    let closeTime: Date?
    let issueNumber: Int?
    let prNumber: Int?
    let repo: String?
    let phase: String?
    let gateRef: String?
    /// The run that started this one as a child workflow. `nil` for a run that stands alone, and
    /// from an orchestrator older than the field.
    let parentWorkflowId: String?
    let parentRunId: String?
    /// The run that waits for this one: a driver that started it without being its parent.
    let waiterWorkflowId: String?
    /// Optional short initiative title (stored in Temporal Memo by newer orchestrators).
    let title: String?

    /// The short initiative title when non-blank, `nil` otherwise.
    var trimmedTitle: String? {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty
        else { return nil }
        return title
    }

    /// The orchestrator's own spelling. Compared exactly, as the dashboard does.
    static let runningStatus = "Running"

    var isRunning: Bool { status == Self.runningStatus }

    /// A delayed run is listed as Running by Temporal before its first execution.
    func isScheduled(at now: Date) -> Bool {
        guard isRunning, let startTime, let executionTime else { return false }
        return executionTime > startTime && executionTime > now
    }

    /// One run, however many lists it appears in.
    var identity: String { namespace + "\u{1F}" + workflowId + "\u{1F}" + runId }

    /// How a run ended, reduced to what a list needs to show.
    enum Outcome: Equatable, Sendable {
        case running
        case completed
        /// Failed, timed out or was terminated: it stopped without finishing.
        case failed
        case canceled
        case other(String)
    }

    var outcome: Outcome {
        switch status {
        case Self.runningStatus: return .running
        case "Completed": return .completed
        case "Failed", "TimedOut", "Terminated": return .failed
        case "Canceled": return .canceled
        default: return .other(status)
        }
    }

    init(
        workflowId: String,
        runId: String,
        workflowType: String,
        namespace: String,
        status: String = WorkflowRun.runningStatus,
        startTime: Date? = nil,
        executionTime: Date? = nil,
        closeTime: Date? = nil,
        issueNumber: Int? = nil,
        prNumber: Int? = nil,
        repo: String? = nil,
        phase: String? = nil,
        gateRef: String? = nil,
        parentWorkflowId: String? = nil,
        parentRunId: String? = nil,
        waiterWorkflowId: String? = nil,
        title: String? = nil
    ) {
        self.workflowId = workflowId
        self.runId = runId
        self.workflowType = workflowType
        self.namespace = namespace
        self.status = status
        self.startTime = startTime
        self.executionTime = executionTime
        self.closeTime = closeTime
        self.issueNumber = issueNumber
        self.prNumber = prNumber
        self.repo = repo
        self.phase = phase
        self.gateRef = gateRef
        self.parentWorkflowId = parentWorkflowId
        self.parentRunId = parentRunId
        self.waiterWorkflowId = waiterWorkflowId
        self.title = title
    }
}

extension WorkflowRun: Decodable {

    private enum CodingKeys: String, CodingKey {
        case workflowId, runId, workflowType, namespace, status, startTime, executionTime, closeTime
        case issueNumber, prNumber, repo, phase, gateRef
        case parentWorkflowId, parentRunId, waiterWorkflowId, title
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            workflowId: try container.decode(String.self, forKey: .workflowId),
            runId: try container.decode(String.self, forKey: .runId),
            workflowType: try container.decode(String.self, forKey: .workflowType),
            namespace: try container.decode(String.self, forKey: .namespace),
            status: try container.decode(String.self, forKey: .status),
            startTime: container.lenient(String.self, .startTime)
                .flatMap(ControlTimestamp.parse),
            executionTime: container.lenient(String.self, .executionTime)
                .flatMap(ControlTimestamp.parse),
            closeTime: container.lenient(String.self, .closeTime)
                .flatMap(ControlTimestamp.parse),
            issueNumber: container.lenient(Int.self, .issueNumber),
            prNumber: container.lenient(Int.self, .prNumber),
            repo: container.lenient(String.self, .repo),
            phase: container.lenient(String.self, .phase),
            gateRef: container.lenient(String.self, .gateRef),
            parentWorkflowId: container.lenient(String.self, .parentWorkflowId),
            parentRunId: container.lenient(String.self, .parentRunId),
            waiterWorkflowId: container.lenient(String.self, .waiterWorkflowId),
            title: container.lenient(String.self, .title)
        )
    }
}

/// One answer a person can give at a gate.
struct SignalButton: Hashable, Sendable {
    let label: String
    /// A JSON object, as text. Sent as given unless a comment is merged into it.
    let payload: String
    let requiresComment: Bool

    init(label: String, payload: String, requiresComment: Bool = false) {
        self.label = label
        self.payload = payload
        self.requiresComment = requiresComment
    }
}

extension SignalButton: Decodable {

    private enum CodingKeys: String, CodingKey {
        case label, payload, requiresComment
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            label: try container.decode(String.self, forKey: .label),
            payload: try container.decode(String.self, forKey: .payload),
            requiresComment: container.lenient(Bool.self, .requiresComment) ?? false
        )
    }
}

/// A signal a workflow type accepts, and the phases in which it is waiting for one.
struct SignalDefinition: Hashable, Sendable {
    let name: String
    let label: String
    let buttons: [SignalButton]
    /// `nil` means the orchestrator does not say when this signal is expected.
    let validPhases: [String]?

    init(name: String, label: String, buttons: [SignalButton], validPhases: [String]? = nil) {
        self.name = name
        self.label = label
        self.buttons = buttons
        self.validPhases = validPhases
    }
}

extension SignalDefinition: Decodable {

    private enum CodingKeys: String, CodingKey {
        case name, label, buttons, validPhases
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let name = try container.decode(String.self, forKey: .name)
        self.init(
            name: name,
            label: container.lenient(String.self, .label) ?? name,
            buttons: try container.decode(LossyList<SignalButton>.self, forKey: .buttons).items,
            validPhases: container.lenient([String].self, .validPhases)
        )
    }
}

/// A list that keeps every element it can read and drops the ones it cannot.
///
/// One agent with a malformed field must not blank the whole fleet, and one workflow this build
/// cannot address must not hide the gates on every other.
struct LossyList<Element: Decodable>: Decodable {

    let items: [Element]
    /// How many elements were dropped. Zero in the ordinary case; kept so a test can say so.
    let droppedCount: Int

    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }

    init(from decoder: Decoder) throws {
        var container = try decoder.unkeyedContainer()
        var items: [Element] = []
        var dropped = 0
        while !container.isAtEnd {
            if let item = try? container.decode(Element.self) {
                items.append(item)
            } else {
                // A failed decode does not advance the container, so the element is consumed
                // explicitly — otherwise this loop never ends.
                _ = try container.decode(Skipped.self)
                dropped += 1
            }
        }
        self.items = items
        self.droppedCount = dropped
    }
}

extension KeyedDecodingContainer {

    /// A field that is absent, null, or of the wrong shape reads as `nil` rather than failing
    /// the value it belongs to.
    func lenient<Value: Decodable>(_ type: Value.Type, _ key: Key) -> Value? {
        try? decodeIfPresent(type, forKey: key)
    }
}

/// Reads the orchestrator's timestamps.
///
/// They carry seven fractional digits and a numeric offset. The fraction is split off and added
/// back by hand, so the parse does not depend on how many digits a formatter happens to accept.
enum ControlTimestamp {

    static func parse(_ raw: String) -> Date? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var fraction: Double = 0

        if let dot = text.firstIndex(of: ".") {
            let digitsStart = text.index(after: dot)
            let digitsEnd = text[digitsStart...].firstIndex { !("0"..."9").contains($0) }
                ?? text.endIndex
            let digits = text[digitsStart..<digitsEnd]
            guard !digits.isEmpty, let value = Double("0." + String(digits)) else { return nil }
            fraction = value
            text.removeSubrange(dot..<digitsEnd)
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let whole = formatter.date(from: text) else { return nil }
        return whole.addingTimeInterval(fraction)
    }
}

// MARK: - Actions, history and starting

/// What can be done to an agent from here.
///
/// The raw value is the last path segment of the orchestrator's route.
enum AgentAction: String, CaseIterable, Sendable {
    /// Ask the agent to drop the task it has in hand. The agent stays up.
    case cancelTask = "cancel"
    case restart
    case stop
    case start
    /// Recreate the agent's container from its stored configuration. What a changed model,
    /// instruction or harness setting waits for.
    case reprovision
}

/// One entry in a run's history, as the orchestrator summarises it.
struct WorkflowEvent: Hashable, Sendable, Identifiable {
    let eventId: Int
    let eventType: String
    let timestamp: Date?
    let activityType: String?
    let agent: String?
    let inputSummary: String?
    let outputSummary: String?
    let signalName: String?
    let failureMessage: String?

    var id: Int { eventId }

    /// Whether this entry records something going wrong.
    var isFailure: Bool {
        if let failureMessage, !failureMessage.isEmpty { return true }
        return eventType.hasSuffix("Failed") || eventType.hasSuffix("TimedOut")
    }

    init(
        eventId: Int,
        eventType: String,
        timestamp: Date? = nil,
        activityType: String? = nil,
        agent: String? = nil,
        inputSummary: String? = nil,
        outputSummary: String? = nil,
        signalName: String? = nil,
        failureMessage: String? = nil
    ) {
        self.eventId = eventId
        self.eventType = eventType
        self.timestamp = timestamp
        self.activityType = activityType
        self.agent = agent
        self.inputSummary = inputSummary
        self.outputSummary = outputSummary
        self.signalName = signalName
        self.failureMessage = failureMessage
    }
}

extension WorkflowEvent: Decodable {

    private enum CodingKeys: String, CodingKey {
        case eventId, eventType, timestamp, activityType, agent
        case inputSummary, outputSummary, signalName, failureMessage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            eventId: try container.decode(Int.self, forKey: .eventId),
            eventType: try container.decode(String.self, forKey: .eventType),
            timestamp: container.lenient(String.self, .timestamp).flatMap(ControlTimestamp.parse),
            activityType: container.lenient(String.self, .activityType),
            agent: container.lenient(String.self, .agent),
            inputSummary: container.lenient(String.self, .inputSummary),
            outputSummary: container.lenient(String.self, .outputSummary),
            signalName: container.lenient(String.self, .signalName),
            failureMessage: container.lenient(String.self, .failureMessage)
        )
    }
}

/// A workflow that can be started, and the inputs it asks for.
struct WorkflowType: Hashable, Sendable, Identifiable {
    let name: String
    let description: String?
    let namespace: String
    let taskQueue: String?
    let fields: [WorkflowInputField]

    var id: String { namespace + "\u{1F}" + name }

    init(
        name: String,
        description: String? = nil,
        namespace: String,
        taskQueue: String? = nil,
        fields: [WorkflowInputField] = []
    ) {
        self.name = name
        self.description = description
        self.namespace = namespace
        self.taskQueue = taskQueue
        self.fields = fields
    }
}

extension WorkflowType: Decodable {

    private enum CodingKeys: String, CodingKey {
        case name, description, namespace, taskQueue, inputSchema
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try container.decode(String.self, forKey: .name),
            description: container.lenient(String.self, .description),
            namespace: try container.decode(String.self, forKey: .namespace),
            taskQueue: container.lenient(String.self, .taskQueue),
            fields: WorkflowInputField.fields(
                fromSchema: container.lenient(String.self, .inputSchema)
            )
        )
    }
}

/// One input a workflow type asks for.
struct WorkflowInputField: Hashable, Sendable, Identifiable {

    enum Kind: String, Hashable, Sendable {
        case text
        case number
        case toggle
    }

    let name: String
    let kind: Kind
    let isRequired: Bool
    let help: String?

    var id: String { name }

    /// Reads the fields out of a JSON Schema, as text.
    ///
    /// Only what a phone form can honestly offer: top-level properties that are strings, numbers
    /// or booleans, in name order. A property of any other shape — an array, a nested object —
    /// is left out rather than rendered as a text box that could only produce the wrong type.
    /// A schema that cannot be read yields no fields, which starts the workflow with no input.
    static func fields(fromSchema schema: String?) -> [WorkflowInputField] {
        guard
            let schema,
            let data = schema.data(using: .utf8),
            let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let properties = root["properties"] as? [String: Any]
        else { return [] }

        let required = Set(root["required"] as? [String] ?? [])
        return properties.keys.sorted().compactMap { name in
            guard let property = properties[name] as? [String: Any] else { return nil }
            let kind: Kind
            switch property["type"] as? String {
            case "string"?: kind = .text
            case "integer"?, "number"?: kind = .number
            case "boolean"?: kind = .toggle
            default: return nil
            }
            return WorkflowInputField(
                name: name,
                kind: kind,
                isRequired: required.contains(name),
                help: property["description"] as? String
            )
        }
    }
}

/// A JSON value a workflow input can take.
enum WorkflowInputValue: Equatable, Sendable, Encodable {
    case text(String)
    case integer(Int)
    case number(Double)
    case toggle(Bool)

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .text(let value): try container.encode(value)
        case .integer(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .toggle(let value): try container.encode(value)
        }
    }
}

/// The body of `POST /api/workflows/start`.
struct StartWorkflowBody: Equatable, Sendable, Encodable {
    let workflowType: String
    let namespace: String
    let taskQueue: String?
    let input: [String: WorkflowInputValue]
    let title: String?

    init(
        workflowType: String,
        namespace: String,
        taskQueue: String?,
        input: [String: WorkflowInputValue],
        title: String? = nil
    ) {
        self.workflowType = workflowType
        self.namespace = namespace
        self.taskQueue = taskQueue
        self.input = input
        self.title = title
    }
}

/// Why a start request could not be built.
enum StartWorkflowError: Error, Equatable, Sendable {
    /// A required input was left empty.
    case missingRequired(String)
    /// A number input holds something that is not a number.
    case notANumber(String)
}

enum StartWorkflow {

    /// Builds the request from what was typed.
    ///
    /// An optional input or title left empty is **omitted**, not sent as an empty string: a
    /// workflow that tests "was this given" must not be told yes, and older servers see the
    /// exact same payload when no title is set.
    static func body(
        type: WorkflowType,
        text: [String: String],
        toggles: [String: Bool],
        title: String = ""
    ) throws -> StartWorkflowBody {
        var input: [String: WorkflowInputValue] = [:]

        for field in type.fields {
            switch field.kind {
            case .toggle:
                input[field.name] = .toggle(toggles[field.name] ?? false)

            case .text, .number:
                let typed = (text[field.name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if typed.isEmpty {
                    if field.isRequired { throw StartWorkflowError.missingRequired(field.name) }
                    continue
                }
                if field.kind == .text {
                    input[field.name] = .text(typed)
                } else if let whole = Int(typed) {
                    input[field.name] = .integer(whole)
                } else if let fractional = Double(typed), fractional.isFinite {
                    input[field.name] = .number(fractional)
                } else {
                    throw StartWorkflowError.notANumber(field.name)
                }
            }
        }

        let normalizedTitle: String? = {
            let cleaned = title
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            return cleaned.isEmpty ? nil : cleaned
        }()

        return StartWorkflowBody(
            workflowType: type.name,
            namespace: type.namespace,
            taskQueue: type.taskQueue,
            input: input,
            title: normalizedTitle
        )
    }
}

// MARK: - Restarting a run

/// What `POST /api/workflows/{namespace}/restart/{workflowId}` started.
struct RestartedRun: Equatable, Sendable, Decodable {
    let newWorkflowId: String
    let newRunId: String?
}

// MARK: - Schedules

/// What can be done to a schedule from here.
///
/// The raw value is the path segment the orchestrator's route takes.
enum ScheduleAction: String, CaseIterable, Sendable {
    case pause
    case unpause
    /// Start one run now, outside the schedule's own timing.
    case trigger
}

/// One schedule, as `GET /api/schedules` lists it.
///
/// A schedule is addressed by its namespace and identifier, so those two are required. Everything
/// else is read leniently, like an agent's fields.
struct FleetSchedule: Hashable, Sendable, Identifiable {
    let scheduleId: String
    let namespace: String
    let workflowType: String?
    let cronExpression: String?
    let isPaused: Bool
    let note: String?

    var id: String { namespace + "\u{1F}" + scheduleId }

    init(
        scheduleId: String,
        namespace: String,
        workflowType: String? = nil,
        cronExpression: String? = nil,
        isPaused: Bool = false,
        note: String? = nil
    ) {
        self.scheduleId = scheduleId
        self.namespace = namespace
        self.workflowType = workflowType
        self.cronExpression = cronExpression
        self.isPaused = isPaused
        self.note = note
    }
}

extension FleetSchedule: Decodable {

    private enum CodingKeys: String, CodingKey {
        case scheduleId, namespace, workflowType, cronExpression, paused, memo
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let scheduleId = try container.decode(String.self, forKey: .scheduleId)
        let namespace = try container.decode(String.self, forKey: .namespace)
        guard !scheduleId.isEmpty, !namespace.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .scheduleId,
                in: container,
                debugDescription: "a schedule needs an identifier and a namespace"
            )
        }
        self.init(
            scheduleId: scheduleId,
            namespace: namespace,
            workflowType: container.lenient(String.self, .workflowType),
            cronExpression: container.lenient(String.self, .cronExpression),
            isPaused: container.lenient(Bool.self, .paused) ?? false,
            note: container.lenient(String.self, .memo)
        )
    }
}

// MARK: - Memory

/// One hit of `GET /api/memory/search`.
struct MemorySearchResult: Hashable, Sendable, Identifiable {
    let id: String
    let title: String
    let project: String?
    let type: String?
    let tags: [String]
    let snippet: String?

    init(
        id: String,
        title: String,
        project: String? = nil,
        type: String? = nil,
        tags: [String] = [],
        snippet: String? = nil
    ) {
        self.id = id
        self.title = title
        self.project = project
        self.type = type
        self.tags = tags
        self.snippet = snippet
    }
}

extension MemorySearchResult: Decodable {

    private enum CodingKeys: String, CodingKey {
        case id, title, project, type, tags, snippet
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let title = container.lenient(String.self, .title)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(
            id: id,
            // A memory with no title is still one that can be opened, under its identifier.
            title: title.isEmpty ? id : title,
            project: container.lenient(String.self, .project),
            type: container.lenient(String.self, .type),
            tags: container.lenient([String].self, .tags) ?? [],
            snippet: container.lenient(String.self, .snippet)
        )
    }
}

/// One memory in full, as `GET /api/memory/{id}` returns it.
struct MemoryDocument: Equatable, Sendable {
    let id: String
    let title: String
    let content: String
    let project: String?
    let type: String?
    let agent: String?
    let tags: [String]

    init(
        id: String,
        title: String,
        content: String,
        project: String? = nil,
        type: String? = nil,
        agent: String? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.project = project
        self.type = type
        self.agent = agent
        self.tags = tags
    }
}

extension MemoryDocument: Decodable {

    private enum CodingKeys: String, CodingKey {
        case id, title, content, project, type, agent, tags
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let title = container.lenient(String.self, .title)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.init(
            id: id,
            title: title.isEmpty ? id : title,
            content: try container.decode(String.self, forKey: .content),
            project: container.lenient(String.self, .project),
            type: container.lenient(String.self, .type),
            agent: container.lenient(String.self, .agent),
            tags: container.lenient([String].self, .tags) ?? []
        )
    }
}

// MARK: - Provider quotas

/// How close a cloud provider's subscription is to its rate limit.
///
/// Unrecognised values are preserved verbatim rather than treated as healthy.
enum ProviderQuotaStatus: Hashable, Sendable {
    case ok
    case warning
    case limited
    case unknown(String)

    static func parse(_ raw: String?) -> ProviderQuotaStatus {
        let trimmed = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "ok": return .ok
        case "warning": return .warning
        case "limited": return .limited
        default: return .unknown(trimmed)
        }
    }
}

/// One rate-limit window reported by `GET /api/setup/providers/quota`.
struct ProviderQuotaWindow: Hashable, Sendable, Identifiable {
    let kind: String
    let usedPercent: Double?
    let resetsAt: Date?

    var id: String { kind }

    /// Remaining share in `0...100`, rounded from `100 - usedPercent`, or `nil` when absent
    /// or non-finite.
    var remainingPercent: Int? {
        guard let usedPercent, usedPercent.isFinite else { return nil }
        let clamped = min(100.0, max(0.0, (100.0 - usedPercent).rounded()))
        return Int(clamped)
    }

    init(kind: String, usedPercent: Double? = nil, resetsAt: Date? = nil) {
        self.kind = kind
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }
}

extension ProviderQuotaWindow: Decodable {

    private enum CodingKeys: String, CodingKey {
        case kind, usedPercent, resetsAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !kind.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "a quota window needs a kind"
            )
        }
        let used = container.lenient(Double.self, .usedPercent).flatMap { $0.isFinite ? $0 : nil }
        self.init(
            kind: kind,
            usedPercent: used,
            resetsAt: container.lenient(String.self, .resetsAt).flatMap(ControlTimestamp.parse)
        )
    }
}

/// The latest rate-limit snapshot for one provider login.
struct ProviderQuota: Hashable, Sendable, Identifiable {
    let provider: String
    let profile: String?
    let status: ProviderQuotaStatus
    let plan: String?
    let windows: [ProviderQuotaWindow]
    let observedAt: Date?

    var id: String { profile.map { "\(provider):\($0)" } ?? provider }

    /// The plan name when non-blank, `nil` otherwise.
    var trimmedPlan: String? {
        guard let plan = plan?.trimmingCharacters(in: .whitespacesAndNewlines),
              !plan.isEmpty
        else { return nil }
        return plan
    }

    /// Lowest remaining percentage across all windows that report one.
    var lowestRemainingPercent: Int? {
        windows.compactMap(\.remainingPercent).min()
    }

    init(
        provider: String,
        profile: String? = nil,
        status: ProviderQuotaStatus = .ok,
        plan: String? = nil,
        windows: [ProviderQuotaWindow] = [],
        observedAt: Date? = nil
    ) {
        self.provider = provider
        let trimmedProfile = profile?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.profile = trimmedProfile?.isEmpty == false ? trimmedProfile : nil
        self.status = status
        self.plan = plan
        self.windows = windows
        self.observedAt = observedAt
    }
}

extension ProviderQuota: Decodable {

    private enum CodingKeys: String, CodingKey {
        case provider, profile, status, plan, windows, observedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let provider = try container.decode(String.self, forKey: .provider)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !provider.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .provider,
                in: container,
                debugDescription: "a provider quota needs a provider name"
            )
        }
        self.init(
            provider: provider,
            profile: container.lenient(String.self, .profile),
            status: ProviderQuotaStatus.parse(container.lenient(String.self, .status)),
            plan: container.lenient(String.self, .plan),
            windows: container.lenient(LossyList<ProviderQuotaWindow>.self, .windows)?.items ?? [],
            observedAt: container.lenient(String.self, .observedAt).flatMap(ControlTimestamp.parse)
        )
    }
}
