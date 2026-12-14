import Foundation
import HTTPTypes
import OpenAPIRuntime
import OpenAPIURLSession

/// An incoming webhook (the URL is the credential), as Slack's IncomingWebhook.
public struct IncomingWebhook: Sendable {
    public let url: URL
    let transport: any ClientTransport
    let retry: RetryConfig

    public init(url: URL, retry: RetryConfig = RetryConfig(), transport: any ClientTransport = URLSessionTransport()) {
        self.url = url
        self.transport = transport
        self.retry = retry
    }

    public func send(_ message: Schemas.IncomingWebhookRequest) async throws {
        try await postJSON(url, try JSONEncoder().encode(message), transport: transport, retry: retry)
    }

    public func send(text: String) async throws {
        try await send(.init(text: text))
    }
}

/// Answers a slash command or interaction through its `response_url` (30 minutes, 5 uses).
public func respond(to responseURL: URL, with message: Schemas.ResponseUrlRequest, transport: any ClientTransport = URLSessionTransport()) async throws {
    try await postJSON(responseURL, try JSONEncoder().encode(message), transport: transport, retry: RetryConfig())
}

/// POSTs JSON to a full URL through the same transport and retry middleware the generated client uses.
func postJSON(_ url: URL, _ data: Data, transport: any ClientTransport, retry: RetryConfig) async throws {
    var request = HTTPRequest(method: .post, scheme: nil, authority: nil, path: nil)
    request.headerFields[.contentType] = "application/json"
    request.headerFields[.userAgent] = "bundle-sdk-swift/\(BundleClient.version)"
    var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
    request.path = parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")
    parts.path = ""
    parts.query = nil
    let base = parts.url!
    let (response, body) = try await RetryMiddleware(config: retry).intercept(request, body: HTTPBody(data), baseURL: base, operationID: "post") { req, body, base in
        try await transport.send(req, body: body, baseURL: base, operationID: "post")
    }
    guard (200..<300).contains(response.status.code) else {
        var text: String?
        if let body { text = try? await String(collecting: body, upTo: 1 << 16) }
        throw HTTPStatusError(status: response.status.code, body: text)
    }
}
