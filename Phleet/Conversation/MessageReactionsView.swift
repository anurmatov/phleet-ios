import SwiftUI

struct MessageReactionsView: View {
    let model: ConversationModel
    let eventID: String
    let principalID: String?
    @State private var showsPicker = false
    @State private var shownReaction: MessageReaction?
    @State private var emoji = ""

    private let quick = ["👍", "❤️", "😂", "🎉", "👀", "🙏"]

    var body: some View {
        let reactions = model.reactions.reactions(for: eventID)
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(reactions) { reaction in
                    let mine = owns(reaction)
                    Button {
                        update(reaction.emoji, add: !mine)
                    } label: {
                        Text("\(reaction.emoji) \(reaction.actors.count)")
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(mine ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canWrite)
                    .accessibilityLabel("\(reaction.emoji), \(reaction.actors.count) reactions")
                    .accessibilityAddTraits(mine ? .isSelected : [])
                    .accessibilityIdentifier("reaction.chip")
                    .accessibilityAction(named: Text("Who reacted")) { shownReaction = reaction }
                    .contextMenu {
                        Button("Who reacted") { shownReaction = reaction }
                    }
                }
                if canWrite {
                    Button {
                        showsPicker = true
                    } label: {
                        Image(systemName: "face.smiling")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add reaction")
                    .accessibilityIdentifier("reaction.open")
                }
            }
        }
        .font(.caption)
        .sheet(isPresented: $showsPicker) {
            VStack(spacing: 16) {
                Text("Add reaction").font(.headline)
                HStack {
                    ForEach(quick, id: \.self) { candidate in
                        Button(candidate) { pick(candidate) }
                            .font(.title2)
                            .accessibilityIdentifier("reaction.pick." + candidate)
                    }
                }
                TextField("Use the emoji keyboard", text: $emoji)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { pick(emoji) }
                Button("Add") { pick(emoji) }
                    .disabled(emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
            .presentationDetents([.medium])
        }
        .sheet(item: $shownReaction) { reaction in
            NavigationStack {
                List(Array(reaction.actors.enumerated()), id: \.offset) { _, actor in
                    Text(verbatim: actor.senderLabel(for: principalID))
                }
                .navigationTitle(Text(verbatim: reaction.emoji))
            }
            .presentationDetents([.medium])
        }
    }

    private var canWrite: Bool { model.canReact && !model.reactionWrites.contains(eventID) }

    private func owns(_ reaction: MessageReaction) -> Bool {
        reaction.actors.contains { $0.kind != "agent" && $0.id == principalID }
    }

    private func pick(_ value: String) {
        showsPicker = false
        emoji = ""
        update(value.trimmingCharacters(in: .whitespacesAndNewlines), add: true)
    }

    private func update(_ value: String, add: Bool) {
        guard !value.isEmpty else { return }
        Task { await model.setReaction(eventID: eventID, emoji: value, add: add) }
    }
}
