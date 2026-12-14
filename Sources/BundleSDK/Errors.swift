import Foundation
import OpenAPIRuntime

/// The API answered `ok: false`. `error` is its code, such as `channel_not_found` or `missing_scope`.
public struct BundleAPIError: Error, Sendable, Hashable, CustomStringConvertible {
    public let method: String
    public let error: String
    /// With `missing_scope`: the scope the method needs.
    public let needed: String?
    public let provided: String?
    public let detail: String?

    public var description: String {
        "\(method) failed: \(error)" + (needed.map { " (needs \($0))" } ?? "") + (detail.map { ": \($0)" } ?? "")
    }
}

/// Rate limited, and the client was told not to wait or ran out of retries. Wait `retryAfter` seconds.
public struct RateLimitedError: Error, Sendable, Hashable {
    public let retryAfter: Int
    public let method: String?
}

/// An HTTP status the SDK can't read as a success (a 404 on a regenerated webhook, a 5xx after its retries).
public struct HTTPStatusError: Error, Sendable, Hashable {
    public let status: Int
    public let body: String?
}

/// A request from Bundle failed signature verification.
public struct SignatureError: Error, Sendable, Hashable {
    public let reason: String
}

/// Runs a generated call and rethrows the SDK's own errors (OpenAPIRuntime wraps what middlewares throw in ClientError).
func call<T>(_ method: String, _ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let error as ClientError {
        if let own = error.underlyingError as? BundleAPIError { throw own }
        if let own = error.underlyingError as? RateLimitedError { throw own }
        if let own = error.underlyingError as? HTTPStatusError { throw own }
        throw error
    }
}
