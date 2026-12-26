import Foundation

struct RoomBody: Encodable {
    let protocolVersion = ProtocolVersion.current
    let title: String?
    let memberIds: [String]?
    let agentNames: [String]?

    func omittingUnchanged(
        from original: ConversationSummary,
        selectedMembers: Set<String>,
        selectedAgents: Set<String>
    ) -> RoomBody {
        // Compare the raw selections from the sheet, not the filtered outgoing lists.
        // A directory change alone does not mean the owner edited a participant list.
        RoomBody(
            title: title == original.title ? nil : title,
            memberIds: selectedMembers == Set(original.members ?? []) ? nil : memberIds,
            agentNames: selectedAgents == Set(original.agents ?? []) ? nil : agentNames
        )
    }

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case title, memberIds, agentNames
    }
}

struct RoomParticipant: Decodable, Equatable, Sendable, Identifiable {
    let kind: String
    let id: String
    let avatarVersion: String?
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
