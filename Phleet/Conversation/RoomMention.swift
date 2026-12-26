import Foundation

/// Completes the mention currently being typed at the end of the draft.
struct RoomMention {
    let prefix: String
    let matches: [String]

    init?(_ draft: String, agents: [String]) {
        guard let at = draft.lastIndex(of: "@") else { return nil }
        let prefix = draft[..<at]
        if let before = prefix.last, before.isLetter || before.isNumber || "_.+/@-".contains(before) {
            return nil
        }
        let query = draft[draft.index(after: at)...]
        guard query.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) }) else { return nil }
        self.prefix = String(prefix)
        matches = agents.filter { $0.lowercased().hasPrefix(query.lowercased()) }
    }

    func replacing(with agent: String) -> String { prefix + "@" + agent + " " }
}
