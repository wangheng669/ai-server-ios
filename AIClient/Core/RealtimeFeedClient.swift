import Foundation

@MainActor
final class RealtimeFeedClient {
    enum Scope: Equatable { case feed, deployment }

    enum Event {
        case post(Post)
        case taskCompleted(String)
        case deploymentStatus(DeploymentStatusSnapshot)
    }

    private let baseURL: URL
    private let session: URLSession
    private var socket: URLSessionWebSocketTask?
    private var connectionTask: Task<Void, Never>?
    var onEvent: ((Event) -> Void)?

    init(baseURL: URL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    deinit {
        connectionTask?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
    }

    func start(scope: Scope = .feed) {
        guard connectionTask == nil, let url = Self.webSocketURL(from: baseURL) else { return }
        connectionTask = Task { [weak self, session] in
            let decoder = JSONDecoder()
            var reconnectDelay = 0.5
            while !Task.isCancelled, self != nil {
                let task = session.webSocketTask(with: url)
                self?.socket = task
                task.resume()

                do {
                    if scope == .deployment {
                        // The server subscribes to live updates after sending its initial snapshot.
                        try await task.send(.string(#"{"type":"request-deployment-snapshot"}"#))
                    }
                    while !Task.isCancelled {
                        let event = try await Self.receiveEvent(from: task, scope: scope, decoder: decoder)
                        guard !Task.isCancelled, let self, self.socket === task else { break }
                        reconnectDelay = 0.5
                        if let event { self.onEvent?(event) }
                    }
                } catch {
                    // A closed socket is expected while the app is backgrounded or the server restarts.
                }

                task.cancel(with: .goingAway, reason: nil)
                if self?.socket === task { self?.socket = nil }
                guard !Task.isCancelled, self != nil else { return }
                try? await Task.sleep(for: .seconds(reconnectDelay))
                reconnectDelay = min(8, reconnectDelay * 1.5)
            }
        }
    }

    func stop() {
        connectionTask?.cancel()
        connectionTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private nonisolated static func receiveEvent(
        from socket: URLSessionWebSocketTask, scope: Scope, decoder: JSONDecoder
    ) async throws -> Event? {
        let data: Data
        switch try await socket.receive() {
        case .data(let bytes): data = bytes
        case .string(let value): data = Data(value.utf8)
        @unknown default: return nil
        }
        try Task.checkCancellation()
        switch scope {
        case .feed: return (try? decoder.decode(FeedMessage.self, from: data))?.event
        case .deployment: return (try? decoder.decode(DeploymentMessage.self, from: data))?.event
        }
    }

    nonisolated static func webSocketURL(from baseURL: URL) -> URL? {
        guard var parts = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https" else { return nil }
        parts.scheme = "wss"
        parts.path = "/post"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}

private struct FeedMessage: Decodable {
    let event: RealtimeFeedClient.Event?

    enum CodingKeys: String, CodingKey { case type, state, completedAt, name }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        switch try fields.decode(String.self, forKey: .type) {
        case "post":
            event = .post(try Post(from: decoder))
        case "task":
            if try fields.decodeIfPresent(String.self, forKey: .state) == "idle",
               let date = try fields.decodeIfPresent(String.self, forKey: .completedAt), !date.isEmpty,
               let name = try fields.decodeIfPresent(String.self, forKey: .name) {
                event = .taskCompleted(name)
            } else {
                event = nil
            }
        default:
            event = nil
        }
    }
}

private struct DeploymentMessage: Decodable {
    let event: RealtimeFeedClient.Event?

    enum CodingKeys: String, CodingKey { case type }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard try fields.decode(String.self, forKey: .type) == "deployment-status",
              let snapshot = DeploymentStatusSnapshot(message: try DeploymentStatusMessage(from: decoder)) else {
            event = nil
            return
        }
        event = .deploymentStatus(snapshot)
    }
}
