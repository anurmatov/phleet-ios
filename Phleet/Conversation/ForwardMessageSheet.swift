import SwiftUI

struct ForwardMessageSheet: View {
    @Bindable var forwarding: MessageForwarding
    let model: ConversationModel
    let chat: ChatModel
    let clientInstanceId: String

    var body: some View {
        NavigationStack {
            Form {
                if let source = forwarding.source {
                    Section("Message") {
                        if !source.preview.isEmpty {
                            Text(verbatim: source.preview).lineLimit(3)
                        }
                        if source.attachmentCount > 0 {
                            Label("Attachments: \(source.attachmentCount)", systemImage: "paperclip")
                        }
                    }
                }
                Section {
                    Picker("To", selection: $forwarding.target) {
                        Text("Choose a chat").tag(nil as ForwardTarget?)
                        ForEach(chat.rooms) { room in
                            Label(room.title ?? room.id, systemImage: "person.2")
                                .tag(ForwardTarget.room(room.id) as ForwardTarget?)
                        }
                        ForEach(chat.orderedAgents) { agent in
                            Label(agent.displayName, systemImage: "cpu")
                                .tag(ForwardTarget.agent(agent.agentName) as ForwardTarget?)
                        }
                    }
                    .accessibilityIdentifier("conversation.forwardTarget")
                    TextField("Note", text: Binding(
                        get: { forwarding.note },
                        set: { forwarding.note = MessageForwarding.limitedNote($0) }
                    ), axis: .vertical)
                    .lineLimit(1...5)
                    .accessibilityIdentifier("conversation.forwardNote")
                } footer: {
                    Text("\(forwarding.note.utf16.count) / 1000")
                }
                .disabled(forwarding.isSending)
                if let failure = forwarding.failure {
                    Text(verbatim: failure).foregroundStyle(.red)
                }
            }
            .navigationTitle("Forward message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { forwarding.clear() }.disabled(forwarding.isSending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if forwarding.isSending {
                        ProgressView()
                    } else {
                        Button("Forward", action: send)
                            .disabled(forwarding.target == nil)
                            .accessibilityIdentifier("conversation.forwardSend")
                    }
                }
            }
        }
        .interactiveDismissDisabled(forwarding.isSending)
        .onDisappear { forwarding.clear() }
    }

    private func send() {
        guard let source = forwarding.source else { return }
        forwarding.send { target in
            try await chat.forwardDestination(target, clientInstanceId: clientInstanceId)
        } valid: {
            model.conversationId == source.conversationID && !model.machine.deletedEventIDs.contains(source.id)
        } post: { id, body in
            try await chat.forward(body, to: id, source: model)
        }
    }
}
