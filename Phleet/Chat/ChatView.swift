import SwiftUI

/// The agents this person can chat with. Choosing one opens its thread.
///
/// Read from the orchestrator each time the list appears and on pull-to-refresh, so an agent
/// whose chat was just turned on in the dashboard shows up without relaunching.
struct ChatView: View {

    let model: ChatModel
    /// The fleet, for how each agent is doing. `nil` where there is none to read, and the rows
    /// then show names only.
    var fleet: ControlPlaneModel?
    @Binding var path: NavigationPath
    var openSettings: (() -> Void)?

    @State private var createsRoom = false
    @State private var editsRoom: ConversationSummary?
    @State private var roomActionFailed = false

    var body: some View {
        List {
            if case .failed(let failure) = model.state {
                Section {
                    FleetStatusRow(symbolName: failure.symbolName, messageKey: failure.messageKey)
                }
            }

            if !model.rooms.isEmpty {
                Section("Rooms") {
                    ForEach(model.rooms) { room in
                        NavigationLink(value: RoomRoute(id: room.id)) {
                            HStack(alignment: .center, spacing: 12) {
                                if let participant = room.participants?.first(where: { $0.kind == "agent" }) {
                                    AvatarView(
                                        name: model.agent(named: participant.id)?.displayName ?? participant.id,
                                        locator: AvatarLocator(id: participant.id, kind: participant.kind,
                                                               version: participant.avatarVersion, roomID: room.id),
                                        size: 40
                                    )
                                } else {
                                    AvatarView(name: room.title ?? "",
                                               locator: AvatarLocator(id: room.id, kind: "room"), size: 40)
                                }

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: room.title ?? "")
                                    Text("\((room.members ?? []).count) people · \((room.agents ?? []).count) agents")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if room.muted == true { Label("Muted", systemImage: "bell.slash") }
                                    if room.nextSeq - 1 > (model.seenPositions[room.seenKey] ?? 0) {
                                        Label("chat.agent.new", systemImage: "circle.fill")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            switch model.state {
            case .loading where model.agents.isEmpty:
                ProgressView()
                    .frame(maxWidth: .infinity)

            case .notAvailable:
                unavailable(
                    titleKey: "chat.notAvailable.title",
                    descriptionKey: "chat.notAvailable.description",
                    identifier: .chatNotAvailable
                )

            case .loaded where model.agents.isEmpty:
                unavailable(
                    titleKey: "chat.noAgents.title",
                    descriptionKey: "chat.noAgents.description",
                    identifier: .chatNoAgents
                )

            default:
                Section {
                    ForEach(model.orderedAgents) { agent in
                        let fleetAgent = fleet?.agent(named: agent.agentName)
                        let hasNew = model.hasNewActivity(agent)
                        NavigationLink(value: agent) {
                            ChatAgentRow(
                                agent: agent,
                                fleetAgent: fleetAgent,
                                hasNewActivity: hasNew,
                                lastActivity: model.lastActivity(agent),
                                lastMessage: model.lastMessageLine(agent)
                            )
                        }
                        .accessibilityIdentifier(AccessibilityIdentifier.chatAgent.identifier)
                        .accessibilityLabel(
                            ChatAgentRow.spokenLabel(
                                for: agent,
                                fleetAgent: fleetAgent,
                                hasNewActivity: hasNew
                            )
                        )
                    }
                } footer: {
                    Text("chat.agents.footer")
                }
            }
        }
        .navigationTitle(Text("chat.title"))
        .toolbar {
            if let openSettings {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: openSettings) { Image(systemName: "gearshape") }
                        .accessibilityIdentifier(AccessibilityIdentifier.fleetConnection.identifier)
                        .accessibilityLabel(AccessibilityIdentifier.fleetConnection.localizedLabel)
                }
            }
            if model.canManageRooms {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Create Room", systemImage: "plus") { createsRoom = true }
                }
            }
        }
        .sheet(isPresented: $createsRoom) { RoomSettingsView(model: model) }
        .navigationDestination(for: RoomRoute.self) { route in
            if let room = model.rooms.first(where: { $0.id == route.id }),
               let conversation = model.conversation(for: room) {
                ConversationView(
                    model: conversation, speech: model.speech,
                    onSeen: { model.markSeen(key: room.seenKey, position: $0) },
                    roomPrincipal: model.principalId, isRoomOwner: model.canManageRooms,
                    openThread: openThread
                )
                .toolbar(.hidden, for: .tabBar)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Room Options", systemImage: "ellipsis.circle") {
                            Button(room.muted == true ? "Unmute Room" : "Mute Room") {
                                Task {
                                    do { try await model.muteRoom(room.id, muted: room.muted != true) }
                                    catch { roomActionFailed = true }
                                }
                            }
                            if model.canManageRooms {
                                Button("Room Settings") { editsRoom = room }
                            }
                        }
                    }
                }
                .sheet(item: $editsRoom) { RoomSettingsView(model: model, room: $0) }
                .alert("Could not update room notifications.", isPresented: $roomActionFailed) {
                    Button("OK", role: .cancel) {}
                }
            } else {
                ContentUnavailableView("Room unavailable", systemImage: "person.2.slash",
                                       description: Text("The room was closed or you no longer have access."))
            }
        }
        .navigationDestination(for: ChatAgent.self) { agent in
            // The thread keeps the whole screen: the composer sits on the bottom edge, and a tab
            // bar under it would put two rows of controls where a thumb expects one.
            ConversationView(
                model: model.conversation(for: agent),
                speech: model.speech,
                onSeen: { position in model.markSeen(agent, position: position) },
                agentProfile: fleet?.agent(named: agent.agentName) == nil ? nil : AgentRoute(agentName: agent.agentName),
                roomPrincipal: model.principalId, openThread: openThread
            )
            .toolbar(.hidden, for: .tabBar)
        }
        .navigationDestination(for: AgentRoute.self) { route in
            if let fleet {
                AgentDetailView(model: fleet, agentName: route.agentName, chatAction: .returnToConversation)
                    .toolbar(.hidden, for: .tabBar)
            }
        }
        .navigationDestination(for: AgentLogRoute.self) { route in
            AgentLogView(agentName: route.agentName)
                .toolbar(.hidden, for: .tabBar)
        }
        .refreshable {
            await model.load()
        }
        .task {
            await model.load()
        }
    }

    private func openThread(_ link: ChatMessageLink) -> Bool {
        guard let destination = model.prepareMessageLink(link) else { return false }
        if let room = destination.room {
            path.append(RoomRoute(id: room.id))
        } else {
            path.append(destination.agent)
        }
        return true
    }

    private func unavailable(
        titleKey: LocalizedStringKey,
        descriptionKey: LocalizedStringKey,
        identifier: AccessibilityIdentifier
    ) -> some View {
        ContentUnavailableView {
            Label {
                Text(titleKey)
            } icon: {
                Image(systemName: "bubble.left.and.bubble.right")
            }
        } description: {
            Text(descriptionKey)
        }
        .accessibilityIdentifier(identifier.identifier)
    }
}

/// One agent: what a person calls it, how it is doing, and whether its thread has moved on.
///
/// How it is doing comes from the fleet, when the fleet lists it: an agent that is down will not
/// answer, and that is worth knowing before writing to it. The mark for new activity is a shape
/// with a word beside it, never a colour alone.
struct ChatAgentRow: View {

    let agent: ChatAgent
    var fleetAgent: FleetAgent?
    var hasNewActivity = false
    var lastActivity: Date?
    /// The thread's newest message, in one line. `nil` where there is none to show.
    var lastMessage: String?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            AvatarView(name: agent.displayName, locator: AvatarLocator(
                id: agent.id, kind: "agent", version: agent.avatarVersion ?? fleetAgent?.avatarVersion
            ), size: 40)
            .overlay(alignment: .bottomTrailing) {
                if let fleetAgent {
                    AgentHealthBadge(health: fleetAgent.health)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: agent.displayName)
                    .font(.body)

                if let caption = Self.caption(for: agent, fleetAgent: fleetAgent) {
                    Text(verbatim: caption)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .accessibilityIdentifier(AccessibilityIdentifier.chatAgentState.identifier)
                }

                if let lastMessage {
                    Text(verbatim: lastMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .accessibilityIdentifier(AccessibilityIdentifier.chatAgentLastMessage.identifier)
                }

                if hasNewActivity || lastActivity != nil {
                    HStack(spacing: 6) {
                        if hasNewActivity {
                            Label {
                                Text("chat.agent.new")
                            } icon: {
                                Image(systemName: "circle.fill")
                                    .imageScale(.small)
                            }
                            .foregroundStyle(.tint)
                        }
                        if let lastActivity {
                            Text(lastActivity, style: .relative)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The task in hand, else how the agent is doing — or, where the fleet does not list it, its
    /// name when that differs from what it is called.
    static func caption(for agent: ChatAgent, fleetAgent: FleetAgent?) -> String? {
        if let fleetAgent {
            return fleetAgent.taskSummary ?? fleetAgent.health.localizedLabel
        }
        return agent.displayName != agent.agentName ? agent.agentName : nil
    }

    static func spokenLabel(
        for agent: ChatAgent,
        fleetAgent: FleetAgent? = nil,
        hasNewActivity: Bool = false
    ) -> String {
        var parts = [agent.displayName]
        if let fleetAgent {
            parts.append(fleetAgent.health.localizedLabel)
        }
        if hasNewActivity {
            parts.append(String(localized: "chat.agent.new", bundle: .main))
        }
        return parts.joined(separator: ". ")
    }
}

struct RoomRoute: Hashable {
    let id: String
}
