import Foundation
import Observation

struct AvatarSession: Decodable {
    let userId: String?
    let displayName: String?
    let avatarVersion: String?
}

struct AvatarLocator: Hashable {
    let id: String
    let kind: String
    var version: String?
    var roomID: String?

    func url(origin: URL) throws -> URL? {
        guard let version, !version.isEmpty, !id.isEmpty else { return nil }
        let escaped = Self.segment(id)
        let kind = self.kind == "agent" ? "agent" : "user"
        let path: String
        if let roomID {
            path = "/v1/conversations/\(Self.segment(roomID))/avatars/\(kind)/\(escaped)"
        } else {
            path = "/api/avatars/\(kind)s/\(escaped)"
        }
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else { return nil }
        let base = components.percentEncodedPath
        components.percentEncodedPath = (base.hasSuffix("/") ? String(base.dropLast()) : base) + path
        components.queryItems = [URLQueryItem(name: "v", value: version)]
        return components.url
    }

    private static func segment(_ value: String) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if value == "." || value == ".." { return value.replacingOccurrences(of: ".", with: "%2E") }
        return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}

/// In-memory only, one instance per sign-in. URLs include the advertised cache version.
@MainActor
@Observable
final class AvatarStore {
    private struct Entry {
        let data: Data
        let etag: String?
    }

    static let maxBytes = 512 * 1024
    private let origin: URL
    private let tokens: AccessTokenHolder
    private let serviceToken: AccessServiceToken?
    private let send: (URLRequest) async throws -> (Data, URLResponse)
    private var entries: [URL: Entry] = [:]
    private var order: [URL] = []
    private(set) var isActive = true
    private(set) var currentProfile: AvatarSession?

    init(origin: URL, tokens: AccessTokenHolder, serviceToken: AccessServiceToken?,
         send: @escaping (URLRequest) async throws -> (Data, URLResponse)) {
        self.origin = origin
        self.tokens = tokens
        self.serviceToken = serviceToken
        self.send = send
    }

    func evict() {
        isActive = false
        currentProfile = nil
        entries.removeAll()
        order.removeAll()
    }

    func data(for locator: AvatarLocator) -> Data? {
        guard let url = try? locator.url(origin: origin) else { return nil }
        return entries[url]?.data
    }

    func load(_ locator: AvatarLocator) async {
        guard let url = try? locator.url(origin: origin), isActive else { return }
        let existing = entries[url]
        do {
            let (data, response) = try await request(url: url, etag: existing?.etag)
            guard isActive, !Task.isCancelled else { return }
            switch response.statusCode {
            case 304:
                if let existing { store(existing, at: url) }
            case 404:
                entries[url] = nil
                order.removeAll { $0 == url }
            case 200 where !data.isEmpty && data.count <= Self.maxBytes:
                store(Entry(data: data, etag: response.value(forHTTPHeaderField: "ETag")), at: url)
            default: break
            }
        } catch { /* Keep a usable previous version when the network is down. */ }
    }

    func profile() async throws -> AvatarSession {
        let url = try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/api/auth/session")
        let (data, response) = try await request(url: url)
        guard response.statusCode == 200 else { throw FleetAPIError.unexpectedStatus(response.statusCode) }
        let profile = try JSONDecoder().decode(AvatarSession.self, from: data)
        currentProfile = profile
        return profile
    }

    func updateProfile(jpeg: Data?) async throws -> String? {
        let url = try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/api/avatars/me")
        let (data, response) = try await request(url: url, method: jpeg == nil ? "DELETE" : "PUT", body: jpeg)
        guard (200..<300).contains(response.statusCode) else { throw FleetAPIError.unexpectedStatus(response.statusCode) }
        let version = jpeg == nil ? nil : try JSONDecoder().decode(AvatarSession.self, from: data).avatarVersion
        if let profile = currentProfile {
            currentProfile = AvatarSession(userId: profile.userId, displayName: profile.displayName, avatarVersion: version)
        }
        return version
    }

    private func store(_ entry: Entry, at url: URL) {
        order.removeAll { $0 == url }
        entries[url] = entry
        order.append(url)
        if order.count > 48 { entries[order.removeFirst()] = nil }
    }

    private func request(url: URL, method: String = "GET", etag: String? = nil, body: Data? = nil)
        async throws -> (Data, HTTPURLResponse) {
        guard isActive else { throw CancellationError() }
        return try await tokens.authorized { token in
            guard isActive else { throw CancellationError() }
            var request = URLSessionFleetAPIClient.request(
                url: url, method: method, accessToken: token, serviceToken: serviceToken
            )
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
            if let body {
                request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
                request.httpBody = body
            }
            let (data, response) = try await send(request)
            guard isActive, !Task.isCancelled else { throw CancellationError() }
            guard let http = response as? HTTPURLResponse else { throw FleetAPIError.transport("non-HTTP response") }
            if http.statusCode == 401 { throw FleetAPIError.unauthorized }
            return (data, http)
        }
    }
}
