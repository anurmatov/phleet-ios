import Foundation

struct RoomBody: Encodable {
    let protocolVersion = ProtocolVersion.current
    let title: String
    let memberIds: [String]
    let agentNames: [String]

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case title, memberIds, agentNames
    }
}

struct RoomResponse: Decodable, ProtocolVersionedResponse {
    let protocolVersion: String?
    let room: ConversationSummary

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case room
    }
}

struct MuteRoomBody: Encodable {
    let protocolVersion = ProtocolVersion.current
    let muted: Bool

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case muted
    }
}

struct RoomMember: Decodable, Identifiable {
    let userId: String
    let displayName: String
    let revokedAt: String?

    var id: String { userId }
}

struct RoomMemberList: Decodable {
    let users: [RoomMember]
}

extension ConversationActor {
    func senderLabel(for principalId: String?) -> String {
        if kind == "agent" { return String(localized: "\(name) (agent)") }
        return id == principalId ? String(localized: "conversation.speaker.you") : name
    }
}
