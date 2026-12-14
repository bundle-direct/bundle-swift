import Foundation
import OpenAPIRuntime
import OpenAPIURLSession

/// Socket Mode, as Slack's: an app with an app-level token (`bxa-…`) gets its events, slash commands and interactions
/// over a WebSocket instead of a public HTTPS URL.
///
///     let socket = SocketModeClient(appToken: ProcessInfo.processInfo.environment["BUNDLE_APP_TOKEN"]!)
///     for try await request in socket.requests() {
///         try await request.ack()                       // within 3 seconds
///         if request.type == "events_api" { print(request.eventType ?? "") }
///     }
///
/// apps.connections.open → a `wss://` URL; envelopes `{ envelope_id, type, payload, accepts_response_payload,
/// retry_attempt?, retry_reason? }` are acked with `{ envelope_id, payload? }`; `hello` opens and `disconnect` asks the
/// client to reconnect (it does, on a fresh URL).
public struct SocketModeClient: Sendable {
    let web: BundleClient

    public init(appToken: String, baseURL: URL = BundleClient.defaultBaseURL, retry: RetryConfig = RetryConfig(), transport: any ClientTransport = URLSessionTransport()) {
        web = BundleClient(token: appToken, baseURL: baseURL, retry: retry, transport: transport)
    }

    /// apps.connections.open: a fresh `wss://` URL for one connection.
    public func connectionURL() async throws -> URL {
        let open = try await web.apps.connections.open()
        guard let string = open.url, let url = URL(string: string) else { throw HTTPStatusError(status: 200, body: "apps.connections.open answered without a url") }
        return url
    }

    /// One envelope: an Events API event (`events_api`), a slash command (`slash_commands`) or an interaction (`interactive`).
    public struct Request: Sendable {
        public let envelopeID: String
        public let type: String
        /// The envelope's `payload`, to decode as you need (`try request.decode(MyPayload.self)`).
        public let payload: Data
        public let acceptsResponsePayload: Bool
        public let retryAttempt: Int?
        public let retryReason: String?
        /// For `events_api`: the event's type (`message`, `app_mention`, …).
        public let eventType: String?
        let send: @Sendable (String) async throws -> Void

        public func decode<T: Decodable>(_ type: T.Type) throws -> T { try JSONDecoder().decode(T.self, from: payload) }

        /// Acknowledge within 3 seconds; for slash commands and interactions, optionally with a response payload.
        public func ack(_ response: [String: any Sendable]? = nil) async throws {
            var frame: [String: Any] = ["envelope_id": envelopeID]
            if let response, acceptsResponsePayload { frame["payload"] = response }
            try await send(String(decoding: try JSONSerialization.data(withJSONObject: frame), as: UTF8.self))
        }

        /// Parses a frame; nil for `hello`, `disconnect` and anything that isn't an envelope.
        static func parse(_ text: String, send: @escaping @Sendable (String) async throws -> Void) -> Request? {
            guard let frame = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let id = frame["envelope_id"] as? String, let type = frame["type"] as? String else { return nil }
            let payload = frame["payload"] as? [String: Any] ?? [:]
            return Request(
                envelopeID: id, type: type,
                payload: (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8),
                acceptsResponsePayload: frame["accepts_response_payload"] as? Bool ?? false,
                retryAttempt: frame["retry_attempt"] as? Int, retryReason: frame["retry_reason"] as? String,
                eventType: type == "events_api" ? (payload["event"] as? [String: Any])?["type"] as? String : nil,
                send: send
            )
        }
    }

    static func frameType(_ text: String) -> String? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])?["type"] as? String
    }

    #if canImport(Darwin)
    /// Connects and yields each envelope; reconnects on `disconnect` or a drop. Ends when the iterating task is cancelled.
    public func requests(reconnectDelay: Duration = .seconds(2)) -> AsyncThrowingStream<Request, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                while !Task.isCancelled {
                    do {
                        let socket = URLSession.shared.webSocketTask(with: try await connectionURL())
                        socket.resume()
                        defer { socket.cancel(with: .normalClosure, reason: nil) }
                        let send: @Sendable (String) async throws -> Void = { try await socket.send(.string($0)) }
                        receive: while !Task.isCancelled {
                            guard case let .string(text) = try await socket.receive() else { continue }
                            if let request = Request.parse(text, send: send) { continuation.yield(request); continue }
                            if Self.frameType(text) == "disconnect" { break receive }
                        }
                    } catch {
                        if Task.isCancelled { break }
                    }
                    try? await Task.sleep(for: reconnectDelay)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    #endif
}
