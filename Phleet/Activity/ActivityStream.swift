import Foundation

struct ActivityStreamEntry: Codable, Equatable, Sendable, Identifiable {
    struct Key: Hashable {
        let itemId: Int64
        let seq: Int
    }

    let itemId: Int64
    let seq: Int
    let kind: String
    let text: String
    let truncated: Bool
    let at: String
    let agent: String?
    let itemKind: String
    let origin: String
    let status: String
    let title: String?
    let namespace: String?
    let workflowId: String?
    let runId: String?

    var id: Key { Key(itemId: itemId, seq: seq) }

    func run(in runs: [WorkflowRun]) -> WorkflowRun? {
        guard let namespace, !namespace.isEmpty, let workflowId, !workflowId.isEmpty,
              let runId, !runId.isEmpty else { return nil }
        return runs.first { $0.namespace == namespace && $0.workflowId == workflowId && $0.runId == runId }
            ?? WorkflowRun(
                workflowId: workflowId, runId: runId, workflowType: itemKind == "run" ? title ?? workflowId : workflowId,
                namespace: namespace, status: "Unknown", title: itemKind == "run" ? title : nil
            )
    }
}

extension ActivityStreamEntry {
    init(step: ActivityStep, card: ActivityItem) {
        self.init(
            itemId: card.id, seq: step.seq, kind: step.kind, text: step.text, truncated: step.truncated,
            at: step.at, agent: card.agent, itemKind: card.kind, origin: card.origin, status: card.status,
            title: card.title, namespace: card.namespace, workflowId: card.workflowId, runId: card.runId
        )
    }
}

struct ActivityStreamPage: Decodable {
    let entries: [ActivityStreamEntry]
    let nextBefore: String?
}

struct ActivityStreamState {
    let query: ActivityQuery
    private var entries: [ActivityStreamEntry.Key: ActivityStreamEntry] = [:]
    private(set) var nextBefore: String?

    init(query: ActivityQuery) {
        self.query = query
    }

    var chronological: [ActivityStreamEntry] {
        entries.values.map { (entry: $0, date: ControlTimestamp.parse($0.at) ?? .distantPast) }
            .sorted { ($0.date, $0.entry.itemId, $0.entry.seq) < ($1.date, $1.entry.itemId, $1.entry.seq) }
            .map(\.entry)
    }

    mutating func append(_ page: ActivityStreamPage, cards: [Int64: ActivityItem]) {
        for entry in page.entries { apply(entry, card: cards[entry.itemId]) }
        nextBefore = page.nextBefore
    }

    mutating func apply(_ entry: ActivityStreamEntry, card: ActivityItem?) {
        guard ["tool", "result", "phase"].contains(entry.kind), entries[entry.id] == nil else { return }
        let matches = card.map { query.matches($0) }
            ?? query.matches(agent: entry.agent, origin: entry.origin, status: entry.status)
        if matches { entries[entry.id] = entry }
    }

    mutating func apply(_ card: ActivityItem) {
        if !query.matches(card) { entries = entries.filter { $0.key.itemId != card.id } }
    }
}

struct WorkingAgent: Identifiable {
    let id: String
    let name: String
    let avatarVersion: String?
    let doing: String?
    let since: Date?

    static func list(cards: [ActivityItem], agents: [FleetAgent]) -> [WorkingAgent] {
        var running: [String: ActivityItem] = [:]
        for card in cards where card.kind == "turn" && card.status == "running" {
            guard let agent = card.agent else { continue }
            let key = agent.lowercased()
            if card.id > (running[key]?.id ?? -1) { running[key] = card }
        }
        let busy = agents.filter { $0.effectiveStatus?.lowercased() == "busy" }
            .map { $0.agentName.lowercased() }
        return Set(running.keys).union(busy).sorted().map { key in
            let agent = agents.first { $0.agentName.lowercased() == key }
            let turn = running[key]
            let lastStep = turn?.lastStep
            return WorkingAgent(
                id: agent?.agentName ?? key, name: agent?.title ?? turn?.agent ?? key,
                avatarVersion: agent?.avatarVersion,
                doing: lastStep.flatMap { $0.isEmpty ? nil : $0 } ?? agent?.taskSummary,
                since: turn.flatMap { ControlTimestamp.parse($0.startedAt) }
            )
        }
    }
}
