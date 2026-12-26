import SwiftUI

struct RoomSettingsView: View {
    let model: ChatModel
    let room: ConversationSummary?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.confirmOwner) private var confirmOwner
    @State private var title: String
    @State private var members: Set<String>
    @State private var agents: Set<String>
    @State private var busy = false
    @State private var failed = false
    @State private var confirmsClose = false

    init(model: ChatModel, room: ConversationSummary? = nil) {
        self.model = model
        self.room = room
        _title = State(initialValue: room?.title ?? "")
        _members = State(initialValue: Set(room?.members ?? []))
        _agents = State(initialValue: Set(room?.agents ?? []))
    }

    var body: some View {
        NavigationStack {
            Form {
                if model.canManageRooms, let owner = model.principalId {
                    Section {
                        TextField("Room title", text: $title)
                            .onChange(of: title) { _, value in
                                if value.utf16.count > 120 {
                                    title = String(value.prefix(whileWithinUTF16: 120))
                                }
                            }
                    } footer: {
                        Text("Room messages are shared with everyone in the room. Agents can receive recent room messages as shared context.")
                    }
                    Section("People (up to 20)") {
                        Label("You (owner)", systemImage: "checkmark")
                        ForEach((model.ownerDirectory ?? []).filter { $0.id != owner }) { member in
                            choice(member.displayName, selected: members.contains(member.id),
                                   disabled: members.union([owner]).count >= 20) {
                                if !members.insert(member.id).inserted { members.remove(member.id) }
                            }
                        }
                    }
                    Section("Agents (up to 10)") {
                        ForEach(model.agents) { agent in
                            choice(agent.displayName, selected: agents.contains(agent.id),
                                   disabled: agents.count >= 10) {
                                if !agents.insert(agent.id).inserted { agents.remove(agent.id) }
                            }
                        }
                    }
                    if room != nil {
                        Button("Close Room", role: .destructive) { confirmsClose = true }
                    }
                    if failed {
                        Text("Could not update the room. Refresh Chats and try again.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(busy)
            .navigationTitle(room == nil ? "Create Room" : "Room Settings")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.canManageRooms {
                        Button("Save") { Task { await save() } }
                            .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .confirmationDialog("Close this room for everyone?", isPresented: $confirmsClose) {
                Button("Close Room", role: .destructive) { Task { await close() } }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    private func choice(_ name: String, selected: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(verbatim: name)
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(disabled && !selected)
    }

    private func save() async {
        guard let owner = model.principalId, !busy else { return }
        let allowedMembers = Set((model.ownerDirectory ?? []).map(\.id))
        let allowedAgents = Set(model.agents.map(\.id))
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let memberIds = members.intersection(allowedMembers).union([owner]).sorted()
        let agentNames = agents.intersection(allowedAgents).sorted()
        guard !trimmedTitle.isEmpty, trimmedTitle.utf16.count <= 120,
              memberIds.count <= 20, agentNames.count <= 10 else { return }
        let fullBody = RoomBody(title: trimmedTitle, memberIds: memberIds, agentNames: agentNames)
        let body = room.map { fullBody.omittingUnchanged(from: $0, selectedMembers: members, selectedAgents: agents) }
            ?? fullBody
        if body.title == nil, body.memberIds == nil, body.agentNames == nil {
            dismiss()
            return
        }
        busy = true
        defer { busy = false }
        do {
            try await model.saveRoom(room?.id, body: body)
            dismiss()
        } catch { failed = true }
    }

    private func close() async {
        guard let room, !busy else { return }
        busy = true
        defer { busy = false }
        guard await confirmOwner(String(localized: "Close Room")) else { return }
        do {
            try await model.closeRoom(room.id)
            dismiss()
        } catch { failed = true }
    }
}

private extension String {
    func prefix(whileWithinUTF16 limit: Int) -> Substring {
        var length = 0
        return prefix { character in
            length += String(character).utf16.count
            return length <= limit
        }
    }
}
