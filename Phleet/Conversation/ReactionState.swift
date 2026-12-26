import Foundation

struct ReactionState {
    private struct Key: Hashable {
        let emoji: String
        let kind: String
        let actorID: String

        init(emoji: String, actor: ConversationActor) {
            self.emoji = emoji
            kind = actor.kind
            actorID = actor.id
        }
    }

    private struct Delta {
        let seq: Int
        let actor: ConversationActor?
    }

    private struct Message {
        var watermark: Int?
        var snapshot: [Key: ConversationActor] = [:]
        var deltas: [Key: Delta] = [:]
    }

    private var messages: [String: Message] = [:]

    func reactions(for eventID: String) -> [MessageReaction] {
        guard let message = messages[eventID] else { return [] }
        var values = message.snapshot
        for (key, delta) in message.deltas { values[key] = delta.actor }
        let grouped = Dictionary(grouping: values, by: { $0.key.emoji })
        return grouped.keys.sorted().map { emoji in
            let actors = (grouped[emoji] ?? []).map(\.value)
                .sorted { ($0.name, $0.kind, $0.id) < ($1.name, $1.kind, $1.id) }
            return MessageReaction(emoji: emoji, actors: actors)
        }
    }

    mutating func apply(_ update: ReactionUpdate, seq: Int) {
        let id = update.targetEventId
        let key = Key(emoji: update.emoji, actor: update.actor)
        var message = messages[id] ?? Message()
        guard seq > (message.watermark ?? -1),
              seq > (message.deltas[key]?.seq ?? -1) else { return }
        message.deltas[key] = Delta(seq: seq, actor: update.action == .add ? update.actor : nil)
        messages[id] = message
    }

    mutating func snapshot(_ reactions: [MessageReaction], for eventID: String, asOf seq: Int) {
        var message = messages[eventID] ?? Message()
        guard seq >= (message.watermark ?? -1) else { return }
        message.watermark = seq
        message.snapshot.removeAll()
        for reaction in reactions {
            for actor in reaction.actors {
                message.snapshot[Key(emoji: reaction.emoji, actor: actor)] = actor
            }
        }
        message.deltas = message.deltas.filter { $0.value.seq > seq }
        messages[eventID] = message
    }

    mutating func apply(_ page: CatchUpResponse) {
        if let seq = page.reactionsAsOfSeq {
            for event in page.events {
                snapshot(page.reactions[event.eventId] ?? [], for: event.eventId, asOf: seq)
            }
        }
        for event in page.events {
            if let update = event.reactionUpdate, let seq = event.seq { apply(update, seq: seq) }
        }
    }
}
