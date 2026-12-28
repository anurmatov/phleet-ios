import SwiftUI

/// The emoji on a message. Nothing at all where there are none; `AddReactionButton` adds the first.
struct MessageReactionsView: View {
    let model: ConversationModel
    let eventID: String
    let principalID: String?
    @State private var shownReaction: MessageReaction?

    var body: some View {
        let reactions = model.reactions.reactions(for: eventID)
        if !reactions.isEmpty {
            // As wide as its chips, so it sits on its message's side; it scrolls once they do not fit.
            ViewThatFits(in: .horizontal) {
                chips(reactions)
                ScrollView(.horizontal, showsIndicators: false) { chips(reactions) }
            }
            .font(.caption)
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
    }

    private func chips(_ reactions: [MessageReaction]) -> some View {
        HStack(spacing: 4) {
            ForEach(reactions) { reaction in
                let mine = owns(reaction)
                Button {
                    Task { await model.setReaction(eventID: eventID, emoji: reaction.emoji, add: !mine) }
                } label: {
                    Text("\(reaction.emoji) \(reaction.actors.count)")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(mine ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!model.canReact || model.reactionWrites.contains(eventID))
                .accessibilityLabel("\(reaction.emoji), \(reaction.actors.count) reactions")
                .accessibilityAddTraits(mine ? .isSelected : [])
                .accessibilityIdentifier("reaction.chip")
                .accessibilityAction(named: Text("Who reacted")) { shownReaction = reaction }
                .contextMenu {
                    Button("Who reacted") { shownReaction = reaction }
                }
            }
        }
    }

    private func owns(_ reaction: MessageReaction) -> Bool {
        reaction.actors.contains { $0.kind != "agent" && $0.id == principalID }
    }
}

/// Opens the emoji picker for one message, from the row under it.
struct AddReactionButton: View {
    let model: ConversationModel
    let eventID: String
    @State private var showsPicker = false
    @State private var showsCustom = false
    @State private var emoji = ""

    private let quick = ["👍", "❤️", "😂", "🎉", "👀", "🙏"]

    var body: some View {
        if model.canReact {
            Button {
                showsCustom = false
                emoji = ""
                showsPicker = true
            } label: {
                Image(systemName: "face.smiling")
                    .imageScale(.small)
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.reactionWrites.contains(eventID))
            .accessibilityLabel("Add reaction")
            .accessibilityIdentifier("reaction.open")
            .popover(isPresented: $showsPicker) {
                VStack(spacing: 8) {
                    HStack(spacing: 0) {
                        ViewThatFits(in: .horizontal) {
                            quickButtons
                            ScrollView(.horizontal) { quickButtons }
                        }
                        Button {
                            showsCustom.toggle()
                        } label: {
                            Image(systemName: "plus.circle")
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Use the emoji keyboard")
                        .accessibilityIdentifier("reaction.custom")
                    }
                    .font(.title2)
                    .buttonStyle(.plain)
                    if showsCustom {
                        HStack {
                            TextField("Use the emoji keyboard", text: $emoji)
                                .textFieldStyle(.roundedBorder)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .onSubmit { pick(emoji) }
                            Button("Add") { pick(emoji) }
                                .buttonStyle(.borderedProminent)
                                .disabled(emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                .disabled(model.reactionWrites.contains(eventID))
                .padding(8)
                .presentationCompactAdaptation(.popover)
            }
        }
    }

    private var quickButtons: some View {
        HStack(spacing: 0) {
            ForEach(quick, id: \.self) { candidate in
                Button { pick(candidate) } label: {
                    Text(verbatim: candidate)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("reaction.pick." + candidate)
            }
        }
    }

    private func pick(_ value: String) {
        showsPicker = false
        emoji = ""
        let picked = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !picked.isEmpty else { return }
        Task { await model.setReaction(eventID: eventID, emoji: picked, add: true) }
    }
}
