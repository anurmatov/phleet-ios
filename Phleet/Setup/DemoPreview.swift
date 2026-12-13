import SwiftUI

/// Reuses the live tabs' rows and value types, not their authenticated models. All three
/// tabs are read-only: there are no clients, tasks, or credential stores in the preview.
struct DemoPreview: View {
    let onConnect: () -> Void

    private static let planner = FleetAgent(
        agentName: "planner", displayName: "Sample planner",
        currentTask: "Review release notes", effectiveStatus: "busy"
    )
    private static let reviewer = FleetAgent(
        agentName: "reviewer", displayName: "Sample reviewer", effectiveStatus: "idle"
    )
    private static let run = WorkflowRun(
        workflowId: "Sample release review", runId: "demo",
        workflowType: "Review", namespace: "demo", status: "Completed"
    )

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("demo.offline", systemImage: "eye")
                    .font(.footnote)
                Spacer()
                Button("demo.connect", action: onConnect)
                    .buttonStyle(.bordered)
            }
            .padding()
            .background(.regularMaterial)

            TabView {
                NavigationStack {
                    List {
                        AgentRow(agent: Self.planner)
                        AgentRow(agent: Self.reviewer)
                    }
                    .navigationTitle(Text("tab.fleet"))
                }
                .tabItem { Label("tab.fleet", systemImage: "square.grid.2x2") }

                NavigationStack {
                    List {
                        RunRow(run: Self.run)
                    }
                    .navigationTitle(Text("tab.runs"))
                }
                .tabItem { Label("tab.runs", systemImage: "list.bullet.rectangle") }

                NavigationStack {
                    List {
                        ChatAgentRow(
                            agent: ChatAgent(agentName: Self.planner.id, displayName: Self.planner.title),
                            fleetAgent: Self.planner,
                            lastMessage: "The release notes are ready for review."
                        )
                    }
                    .navigationTitle(Text("tab.chat"))
                }
                .tabItem { Label("tab.chat", systemImage: "bubble.left.and.bubble.right") }
            }
        }
    }
}
