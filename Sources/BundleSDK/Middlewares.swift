import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Retries: 429 waits `Retry-After` (unless `rejectRateLimitedCalls`); 5xx and network errors back off exponentially.
public struct RetryConfig: Sendable {
    /// Retries after the first try; 0 turns them off.
    public var retries: Int
    public var minTimeout: Duration
    public var maxTimeout: Duration
    public var randomize: Bool
    public var rejectRateLimitedCalls: Bool

    public init(retries: Int = 3, minTimeout: Duration = .milliseconds(500), maxTimeout: Duration = .seconds(30), randomize: Bool = true, rejectRateLimitedCalls: Bool = false) {
        self.retries = retries
        self.minTimeout = minTimeout
        self.maxTimeout = maxTimeout
        self.randomize = randomize
        self.rejectRateLimitedCalls = rejectRateLimitedCalls
    }

    public static let none = RetryConfig(retries: 0)
    public static let fewRetries = RetryConfig()
    public static let tenRetriesInAboutThirtyMinutes = RetryConfig(retries: 10, minTimeout: .seconds(1), maxTimeout: .seconds(300))
}

/// Seconds from a `Retry-After` value (seconds or an HTTP date); 1 when absent or unreadable.
func retryAfterSeconds(_ value: String?, now: Date = Date()) -> Int {
    guard let value, !value.isEmpty else { return 1 }
    if let n = Int(value.trimmingCharacters(in: .whitespaces)) { return max(0, n) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "GMT")
    f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    guard let at = f.date(from: value) else { return 1 }
    return max(0, Int((at.timeIntervalSince(now)).rounded(.up)))
}

private func method(of path: String?) -> String? {
    guard let path, let r = path.range(of: "/api/") else { return nil }
    return String(path[r.upperBound...].prefix { $0 != "?" })
}

/// Bearer token and User-Agent on every call.
struct HeadersMiddleware: ClientMiddleware {
    let token: @Sendable () -> String?
    let headers: [String: String]

    func intercept(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String, next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        if let token = token(), request.headerFields[.authorization] == nil { request.headerFields[.authorization] = "Bearer \(token)" }
        request.headerFields[.userAgent] = "bundle-sdk-swift/\(BundleClient.version)"
        for (k, v) in headers { if let name = HTTPField.Name(k) { request.headerFields[name] = v } }
        return try await next(request, body, baseURL)
    }
}

struct RetryMiddleware: ClientMiddleware {
    let config: RetryConfig
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    func intercept(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String, next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        // Buffered, so each try sends the same bytes.
        let bytes: Data? = if let body { try await Data(collecting: body, upTo: 10 << 20) } else { nil }
        var attempt = 0
        while true {
            let result: (HTTPResponse, HTTPBody?)
            do {
                result = try await next(request, bytes.map { HTTPBody($0) }, baseURL)
            } catch {
                // An answer (ok: false) is final; only a request that got no answer is tried again.
                if error is BundleAPIError || (error as? ClientError)?.underlyingError is BundleAPIError || Task.isCancelled || attempt >= config.retries { throw error }
                try await sleep(backoff(attempt)); attempt += 1
                continue
            }
            let (response, responseBody) = result
            if response.status.code == 429 {
                let wait = retryAfterSeconds(response.headerFields[.retryAfter])
                if config.rejectRateLimitedCalls || attempt >= config.retries { throw RateLimitedError(retryAfter: wait, method: method(of: request.path)) }
                try await sleep(.seconds(wait)); attempt += 1
                continue
            }
            if response.status.code >= 500, attempt < config.retries {
                try await sleep(backoff(attempt)); attempt += 1
                continue
            }
            return (response, responseBody)
        }
    }

    private func backoff(_ attempt: Int) -> Duration {
        let ms = min(config.maxTimeout, config.minTimeout * (1 << min(attempt, 30)))
        return config.randomize ? ms * Double.random(in: 1..<2) : ms
    }
}

/// A Web API answer of `ok: false` (any status but 429) becomes a `BundleAPIError` before the generated code decodes it.
struct OkFalseMiddleware: ClientMiddleware {
    func intercept(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String, next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
        let (response, responseBody) = try await next(request, body, baseURL)
        guard let name = method(of: request.path), response.status.code != 429, let responseBody,
              response.headerFields[.contentType]?.contains("json") == true else { return (response, responseBody) }
        let data = try await Data(collecting: responseBody, upTo: 10 << 20)
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], obj["ok"] as? Bool == false {
            throw BundleAPIError(method: name, error: obj["error"] as? String ?? "unknown_error", needed: obj["needed"] as? String, provided: obj["provided"] as? String, detail: obj["detail"] as? String)
        }
        return (response, HTTPBody(data))
    }
}
