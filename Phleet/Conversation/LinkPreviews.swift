import Foundation

enum PreviewLink {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    final class Scan {
        let url: URL?
        init(_ url: URL?) { self.url = url }
    }

    private static let scans: NSCache<NSString, Scan> = {
        let cache = NSCache<NSString, Scan>()
        cache.countLimit = 256
        return cache
    }()

    static func first(in text: String, origin: URL? = nil) -> URL? {
        scan(text, origin: origin).url
    }

    static func scan(_ text: String, origin: URL?) -> Scan {
        let key = ((origin?.absoluteString ?? "") + "\n" + text) as NSString
        if let cached = scans.object(forKey: key) { return cached }
        let result = Scan(detect(text, origin: origin))
        scans.setObject(result, forKey: key)
        return result
    }

    private static func detect(_ text: String, origin: URL?) -> URL? {
        guard text.range(of: "http", options: .caseInsensitive) != nil else { return nil }
        for segment in ReplyMarkdown.segments(of: text) {
            guard case .prose(let prose) = segment else { continue }
            let parsed = ReplyMarkdown.inline(prose)
            for run in parsed.runs where run.inlinePresentationIntent?.contains(.code) != true {
                if let link = run.link {
                    if ChatMessageLink.parse(link, origin: origin) != nil { continue }
                    if isWebURL(link) { return link }
                }
                let words = String(parsed[run.range].characters)
                let matches = detector?.matches(in: words, range: NSRange(words.startIndex..., in: words)) ?? []
                for match in matches {
                    guard let range = Range(match.range, in: words), let link = match.url,
                          isWebURL(link), ChatMessageLink.parse(link, origin: origin) == nil else {
                        continue
                    }
                    let literal = words[range].lowercased()
                    if literal.hasPrefix("https://") || literal.hasPrefix("http://") { return link }
                }
            }
        }
        return nil
    }

    static func isWebURL(_ url: URL) -> Bool {
        ReplyMarkdown.isOpenable(url) && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }

    static func normalized(_ url: URL) -> URL? {
        guard isWebURL(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        parts.fragment = nil
        if (parts.scheme == "http" && parts.port == 80) || (parts.scheme == "https" && parts.port == 443) {
            parts.port = nil
        }
        if parts.path.isEmpty { parts.path = "/" }
        return parts.url
    }
}

/// Shared by all threads of one sign-in. Readers share an in-flight fetch even if a row disappears.
@MainActor
final class LinkPreviewCache {
    struct Result {
        let preview: LinkPreview?
    }

    private let fetch: (URL) async -> LinkPreview?
    private var results: [URL: Result] = [:]
    private var order: [URL] = []
    private var inFlight: [URL: Task<LinkPreview?, Never>] = [:]
    private var active = true

    init(fetch: @escaping (URL) async -> LinkPreview?) {
        self.fetch = fetch
    }

    /// A result with no preview is a cached negative response, not a miss.
    func cached(_ url: URL) -> Result? {
        guard active, let key = PreviewLink.normalized(url) else { return nil }
        return results[key]
    }

    func load(_ url: URL) async -> LinkPreview? {
        guard active, let key = PreviewLink.normalized(url) else { return nil }
        if let result = results[key] { return result.preview }
        if let task = inFlight[key] {
            let preview = await task.value
            return active ? preview : nil
        }
        guard inFlight.count < 100 else { return nil }
        let task = Task { [fetch] in await fetch(key) }
        inFlight[key] = task
        let preview = await task.value
        guard active else { return nil }
        inFlight[key] = nil
        results[key] = Result(preview: preview)
        order.append(key)
        if order.count > 100 {
            results[order.removeFirst()] = nil
        }
        return preview
    }

    func evict() {
        active = false
        for task in inFlight.values { task.cancel() }
        inFlight.removeAll()
        results.removeAll()
        order.removeAll()
    }
}
