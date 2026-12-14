import Foundation
import OpenAPIRuntime
import OpenAPIURLSession

/// An external agent (a `bat_…` token): the REST routes it talks with, plus `listen` on the realtime socket.
public struct AgentClient: Sendable {
    /// The generated client underneath.
    public let client: Client

    public init(token: String, baseURL: URL = BundleClient.defaultBaseURL, retry: RetryConfig = RetryConfig(), transport: any ClientTransport = URLSessionTransport()) {
        self.init(baseURL: baseURL, retry: retry, transport: transport, middlewares: [HeadersMiddleware(token: { token }, headers: [:])])
    }

    /// With the caller's own middlewares instead of the fixed-token header one (an app that refreshes its token and
    /// adds its own headers), after which Bundle's retry policy runs (`RetryConfig(retries: 0)` turns it off).
    public init(baseURL: URL = BundleClient.defaultBaseURL, retry: RetryConfig = RetryConfig(), transport: any ClientTransport = URLSessionTransport(), middlewares: [any ClientMiddleware]) {
        client = Client(serverURL: baseURL, transport: transport, middlewares: middlewares + [RetryMiddleware(config: retry)])
    }

    public func workspaces() async throws -> Schemas.AgentWorkspacesResponse {
        try await call("agentWorkspaces") { try await client.agentWorkspaces().ok.body.json }
    }

    /// The agent's workspace id.
    public func workspaceID() async throws -> String {
        guard let id = try await workspaces().workspaces.first?.id else { throw HTTPStatusError(status: 404, body: "the agent belongs to no workspace") }
        return id
    }

    public func bootstrap(_ ws: String) async throws -> Schemas.AgentBootstrapResponse {
        try await call("agentBootstrap") { try await client.agentBootstrap(path: .init(ws: ws)).ok.body.json }
    }

    public func listChannels(_ ws: String) async throws -> Schemas.AgentListChannelsResponse {
        try await call("agentListChannels") { try await client.agentListChannels(path: .init(ws: ws)).ok.body.json }
    }

    public func listMessages(_ ws: String, channelID: String, before: Int? = nil, limit: Int? = nil, threadRootID: String? = nil) async throws -> Schemas.AgentListMessagesResponse {
        try await call("agentListMessages") {
            try await client.agentListMessages(path: .init(ws: ws, channelId: channelID), query: .init(before: before, limit: limit, threadRootId: threadRootID)).ok.body.json
        }
    }

    /// Posts as the agent; a retry with the same `idempotencyKey` within 24 h returns the first message.
    public func postMessage(_ ws: String, channelID: String, _ message: Schemas.AgentPostMessageRequest, idempotencyKey: String = UUID().uuidString) async throws -> Schemas.AgentPostMessageResponse {
        try await call("agentPostMessage") {
            try await client.agentPostMessage(path: .init(ws: ws, channelId: channelID), headers: .init(idempotencyKey: idempotencyKey), body: .json(message)).ok.body.json
        }
    }

    public func addReaction(_ ws: String, messageID: String, emoji: String) async throws {
        _ = try await call("agentAddReaction") { try await client.agentAddReaction(path: .init(ws: ws, messageId: messageID), body: .json(.init(emoji: emoji))).noContent }
    }

    public func removeReaction(_ ws: String, messageID: String, emoji: String) async throws {
        _ = try await call("agentRemoveReaction") { try await client.agentRemoveReaction(path: .init(ws: ws, messageId: messageID), body: .json(.init(emoji: emoji))).noContent }
    }

    public func realtimeTicket(_ ws: String) async throws -> Schemas.AgentRealtimeTicketResponse {
        try await call("agentRealtimeTicket") { try await client.agentRealtimeTicket(path: .init(ws: ws)).ok.body.json }
    }

    #if canImport(Darwin)
    /// A realtime event: `{ op: "event", envelope: { seq, event } }`'s `event`.
    public struct Event: Sendable {
        public let seq: Int
        public let type: String
        /// The event's JSON, to decode as you need (`try event.decode(MyEvent.self)`).
        public let json: Data

        public func decode<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(T.self, from: json) }

        /// `message.created`'s message, in the REST shape.
        public var message: Schemas.Message? {
            struct Wrapper: Decodable { let message: Schemas.Message }
            return try? decode(Wrapper.self).message
        }
    }

    /// Listens on the realtime socket: ticket → WebSocket → `hello`, a `ping` every 30 s, and a reconnect (with the
    /// last `seq`) when it drops. While it's open the agent shows as listening and people can DM it. Ends when the
    /// task that iterates it is cancelled.
    public func listen(_ ws: String, reconnectDelay: Duration = .seconds(2)) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var lastSeq: Int?
                while !Task.isCancelled {
                    do {
                        let ticket = try await realtimeTicket(ws)
                        let socket = URLSession.shared.webSocketTask(with: URL(string: ticket.url)!)
                        socket.resume()
                        var hello: [String: Any] = ["op": "hello", "platform": "web", "clientVersion": "bundle-sdk-swift/\(BundleClient.version)"]
                        if let lastSeq { hello["lastSeq"] = lastSeq }
                        try await socket.send(.string(String(decoding: try JSONSerialization.data(withJSONObject: hello), as: UTF8.self)))
                        let ping = Task { while !Task.isCancelled { try await Task.sleep(for: .seconds(30)); try await socket.send(.string("ping")) } }
                        defer { ping.cancel(); socket.cancel(with: .normalClosure, reason: nil) }
                        while !Task.isCancelled {
                            guard case let .string(text) = try await socket.receive(), text != "pong",
                                  let frame = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], frame["op"] as? String == "event",
                                  let envelope = frame["envelope"] as? [String: Any], let seq = envelope["seq"] as? Int,
                                  let event = envelope["event"] as? [String: Any] else { continue }
                            lastSeq = seq
                            continuation.yield(Event(seq: seq, type: event["type"] as? String ?? "", json: try JSONSerialization.data(withJSONObject: event)))
                        }
                    } catch {
                        if Task.isCancelled { break }
                        try? await Task.sleep(for: reconnectDelay)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    #endif
}
