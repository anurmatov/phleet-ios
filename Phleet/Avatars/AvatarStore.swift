import Foundation
import Observation
import UIKit

struct AvatarSession: Decodable {
    let userId: String?
    let displayName: String?
    var avatarVersion: String?
    var role: String?
    var signedIn: Bool?

    var sessionRole: SessionRole {
        // Only legacy authenticated sessions without a role default to owner.
        signedIn != false && (role == nil || role == "owner") ? .owner : .member
    }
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

/// In-memory only, one instance per sign-in. A locator includes the advertised version, so what is
/// held for one never goes out of date: a new picture is a new locator.
@MainActor
@Observable
final class AvatarStore {
    private struct Entry {
        let data: Data
        /// Decoded once, off the main thread. `nil` when the bytes are not a picture.
        let image: UIImage?
    }

    static let maxBytes = 512 * 1024
    private let origin: URL
    private let tokens: AccessTokenHolder
    private let serviceToken: AccessServiceToken?
    private let send: (URLRequest) async throws -> (Data, URLResponse)
    private var entries: [AvatarLocator: Entry] = [:]
    /// Least recently used first. Not observed, so finding an avatar here redraws nothing.
    @ObservationIgnored private var order: [AvatarLocator] = []
    private(set) var isActive = true
    var onSessionRole: ((SessionRole) -> Void)?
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
        entries[locator]?.data
    }

    func image(for locator: AvatarLocator) -> UIImage? {
        entries[locator]?.image
    }

    func load(_ locator: AvatarLocator) async {
        if entries[locator] != nil {
            markUsed(locator)
            return
        }
        guard let url = try? locator.url(origin: origin), isActive,
              let (data, response) = try? await request(url: url),
              response.statusCode == 200, !data.isEmpty, data.count <= Self.maxBytes else { return }
        let image = await Self.decoded(data)
        // Another row may have loaded the same avatar meanwhile.
        guard isActive, !Task.isCancelled, entries[locator] == nil else { return }
        entries[locator] = Entry(data: data, image: image)
        markUsed(locator)
        if order.count > 48 { entries[order.removeFirst()] = nil }
    }

    private nonisolated static func decoded(_ data: Data) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }

    func profile() async throws -> AvatarSession {
        let url = try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/api/auth/session")
        let (data, response) = try await request(url: url)
        guard response.statusCode == 200 else { throw FleetAPIError.unexpectedStatus(response.statusCode) }
        let profile = try JSONDecoder().decode(AvatarSession.self, from: data)
        currentProfile = profile
        onSessionRole?(profile.sessionRole)
        return profile
    }

    func updateProfile(jpeg: Data?) async throws -> String? {
        let url = try URLSessionFleetAPIClient.routeURL(origin: origin, path: "/api/avatars/me")
        let (data, response) = try await request(url: url, method: jpeg == nil ? "DELETE" : "PUT", body: jpeg)
        guard (200..<300).contains(response.statusCode) else { throw FleetAPIError.unexpectedStatus(response.statusCode) }
        let version = jpeg == nil ? nil : try JSONDecoder().decode(AvatarSession.self, from: data).avatarVersion
        currentProfile?.avatarVersion = version
        return version
    }

    private func markUsed(_ locator: AvatarLocator) {
        order.removeAll { $0 == locator }
        order.append(locator)
    }

    private func request(url: URL, method: String = "GET", body: Data? = nil)
        async throws -> (Data, HTTPURLResponse) {
        guard isActive else { throw CancellationError() }
        return try await tokens.authorized { token in
            guard isActive else { throw CancellationError() }
            var request = URLSessionFleetAPIClient.request(
                url: url, method: method, accessToken: token, serviceToken: serviceToken
            )
            request.cachePolicy = .reloadIgnoringLocalCacheData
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
