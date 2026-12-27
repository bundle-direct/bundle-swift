import Foundation
import HTTPTypes
import OpenAPIRuntime
import XCTest
@testable import BundleSDK

/// A fake API: records requests, answers from a queue.
final class FakeTransport: ClientTransport, @unchecked Sendable {
    struct Sent { let request: HTTPRequest; let body: String; let baseURL: URL }
    private let lock = NSLock()
    private var answers: [(Int, String, [HTTPField.Name: String])]
    private(set) var sent: [Sent] = []

    init(_ answers: [(Int, String, [HTTPField.Name: String])]) { self.answers = answers }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        let text = if let body { try await String(collecting: body, upTo: 1 << 20) } else { "" }
        let (status, answer, headers) = lock.withLock {
            sent.append(Sent(request: request, body: text, baseURL: baseURL))
            return answers.removeFirst()
        }
        var fields = HTTPFields()
        fields[.contentType] = "application/json"
        for (k, v) in headers { fields[k] = v }
        return (HTTPResponse(status: .init(code: status), headerFields: fields), HTTPBody(answer))
    }
}

let fast = RetryConfig(minTimeout: .milliseconds(1), maxTimeout: .milliseconds(2), randomize: false)
let base = URL(string: "https://api.test")!
func json(_ text: String) -> [String: Any] { try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }

final class BundleSDKTests: XCTestCase {
    func testPostsWithGroupMethodTokenAndJSON() async throws {
        let t = FakeTransport([(200, #"{"ok":true,"channel":"C1","ts":"1.2","message":{"text":"hi"}}"#, [:])])
        let sent = try await BundleClient(token: "bxb-test", baseURL: base, retry: fast, transport: t).chat.postMessage(.init(channel: "C1", text: "hi"))
        XCTAssertEqual(sent.ts, "1.2")
        let r = t.sent[0].request
        XCTAssertEqual(r.path, "/api/chat.postMessage")
        XCTAssertEqual(r.headerFields[.authorization], "Bearer bxb-test")
        XCTAssertEqual(r.headerFields[.userAgent], "bundle-sdk-swift/\(BundleClient.version)")
        XCTAssertEqual(json(t.sent[0].body) as NSDictionary, ["channel": "C1", "text": "hi"])
    }

    func testOkFalseThrowsBundleAPIError() async throws {
        let t = FakeTransport([(200, #"{"ok":false,"error":"missing_scope","needed":"chat:write","provided":"commands"}"#, [:])])
        do {
            _ = try await BundleClient(token: "t", baseURL: base, retry: fast, transport: t).chat.postMessage(.init(channel: "C", text: "x"))
            XCTFail("no error")
        } catch let e as BundleAPIError {
            XCTAssertEqual(e.error, "missing_scope")
            XCTAssertEqual(e.needed, "chat:write")
            XCTAssertEqual(e.method, "chat.postMessage")
        }
    }

    func testRetriesAfter429And5xxThenRejectsWhenAsked() async throws {
        let ok = #"{"ok":true,"url":"https://x/","team":"Acme","team_id":"W1","user_id":"U1","bot_id":"B1","app_id":"A1"}"#
        let t = FakeTransport([(429, #"{"ok":false,"error":"ratelimited"}"#, [.retryAfter: "0"]), (503, "{}", [:]), (200, ok, [:])])
        let me = try await BundleClient(token: "t", baseURL: base, retry: fast, transport: t).auth.test()
        XCTAssertEqual(me.teamId, "W1")
        XCTAssertEqual(t.sent.count, 3)
        XCTAssertEqual(Set(t.sent.map(\.body)).count, 1) // the same body on each try

        let limited = FakeTransport([(429, #"{"ok":false,"error":"ratelimited"}"#, [.retryAfter: "30"])])
        var reject = fast
        reject.rejectRateLimitedCalls = true
        do {
            _ = try await BundleClient(token: "t", baseURL: base, retry: reject, transport: limited).auth.test()
            XCTFail("no error")
        } catch let e as RateLimitedError {
            XCTAssertEqual(e.retryAfter, 30)
            XCTAssertEqual(e.method, "auth.test")
        }
    }

    func testPaginatesByNextCursor() async throws {
        let t = FakeTransport([
            (200, #"{"ok":true,"messages":[{"text":"c"},{"text":"b"}],"has_more":true,"response_metadata":{"next_cursor":"c2"}}"#, [:]),
            (200, #"{"ok":true,"messages":[{"text":"a"}],"has_more":false,"response_metadata":{"next_cursor":""}}"#, [:]),
        ])
        let bundle = BundleClient(token: "t", baseURL: base, retry: fast, transport: t)
        var pages = 0
        for try await page in BundleClient.paginate({ $0.responseMetadata.nextCursor }, { cursor in try await bundle.conversations.history(.init(channel: "C", limit: 2, cursor: cursor)) }) {
            pages += 1
            XCTAssertFalse(page.messages.isEmpty)
        }
        XCTAssertEqual(pages, 2)
        XCTAssertEqual(json(t.sent[1].body)["cursor"] as? String, "c2")
    }

    func testOAuth() async throws {
        let url = OAuth.authorizeURL(clientID: "A1", scopes: ["chat:write", "channels:read"], redirectURI: "https://x.test/cb", state: "s")
        XCTAssertEqual(url.path, "/oauth/authorize")
        XCTAssertTrue(url.absoluteString.contains("scope=chat:write,channels:read"))
        let t = FakeTransport([(200, #"{"ok":true,"access_token":"bxb-new","token_type":"bot","team":{"id":"W1"}}"#, [:])])
        let install = try await OAuth.exchangeCode(clientID: "A1", clientSecret: "sec", code: "c0de", baseURL: base, transport: t)
        XCTAssertEqual(install.accessToken, "bxb-new")
        XCTAssertNil(t.sent[0].request.headerFields[.authorization])
        XCTAssertEqual(t.sent[0].request.headerFields[.contentType], "application/x-www-form-urlencoded")
        XCTAssertTrue(t.sent[0].body.contains("code=c0de"))
    }

    func testVerifiesSlacksDocumentedExample() throws {
        let secret = "8f742231b10e8888abcd99yyyzzz85a5"
        let body = Data("token=xyzz0WbapA4vBCDEFasx0q6G&team_id=T1DC2JH3J&team_domain=testteamnow&channel_id=G8PSS9T3V&channel_name=foobar&user_id=U2CERLKJA&user_name=roadrunner&command=%2Fwebhook-collect&text=&response_url=https%3A%2F%2Fhooks.slack.com%2Fcommands%2FT1DC2JH3J%2F397700885554%2F96rGlfmibIGlgcZRskXaIFfN&trigger_id=398738663015.47445629121.803a0bc887a14d10d2c447fce8b6703c".utf8)
        let headers = ["x-bundle-request-timestamp": "1531420618", "x-bundle-signature": "v0=a2114d57b48eac39b9ad189dd8316235a7b4a8d21a10bd27519666489c69b503"]
        let lookup = { (name: String) in headers[name.lowercased()] }
        let then = Date(timeIntervalSince1970: 1531420618)
        XCTAssertTrue(RequestVerifier.isValid(signingSecret: secret, body: body, header: lookup, now: then))
        XCTAssertFalse(RequestVerifier.isValid(signingSecret: "other", body: body, header: lookup, now: then))
        XCTAssertFalse(RequestVerifier.isValid(signingSecret: secret, body: body, header: lookup, now: then.addingTimeInterval(301)))
        let signed = RequestVerifier.sign(signingSecret: secret, body: "a=1", now: then)
        XCTAssertNoThrow(try RequestVerifier.verify(signingSecret: secret, body: Data("a=1".utf8), header: { signed[$0] }, now: then))
    }

    func testIncomingWebhook() async throws {
        let t = FakeTransport([(200, "ok", [:]), (404, "gone", [:])])
        let hook = IncomingWebhook(url: URL(string: "https://api.test/v1/hooks/W/H/S")!, retry: fast, transport: t)
        try await hook.send(text: "Deployed")
        XCTAssertEqual(t.sent[0].request.path, "/v1/hooks/W/H/S")
        XCTAssertEqual(json(t.sent[0].body)["text"] as? String, "Deployed")
        do { try await hook.send(text: "x"); XCTFail("no error") } catch let e as HTTPStatusError { XCTAssertEqual(e.status, 404) }
    }

    func testAgentRoutes() async throws {
        let t = FakeTransport([
            (200, #"{"workspaces":[{"id":"W1","name":"Acme","slug":"acme","createdAt":1767268800000}]}"#, [:]),
            (200, #"{"message":{"id":"M1","channelId":"C1","seq":4,"authorId":"U1","text":"hi","blocks":[],"createdAt":1767268800000,"deleted":false,"reactions":[],"replyCount":0,"replyUserIds":[],"files":[]}}"#, [:]),
        ])
        let agent = AgentClient(token: "bat_x", baseURL: base, retry: fast, transport: t)
        let ws = try await agent.workspaceID()
        XCTAssertEqual(ws, "W1")
        let posted = try await agent.postMessage(ws, channelID: "C1", .init(text: "hi"), idempotencyKey: "k1")
        XCTAssertEqual(posted.message.createdAt, 1767268800000)
        XCTAssertEqual(t.sent[1].request.path, "/v1/w/W1/channels/C1/messages")
        XCTAssertEqual(t.sent[1].request.headerFields[.authorization], "Bearer bat_x")
        XCTAssertEqual(t.sent[1].request.headerFields[HTTPField.Name("Idempotency-Key")!], "k1")
    }

    /// An app that brings its own auth (a token that refreshes) passes middlewares instead of a token.
    func testAgentRoutesWithOwnMiddlewaresAndReactions() async throws {
        struct Auth: ClientMiddleware {
            let token: @Sendable () -> String
            func intercept(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String, next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)) async throws -> (HTTPResponse, HTTPBody?) {
                var request = request
                request.headerFields[.authorization] = "Bearer \(token())"
                return try await next(request, body, baseURL)
            }
        }
        let t = FakeTransport([(204, "", [:]), (204, "", [:])])
        let agent = AgentClient(baseURL: base, retry: .none, transport: t, middlewares: [Auth(token: { "s1" })])
        try await agent.addReaction("W1", messageID: "M1", emoji: "wave")
        try await agent.removeReaction("W1", messageID: "M1", emoji: "wave")
        XCTAssertEqual(t.sent.map { "\($0.request.method) \($0.request.path ?? "")" }, ["POST /v1/w/W1/messages/M1/reactions", "DELETE /v1/w/W1/messages/M1/reactions"])
        XCTAssertEqual(t.sent[1].request.headerFields[.authorization], "Bearer s1")
        XCTAssertEqual(json(t.sent[1].body)["emoji"] as? String, "wave")
    }

    func testRetryAfterSeconds() {
        XCTAssertEqual(retryAfterSeconds("5"), 5)
        XCTAssertEqual(retryAfterSeconds("Thu, 01 Jan 1970 00:00:10 GMT", now: Date(timeIntervalSince1970: 0)), 10)
        XCTAssertEqual(retryAfterSeconds(nil), 1)
    }
}

final class UserTokenUploadSocketTests: XCTestCase {
    func testPKCEChallengeAndUserScopeAuthorizeURL() {
        XCTAssertEqual(OAuth.PKCE(verifier: "dBjftJeZ4CVP-mJ92ZbmBwZ0xq3qCIhzECc6OkJTlyM").challenge, "gpWCaDjIANI1pSTwyCzkU8PfXbJr3Ull9EqGcB1b1Ak")
        let p = OAuth.PKCE()
        XCTAssertEqual(p.verifier.count, 43)
        XCTAssertEqual(OAuth.PKCE(verifier: p.verifier).challenge, p.challenge)
        let url = OAuth.authorizeURL(clientID: "A1", userScopes: ["search:read"], redirectURI: "http://127.0.0.1:8765/cb", state: "s", codeChallenge: "ch")
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(q, ["client_id": "A1", "user_scope": "search:read", "redirect_uri": "http://127.0.0.1:8765/cb", "state": "s", "code_challenge": "ch", "code_challenge_method": "S256"])
    }

    func testExchangeWithVerifierAndRefresh() async throws {
        let t = FakeTransport([
            (200, #"{"ok":true,"authed_user":{"id":"U1","access_token":"bxp-1","token_type":"user","refresh_token":"bxr-1","expires_in":43200}}"#, [:]),
            (200, #"{"ok":true,"app_id":"A1","team":{"id":"W1"},"authed_user":{"id":"U1","scope":"search:read","token_type":"user","access_token":"bxp-2","refresh_token":"bxr-2","expires_in":43200},"access_token":"bxp-2","token_type":"user","refresh_token":"bxr-2","expires_in":43200}"#, [:]),
        ])
        let res = try await OAuth.exchangeCode(clientID: "A1", code: "c", codeVerifier: "v", baseURL: base, transport: t)
        XCTAssertEqual(res.authedUser?.accessToken, "bxp-1")
        XCTAssertEqual(Set(t.sent[0].body.split(separator: "&").map(String.init)), ["client_id=A1", "code=c", "code_verifier=v"])
        XCTAssertNil(t.sent[0].request.headerFields[.authorization])
        let next = try await OAuth.refreshToken(clientID: "A1", refreshToken: "bxr-1", baseURL: base, transport: t)
        XCTAssertEqual(next.authedUser?.refreshToken, "bxr-2")
        XCTAssertEqual(next.tokenType, .user)
        XCTAssertEqual(next.refreshToken, "bxr-2")
        XCTAssertEqual(Set(t.sent[1].body.split(separator: "&").map(String.init)), ["client_id=A1", "grant_type=refresh_token", "refresh_token=bxr-1"])
    }

    func testFilesUploadV2() async throws {
        let t = FakeTransport([
            (200, #"{"ok":true,"upload_url":"https://up.test/u/1?k=2","file_id":"F1"}"#, [:]),
            (200, "OK", [:]),
            (200, #"{"ok":true,"files":[{"id":"F1","name":"a.txt","title":"A","mimetype":"text/plain","size":2}]}"#, [:]),
        ])
        let bundle = BundleClient(token: "bxb-test", baseURL: base, retry: fast, transport: t)
        let res = try await bundle.filesUploadV2(channelID: "C1", files: [.init(data: Data("hi".utf8), filename: "a.txt", title: "A")], initialComment: "here")
        XCTAssertEqual(res.files.first?.id, "F1")
        XCTAssertEqual(json(t.sent[0].body) as NSDictionary, ["filename": "a.txt", "length": 2])
        XCTAssertEqual(t.sent[1].baseURL.absoluteString, "https://up.test")
        XCTAssertEqual(t.sent[1].request.path, "/u/1?k=2")
        XCTAssertEqual(t.sent[1].body, "hi")
        XCTAssertNil(t.sent[1].request.headerFields[.authorization])
        XCTAssertEqual(json(t.sent[2].body) as NSDictionary, ["files": [["id": "F1", "title": "A"]], "channel_id": "C1", "initial_comment": "here"])
    }

    func testSocketModeOpensAndParsesEnvelopes() async throws {
        let t = FakeTransport([(200, #"{"ok":true,"url":"wss://x.test/v1/apps/socket?ticket=t"}"#, [:])])
        let url = try await SocketModeClient(appToken: "bxa-1", baseURL: base, retry: fast, transport: t).connectionURL()
        XCTAssertEqual(url.absoluteString, "wss://x.test/v1/apps/socket?ticket=t")
        XCTAssertEqual(t.sent[0].request.path, "/api/apps.connections.open")
        XCTAssertEqual(t.sent[0].request.headerFields[.authorization], "Bearer bxa-1")

        let sent = Sent()
        let frame = #"{"envelope_id":"E1","type":"slash_commands","payload":{"command":"/hi","text":"there"},"accepts_response_payload":true}"#
        let req = try XCTUnwrap(SocketModeClient.Request.parse(frame) { await sent.add($0) })
        XCTAssertEqual(req.type, "slash_commands")
        XCTAssertEqual(json(String(decoding: req.payload, as: UTF8.self))["text"] as? String, "there")
        try await req.ack(["text": "hello"])
        let acked = await sent.all
        XCTAssertEqual(json(acked[0]) as NSDictionary, ["envelope_id": "E1", "payload": ["text": "hello"]])

        let event = try XCTUnwrap(SocketModeClient.Request.parse(#"{"envelope_id":"E2","type":"events_api","payload":{"event":{"type":"app_mention"}},"accepts_response_payload":false}"#) { _ in })
        XCTAssertEqual(event.eventType, "app_mention")
        XCTAssertNil(SocketModeClient.Request.parse(#"{"type":"hello"}"#) { _ in })
        XCTAssertEqual(SocketModeClient.frameType(#"{"type":"disconnect","reason":"refresh_requested"}"#), "disconnect")
    }
}

actor Sent {
    var all: [String] = []
    func add(_ s: String) { all.append(s) }
}
