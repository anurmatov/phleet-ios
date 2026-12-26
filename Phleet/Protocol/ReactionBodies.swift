import Foundation

struct MessageReaction: Decodable, Equatable, Sendable, Identifiable {
    let emoji: String
    let actors: [ConversationActor]
    var id: String { emoji }
}

struct ReactionUpdate: Decodable, Equatable, Sendable {
    enum Action: String, Decodable, Sendable { case add, remove }

    let targetEventId: String
    let emoji: String
    let action: Action
    let actor: ConversationActor
}

struct ReactionBody: Encodable {
    let `protocol` = ProtocolVersion.current
    let emoji: String
}

struct ReactionsResponse: Decodable, ProtocolVersionedResponse {
    let protocolVersion: String?
    let eventId: String
    let reactions: [MessageReaction]
    let reactionsAsOfSeq: Int

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case eventId, reactions, reactionsAsOfSeq
    }
}
