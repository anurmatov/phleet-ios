import Foundation

struct ForwardBody: Encodable, Equatable, Sendable {
    let `protocol` = ProtocolVersion.current
    let submissionId: String
    let sourceConversationId: String
    let sourceEventId: String
    let note: String?

    init(submissionId: String, sourceConversationId: String, sourceEventId: String, note: String) {
        self.submissionId = submissionId
        self.sourceConversationId = sourceConversationId
        self.sourceEventId = sourceEventId
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        self.note = trimmed.isEmpty ? nil : trimmed
    }
}

struct ForwardedMessage: Decodable, Equatable, Sendable {
    let fromKind: String
    let fromName: String
    let note: String?

    private enum CodingKeys: CodingKey { case fromKind, fromName, note }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        fromKind = try fields.decode(String.self, forKey: .fromKind)
        fromName = try fields.decode(String.self, forKey: .fromName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fromName.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .fromName, in: fields, debugDescription: "Missing author")
        }
        let value = fields.lenient(String.self, .note)?.trimmingCharacters(in: .whitespacesAndNewlines)
        note = value?.isEmpty == true ? nil : value
    }

    func body(_ text: String) -> String {
        guard let note else { return text }
        if text == note { return "" }
        let prefix = note + "\n\n"
        return text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    }
}
