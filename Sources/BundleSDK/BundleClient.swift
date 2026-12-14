import Foundation
import OpenAPIRuntime
import OpenAPIURLSession

/// The Web API client, shaped like Slack's SDKs:
///
///     let bundle = BundleClient(token: ProcessInfo.processInfo.environment["BUNDLE_BOT_TOKEN"])
///     let sent = try await bundle.chat.postMessage(.init(channel: "C123", text: "Hello"))
///
/// Each group (`chat`, `conversations`, …) calls the client Swift OpenAPI Generator made from the spec. `ok: false`
/// throws `BundleAPIError`; 429 waits `Retry-After` or throws `RateLimitedError`.
public struct BundleClient: Sendable {
    public static let version = "0.1.0"
    public static let defaultBaseURL = URL(string: "https://app.bundle.direct")!

    /// The generated client underneath, for operations the groups don't cover yet.
    public let client: Client
    /// The transport and retry policy, for requests outside the spec (files upload v2's upload URLs).
    let transport: any ClientTransport
    let retry: RetryConfig

    /// - Parameters:
    ///   - token: a bot token (`bxb-…`); nil for calls that take none (oauth.v2.access).
    ///   - transport: defaults to URLSession; pass another `ClientTransport` (AsyncHTTPClient on servers, a fake in tests).
    public init(token: String?, baseURL: URL = BundleClient.defaultBaseURL, retry: RetryConfig = RetryConfig(), headers: [String: String] = [:], transport: any ClientTransport = URLSessionTransport()) {
        self.transport = transport
        self.retry = retry
        client = Client(
            serverURL: baseURL,
            transport: transport,
            middlewares: [HeadersMiddleware(token: { token }, headers: headers), RetryMiddleware(config: retry), OkFalseMiddleware()]
        )
    }

    /// Every page of a cursor-paged method, following `response_metadata.next_cursor`:
    ///
    ///     for try await page in BundleClient.paginate({ $0.responseMetadata.nextCursor }) { cursor in
    ///         try await bundle.conversations.history(.init(channel: "C123", cursor: cursor))
    ///     } { … }
    public static func paginate<Page: Sendable>(_ nextCursor: @escaping @Sendable (Page) -> String?, _ fetch: @escaping @Sendable (String?) async throws -> Page) -> AsyncThrowingStream<Page, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var cursor: String?
                do {
                    repeat {
                        let page = try await fetch(cursor)
                        continuation.yield(page)
                        cursor = nextCursor(page).flatMap { $0.isEmpty ? nil : $0 }
                    } while cursor != nil
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The spec's types, as `Bundle.ChatPostMessageRequest` etc.
public typealias Schemas = Components.Schemas
