import Foundation

enum ComposerAction: Equatable {
    case mic, stopRecording, cancelDictation, send

    static func select(
        text: String, hasAttachments: Bool, stt: Bool, state: ConversationSpeech.State
    ) -> Self {
        guard stt else { return .send }
        switch state {
        case .recording: return .stopRecording
        case .requestingPermission, .transcribing: return .cancelDictation
        default:
            let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return hasText || hasAttachments ? .send : .mic
        }
    }
}
