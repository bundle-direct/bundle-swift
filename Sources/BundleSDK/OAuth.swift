import Foundation
import OpenAPIRuntime
import OpenAPIURLSession
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Installing an app in other workspaces (OAuth 2): `authorizeURL` → the person approves → `exchangeCode` with the
/// `code` from your redirect URL. Check `state` on the way back.
///
/// User tokens (`bxp-…`) act as the member who approved: ask with `userScopes`, read `authedUser`. Apps that can't keep
/// a secret (iOS, macOS, CLIs) use PKCE instead of the client secret:
///
///     let pkce = OAuth.PKCE()
///     let url = OAuth.authorizeURL(clientID: id, userScopes: ["search:read"], redirectURI: cb, state: state, codeChallenge: pkce.challenge)
///     let res = try await OAuth.exchangeCode(clientID: id, code: code, codeVerifier: pkce.verifier, redirectURI: cb)
///     // with token rotation on, before res.authedUser?.expiresIn runs out:
///     let next = try await OAuth.refreshToken(clientID: id, refreshToken: res.authedUser!.refreshToken!)
public enum OAuth {
    /// - Parameters:
    ///   - scopes: bot scopes, such as `chat:write` (the install gets a bot token).
    ///   - userScopes: user scopes, such as `search:read` (the member who approves gets a user token).
    ///   - codeChallenge: PKCE's `challenge`; then exchange the code with its `verifier` and no secret.
    public static func authorizeURL(clientID: String, scopes: [String] = [], userScopes: [String] = [], redirectURI: String, state: String, codeChallenge: String? = nil, baseURL: URL = BundleClient.defaultBaseURL) -> URL {
        precondition(!scopes.isEmpty || !userScopes.isEmpty, "authorizeURL: pass scopes, userScopes or both")
        var c = URLComponents(url: baseURL.appendingPathComponent("oauth/authorize"), resolvingAgainstBaseURL: false)!
        var items: [URLQueryItem] = [.init(name: "client_id", value: clientID)]
        if !scopes.isEmpty { items.append(.init(name: "scope", value: scopes.joined(separator: ","))) }
        if !userScopes.isEmpty { items.append(.init(name: "user_scope", value: userScopes.joined(separator: ","))) }
        items += [.init(name: "redirect_uri", value: redirectURI), .init(name: "state", value: state)]
        if let codeChallenge { items += [.init(name: "code_challenge", value: codeChallenge), .init(name: "code_challenge_method", value: "S256")] }
        c.queryItems = items
        return c.url!
    }

    /// A random `state` (128 bits, URL-safe).
    public static func newState() -> String { base64url(random(16)) }

    /// PKCE (RFC 7636, S256): a random `verifier` (256 bits) and its `challenge`, BASE64URL(SHA-256(verifier)).
    public struct PKCE: Sendable {
        public let verifier: String
        public let challenge: String

        public init() { self.init(verifier: OAuth.base64url(OAuth.random(32))) }
        public init(verifier: String) {
            self.verifier = verifier
            challenge = OAuth.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        }
    }

    /// oauth.v2.access: the code → the bot token (`accessToken`) and/or the member's user token (`authedUser`).
    /// Pass `clientSecret`, or `codeVerifier` with PKCE. Throws `BundleAPIError` (`invalid_code`, …).
    public static func exchangeCode(clientID: String, clientSecret: String? = nil, code: String, codeVerifier: String? = nil, redirectURI: String? = nil, baseURL: URL = BundleClient.defaultBaseURL, transport: any ClientTransport = URLSessionTransport()) async throws -> Schemas.OauthV2AccessResponse {
        precondition(clientSecret != nil || codeVerifier != nil, "exchangeCode: pass clientSecret or codeVerifier")
        return try await access(.init(clientId: clientID, clientSecret: clientSecret, code: code, codeVerifier: codeVerifier, redirectUri: redirectURI), baseURL: baseURL, transport: transport)
    }

    /// Token rotation: a refresh token (`bxr-…`, single use) → a new user token and the next refresh token, in `authedUser`.
    public static func refreshToken(clientID: String, clientSecret: String? = nil, refreshToken: String, baseURL: URL = BundleClient.defaultBaseURL, transport: any ClientTransport = URLSessionTransport()) async throws -> Schemas.OauthV2AccessResponse {
        try await access(.init(clientId: clientID, clientSecret: clientSecret, grantType: .refreshToken, refreshToken: refreshToken), baseURL: baseURL, transport: transport)
    }

    private static func access(_ form: Schemas.OauthV2AccessRequest, baseURL: URL, transport: any ClientTransport) async throws -> Schemas.OauthV2AccessResponse {
        let client = BundleClient(token: nil, baseURL: baseURL, transport: transport).client
        return try await call("oauth.v2.access") { try await client.oauth_v2_access(body: .urlEncodedForm(form)).ok.body.json }
    }

    static func random(_ count: Int) -> Data {
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &g) })
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
