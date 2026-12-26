import Foundation

/// The in-app smoke test's Activity data. It never connects to a server.
@MainActor
struct ScriptedActivityReader: ActivityReading {
    private let time = "2026-01-01T00:00:00Z"

    private var cards: [ActivityItem] {
        [card(1, "scripted-builder", "Build fixture"), card(2, "scripted-planner", "Plan fixture")]
    }

    private func card(_ id: Int64, _ agent: String, _ title: String) -> ActivityItem {
        ActivityItem(
            id: id, kind: "turn", origin: "relay", agent: agent, sender: nil, title: title,
            status: "running", lastStep: "Read fixture", stepCount: 2, rev: 1,
            namespace: nil, workflowId: nil, runId: nil, startedAt: time, updatedAt: time, endedAt: nil
        )
    }

    func checkOwner() async throws {}

    func page(_ query: ActivityQuery, before: Int64?) async throws -> ActivityPage {
        ActivityPage(items: cards.filter { query.matches($0) }, nextBefore: nil)
    }

    func stream(_ query: ActivityQuery, before: String?) async throws -> ActivityStreamPage {
        let entries = cards.filter { query.matches($0) }.flatMap { card in
            ["result", "tool"].enumerated().map { index, kind in
                ActivityStreamEntry(
                    itemId: card.id, seq: 1 - index, kind: kind,
                    text: kind == "result" ? "Synthetic output" : "Read\nCheck\nSummarize\nFinish",
                    truncated: false, at: time, agent: card.agent, itemKind: card.kind,
                    origin: card.origin, status: card.status, title: card.title,
                    namespace: nil, workflowId: nil, runId: nil
                )
            }
        }
        return ActivityStreamPage(entries: entries, nextBefore: nil)
    }

    func steps(_ id: Int64, after: Int) async throws -> ActivityStepsPage {
        guard let card = cards.first(where: { $0.id == id }) else { throw URLError(.resourceUnavailable) }
        return ActivityStepsPage(item: card, steps: [], turns: [], nextAfter: nil)
    }

    func open() async throws -> ActivitySocket {
        let (frames, continuation) = AsyncThrowingStream<ActivityFrame, Error>.makeStream()
        return ActivitySocket(frames: frames, close: { continuation.finish() })
    }
}
