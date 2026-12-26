import Foundation
import Intents

/// Donates recipient metadata only, never the shared text or attachments.
@MainActor
final class MessageSuggestions {
    private let donateInteraction: (INInteraction) async -> Void
    private let deleteInteractions: () async -> Void
    private var pending: Task<Void, Never>?

    init(
        donate: @escaping (INInteraction) async -> Void,
        deleteAll: @escaping () async -> Void
    ) {
        donateInteraction = donate
        deleteInteractions = deleteAll
    }

    static func live() -> MessageSuggestions {
        MessageSuggestions(
            donate: { interaction in
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    interaction.donate { _ in done.resume() }
                }
            },
            deleteAll: { try? await INInteraction.deleteAll() }
        )
    }

    @discardableResult
    func donate(to agent: ChatAgent, avatar: Data?, isCurrent: @escaping @MainActor () -> Bool) -> Task<Void, Never> {
        let name = INSpeakableString(spokenPhrase: agent.displayName)
        let intent = INSendMessageIntent(
            recipients: nil, outgoingMessageType: .outgoingMessageText, content: nil,
            speakableGroupName: name, conversationIdentifier: agent.agentName,
            serviceName: nil, sender: nil, attachments: nil
        )
        if let avatar {
            intent.setImage(INImage(imageData: avatar), forParameterNamed: \.speakableGroupName)
        }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .outgoing
        let previous = pending
        let task = Task { [donateInteraction] in
            await previous?.value
            guard isCurrent() else { return }
            await donateInteraction(interaction)
            // The containing app can sign out while an extension donation is in flight.
            if !isCurrent() {
                try? await INInteraction.delete(with: [interaction.identifier])
            }
        }
        pending = task
        return task
    }

    @discardableResult
    func clear() -> Task<Void, Never> {
        let previous = pending
        let task = Task { [deleteInteractions] in
            await previous?.value
            await deleteInteractions()
        }
        pending = task
        return task
    }
}
