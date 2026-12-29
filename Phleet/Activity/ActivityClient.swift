import Foundation

struct ActivitySession: Decodable {
    let signedIn: Bool
    let role: String?

    func requireOwner() throws {
        guard signedIn, role == "owner" else { throw ActivityAccessError.notOwner }
    }
}

enum ActivityAccessError: Error { case notOwner }

struct ActivitySocket {
    let frames: AsyncThrowingStream<ActivityFrame, Error>
    let close: () -> Void
}

@MainActor
protocol ActivityReading {
    func checkOwner() async throws
    func stream(_ query: ActivityQuery, before: String?) async throws -> ActivityStreamPage
    func page(_ query: ActivityQuery, before: Int64?) async throws -> ActivityPage
    func steps(_ id: Int64, after: Int) async throws -> ActivityStepsPage
    func open() async throws -> ActivitySocket
}

/// Uses the device bearer and the same ephemeral, redirect-refusing transport as Control.
/// Check the server's role on the same bearer before any Activity route, including the upgrade.
@MainActor
struct ActivityClient: ActivityReading {
    let tokens: AccessTokenHolder
    let connection: ControlConnection
    let session: URLSession
    var onSessionRole: ((SessionRole) -> Void)?

    func checkOwner() async throws {
        try await authorized { _ in () }
    }

    func page(_ query: ActivityQuery, before: Int64? = nil) async throws -> ActivityPage {
        var parameters = [URLQueryItem(name: "filter", value: query.filter.rawValue),
                          URLQueryItem(name: "limit", value: "100")]
        if let agent = query.agent { parameters.append(URLQueryItem(name: "agent", value: agent)) }
        if let before { parameters.append(URLQueryItem(name: "before", value: String(before))) }
        return try await authorized {
            try await get("/api/activity", connection: $0, query: parameters)
        }
    }

    func stream(_ query: ActivityQuery, before: String?) async throws -> ActivityStreamPage {
        var parameters = [URLQueryItem(name: "filter", value: query.filter.rawValue),
                          URLQueryItem(name: "limit", value: "100")]
        if let agent = query.agent { parameters.append(URLQueryItem(name: "agent", value: agent)) }
        if let before { parameters.append(URLQueryItem(name: "before", value: before)) }
        return try await authorized {
            try await get("/api/activity/stream", connection: $0, query: parameters)
        }
    }

    func steps(_ id: Int64, after: Int) async throws -> ActivityStepsPage {
        try await authorized {
            try await get("/api/activity/\(id)/steps", connection: $0, query: [
                URLQueryItem(name: "after", value: String(after)),
                URLQueryItem(name: "limit", value: "200")
            ])
        }
    }

    func open() async throws -> ActivitySocket {
        try await authorized { connection in
            var request = try ControlRequest.make(connection: connection, method: "GET", percentEncodedPath: "/ws/activity")
            guard let url = request.url, var target = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  target.scheme == "https" else { throw ControlAPIError.accessDenied }
            target.scheme = "wss"
            request.url = target.url
            let socket = session.webSocketTask(with: request)
            socket.resume()

            do {
                // A pong confirms the upgrade. The server subscribes before accepting it.
                try await withTaskCancellationHandler {
                    try await Self.ping(socket)
                } onCancel: {
                    socket.cancel(with: .goingAway, reason: nil)
                }
                try Task.checkCancellation()
            } catch {
                socket.cancel(with: .goingAway, reason: nil)
                if (socket.response as? HTTPURLResponse)?.statusCode == 401 { throw ControlAPIError.unauthorized }
                throw error
            }

            let frames = AsyncThrowingStream<ActivityFrame, Error> { continuation in
                let pump = Task {
                    do {
                        while !Task.isCancelled {
                            let data: Data
                            switch try await socket.receive() {
                            case .string(let text): data = Data(text.utf8)
                            case .data(let bytes): data = bytes
                            @unknown default: continue
                            }
                            if let frame = ActivityFrame.decode(data) { continuation.yield(frame) }
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                let keepAlive = Task {
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(15))
                            try await Self.ping(socket)
                        }
                    } catch {
                        if !Task.isCancelled { continuation.finish(throwing: error) }
                    }
                }
                continuation.onTermination = { _ in
                    keepAlive.cancel()
                    pump.cancel()
                    socket.cancel(with: .goingAway, reason: nil)
                }
            }
            return ActivitySocket(frames: frames, close: { socket.cancel(with: .goingAway, reason: nil) })
        }
    }

    private nonisolated static func ping(_ socket: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            socket.sendPing { error in
                if let error { ready.resume(throwing: error) }
                else { ready.resume() }
            }
        }
    }

    private func authorized<T>(_ read: (ControlConnection) async throws -> T) async throws -> T {
        try tokens.validateSession(for: connection)
        return try await tokens.authorized { token in
            let authenticated = connection.bearing(token)
            let principal: ActivitySession = try await get("/api/auth/session", connection: authenticated)
            try Task.checkCancellation()
            if principal.signedIn, let role = principal.role, role != "owner" {
                onSessionRole?(.member)
            }
            try principal.requireOwner()
            return try await read(authenticated)
        }
    }

    private func get<T: Decodable>(
        _ path: String, connection: ControlConnection, query: [URLQueryItem] = []
    ) async throws -> T {
        let request = try ControlRequest.make(connection: connection, method: "GET", percentEncodedPath: path, percentEncodedQuery: query)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ControlAPIError.transport("non-HTTP response") }
        if let failure = URLSessionControlAPIClient.failure(status: http.statusCode, body: data) { throw failure }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
