import Foundation

/// A response that carries the protocol field, so it can be verified rather than assumed.
protocol ProtocolVersionedResponse {
    var protocolVersion: String? { get }
}

extension SessionResponse: ProtocolVersionedResponse {}
extension OpenConversationResponse: ProtocolVersionedResponse {}
extension CatchUpResponse: ProtocolVersionedResponse {}
extension SubmissionAcceptedResponse: ProtocolVersionedResponse {}
extension CursorAcceptedResponse: ProtocolVersionedResponse {}
extension ConversationListResponse: ProtocolVersionedResponse {}
extension CancelAcceptedResponse: ProtocolVersionedResponse {}
extension ReserveAttachmentResponse: ProtocolVersionedResponse {}
extension SealedAttachmentResponse: ProtocolVersionedResponse {}

private struct TranscriptionResponse: Decodable, ProtocolVersionedResponse {
    let protocolVersion: String?
    let text: String

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol"
        case text
    }
}

private struct SynthesisBody: Encodable {
    let text: String
}

/// The `URLSession` implementation of the chat routes.
///
/// The access token is carried in `Authorization` and appears in no URL — query, path or
/// fragment — on any request here. URLs are retained by intermediaries, access logs and crash
/// reports; headers are not.
///
/// The chat service is reached through the same address as the orchestrator, so a request goes
/// through the same access proxy with the same service token, on a session that follows no
/// redirect and keeps no cookie (`ControlTransport.makeSession`).
final class URLSessionFleetAPIClient: FleetAPIClient {

    private let session: URLSession
    private let serviceToken: AccessServiceToken?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(session: URLSession, serviceToken: AccessServiceToken?) {
        self.session = session
        self.serviceToken = serviceToken
    }

    // MARK: - Routes

    func linkPreview(origin: URL, accessToken: String, url: URL) async -> LinkPreview? {
        guard let route = try? Self.routeURL(
            origin: origin, path: "/v1/link-preview", query: [URLQueryItem(name: "url", value: url.absoluteString)]
        ) else { return nil }
        var request = Self.request(url: route, method: "GET", accessToken: accessToken, serviceToken: serviceToken)
        request.timeoutInterval = 10
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await checkedData(request), response.statusCode == 200 else {
            return nil
        }
        return try? decoder.decode(LinkPreview.self, from: data)
    }

    func session(origin: URL, accessToken: String) async throws -> SessionResponse {
        let request = Self.request(
            url: try Self.routeURL(origin: origin, path: "/v1/session"),
            method: "GET",
            accessToken: accessToken,
            serviceToken: serviceToken
        )
        return try await perform(request)
    }

    func transcribeAudio(
        origin: URL, accessToken: String, data: Data, filename: String, mimeType: String
    ) async throws -> String {
        let filenameCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-")
        let typeCharacters = filenameCharacters.union(CharacterSet(charactersIn: "/+"))
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024,
              !filename.isEmpty, filename.unicodeScalars.allSatisfy(filenameCharacters.contains),
              mimeType.hasPrefix("audio/"), mimeType.unicodeScalars.allSatisfy(typeCharacters.contains)
        else { throw FleetAPIError.decoding("invalid audio part") }

        let boundary = UUID().uuidString
        var request = Self.request(
            url: try Self.routeURL(origin: origin, path: "/v1/speech/transcribe"),
            method: "POST", accessToken: accessToken, serviceToken: serviceToken
        )
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data(("--\(boundary)\r\n"
            + "Content-Disposition: form-data; name=\"audio\"; filename=\"\(filename)\"\r\n"
            + "Content-Type: \(mimeType)\r\n\r\n").utf8)
        body.append(data)
        body.append(contentsOf: "\r\n--\(boundary)--\r\n".utf8)
        request.httpBody = body
        let transcript: TranscriptionResponse = try await perform(request)
        return transcript.text
    }

    func synthesizeSpeech(origin: URL, accessToken: String, text: String) async throws -> Data {
        var request = Self.request(
            url: try Self.routeURL(origin: origin, path: "/v1/speech/synthesize"),
            method: "POST", accessToken: accessToken, serviceToken: serviceToken
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(SynthesisBody(text: Self.speechPrefix(text)))
        let (data, http) = try await checkedData(request)
        guard http.mimeType == "audio/mpeg", !data.isEmpty else {
            throw FleetAPIError.decoding("expected MP3 audio")
        }
        return data
    }

    /// The server measures UTF-16 units; never split a composed character to meet its limit.
    static func speechPrefix(_ text: String) -> String {
        var count = 0
        return String(text.prefix(while: { character in
            count += String(character).utf16.count
            return count <= 2000
        }))
    }

    func openConversation(
        origin: URL,
        accessToken: String,
        externalRef: String,
        agent: String,
        clientInstanceId: String
    ) async throws -> OpenConversationResponse {
        try await post(
            origin: origin,
            path: "/v1/conversations",
            accessToken: accessToken,
            body: OpenConversationBody(
                externalRef: externalRef,
                agent: agent,
                clientInstanceId: clientInstanceId
            )
        )
    }

    func catchUp(
        origin: URL,
        accessToken: String,
        conversationId: String,
        afterSeq: Int,
        limit: Int
    ) async throws -> CatchUpResponse {
        try await events(
            origin: origin, accessToken: accessToken, conversationId: conversationId,
            cursor: URLQueryItem(name: "afterSeq", value: String(afterSeq)), limit: limit
        )
    }

    func history(
        origin: URL,
        accessToken: String,
        conversationId: String,
        beforeSeq: Int,
        limit: Int
    ) async throws -> CatchUpResponse {
        try await events(
            origin: origin, accessToken: accessToken, conversationId: conversationId,
            cursor: URLQueryItem(name: "beforeSeq", value: String(beforeSeq)), limit: limit
        )
    }

    func window(
        origin: URL, accessToken: String, conversationId: String, aroundEventId: String, limit: Int
    ) async throws -> CatchUpResponse {
        try await events(
            origin: origin, accessToken: accessToken, conversationId: conversationId,
            cursor: URLQueryItem(name: "aroundEventId", value: aroundEventId), limit: limit
        )
    }

    func window(
        origin: URL, accessToken: String, conversationId: String, aroundSeq: Int, limit: Int
    ) async throws -> CatchUpResponse {
        try await events(
            origin: origin, accessToken: accessToken, conversationId: conversationId,
            cursor: URLQueryItem(name: "aroundSeq", value: String(aroundSeq)), limit: limit
        )
    }

    func searchConversation(
        origin: URL, accessToken: String, conversationId: String, query: String,
        beforeSeq: Int?, limit: Int
    ) async throws -> ConversationSearchResponse {
        var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: String(limit))]
        if let beforeSeq { items.append(URLQueryItem(name: "beforeSeq", value: String(beforeSeq))) }
        let url = try Self.routeURL(
            origin: origin, path: "/v1/conversations/" + escaped(conversationId) + "/search", query: items
        )
        return try await perform(Self.request(
            url: url, method: "GET", accessToken: accessToken, serviceToken: serviceToken
        ))
    }

    private func events(
        origin: URL,
        accessToken: String,
        conversationId: String,
        cursor: URLQueryItem,
        limit: Int
    ) async throws -> CatchUpResponse {
        let target = try Self.routeURL(
            origin: origin,
            path: "/v1/conversations/" + escaped(conversationId) + "/events",
            query: [
                cursor,
                URLQueryItem(name: "limit", value: String(limit))
            ]
        )
        let request = Self.request(
            url: target,
            method: "GET",
            accessToken: accessToken,
            serviceToken: serviceToken
        )
        return try await perform(request)
    }

    func forward(origin: URL, accessToken: String, conversationId: String,
                 body: ForwardBody) async throws -> SubmissionAcceptedResponse {
        try Task.checkCancellation()
        return try await post(origin: origin, path: "/v1/conversations/" + escaped(conversationId) + "/forwards",
                              accessToken: accessToken, body: body)
    }

    func submit(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: SubmissionBody
    ) async throws -> SubmissionAcceptedResponse {
        try await post(
            origin: origin,
            path: "/v1/conversations/" + escaped(conversationId) + "/submissions",
            accessToken: accessToken,
            body: body
        )
    }

    func advanceCursor(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: CursorBody
    ) async throws -> CursorAcceptedResponse {
        try await post(
            origin: origin,
            path: "/v1/conversations/" + escaped(conversationId) + "/cursor",
            accessToken: accessToken,
            body: body
        )
    }

    func deleteMessage(origin: URL, accessToken: String, conversationId: String, eventId: String) async throws {
        let path = "/v1/conversations/" + escaped(conversationId) + "/events/" + escaped(eventId)
        let request = Self.request(
            url: try Self.routeURL(origin: origin, path: path),
            method: "DELETE", accessToken: accessToken, serviceToken: serviceToken
        )
        do {
            _ = try await checkedData(request)
        } catch FleetAPIError.refused(.unknown("event_not_found"), 404, _) {
            // Another participant already removed it. A missing conversation is not success.
        }
    }

    func setReaction(origin: URL, accessToken: String, conversationId: String,
                     eventId: String, emoji: String, add: Bool) async throws -> ReactionsResponse {
        let path = "/v1/conversations/" + escaped(conversationId) + "/events/" + escaped(eventId) + "/reactions"
        if add {
            return try await post(origin: origin, path: path, accessToken: accessToken,
                                  body: ReactionBody(emoji: emoji), method: "PUT")
        }
        let request = Self.request(
            url: try Self.routeURL(origin: origin, path: path, query: [URLQueryItem(name: "emoji", value: emoji)]),
            method: "DELETE", accessToken: accessToken, serviceToken: serviceToken
        )
        return try await perform(request)
    }

    func saveRoom(origin: URL, accessToken: String, id: String?, body: RoomBody) async throws -> RoomResponse {
        let path = "/v1/rooms" + (id.map { "/" + escaped($0) } ?? "")
        return try await post(
            origin: origin, path: path, accessToken: accessToken, body: body,
            method: id == nil ? "POST" : "PATCH"
        )
    }

    func closeRoom(origin: URL, accessToken: String, id: String) async throws {
        let request = Self.request(
            url: try Self.routeURL(origin: origin, path: "/v1/rooms/" + escaped(id)),
            method: "DELETE", accessToken: accessToken, serviceToken: serviceToken
        )
        _ = try await checkedData(request)
    }

    func muteRoom(origin: URL, accessToken: String, id: String, body: MuteRoomBody) async throws {
        var request = Self.request(
            url: try Self.routeURL(origin: origin, path: "/v1/rooms/" + escaped(id) + "/mute"),
            method: "PUT", accessToken: accessToken, serviceToken: serviceToken
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        _ = try await checkedData(request)
    }

    func conversations(origin: URL, accessToken: String) async throws -> ConversationListResponse {
        let request = Self.request(
            url: try Self.routeURL(origin: origin, path: "/v1/conversations"),
            method: "GET",
            accessToken: accessToken,
            serviceToken: serviceToken
        )
        return try await perform(request)
    }

    func cancel(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: CancelBody
    ) async throws -> CancelAcceptedResponse {
        try await post(
            origin: origin,
            // `:cancel` is a literal suffix on the identifier's own segment, not a segment.
            path: "/v1/conversations/" + escaped(conversationId) + ":cancel",
            accessToken: accessToken,
            body: body
        )
    }

    func reserveAttachment(
        origin: URL,
        accessToken: String,
        conversationId: String,
        body: ReserveAttachmentBody
    ) async throws -> ReserveAttachmentResponse {
        try await post(
            origin: origin,
            path: "/v1/conversations/" + escaped(conversationId) + "/attachments",
            accessToken: accessToken,
            body: body
        )
    }

    func uploadAttachment(
        origin: URL,
        uploadToken: String,
        attachmentId: String,
        contentType: String,
        data: Data
    ) async throws -> SealedAttachmentResponse {
        // The address is built here from the identifier, never taken from the reservation's
        // answer: the bytes and the token go to the server this phone is signed in to, whatever
        // that answer said. The token rides where a sign-in would, and no sign-in is sent.
        var request = Self.request(
            url: try Self.routeURL(origin: origin, path: Self.attachmentPath(attachmentId)),
            method: "PUT",
            accessToken: uploadToken,
            serviceToken: serviceToken
        )
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")

        let body: Data
        let response: URLResponse
        do {
            (body, response) = try await session.upload(for: request, from: data)
        } catch {
            throw FleetAPIError.transport(String(describing: type(of: error)))
        }
        return try decoded(body, response)
    }

    func attachmentContent(
        origin: URL,
        accessToken: String,
        attachmentId: String
    ) async throws -> Data {
        let request = Self.request(
            url: try Self.routeURL(origin: origin, path: Self.attachmentPath(attachmentId)),
            method: "GET",
            accessToken: accessToken,
            serviceToken: serviceToken
        )
        let (data, _) = try await checkedData(request)
        return data
    }

    private func checkedData(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw FleetAPIError.transport(String(describing: type(of: error)))
        }
        guard let http = response as? HTTPURLResponse else {
            throw FleetAPIError.transport("non-HTTP response")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw failure(status: http.statusCode, headers: http, data: data)
        }
        return (data, http)
    }

    /// The one address an attachment's bytes move through, in either direction.
    static func attachmentPath(_ attachmentId: String) -> String {
        let escaped = attachmentId.addingPercentEncoding(withAllowedCharacters: identifierCharacters)
            ?? attachmentId
        return "/v1/attachments/" + escaped + "/content"
    }

    // MARK: - Plumbing

    private func post<Body: Encodable, Response: Decodable & ProtocolVersionedResponse>(
        origin: URL,
        path: String,
        accessToken: String,
        body: Body,
        method: String = "POST"
    ) async throws -> Response {
        var request = Self.request(
            url: try Self.routeURL(origin: origin, path: path),
            method: method,
            accessToken: accessToken,
            serviceToken: serviceToken
        )
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        do {
            request.httpBody = try encoder.encode(body)
        } catch {
            throw FleetAPIError.decoding("request body could not be encoded")
        }
        return try await perform(request)
    }

    /// Builds a request with the credentials in headers and nowhere else.
    ///
    /// Static and reachable from the tests: where the secrets go is a property of this function.
    static func request(
        url: URL,
        method: String,
        accessToken: String,
        serviceToken: AccessServiceToken?
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        if let serviceToken {
            request.setValue(
                serviceToken.clientId,
                forHTTPHeaderField: ControlRequest.accessClientIdHeader
            )
            request.setValue(
                serviceToken.clientSecret,
                forHTTPHeaderField: ControlRequest.accessClientSecretHeader
            )
        }
        return request
    }

    private func perform<Response: Decodable & ProtocolVersionedResponse>(
        _ request: URLRequest
    ) async throws -> Response {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw FleetAPIError.transport(String(describing: type(of: error)))
        }

        return try decoded(data, response)
    }

    private func decoded<Response: Decodable & ProtocolVersionedResponse>(
        _ data: Data,
        _ response: URLResponse
    ) throws -> Response {
        guard let http = response as? HTTPURLResponse else {
            throw FleetAPIError.transport("non-HTTP response")
        }

        guard (200..<300).contains(http.statusCode) else {
            throw failure(status: http.statusCode, headers: http, data: data)
        }

        let decoded: Response
        do {
            decoded = try decoder.decode(Response.self, from: data)
        } catch {
            throw FleetAPIError.decoding(String(describing: Response.self))
        }

        // Verified, not assumed. A body that does not name this protocol version is not a body
        // this build knows how to believe.
        guard ProtocolVersion.isSupported(decoded.protocolVersion) else {
            throw FleetAPIError.protocolMismatch(decoded.protocolVersion)
        }
        return decoded
    }

    private func failure(status: Int, headers: HTTPURLResponse, data: Data) -> FleetAPIError {
        if status == 401 {
            // One case, nothing in it. Every auth failure is indistinguishable by contract, and
            // a richer type here would invite a UI that guesses which.
            return .unauthorized
        }
        if status == 429 {
            let header = headers.value(forHTTPHeaderField: "Retry-After")
            return .rateLimited(retryAfterSeconds: RetryAfterParser.seconds(from: header))
        }
        if let body = try? decoder.decode(ProtocolErrorBody.self, from: data) {
            return .refused(body.code, status: status, message: body.message)
        }
        return .unexpectedStatus(status)
    }

    /// Builds a route URL.
    ///
    /// Static and reachable from the tests on purpose: "the access token never appears in a URL"
    /// is a property of this function, and asserting it on a double that is handed the token as a
    /// parameter would prove nothing.
    static func routeURL(origin: URL, path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(url: origin, resolvingAgainstBaseURL: false) else {
            throw FleetAPIError.transport("malformed origin")
        }
        var base = components.path
        if base.hasSuffix("/") {
            base.removeLast()
        }
        components.path = base + path
        components.queryItems = query.isEmpty ? nil : query
        // URLComponents leaves "+" literal, but the server reads it as a space in a query.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")

        guard let built = components.url else {
            throw FleetAPIError.transport("malformed request URL")
        }
        return built
    }

    /// Identifiers are `[A-Za-z0-9_-]` by the shared rule, so this escapes nothing in practice —
    /// it is here so a value that somehow bypassed validation cannot reshape a path. The allowed
    /// set is exactly the identifier charset: escaping `-` or `_` would mangle a legitimate id.
    private func escaped(_ component: String) -> String {
        component.addingPercentEncoding(withAllowedCharacters: Self.identifierCharacters)
            ?? component
    }

    private static let identifierCharacters: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-_")
        return set
    }()
}
