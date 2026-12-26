import SwiftUI

struct ActivityView: View {
    let fleet: ControlPlaneModel
    let runs: RunsModel
    @State var model: ActivityModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ActivityQuery()

    private struct Visit: Equatable {
        let active: Bool
        let query: ActivityQuery
    }

    var body: some View {
        List {
            Section {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(ActivityFilter.allCases, id: \.self) { filter in
                            Button {
                                query.filter = filter
                            } label: {
                                Text(filter.copyKey)
                            }
                            .buttonStyle(.bordered)
                            .tint(query.filter == filter ? Color.accentColor : Color.secondary)
                            .accessibilityAddTraits(query.filter == filter ? .isSelected : [])
                        }
                    }
                }
                Picker("activity.agent", selection: $query.agent) {
                    Text("activity.allAgents").tag(nil as String?)
                    ForEach(fleet.agents) { agent in
                        Text(verbatim: agent.title).tag(Optional(agent.agentName))
                    }
                }
            }

            if model.failed {
                Text(model.state.cards.isEmpty ? "activity.unavailable" : "activity.reconnecting")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if model.refreshing && model.state.cards.isEmpty {
                ProgressView()
            }
            if !model.state.pinned.isEmpty {
                Section("activity.active") {
                    ForEach(model.state.pinned) { card($0) }
                }
            }
            Section("activity.recent") {
                ForEach(model.state.feed) { card($0) }
                if model.state.nextBefore != nil {
                    Button("activity.more") { Task { await model.loadMore() } }
                        .disabled(model.refreshing || model.loadingMore)
                } else if !model.refreshing && !model.failed &&
                            model.state.pinned.isEmpty && model.state.feed.isEmpty {
                    Text("activity.empty").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(Text("activity.title"))
        .task(id: Visit(active: scenePhase == .active, query: query)) {
            if scenePhase == .active { await model.follow(query) }
        }
    }

    private func card(_ item: ActivityItem) -> some View {
        ActivityDisclosure(expanded: expansion(item.id)) {
            cardHeader(item)
        } detail: {
            stepRows(item)
            ForEach(model.details[item.id]?.turns ?? []) { turn in
                ActivityDisclosure(expanded: expansion(turn.id)) {
                    cardHeader(turn)
                } detail: {
                    stepRows(turn)
                }
            }
        }
    }

    private func expansion(_ id: Int64) -> Binding<Bool> {
        Binding(
            get: { model.expanded.contains(id) },
            set: { value in Task { await model.setExpanded(id, value) } }
        )
    }

    private func cardHeader(_ item: ActivityItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let agent = item.agent {
                Text(verbatim: item.sender.map { "\($0) → \(agent)" } ?? agent)
                    .font(.caption)
            }
            if let title = item.title, !title.isEmpty {
                Text(verbatim: title).font(.headline)
            } else {
                Text(item.kind == "run" ? "activity.workflow" : "activity.turn").font(.headline)
            }
            HStack {
                Text(item.statusKey)
                    .padding(.horizontal, 6)
                    .background(.quaternary, in: Capsule())
                if item.stepCount == 1 { Text("activity.oneStep") }
                else { Text("activity.steps \(item.stepCount)") }
                if let start = ControlTimestamp.parse(item.startedAt) {
                    if item.isActive {
                        Text(start, style: .timer).monospacedDigit()
                    } else if let end = item.endedAt.flatMap(ControlTimestamp.parse), end >= start {
                        Text(verbatim: ActivityElapsed.text(from: start, to: end)).monospacedDigit()
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func stepRows(_ item: ActivityItem) -> some View {
        if let detail = model.details[item.id] {
            ForEach(detail.steps) { step in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: step.kind).font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: step.text + (step.truncated ? "…" : ""))
                        .font(.subheadline)
                        .textSelection(.enabled)
                }
            }
        } else if !model.detailFailures.contains(item.id) {
            ProgressView()
        }
        if model.detailFailures.contains(item.id) {
            Button("activity.retrySteps") { Task { await model.setExpanded(item.id, true) } }
        }
        if let run = item.run(in: fleet.runs + runs.closed) {
            NavigationLink("activity.run") { RunDetailView(fleet: fleet, runs: runs, snapshot: run) }
        }
        if let agent = item.agent {
            NavigationLink("activity.logs") { AgentLogView(agentName: agent) }
        }
    }
}

private extension ActivityFilter {
    var copyKey: LocalizedStringKey {
        switch self {
        case .all: return "activity.all"
        case .active: return "activity.active"
        case .workflows: return "activity.workflows"
        case .relays: return "activity.relays"
        case .errors: return "activity.errors"
        }
    }
}

private extension ActivityItem {
    var statusKey: LocalizedStringKey {
        switch status {
        case "running": return "activity.running"
        case "waiting": return "activity.waiting"
        case "done": return "activity.done"
        case "failed": return "activity.failed"
        case "canceled": return "activity.canceled"
        case "idle": return "activity.idle"
        default: return "activity.unknown"
        }
    }
}
