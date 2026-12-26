import SwiftUI

struct LiveActivityView: View {
    let model: ActivityModel
    let fleet: ControlPlaneModel
    let runs: RunsModel

    @State private var followsLatest = true
    @State private var dragging = false
    @State private var nearBottom = true
    @State private var contentFrame: CGRect?
    @State private var decelerating = false
    private static let bottom = "activity-stream-bottom"
    private static let viewport = "activity-stream-viewport"

    var body: some View {
        let entries = model.stream.chronological
        ScrollViewReader { scroll in
            GeometryReader { viewport in
                let content = ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if model.failed {
                            Text(entries.isEmpty ? "activity.unavailable" : "activity.reconnecting")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if model.stream.nextBefore != nil {
                            Button("Load older") { Task { await model.loadMore() } }
                                .disabled(model.refreshing || model.loadingMore)
                        }
                        if entries.isEmpty {
                            if model.refreshing { ProgressView() }
                            else if !model.failed { Text("activity.empty").foregroundStyle(.secondary) }
                        }
                        ForEach(entries) { entry in
                            row(entry)
                                .id(entry.id)
                        }
                        Color.clear.frame(height: 1).id(Self.bottom)
                    }
                    .padding()
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(Self.viewport))
                    } action: { frame in
                        let previous = contentFrame
                        contentFrame = frame
                        nearBottom = frame.maxY <= viewport.size.height + 72
                        if nearBottom {
                            followsLatest = true
                        } else if let previous, abs(frame.height - previous.height) < 1,
                                  frame.minY > previous.minY {
                            // An offset change, not a new or resized row. This also sees
                            // momentum after the finger lifts on iOS 17.
                            followsLatest = false
                        }
                    }
                }
                .coordinateSpace(name: Self.viewport)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { _ in dragging = true; followsLatest = nearBottom }
                        .onEnded { _ in dragging = false; followsLatest = nearBottom }
                )
                trackMomentum(content)
                .onChange(of: entries.last?.id, initial: true) { _, _ in
                    if followsLatest, !dragging, !decelerating { scroll.scrollTo(Self.bottom, anchor: .bottom) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !followsLatest {
                        Button {
                            followsLatest = true
                            withAnimation { scroll.scrollTo(Self.bottom, anchor: .bottom) }
                        } label: {
                            Label("Jump to latest", systemImage: "arrow.down")
                        }
                        .buttonStyle(.borderedProminent)
                        .clipShape(Capsule())
                        .padding()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func trackMomentum<Content: View>(_ content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase, _ in
                decelerating = phase == .decelerating
            }
        } else {
            content
        }
    }

    @ViewBuilder
    private func row(_ entry: ActivityStreamEntry) -> some View {
        switch entry.kind {
        case "tool":
            ActivityToolBlock(entry: entry)
        case "result":
            let agent = entry.agent.flatMap { fleet.agent(named: $0) }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let id = entry.agent {
                        AvatarView(name: agent?.title ?? id, locator: AvatarLocator(
                            id: id, kind: "agent", version: agent?.avatarVersion
                        ), size: 22)
                    }
                    Text(verbatim: agent?.title ?? entry.agent ?? entry.title ?? String(localized: "Workflow"))
                    if let at = ControlTimestamp.parse(entry.at) {
                        Text(at, style: .time).foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                Text(verbatim: entry.text + (entry.truncated ? "…" : ""))
                    .textSelection(.enabled)
                    .padding(8)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .accessibilityIdentifier("activity.stream.result")
                HStack {
                    if let run = entry.run(in: fleet.runs + runs.closed) {
                        NavigationLink("activity.run") { RunDetailView(fleet: fleet, runs: runs, snapshot: run) }
                    }
                    if let agent = entry.agent {
                        NavigationLink("activity.logs") { AgentLogView(agentName: agent) }
                    }
                }
                .font(.caption)
            }
        case "phase":
            Text(verbatim: (entry.title.map { $0 + " · " } ?? "") + entry.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }
}

private struct ActivityToolBlock: View {
    let entry: ActivityStreamEntry
    @State private var expanded = false

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(alignment: .top) {
                Image(systemName: "wrench")
                VStack(alignment: .leading, spacing: 4) {
                    if let agent = entry.agent {
                        Text(verbatim: agent).font(.caption.weight(.semibold))
                    }
                    Text(verbatim: entry.text + (entry.truncated ? "…" : ""))
                        .lineLimit(expanded ? nil : 3)
                        .font(.footnote.monospaced())
                }
                Spacer(minLength: 0)
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
            }
            .padding(8)
            .contentShape(Rectangle())
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.5)) }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("activity.stream.tool")
        .accessibilityValue(Text(expanded ? "Expanded" : "Collapsed"))
    }
}
