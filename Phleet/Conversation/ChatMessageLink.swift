import Foundation

/// A fragment identifies a message, never a server to send credentials to.
struct ChatMessageLink: Equatable {
    let target: String
    let eventID: String

    static func parse(_ url: URL, origin: URL? = nil) -> Self? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let fragment = parts.percentEncodedFragment else { return nil }
        if !url.absoluteString.hasPrefix("#") {
            guard let origin, parts.user == nil, parts.password == nil, parts.query == nil,
                  PreviewLink.normalized(url) == PreviewLink.normalized(origin),
                  PreviewLink.isWebURL(url) else { return nil }
        }
        let fields = fragment.split(separator: "/", omittingEmptySubsequences: false)
        guard fields.count == 3, fields[0] == "chat",
              let target = fields[1].removingPercentEncoding,
              let eventID = fields[2].removingPercentEncoding,
              ClientIdentifier.isValid(target.hasPrefix("room:") ? String(target.dropFirst(5)) : target),
              ClientIdentifier.isValid(eventID) else { return nil }
        return Self(target: target, eventID: eventID)
    }

    /// Keep pasted links tappable without interpreting the sender's words as Markdown.
    static func linking(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard text.contains("#chat/") else { return result }
        for word in text.split(whereSeparator: { $0.isWhitespace }) where word.contains("#chat/") {
            guard let url = URL(string: String(word)),
                  parse(url) != nil || (PreviewLink.isWebURL(url) && parse(url, origin: url) != nil),
                  let start = AttributedString.Index(word.startIndex, within: result),
                  let end = AttributedString.Index(word.endIndex, within: result) else { continue }
            result[start..<end].link = url
        }
        return result
    }

    func url(origin: URL) -> URL? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard var parts = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              let name = target.addingPercentEncoding(withAllowedCharacters: allowed),
              ClientIdentifier.isValid(eventID) else { return nil }
        if parts.path.isEmpty { parts.path = "/" }
        parts.percentEncodedFragment = "chat/\(name)/\(eventID)"
        return parts.url
    }
}
