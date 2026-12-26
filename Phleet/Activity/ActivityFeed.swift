import Foundation

struct ActivityItem: Codable, Equatable, Sendable, Identifiable {
    let id: Int64
    let kind: String
    let origin: String
    let agent: String?
    let sender: String?
    let title: String?
    let status: String
    let lastStep: String?
    let stepCount: Int
    let rev: Int
    let namespace: String?
    let workflowId: String?
    let runId: String?
    let startedAt: String
    let updatedAt: String
    let endedAt: String?

    var isActive: Bool { status == "running" || status == "waiting" }

    func run(in runs: [WorkflowRun]) -> WorkflowRun? {
        guard let namespace, let workflowId, let runId,
              !namespace.isEmpty, !workflowId.isEmpty, !runId.isEmpty else { return nil }
        return runs.first {
            $0.namespace == namespace && $0.workflowId == workflowId && $0.runId == runId
        } ?? WorkflowRun(
            workflowId: workflowId, runId: runId, workflowType: kind == "run" ? title ?? workflowId : workflowId,
            namespace: namespace, status: kind == "run" ? runStatus : "Unknown",
            startTime: ControlTimestamp.parse(startedAt),
            closeTime: endedAt.flatMap(ControlTimestamp.parse),
            title: kind == "run" ? title : nil
        )
    }

    private var runStatus: String {
        switch status {
        case "running", "waiting": return "Running"
        case "done": return "Completed"
        case "failed": return "Failed"
        case "canceled": return "Canceled"
        default: return "Unknown"
        }
    }
}

struct ActivityStep: Codable, Equatable, Sendable, Identifiable {
    let seq: Int
    let kind: String
    let text: String
    let truncated: Bool
    let at: String
    var id: Int { seq }
}

struct ActivityPage: Decodable {
    let items: [ActivityItem]
    let nextBefore: Int64?
}

struct ActivityStepsPage: Decodable {
    let item: ActivityItem
    let steps: [ActivityStep]
    let turns: [ActivityItem]
    let nextAfter: Int?
}

struct ActivityFrame: Decodable {
    let type: String
    let item: ActivityItem?

    static func decode(_ data: Data) -> ActivityItem? {
        guard let frame = try? JSONDecoder().decode(Self.self, from: data), frame.type == "item" else { return nil }
        return frame.item
    }
}

enum ActivityFilter: String, CaseIterable {
    case all, active, workflows, relays, errors
}

struct ActivityQuery: Equatable, Hashable {
    var filter: ActivityFilter = .all
    var agent: String?

    func matches(_ item: ActivityItem) -> Bool {
        if let agent {
            guard item.agent == agent.lowercased() else { return false }
        } else if item.status == "idle" { return false }

        switch filter {
        case .all: return true
        case .active: return item.isActive
        case .workflows: return item.origin == "workflow"
        case .relays: return item.origin == "relay"
        case .errors: return item.status == "failed" || item.status == "unknown"
        }
    }
}

/// The snapshot is authoritative for membership; revisions only arbitrate updates within it.
struct ActivityFeedState {
    let query: ActivityQuery
    private(set) var cards: [Int64: ActivityItem] = [:]
    private(set) var nextBefore: Int64?
    private(set) var oldestLoadedID: Int64?

    var pinned: [ActivityItem] {
        cards.values.filter { $0.isActive && query.matches($0) }.sorted { $0.id > $1.id }
    }

    var feed: [ActivityItem] {
        cards.values.filter {
            !$0.isActive && query.matches($0) && $0.id >= (nextBefore ?? 0)
        }.sorted { $0.id > $1.id }
    }

    mutating func replace(active: [ActivityItem], feed: [ActivityItem], nextBefore: Int64?) {
        cards.removeAll()
        for item in active + feed { apply(item) }
        self.nextBefore = nextBefore
        oldestLoadedID = feed.map(\.id).min()
    }

    mutating func append(_ page: ActivityPage) {
        for item in page.items { apply(item) }
        nextBefore = page.nextBefore
        if let oldest = page.items.map(\.id).min() {
            oldestLoadedID = min(oldestLoadedID ?? oldest, oldest)
        }
    }

    mutating func apply(_ item: ActivityItem) {
        guard item.rev > (cards[item.id]?.rev ?? -1) else { return }
        cards[item.id] = item
    }
}

struct ActivityDetail {
    var item: ActivityItem?
    var steps: [ActivityStep] = []
    var turns: [ActivityItem] = []

    mutating func apply(_ page: ActivityStepsPage) {
        guard page.item.rev >= (item?.rev ?? -1) else { return }
        item = page.item
        let last = steps.last?.seq ?? -1
        steps += page.steps.filter { $0.seq > last }
        turns = page.turns
    }

    mutating func applyTurn(_ turn: ActivityItem) {
        if let index = turns.firstIndex(where: { $0.id == turn.id }) {
            if turn.rev > turns[index].rev { turns[index] = turn }
        } else {
            turns.append(turn)
            turns.sort { $0.id < $1.id }
        }
    }
}
