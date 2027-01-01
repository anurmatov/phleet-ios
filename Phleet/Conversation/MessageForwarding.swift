import Foundation
import Observation

enum ForwardTarget: Hashable {
    case room(String)
    case agent(String)
}

@MainActor
@Observable
final class MessageForwarding {
    struct Source: Identifiable {
        let id: String
        let conversationID: String
        let preview: String
        let attachmentCount: Int
    }

    // Match the server's UTF-16 limit without cutting a composed character in half.
    static let noteLimit = 1000

    static func limitedNote(_ text: String) -> String {
        var units = 0
        return String(text.prefix { character in
            units += String(character).utf16.count
            return units <= noteLimit
        })
    }

    var source: Source?
    var target: ForwardTarget? { didSet { if oldValue != target { resetRequest() } } }
    var note = "" { didSet { if oldValue != note { resetRequest() } } }
    private(set) var failure: String?
    var confirmed = false
    private var submissionID = ""
    private var task: Task<Void, Never>?
    var isSending: Bool { task != nil }

    private func resetRequest() {
        submissionID = "s_" + ClientIdentifier.random()
        failure = nil
    }

    func clear() {
        task?.cancel()
        task = nil
        source = nil
        target = nil
        note = ""
        failure = nil
    }

    @discardableResult
    func send(
        resolve: @escaping (ForwardTarget) async throws -> String,
        valid: @escaping () -> Bool,
        post: @escaping (String, ForwardBody) async throws -> Void
    ) -> Task<Void, Never>? {
        guard !isSending, let source, let target, note.utf16.count <= Self.noteLimit else { return nil }
        let body = ForwardBody(submissionId: submissionID, sourceConversationId: source.conversationID,
                               sourceEventId: source.id, note: note)
        failure = nil
        task = Task {
            guard !Task.isCancelled else { return }
            guard valid() else { clear(); return }
            do {
                let id = try await resolve(target)
                try Task.checkCancellation()
                guard valid() else { clear(); return }
                try await post(id, body)
                try Task.checkCancellation()
                clear()
                confirmed = true
            } catch {
                guard !Task.isCancelled else { return }
                guard valid() else { clear(); return }
                task = nil
                failure = Self.message(for: error)
            }
        }
        return task
    }

    static func message(for error: Error) -> String {
        guard case let FleetAPIError.refused(code, status, _) = error else {
            return String(localized: "Couldn't forward. Try again.")
        }
        switch (code, status) {
        case (.conversationNotFound, 404), (.agentUnavailable, 409):
            return String(localized: "This chat is unavailable.")
        case (.unknown("event_not_found"), 404):
            return String(localized: "This message is unavailable.")
        case (.unknown("attachment_gone"), 410):
            return String(localized: "An attachment is no longer available.")
        case (.unknown("attachment_limit"), 409), (.internalError, 507):
            return String(localized: "Not enough room for the attachments.")
        case (.payloadTooLarge, 413):
            return String(localized: "The message or note is too long.")
        case (.idempotencyConflict, 409):
            return String(localized: "Forwarding conflict. Check the destination chat.")
        default:
            return String(localized: "Couldn't forward. Try again.")
        }
    }
}
